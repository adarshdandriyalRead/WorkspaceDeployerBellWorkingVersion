/**
 * Works out, per product decomposition rule, what the Decomposition Rule Deployer would change on the target.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-05
 * @group P2O Team
 * @description Create: source rules the target is missing, with their enrichment rules. Modify: rules on both orgs
 * whose fields, condition or enrichment rules differ; target-only enrichment rules are only reported. Delete: target
 * rules with their enrichment rules. Rules match by Global Key, then by name, source, destination and priority.
 * Products, classifications, attributes and transform groups are remapped to target Ids; a row that cannot be
 * remapped safely is HOLD with the reason, never guessed.
 */
public with sharing class WD_DecompPlanner {
	/**
	 * @description What to plan.
	 */
	public class Scope {
		/** @description create, modify or delete. */
		public String mode;
		/** @description Row keys to plan; null plans every rule. */
		public Set<String> onlyKeys;
		/** @description Part Ids the user unticked, by row key. */
		public Map<String, Set<String>> skipped = new Map<String, Set<String>>();

		/**
		 * @description Builds a scope.
		 * @param mode create, modify or delete
		 * @param onlyKeys Row keys to plan; null plans every rule
		 */
		public Scope(String mode, Set<String> onlyKeys) {
			this.mode = mode;
			this.onlyKeys = onlyKeys;
		}

		Boolean wants(String key) {
			return onlyKeys == null || onlyKeys.contains(key);
		}

		Set<String> skipFor(String key) {
			return skipped.containsKey(key) ? skipped.get(key) : new Set<String>();
		}
	}

	/**
	 * @description Planner output.
	 */
	public class Result {
		/** @description One plan per rule, sorted by source, destination and name. */
		public List<Plan> plans = new List<Plan>();
		/** @description Plans by row key. */
		public Map<String, Plan> byKey = new Map<String, Plan>();
	}

	/**
	 * @description What one decomposition rule row would change.
	 */
	public class Plan {
		/** @description Row key: the source rule Id, or the target rule Id in delete mode. */
		public String key;
		/** @description Source to destination. */
		public String label;
		/** @description Rule name. */
		public String name;
		/** @description CREATE, UPDATE, DELETE or HOLD. */
		public String change;
		/** @description Source rule Id. */
		public String sourceId;
		/** @description Target rule Id. */
		public String targetId;
		/** @description Global Key. */
		public String globalKey;
		/** @description Readable list of the writes. */
		public List<String> actions = new List<String>();
		/** @description Why the row cannot be written. */
		public List<String> blockers = new List<String>();
		/** @description Information only. */
		public List<String> notes = new List<String>();
		/** @description Rule writes and enrichment deletes; they run before the condition is compiled. */
		public List<WD_ContextApply.Op> ops = new List<WD_ContextApply.Op>();
		/** @description Enrichment creates and updates; they run once the rule and its condition are saved. */
		public List<WD_ContextApply.Op> childOps = new List<WD_ContextApply.Op>();
		/** @description The rule create or update, when there is one. */
		public WD_ContextApply.Op ruleOp;
		/** @description ConditionData to compile on the target; null when nothing to compile. */
		public String condition;
		/** @description Target ConditionData before this deploy, put back when compiling fails. */
		public String oldCondition;
		/** @description Why compiling the condition failed. */
		public String compileError;
		/** @description Every part of the row, ticked or not. */
		public List<WD_DecompParts.Part> parts = new List<WD_DecompParts.Part>();
		/** @description Part Ids the user unticked. */
		public Set<String> skip = new Set<String>();
		/** @description Parts left out because the user unticked them. */
		public List<String> skippedText = new List<String>();

		/**
		 * @description Adds a part to the row. True when its writes go in: it is locked or the user kept it ticked.
		 * @param part Part
		 * @return Deploy flag
		 */
		public Boolean take(WD_DecompParts.Part part) {
			parts.add(part);
			if (part.locked || !skip.contains(part.id)) {
				return true;
			}
			skippedText.add(part.label + (String.isBlank(part.detail) ? '' : ' (' + part.detail + ')'));
			return false;
		}

		/**
		 * @description Adds a part whose writes always go in, whatever the user ticked.
		 * @param part Part
		 * @return True
		 */
		public Boolean keep(WD_DecompParts.Part part) {
			parts.add(part);
			return true;
		}

		/**
		 * @description True when the plan creates the rule.
		 * @return Create flag
		 */
		public Boolean isNew() {
			return change == WD_Constants.CHANGE_CREATE;
		}

		/**
		 * @description Every write of the plan.
		 * @return Writes
		 */
		public List<WD_ContextApply.Op> allOps() {
			List<WD_ContextApply.Op> out = new List<WD_ContextApply.Op>(ops);
			out.addAll(childOps);
			return out;
		}
	}

	/**
	 * @description Reads both orgs and plans every rule in scope.
	 * @param scope Mode and row keys
	 * @param sourcePort Source org; unused in delete mode
	 * @param targetPort Target org
	 * @return Plans
	 */
	public static Result build(Scope scope, WD_OrgPort sourcePort, WD_OrgPort targetPort) {
		Result out = new Result();
		WD_DecompGraph.Snapshot tgt = WD_DecompGraph.load(targetPort);
		if (scope.mode == WD_Constants.CONTEXT_MODE_DELETE) {
			for (WD_DecompGraph.Rule one : tgt.rules) {
				if (scope.wants(one.id)) {
					add(out, planDelete(one, scope.skipFor(one.id)));
				}
			}
			return finish(out);
		}
		List<WD_DecompGraph.Rule> wanted = new List<WD_DecompGraph.Rule>();
		for (WD_DecompGraph.Rule one : WD_DecompGraph.load(sourcePort).rules) {
			if (scope.wants(one.id)) {
				wanted.add(one);
			}
		}
		WD_DecompGraph.markStaleRules(targetPort, tgt.rules);
		Planner planner = new Planner(scope, tgt, WD_DecompRefs.load(targetPort, wanted));
		for (WD_DecompGraph.Rule one : wanted) {
			Plan plan = planner.plan(one);
			if (plan != null) {
				add(out, plan);
			}
		}
		return finish(out);
	}

	static void add(Result out, Plan plan) {
		out.byKey.put(plan.key, plan);
	}

	static Result finish(Result out) {
		Map<String, Plan> bySort = new Map<String, Plan>();
		for (Plan plan : out.byKey.values()) {
			bySort.put(WD_RecordUtil.normKey(plan.label + '|' + plan.name) + '|' + plan.key, plan);
		}
		List<String> order = new List<String>(bySort.keySet());
		order.sort();
		for (String sortKey : order) {
			out.plans.add(bySort.get(sortKey));
		}
		return out;
	}

	static Plan newPlan(WD_DecompGraph.Rule one, String change, Set<String> skip) {
		Plan plan = new Plan();
		plan.key = one.id;
		plan.label = one.label();
		plan.name = one.name;
		plan.change = change;
		plan.globalKey = one.globalKey;
		plan.skip = skip == null ? new Set<String>() : skip;
		return plan;
	}

	// Deleting the rule takes every enrichment rule with it; with the rule unticked only the ticked enrichment rules go.
	@TestVisible
	static Plan planDelete(WD_DecompGraph.Rule one, Set<String> skip) {
		Plan plan = newPlan(one, WD_Constants.CHANGE_DELETE, skip);
		plan.targetId = one.id;
		Boolean wholeRule = plan.take(
			WD_DecompParts.part(WD_DecompParts.RULE, WD_DecompParts.GROUP_RULE, 'Delete rule').about(one.name + ', ' + one.label())
		);
		for (WD_DecompGraph.Child child : one.children) {
			WD_DecompParts.Part part = WD_DecompParts.part(WD_DecompParts.ENRICHMENT_PREFIX + child.id, WD_DecompParts.GROUP_ENRICHMENT, 'Delete enrichment')
				.about(child.label());
			part.followsRule = true;
			if (wholeRule ? plan.keep(part) : plan.take(part)) {
				WD_ContextApply.Op del = write(WD_ContextApply.ACTION_DELETE, WD_DecompGraph.CHILD_OBJECT, 'Enrichment ' + child.label());
				del.recordId = child.id;
				del.depth = 1;
				plan.ops.add(del);
				addIf(plan.actions, !wholeRule, 'Delete enrichment ' + child.label() + ' (the rule stays)');
			}
		}
		if (wholeRule) {
			deleteRule(plan, one);
		}
		return plan;
	}

	static void deleteRule(Plan plan, WD_DecompGraph.Rule one) {
		plan.ruleOp = write(WD_ContextApply.ACTION_DELETE, WD_DecompGraph.RULE_OBJECT, 'Rule ' + one.name);
		plan.ruleOp.recordId = one.id;
		plan.ops.add(plan.ruleOp);
		plan.actions.add('Delete rule ' + one.name + ' (' + one.label() + ')');
		addIf(plan.actions, !one.children.isEmpty(), 'Delete its ' + one.children.size() + ' enrichment rule(s)');
		addIf(plan.notes, one.compiled(), 'Has a compiled condition (' + one.ruleSet + ').');
	}

	static void addIf(List<String> target, Boolean condition, String text) {
		if (condition) {
			target.add(text);
		}
	}

	/**
	 * @description New write.
	 * @param action create, update or delete
	 * @param objectApi sObject API name
	 * @param label Readable description
	 * @return Write
	 */
	public static WD_ContextApply.Op write(String action, String objectApi, String label) {
		return new WD_ContextApply.Op(action, objectApi, label);
	}

	/**
	 * @description ConditionData as it is written to the target: without the source's compiled rule names.
	 * @param raw Source ConditionData
	 * @return Condition to write
	 */
	public static String portable(String raw) {
		return String.isBlank(raw) ? null : WD_RecordUtil.stripDfoApiNames(raw);
	}

	static Boolean sameCondition(String left, String right) {
		return WD_RecordUtil.conditionFingerprint(portable(left)) == WD_RecordUtil.conditionFingerprint(portable(right));
	}

	static Object priorityValue(String raw) {
		return String.isBlank(raw) ? null : (Object) Decimal.valueOf(raw).intValue();
	}

	// One matched rule in modify mode: the rule-level differences, each one a part the user can untick.
	class Edit {
		final Planner owner;
		final Plan plan;
		final Map<String, Object> fields = new Map<String, Object>();
		final WD_DecompGraph.Rule src;
		final WD_DecompGraph.Rule onTarget;

		Edit(Planner owner, WD_DecompGraph.Rule src, WD_DecompGraph.Rule onTarget) {
			this.owner = owner;
			this.src = src;
			this.onTarget = onTarget;
			plan = newPlan(src, WD_Constants.CHANGE_UPDATE, owner.scope.skipFor(src.id));
			plan.sourceId = src.id;
			plan.targetId = onTarget.id;
		}

		void diff() {
			if (!WD_RecordUtil.valuesEqual(src.name, onTarget.name) && takeField('Name', onTarget.name, src.name)) {
				fields.put('Name', src.name);
			}
			if (!WD_RecordUtil.valuesEqual(src.priority, onTarget.priority) && takeField('Priority', onTarget.priority, src.priority)) {
				fields.put('Priority', priorityValue(src.priority));
			}
			if (WD_RecordUtil.normKey(src.sourceRef) != WD_RecordUtil.normKey(onTarget.sourceRef) && takeField('Source', onTarget.sourceRef, src.sourceRef)) {
				fields.putAll(owner.sourceFields(src, plan.blockers));
			}
			if (WD_RecordUtil.normKey(src.destRef) != WD_RecordUtil.normKey(onTarget.destRef) && takeField('Destination', onTarget.destRef, src.destRef)) {
				fields.putAll(owner.destinationFields(src, plan.blockers));
			}
			globalKeyDiff();
			conditionDiff();
		}

		Boolean takeField(String field, String have, String want) {
			String change = blankLabel(have) + ' → ' + blankLabel(want);
			if (!plan.take(WD_DecompParts.part(WD_DecompParts.FIELD_PREFIX + field, WD_DecompParts.GROUP_RULE, field).about(change))) {
				return false;
			}
			plan.actions.add(field + ': ' + change);
			return true;
		}

		void globalKeyDiff() {
			String want = src.globalKey;
			String have = onTarget.globalKey;
			if (String.isBlank(want) || want == have) {
				return;
			}
			if (String.isNotBlank(have)) {
				plan.notes.add(
					'Matched by name, source, destination and priority. The Global Keys differ (source ' + want +
					', target ' + have + ') and are left as they are.'
				);
			} else if (plan.take(WD_DecompParts.part(WD_DecompParts.GLOBAL_KEY, WD_DecompParts.GROUP_RULE, 'Global Key').about('Stamp ' + want))) {
				fields.put('Global_Key__c', want);
				plan.actions.add('Stamp Global Key ' + want);
			}
		}

		void conditionDiff() {
			if (String.isBlank(src.condition)) {
				addIf(
					plan.notes,
					String.isNotBlank(onTarget.condition),
					'The target rule has a condition the source rule does not have. The app does not remove conditions; clear it on the target rule if it should go.'
				);
				return;
			}
			Boolean differs = !sameCondition(src.condition, onTarget.condition);
			if (!differs && onTarget.compiled() && !onTarget.staleRule) {
				return;
			}
			String detail = differs
				? 'Condition differs: write the source condition and recompile it'
				: (onTarget.staleRule ? 'Compiled condition differs from the condition: recompile it' : 'Compile the condition the target already has');
			if (!plan.take(WD_DecompParts.part(WD_DecompParts.CONDITION, WD_DecompParts.GROUP_EXECUTION, 'Execution rule').about(detail))) {
				return;
			}
			plan.condition = portable(src.condition);
			if (differs) {
				plan.oldCondition = onTarget.condition;
				fields.put('ConditionData', plan.condition);
				plan.actions.add(
					'Condition differs: write the source condition and recompile it with Lightning Save Rule. If that fails, the old condition is put back'
				);
			} else {
				plan.actions.add(compileDetail() + ' with Lightning Save Rule');
			}
		}

		String compileDetail() {
			return onTarget.staleRule
				? 'The compiled condition on the target does not match its condition: recompile it'
				: 'The condition is not compiled on the target: compile it';
		}
	}

	class Planner {
		final Scope scope;
		final WD_DecompGraph.Snapshot tgt;
		final WD_DecompRefs refs;
		final WD_DecompChildren children;
		final Set<String> usedTargets = new Set<String>();

		Planner(Scope scope, WD_DecompGraph.Snapshot tgt, WD_DecompRefs refs) {
			this.scope = scope;
			this.tgt = tgt;
			this.refs = refs;
			this.children = new WD_DecompChildren(refs);
		}

		Plan plan(WD_DecompGraph.Rule src) {
			WD_DecompGraph.Rule onTarget = tgt.match(src);
			if (onTarget == null && tgt.sameIdentity(src) > 1) {
				return held(
					src,
					tgt.sameIdentity(src) + ' target rules have this name, source, destination and priority and none has ' +
					'this Global Key. Give the target rule the source Global Key, then check again.'
				);
			}
			Boolean creating = scope.mode == WD_Constants.CONTEXT_MODE_CREATE;
			if (creating != (onTarget == null)) {
				return null;
			}
			if (onTarget != null && !usedTargets.add(onTarget.id)) {
				return held(src, 'Target rule ' + onTarget.name + ' already matches another source rule.');
			}
			return creating ? planCreate(src) : planModify(src, onTarget);
		}

		Plan held(WD_DecompGraph.Rule src, String reason) {
			Plan plan = newPlan(src, WD_Constants.CHANGE_HOLD, null);
			plan.sourceId = src.id;
			plan.blockers.add(reason);
			return plan;
		}

		Plan planCreate(WD_DecompGraph.Rule src) {
			Plan plan = newPlan(src, WD_Constants.CHANGE_CREATE, scope.skipFor(src.id));
			plan.sourceId = src.id;
			String created = src.label() + (String.isBlank(src.priority) ? '' : ', priority ' + src.priority);
			plan.take(WD_DecompParts.part(WD_DecompParts.RULE, WD_DecompParts.GROUP_RULE, 'Create rule').about(created).lock());
			Map<String, Object> fields = new Map<String, Object>{ 'Name' => src.name, 'Priority' => priorityValue(src.priority) };
			fields.putAll(sourceFields(src, plan.blockers));
			fields.putAll(destinationFields(src, plan.blockers));
			if (String.isNotBlank(src.globalKey)) {
				fields.put('Global_Key__c', src.globalKey);
			}
			if (String.isNotBlank(src.condition) && plan.take(createCondition())) {
				plan.condition = portable(src.condition);
				fields.put('ConditionData', plan.condition);
			}
			plan.ruleOp = write(WD_ContextApply.ACTION_CREATE, WD_DecompGraph.RULE_OBJECT, 'Rule ' + src.name);
			plan.ruleOp.fields = fields;
			plan.ops.add(plan.ruleOp);
			plan.actions.add('Create rule ' + src.name + ': ' + created);
			if (plan.condition != null) {
				plan.actions.add(
					'Compile its condition with Lightning Save Rule. If that fails, the new rule is removed again so it never runs without its condition'
				);
			} else if (String.isNotBlank(src.condition)) {
				plan.notes.add('Created with no execution rule, as you chose: it applies to every order of its source.');
			}
			children.addAll(plan, src);
			return settle(plan, src);
		}

		WD_DecompParts.Part createCondition() {
			WD_DecompParts.Part part = WD_DecompParts.part(WD_DecompParts.CONDITION, WD_DecompParts.GROUP_EXECUTION, 'Execution rule')
				.about('Write the source condition and compile it with Lightning Save Rule');
			part.warning = 'This rule will be created with no condition, so it applies to every order of its source product.';
			return part;
		}

		Plan planModify(WD_DecompGraph.Rule src, WD_DecompGraph.Rule onTarget) {
			Edit edit = new Edit(this, src, onTarget);
			Plan plan = edit.plan;
			edit.diff();
			if (!edit.fields.isEmpty()) {
				plan.ruleOp = write(WD_ContextApply.ACTION_UPDATE, WD_DecompGraph.RULE_OBJECT, 'Rule ' + src.name);
				plan.ruleOp.recordId = onTarget.id;
				plan.ruleOp.fields = edit.fields;
				plan.ops.add(plan.ruleOp);
			}
			children.align(plan, src, onTarget);
			if (plan.actions.isEmpty() && plan.blockers.isEmpty() && plan.skippedText.isEmpty()) {
				return null;
			}
			return settle(plan, src);
		}

		Map<String, Object> sourceFields(WD_DecompGraph.Rule src, List<String> blockers) {
			String productId = String.isBlank(src.sourceProductCode) ? null : refs.product(src.sourceProductCode, blockers);
			String classId = String.isBlank(src.sourceClassCode) ? null : refs.classification(src.sourceClassCode, blockers);
			return new Map<String, Object>{
				'SourceProductId' => productId,
				'SourceIdentifier' => productId,
				'SourceProductClassificationId' => classId,
				'SourceClassIdentifier' => classId
			};
		}

		Map<String, Object> destinationFields(WD_DecompGraph.Rule src, List<String> blockers) {
			String productId = String.isBlank(src.destRef) ? null : refs.product(src.destRef, blockers);
			return new Map<String, Object>{ 'DestinationProductId' => productId, 'DestinationIdentifier' => productId };
		}

		Plan settle(Plan plan, WD_DecompGraph.Rule src) {
			for (String field : src.uncoded) {
				plan.blockers.add('The source ' + field + ' has no code, so it cannot be found on the target.');
			}
			if (!plan.blockers.isEmpty()) {
				plan.change = WD_Constants.CHANGE_HOLD;
				plan.ops.clear();
				plan.childOps.clear();
				plan.ruleOp = null;
				plan.condition = null;
			}
			return plan;
		}
	}

	/**
	 * @description Shows a blank value as (none).
	 * @param value Value
	 * @return Label
	 */
	public static String blankLabel(String value) {
		return String.isBlank(value) ? '(none)' : value;
	}
}
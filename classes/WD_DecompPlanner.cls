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
					add(out, planDelete(one));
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
		Planner planner = new Planner(scope.mode, tgt, WD_DecompRefs.load(targetPort, wanted));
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

	static Plan newPlan(WD_DecompGraph.Rule one, String change) {
		Plan plan = new Plan();
		plan.key = one.id;
		plan.label = one.label();
		plan.name = one.name;
		plan.change = change;
		plan.globalKey = one.globalKey;
		return plan;
	}

	@TestVisible
	static Plan planDelete(WD_DecompGraph.Rule one) {
		Plan plan = newPlan(one, WD_Constants.CHANGE_DELETE);
		plan.targetId = one.id;
		for (WD_DecompGraph.Child child : one.children) {
			WD_ContextApply.Op del = write(WD_ContextApply.ACTION_DELETE, WD_DecompGraph.CHILD_OBJECT, 'Enrichment ' + child.label());
			del.recordId = child.id;
			del.depth = 1;
			plan.ops.add(del);
		}
		plan.ruleOp = write(WD_ContextApply.ACTION_DELETE, WD_DecompGraph.RULE_OBJECT, 'Rule ' + one.name);
		plan.ruleOp.recordId = one.id;
		plan.ops.add(plan.ruleOp);
		plan.actions.add('Delete rule ' + one.name + ' (' + one.label() + ')');
		if (!one.children.isEmpty()) {
			plan.actions.add('Delete its ' + one.children.size() + ' enrichment rule(s)');
		}
		if (one.compiled()) {
			plan.notes.add('Has a compiled condition (' + one.ruleSet + ').');
		}
		return plan;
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

	class Edit {
		final Plan plan;
		final Map<String, Object> fields;
		final WD_DecompGraph.Rule src;
		final WD_DecompGraph.Rule onTarget;

		Edit(Plan plan, WD_DecompGraph.Rule src, WD_DecompGraph.Rule onTarget) {
			this.plan = plan;
			this.fields = new Map<String, Object>();
			this.src = src;
			this.onTarget = onTarget;
		}
	}

	class Planner {
		final String mode;
		final WD_DecompGraph.Snapshot tgt;
		final WD_DecompRefs refs;
		final WD_DecompChildren children;
		final Set<String> usedTargets = new Set<String>();

		Planner(String mode, WD_DecompGraph.Snapshot tgt, WD_DecompRefs refs) {
			this.mode = mode;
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
			Boolean creating = mode == WD_Constants.CONTEXT_MODE_CREATE;
			if (creating != (onTarget == null)) {
				return null;
			}
			if (onTarget != null && !usedTargets.add(onTarget.id)) {
				return held(src, 'Target rule ' + onTarget.name + ' already matches another source rule.');
			}
			return creating ? planCreate(src) : planModify(src, onTarget);
		}

		Plan held(WD_DecompGraph.Rule src, String reason) {
			Plan plan = newPlan(src, WD_Constants.CHANGE_HOLD);
			plan.sourceId = src.id;
			plan.blockers.add(reason);
			return plan;
		}

		Plan planCreate(WD_DecompGraph.Rule src) {
			Plan plan = newPlan(src, WD_Constants.CHANGE_CREATE);
			plan.sourceId = src.id;
			Map<String, Object> fields = new Map<String, Object>{ 'Name' => src.name, 'Priority' => priorityValue(src.priority) };
			fields.putAll(sourceFields(src, plan.blockers));
			fields.putAll(destinationFields(src, plan.blockers));
			if (String.isNotBlank(src.globalKey)) {
				fields.put('Global_Key__c', src.globalKey);
			}
			if (String.isNotBlank(src.condition)) {
				plan.condition = portable(src.condition);
				fields.put('ConditionData', plan.condition);
			}
			plan.ruleOp = write(WD_ContextApply.ACTION_CREATE, WD_DecompGraph.RULE_OBJECT, 'Rule ' + src.name);
			plan.ruleOp.fields = fields;
			plan.ops.add(plan.ruleOp);
			plan.actions.add(
				'Create rule ' + src.name + ': ' + src.label() + (String.isBlank(src.priority) ? '' : ', priority ' + src.priority)
			);
			if (plan.condition != null) {
				plan.actions.add(
					'Compile its condition with Lightning Save Rule. If that fails, the new rule is removed again so it never runs without its condition'
				);
			}
			children.addAll(plan, src);
			return settle(plan, src);
		}

		Plan planModify(WD_DecompGraph.Rule src, WD_DecompGraph.Rule onTarget) {
			Plan plan = newPlan(src, WD_Constants.CHANGE_UPDATE);
			plan.sourceId = src.id;
			plan.targetId = onTarget.id;
			Edit edit = new Edit(plan, src, onTarget);
			Map<String, Object> fields = edit.fields;
			if (!WD_RecordUtil.valuesEqual(src.name, onTarget.name)) {
				fields.put('Name', src.name);
				plan.actions.add('Name: ' + onTarget.name + ' → ' + src.name);
			}
			if (!WD_RecordUtil.valuesEqual(src.priority, onTarget.priority)) {
				fields.put('Priority', priorityValue(src.priority));
				plan.actions.add('Priority: ' + blankLabel(onTarget.priority) + ' → ' + blankLabel(src.priority));
			}
			if (WD_RecordUtil.normKey(src.sourceRef) != WD_RecordUtil.normKey(onTarget.sourceRef)) {
				fields.putAll(sourceFields(src, plan.blockers));
				plan.actions.add('Source: ' + blankLabel(onTarget.sourceRef) + ' → ' + blankLabel(src.sourceRef));
			}
			if (WD_RecordUtil.normKey(src.destRef) != WD_RecordUtil.normKey(onTarget.destRef)) {
				fields.putAll(destinationFields(src, plan.blockers));
				plan.actions.add('Destination: ' + blankLabel(onTarget.destRef) + ' → ' + blankLabel(src.destRef));
			}
			globalKeyDiff(edit);
			conditionDiff(edit);
			if (!fields.isEmpty()) {
				plan.ruleOp = write(WD_ContextApply.ACTION_UPDATE, WD_DecompGraph.RULE_OBJECT, 'Rule ' + src.name);
				plan.ruleOp.recordId = onTarget.id;
				plan.ruleOp.fields = fields;
				plan.ops.add(plan.ruleOp);
			}
			children.align(plan, src, onTarget);
			if (plan.actions.isEmpty() && plan.blockers.isEmpty()) {
				return null;
			}
			return settle(plan, src);
		}

		void globalKeyDiff(Edit edit) {
			String want = edit.src.globalKey;
			String have = edit.onTarget.globalKey;
			if (String.isBlank(want) || want == have) {
				return;
			}
			if (String.isBlank(have)) {
				edit.fields.put('Global_Key__c', want);
				edit.plan.actions.add('Stamp Global Key ' + want);
				return;
			}
			edit.plan.notes.add(
				'Matched by name, source, destination and priority. The Global Keys differ (source ' + want +
				', target ' + have + ') and are left as they are.'
			);
		}

		void conditionDiff(Edit edit) {
			Plan plan = edit.plan;
			if (String.isBlank(edit.src.condition)) {
				if (String.isNotBlank(edit.onTarget.condition)) {
					plan.notes.add(
						'The target rule has a condition the source rule does not have. The app does not remove conditions; clear it on the target rule if it should go.'
					);
				}
				return;
			}
			if (!sameCondition(edit.src.condition, edit.onTarget.condition)) {
				plan.condition = portable(edit.src.condition);
				plan.oldCondition = edit.onTarget.condition;
				edit.fields.put('ConditionData', plan.condition);
				plan.actions.add(
					'Condition differs: write the source condition and recompile it with Lightning Save Rule. If that fails, the old condition is put back'
				);
			} else if (!edit.onTarget.compiled()) {
				plan.condition = portable(edit.src.condition);
				plan.actions.add('The condition is not compiled on the target: compile it with Lightning Save Rule');
			}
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
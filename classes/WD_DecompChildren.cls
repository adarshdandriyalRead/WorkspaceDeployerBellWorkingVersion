/**
 * Plans the enrichment rules of one decomposition rule for the Decomposition Rule Deployer.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-05
 * @group P2O Team
 * @description Enrichment rules match by Global Key, then by source and destination. Missing ones are created and
 * differing ones updated; target-only ones are only reported. Attributes and transform groups are remapped to
 * target Ids. A context tag that the target's active context definitions lack holds the rule. Each enrichment rule
 * is one part of the row: an unticked one is left out and does not hold the rule.
 */
public with sharing class WD_DecompChildren {
	static final List<String> COPIED = new List<String>{
		'SourceType',
		'SourceApiName',
		'SourceContextTag',
		'DestinationType',
		'DestinationApiName',
		'DestinationContextTag',
		'CalculationMethod',
		'RuleEnforcement'
	};
	static final List<String> SIDES = new List<String>{ 'Source', 'Destination' };

	final WD_DecompRefs refs;
	List<String> blockers = new List<String>();

	/**
	 * @description Planner for one target org.
	 * @param refs Target lookup Ids
	 */
	public WD_DecompChildren(WD_DecompRefs refs) {
		this.refs = refs;
	}

	/**
	 * @description Creates every enrichment rule of a new decomposition rule, once the rule is saved.
	 * @param plan Plan of the new rule
	 * @param src Source rule
	 */
	public void addAll(WD_DecompPlanner.Plan plan, WD_DecompGraph.Rule src) {
		blockers = plan.blockers;
		for (WD_DecompGraph.Child child : src.children) {
			if (plan.take(partOf(child, 'Add enrichment'))) {
				WD_ContextApply.Op op = create(plan, child);
				op.needs.put('DecompositionRuleId', plan.ruleOp);
			}
		}
	}

	static WD_DecompParts.Part partOf(WD_DecompGraph.Child child, String label) {
		return WD_DecompParts.part(WD_DecompParts.ENRICHMENT_PREFIX + child.id, WD_DecompParts.GROUP_ENRICHMENT, label + ' ' + child.label());
	}

	/**
	 * @description Makes the enrichment rules of a matched target rule like the source's.
	 * @param plan Plan of the rule
	 * @param src Source rule
	 * @param onTarget Target rule
	 */
	public void align(WD_DecompPlanner.Plan plan, WD_DecompGraph.Rule src, WD_DecompGraph.Rule onTarget) {
		blockers = plan.blockers;
		Map<String, WD_DecompGraph.Child> byKey = new Map<String, WD_DecompGraph.Child>();
		Map<String, WD_DecompGraph.Child> byIdentity = new Map<String, WD_DecompGraph.Child>();
		for (WD_DecompGraph.Child child : onTarget.children) {
			if (String.isNotBlank(child.globalKey)) {
				byKey.put(child.globalKey, child);
			}
			byIdentity.put(child.identity(), child);
		}
		Set<String> used = new Set<String>();
		for (WD_DecompGraph.Child child : src.children) {
			WD_DecompGraph.Child match = byKey.containsKey(child.globalKey) ? byKey.get(child.globalKey) : byIdentity.get(child.identity());
			if (match == null || used.contains(match.id)) {
				addMissing(plan, child, onTarget);
			} else {
				used.add(match.id);
				alignOne(plan, new Diff(this, child, match));
			}
		}
		for (WD_DecompGraph.Child child : onTarget.children) {
			if (!used.contains(child.id)) {
				plan.notes.add('Target-only enrichment ' + child.label() + ' is left as it is.');
			}
		}
	}

	void addMissing(WD_DecompPlanner.Plan plan, WD_DecompGraph.Child child, WD_DecompGraph.Rule onTarget) {
		if (plan.take(partOf(child, 'Add enrichment'))) {
			create(plan, child).fields.put('DecompositionRuleId', onTarget.id);
		}
	}

	WD_ContextApply.Op create(WD_DecompPlanner.Plan plan, WD_DecompGraph.Child child) {
		WD_ContextApply.Op op = WD_DecompPlanner.write(
			WD_ContextApply.ACTION_CREATE,
			WD_DecompGraph.CHILD_OBJECT,
			'Enrichment ' + child.label()
		);
		for (String field : COPIED) {
			op.fields.put(field, child.row.get(field));
		}
		if (String.isNotBlank(child.globalKey)) {
			op.fields.put('Global_Key__c', child.globalKey);
		}
		for (String side : SIDES) {
			putAttribute(op.fields, child, side);
		}
		if (String.isNotBlank(child.groupRef())) {
			op.fields.put('ListMappingGroupId', refs.transformGroup(child, blockers));
		}
		for (String side : SIDES) {
			refs.contextTag(WD_RecordUtil.strVal(child.row, side + 'ContextTag'), 'Enrichment ' + child.label(), blockers);
		}
		unsupported(child);
		plan.childOps.add(op);
		plan.actions.add('Add enrichment ' + child.label());
		return op;
	}

	// One matched enrichment rule. Its blockers are collected apart from the rule's, so an enrichment rule the user
	// unticked never holds the rule.
	class Diff {
		final WD_DecompChildren owner;
		final WD_DecompGraph.Child src;
		final WD_DecompGraph.Child onTarget;
		final Map<String, Object> fields = new Map<String, Object>();
		final List<String> changes = new List<String>();
		final List<String> found = new List<String>();

		Diff(WD_DecompChildren owner, WD_DecompGraph.Child src, WD_DecompGraph.Child onTarget) {
			this.owner = owner;
			this.src = src;
			this.onTarget = onTarget;
		}

		void change(String field, Object value, String text) {
			fields.put(field, value);
			changes.add(text);
		}

		void compute() {
			List<String> ruleBlockers = owner.blockers;
			owner.blockers = found;
			for (String field : COPIED) {
				Object want = src.row.get(field);
				Object have = onTarget.row.get(field);
				if (!WD_RecordUtil.valuesEqual(want, have)) {
					change(field, want, field + ': ' + text(have) + ' → ' + text(want));
				}
			}
			for (String side : SIDES) {
				attributeDiff(side);
			}
			if (WD_RecordUtil.normKey(src.groupRef()) != WD_RecordUtil.normKey(onTarget.groupRef())) {
				String groupId = String.isBlank(src.groupRef()) ? null : owner.refs.transformGroup(src, found);
				change('ListMappingGroupId', groupId, 'Value transform group: ' + text(onTarget.groupRef()) + ' → ' + text(src.groupRef()));
			}
			if (String.isNotBlank(src.globalKey) && String.isBlank(onTarget.globalKey)) {
				change('Global_Key__c', src.globalKey, 'Stamp Global Key ' + src.globalKey);
			}
			checkChangedTags();
			owner.unsupported(src);
			owner.blockers = ruleBlockers;
		}

		void attributeDiff(String side) {
			String want = WD_RecordUtil.strVal(src.row, side + 'AttributeDefinition.Code');
			String have = WD_RecordUtil.strVal(onTarget.row, side + 'AttributeDefinition.Code');
			if (WD_RecordUtil.normKey(want) != WD_RecordUtil.normKey(have)) {
				owner.putAttribute(fields, src, side);
				changes.add(side + ' attribute: ' + text(have) + ' → ' + text(want));
			}
		}

		void checkChangedTags() {
			for (String side : SIDES) {
				if (fields.containsKey(side + 'ContextTag')) {
					owner.refs.contextTag(WD_RecordUtil.strVal(src.row, side + 'ContextTag'), 'Enrichment ' + src.label(), found);
				}
			}
		}
	}

	void alignOne(WD_DecompPlanner.Plan plan, Diff diff) {
		diff.compute();
		Boolean differs = !diff.fields.isEmpty();
		if (differs && !plan.take(partOf(diff.src, 'Enrichment').about(String.join(diff.changes, '; ')))) {
			return;
		}
		blockers.addAll(diff.found);
		if (differs) {
			WD_ContextApply.Op op = WD_DecompPlanner.write(WD_ContextApply.ACTION_UPDATE, WD_DecompGraph.CHILD_OBJECT, 'Enrichment ' + diff.src.label());
			op.recordId = diff.onTarget.id;
			op.fields = diff.fields;
			plan.childOps.add(op);
			plan.actions.add('Enrichment ' + diff.src.label() + ': ' + String.join(diff.changes, '; '));
		}
	}

	void putAttribute(Map<String, Object> fields, WD_DecompGraph.Child child, String side) {
		String code = WD_RecordUtil.strVal(child.row, side + 'AttributeDefinition.Code');
		String attrId = null;
		if (String.isNotBlank(code)) {
			attrId = refs.attribute(code, blockers);
		} else if (String.isNotBlank(WD_RecordUtil.strVal(child.row, side + 'AttributeDefinitionId'))) {
			blockers.add(
				'Enrichment ' + child.label() + ': the ' + side.toLowerCase() + ' attribute has no code, so it cannot be found on the target.'
			);
		}
		fields.put(side + 'AttributeDefinitionId', attrId);
		fields.put(side + 'AttributeIdentifier', attrId);
	}

	void unsupported(WD_DecompGraph.Child child) {
		if (String.isNotBlank(WD_RecordUtil.strVal(child.row, 'CalculationDefinitionId'))) {
			blockers.add('Enrichment ' + child.label() + ' uses a calculation definition, which the app does not copy.');
		}
	}

	static String text(Object value) {
		return WD_DecompPlanner.blankLabel(value == null ? null : String.valueOf(value));
	}
}
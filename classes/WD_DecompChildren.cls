/**
 * Plans the enrichment rules of one decomposition rule for the Decomposition Rule Deployer.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-05
 * @group P2O Team
 * @description Enrichment rules match by Global Key, then by source and destination. Missing ones are created and
 * differing ones updated; target-only ones are only reported. Attributes and transform groups are remapped to
 * target Ids. A context tag that the target's active context definitions lack holds the rule.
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
			WD_ContextApply.Op op = create(plan, child);
			op.needs.put('DecompositionRuleId', plan.ruleOp);
		}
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
				create(plan, child).fields.put('DecompositionRuleId', onTarget.id);
			} else {
				used.add(match.id);
				alignOne(plan, new Diff(child, match));
			}
		}
		for (WD_DecompGraph.Child child : onTarget.children) {
			if (!used.contains(child.id)) {
				plan.notes.add('Target-only enrichment ' + child.label() + ' is left as it is.');
			}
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

	class Diff {
		final WD_DecompGraph.Child src;
		final WD_DecompGraph.Child onTarget;
		final Map<String, Object> fields = new Map<String, Object>();
		final List<String> changes = new List<String>();

		Diff(WD_DecompGraph.Child src, WD_DecompGraph.Child onTarget) {
			this.src = src;
			this.onTarget = onTarget;
		}

		void change(String field, Object value, String text) {
			fields.put(field, value);
			changes.add(text);
		}
	}

	void alignOne(WD_DecompPlanner.Plan plan, Diff diff) {
		WD_DecompGraph.Child src = diff.src;
		WD_DecompGraph.Child onTarget = diff.onTarget;
		for (String field : COPIED) {
			Object want = src.row.get(field);
			Object have = onTarget.row.get(field);
			if (!WD_RecordUtil.valuesEqual(want, have)) {
				diff.change(field, want, field + ': ' + text(have) + ' → ' + text(want));
			}
		}
		for (String side : SIDES) {
			attributeDiff(diff, side);
		}
		if (WD_RecordUtil.normKey(src.groupRef()) != WD_RecordUtil.normKey(onTarget.groupRef())) {
			String groupId = String.isBlank(src.groupRef()) ? null : refs.transformGroup(src, blockers);
			diff.change('ListMappingGroupId', groupId, 'Value transform group: ' + text(onTarget.groupRef()) + ' → ' + text(src.groupRef()));
		}
		if (String.isNotBlank(src.globalKey) && String.isBlank(onTarget.globalKey)) {
			diff.change('Global_Key__c', src.globalKey, 'Stamp Global Key ' + src.globalKey);
		}
		checkChangedTags(diff);
		unsupported(src);
		if (diff.fields.isEmpty()) {
			return;
		}
		WD_ContextApply.Op op = WD_DecompPlanner.write(WD_ContextApply.ACTION_UPDATE, WD_DecompGraph.CHILD_OBJECT, 'Enrichment ' + src.label());
		op.recordId = onTarget.id;
		op.fields = diff.fields;
		plan.childOps.add(op);
		plan.actions.add('Enrichment ' + src.label() + ': ' + String.join(diff.changes, '; '));
	}

	void attributeDiff(Diff diff, String side) {
		String want = WD_RecordUtil.strVal(diff.src.row, side + 'AttributeDefinition.Code');
		String have = WD_RecordUtil.strVal(diff.onTarget.row, side + 'AttributeDefinition.Code');
		if (WD_RecordUtil.normKey(want) == WD_RecordUtil.normKey(have)) {
			return;
		}
		putAttribute(diff.fields, diff.src, side);
		diff.changes.add(side + ' attribute: ' + text(have) + ' → ' + text(want));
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

	void checkChangedTags(Diff diff) {
		for (String side : SIDES) {
			if (diff.fields.containsKey(side + 'ContextTag')) {
				refs.contextTag(WD_RecordUtil.strVal(diff.src.row, side + 'ContextTag'), 'Enrichment ' + diff.src.label(), blockers);
			}
		}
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
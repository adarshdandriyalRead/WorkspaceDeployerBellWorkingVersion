/**
 * Global_Key-first delta between two workspace graphs. EXTRA rows are never deployable.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 * @description Builds WD_Diff_Item__c rows; does not DML.
 */
public with sharing class WD_DiffEngine {
	static final List<String> STEP_FIELDS = new List<String>{
		'Scope', 'StepType', 'UsageType', 'FlowDefinitionName', 'OmniscriptName',
		'IsSkipBranch', 'TaskAllocationType', 'PointOfNoReturn', 'ExecuteOn', 'DelayOf',
		'DelayUnit', 'ForcePlanFreezeDuringExecution', 'CustomBaseExecutionDate',
		'CustomFulfillmentScope', 'CustomConfigParameter'
	};
	static final List<String> STEP_GROUP_REFS = new List<String>{ 'AmendGroup', 'CancelledGroup' };
	static final List<String> SCENARIO_FIELDS = new List<String>{
		'Action', 'Type', 'SourceIdentifier', 'SourceClassIdentifier', 'UsageType'
	};
	static final List<String> SCENARIO_UPDATE_FIELDS = new List<String>{ 'Name', 'Action', 'Type', 'UsageType' };
	static final List<String> NAME_FIELD = new List<String>{ 'Name' };
	@TestVisible
	static final String STEP_RENAME_NOTE = 'Step renamed: Apex or custom metadata that finds steps by name may need the same change.';
	@TestVisible
	static final String SWIMLANE_RENAME_NOTE = 'Swimlane renamed: Apex that finds swimlanes by name may need the same change.';

	final Id sessionId;
	final WD_GraphExtractor.Graph src;
	final WD_GraphExtractor.Graph tgt;
	final List<WD_Diff_Item__c> items = new List<WD_Diff_Item__c>();
	Integer sortOrder = 0;
	final Set<String> matchedTargetIds = new Set<String>();
	final Map<String, String> stepTwin = new Map<String, String>();

	WD_DiffEngine(Id sessionId, WD_GraphExtractor.Graph src, WD_GraphExtractor.Graph tgt) {
		this.sessionId = sessionId;
		this.src = src;
		this.tgt = tgt;
	}

	/**
	 * @description Computes CREATE/UPDATE/EXTRA rows for one workspace pair.
	 * @param sessionId Parent session
	 * @param sourceGraph Source of truth
	 * @param targetGraph Target org graph
	 * @return Diff rows (not inserted)
	 */
	public static List<WD_Diff_Item__c> diff(
		Id sessionId,
		WD_GraphExtractor.Graph sourceGraph,
		WD_GraphExtractor.Graph targetGraph
	) {
		return diff(sessionId, sourceGraph, targetGraph, null);
	}

	/**
	 * @description Computes CREATE/UPDATE/EXTRA rows plus CONTEXT rows for rules whose tags the target does not hydrate.
	 * @param sessionId Parent session
	 * @param sourceGraph Source of truth
	 * @param targetGraph Target org graph
	 * @param contextNotes WD_ContextCheck notes keyed by source step or scenario Id
	 * @return Diff rows (not inserted)
	 */
	public static List<WD_Diff_Item__c> diff(
		Id sessionId,
		WD_GraphExtractor.Graph sourceGraph,
		WD_GraphExtractor.Graph targetGraph,
		Map<String, String> contextNotes
	) {
		WD_DiffEngine engine = new WD_DiffEngine(sessionId, sourceGraph, targetGraph);
		engine.contextNotes = contextNotes == null ? new Map<String, String>() : contextNotes;
		engine.run();
		return engine.items;
	}

	Map<String, String> contextNotes = new Map<String, String>();

	void run() {
		diffWorkspace();
		diffSwimlanes();
		diffSteps();
		diffStepOrder();
		diffDependencies();
		diffScenarios();
		diffContext();
	}

	void diffContext() {
		addContextRows(src.steps, 'FulfillmentStepDefinition', tgt.steps);
		addContextRows(src.scenarios, 'ProductFulfillmentScenario', null);
	}

	void addContextRows(List<Map<String, Object>> rows, String objectApi, List<Map<String, Object>> targetRows) {
		if (rows == null || contextNotes.isEmpty()) {
			return;
		}
		for (Map<String, Object> row : rows) {
			String note = contextNotes.get(WD_RecordUtil.strVal(row, 'Id'));
			if (String.isBlank(note)) {
				continue;
			}
			String twinId = stepTwin.get(WD_RecordUtil.strVal(row, 'Id'));
			Map<String, Object> twin = twinId == null || targetRows == null ? null : WD_RecordUtil.rowById(targetRows, twinId);
			addRow(
				new Draft()
					.typed('Context', objectApi, WD_Constants.CHANGE_CONTEXT)
					.pair(row, twin)
					.named(WD_RecordUtil.strVal(row, '_group'), WD_RecordUtil.strVal(row, 'Name'))
					.withFields(new List<String>())
					.note(note)
			);
		}
	}

	void diffWorkspace() {
		Map<String, Object> s = src.workspace;
		Map<String, Object> t = tgt.workspace;
		if (t == null) {
			addRow(
				new Draft()
					.typed('Workspace', 'FulfillmentWorkspace', WD_Constants.CHANGE_CREATE)
					.pair(s, null)
					.named('', WD_RecordUtil.strVal(s, 'Name'))
					.withFields(new List<String>{ 'Name', 'Description', 'Global_Key__c' })
					.note('Workspace missing in target')
			);
			return;
		}
		remember(t);
		List<String> fields = new List<String>();
		if (!WD_RecordUtil.valuesEqual(s.get('Description'), t.get('Description'))) {
			fields.add('Description');
		}
		fields.addAll(extraDiffs(s, t, 'FulfillmentWorkspace'));
		if (keyDiffers(s, t)) {
			fields.add('Global_Key__c');
		}
		if (!fields.isEmpty()) {
			Draft d = new Draft();
			d.kind = 'Workspace';
			d.objectApi = 'FulfillmentWorkspace';
			d.change = WD_Constants.CHANGE_UPDATE;
			d.srcRow = s;
			d.tgtRow = t;
			d.name = WD_RecordUtil.strVal(s, 'Name');
			d.fields = fields;
			d.notes = 'Header fields differ';
			addRow(d);
		}
	}

	void diffSwimlanes() {
		List<Map<String, Object>> sourceLanes = uniqueItems(src.items, tgt.items);
		List<Map<String, Object>> targetLanes = uniqueItems(tgt.items, null);
		Index idx = new Index();
		idx.byGkey = indexByGkey(targetLanes);
		idx.byName = indexItemsByName(targetLanes);
		for (Map<String, Object> sItem : sourceLanes) {
			Map<String, Object> tItem = matchRow(sItem, idx, WD_RecordUtil.normKey(WD_RecordUtil.strVal(sItem, '_group')));
			String lane = WD_RecordUtil.strVal(sItem, '_group');
			if (tItem == null) {
				addRow(
					new Draft()
						.typed('Swimlane', 'FulfillmentWorkspaceItem', WD_Constants.CHANGE_CREATE)
						.pair(sItem, null)
						.named(lane, lane)
						.withFields(new List<String>{ 'ShowOrder', 'Global_Key__c' })
						.note('Missing swimlane in target')
				);
				continue;
			}
			remember(tItem);
			List<String> fields = new List<String>();
			if (!WD_RecordUtil.valuesEqual(sItem.get('ShowOrder'), tItem.get('ShowOrder'))) {
				fields.add('ShowOrder');
			}
			fields.addAll(extraDiffs(sItem, tItem, 'FulfillmentWorkspaceItem'));
			if (keyDiffers(sItem, tItem)) {
				fields.add('Global_Key__c');
			}
			if (!fields.isEmpty()) {
				addRow(
					new Draft()
						.typed('Swimlane', 'FulfillmentWorkspaceItem', WD_Constants.CHANGE_UPDATE)
						.pair(sItem, tItem)
						.named(lane, lane)
						.withFields(fields)
						.note('Swimlane fields differ')
				);
			}
			addGroupRename(sItem, tItem);
		}
		addExtras(new Draft().typed('Swimlane', 'FulfillmentWorkspaceItem', WD_Constants.CHANGE_EXTRA), tgt.items, '_group');
	}

	static String renameNote(Boolean renamed, Map<String, Object> tStep) {
		return renamed ? 'Step is "' + WD_RecordUtil.strVal(tStep, 'Name') + '" on the target. ' + STEP_RENAME_NOTE + ' ' : '';
	}

	/**
	 * @description Same group on both orgs (same Global_Key__c) under another name: one UPDATE on the group's Name.
	 * Steps, scenarios and the workspace item keep their Ids.
	 * @param sItem Source workspace item
	 * @param tItem Matched target workspace item
	 */
	void addGroupRename(Map<String, Object> sItem, Map<String, Object> tItem) {
		Map<String, Object> sGroup = itemGroup(src, sItem);
		Map<String, Object> tGroup = itemGroup(tgt, tItem);
		String srcKey = WD_RecordUtil.globKey(WD_RecordUtil.strVal(sGroup, 'Global_Key__c'));
		String tgtKey = WD_RecordUtil.globKey(WD_RecordUtil.strVal(tGroup, 'Global_Key__c'));
		String srcName = WD_RecordUtil.strVal(sGroup, 'Name');
		String tgtName = WD_RecordUtil.strVal(tGroup, 'Name');
		if (String.isBlank(srcKey) || srcKey != tgtKey || WD_RecordUtil.valuesEqual(srcName, tgtName)) {
			return;
		}
		addRow(
			new Draft()
				.typed('Swimlane', 'FulfillmentStepDefinitionGroup', WD_Constants.CHANGE_UPDATE)
				.pair(sGroup, tGroup)
				.named(srcName, srcName)
				.withFields(NAME_FIELD)
				.note('Swimlane is "' + tgtName + '" on the target and "' + srcName + '" on the source. ' + SWIMLANE_RENAME_NOTE)
		);
	}

	static Map<String, Object> itemGroup(WD_GraphExtractor.Graph graph, Map<String, Object> item) {
		String groupId = WD_RecordUtil.strVal(item, 'FulfillmentStepDefinitionGroupId');
		Map<String, Object> grp = graph.groups.get(groupId);
		if (grp != null) {
			return grp;
		}
		return new Map<String, Object>{
			'Id' => groupId,
			'Name' => WD_RecordUtil.strVal(item, 'FulfillmentStepDefinitionGroup.Name'),
			'Global_Key__c' => WD_RecordUtil.strVal(item, 'FulfillmentStepDefinitionGroup.Global_Key__c')
		};
	}

	static String stepGroupKey(WD_GraphExtractor.Graph graph, Map<String, Object> step) {
		Map<String, Object> grp = graph.groups.get(WD_RecordUtil.strVal(step, 'StepDefinitionGroupId'));
		return grp == null ? '' : WD_RecordUtil.globKey(WD_RecordUtil.strVal(grp, 'Global_Key__c'));
	}

	/**
	 * @description Group Global_Key__c on both sides decides; a side without a key falls back to the swimlane name.
	 * @param sStep Source step
	 * @param tStep Matched target step
	 * @return True when the target step sits in another swimlane
	 */
	Boolean stepMoved(Map<String, Object> sStep, Map<String, Object> tStep) {
		String srcKey = stepGroupKey(src, sStep);
		String tgtKey = stepGroupKey(tgt, tStep);
		if (String.isNotBlank(srcKey) && String.isNotBlank(tgtKey)) {
			return srcKey != tgtKey;
		}
		return WD_RecordUtil.normKey(WD_RecordUtil.strVal(sStep, '_group')) !=
			WD_RecordUtil.normKey(WD_RecordUtil.strVal(tStep, '_group'));
	}

	/**
	 * @description Target swimlane name to source swimlane name for groups that share a Global_Key__c but not a name.
	 * @return Lowercase target name to lowercase source name
	 */
	Map<String, String> laneRenames() {
		Map<String, String> out = new Map<String, String>();
		Map<String, Map<String, Object>> tgtByKey = WD_KeyField.indexUnique(tgt.groups.values());
		for (Map<String, Object> sGroup : src.groups.values()) {
			String key = WD_RecordUtil.globKey(WD_RecordUtil.strVal(sGroup, 'Global_Key__c'));
			Map<String, Object> tGroup = String.isBlank(key) ? null : tgtByKey.get(key);
			if (tGroup == null) {
				continue;
			}
			String srcName = WD_RecordUtil.normKey(WD_RecordUtil.strVal(sGroup, 'Name'));
			String tgtName = WD_RecordUtil.normKey(WD_RecordUtil.strVal(tGroup, 'Name'));
			if (srcName != tgtName) {
				out.put(tgtName, srcName);
			}
		}
		return out;
	}

	void diffSteps() {
		Index idx = new Index();
		idx.byGkey = indexByGkey(tgt.steps);
		idx.byName = indexByGroupName(tgt.steps);
		for (Map<String, Object> sStep : src.steps) {
			Map<String, Object> tStep = matchRow(sStep, idx, groupNameKey(sStep));
			String lane = WD_RecordUtil.strVal(sStep, '_group');
			String name = WD_RecordUtil.strVal(sStep, 'Name');
			if (tStep == null) {
				addRow(
					new Draft()
						.typed('Step', 'FulfillmentStepDefinition', WD_Constants.CHANGE_CREATE)
						.pair(sStep, null)
						.named(lane, name)
						.withFields(STEP_FIELDS)
						.note('Missing step (includes execution JSON)')
				);
				continue;
			}
			remember(tStep);
			stepTwin.put(WD_RecordUtil.strVal(sStep, 'Id'), WD_RecordUtil.strVal(tStep, 'Id'));
			List<String> header = differing(sStep, tStep, NAME_FIELD);
			Boolean renamed = !header.isEmpty();
			header.addAll(differing(sStep, tStep, STEP_FIELDS));
			header.addAll(extraDiffs(sStep, tStep, 'FulfillmentStepDefinition'));
			for (String rel : STEP_GROUP_REFS) {
				if (groupRefDiffers(sStep, tStep, rel)) {
					header.add(rel + 'Id');
				}
			}
			if (keyDiffers(sStep, tStep)) {
				header.add('Global_Key__c');
			}
			String tgtLane = WD_RecordUtil.strVal(tStep, '_group');
			Boolean moved = stepMoved(sStep, tStep);
			if (moved) {
				header.add('StepDefinitionGroupId');
			}
			if (!header.isEmpty()) {
				String note = renameNote(renamed, tStep) + stepNote(header, tgt.missingStepFields);
				addRow(
					new Draft()
						.typed('Step', 'FulfillmentStepDefinition', WD_Constants.CHANGE_UPDATE)
						.pair(sStep, tStep)
						.named(lane, name)
						.withFields(header)
						.note(moved ? moveNote(lane, tgtLane) + ' ' + note : note)
				);
			}
			addCondition(new Draft().typed('ExecutionRule', 'FulfillmentStepDefinition', WD_Constants.CHANGE_UPDATE).pair(sStep, tStep).named(lane, name).withFields(new List<String>{ 'ExecuteOnConditionData' }));
			addCondition(new Draft().typed('ResumeRule', 'FulfillmentStepDefinition', WD_Constants.CHANGE_UPDATE).pair(sStep, tStep).named(lane, name).withFields(new List<String>{ 'ResumeOnConditionData' }));
		}
		addExtras(new Draft().typed('Step', 'FulfillmentStepDefinition', WD_Constants.CHANGE_EXTRA), tgt.steps, 'Name');
	}

	/**
	 * @description A PATCH cannot change CreatedDate, so a lane the designer draws differently is reported as an
	 * ORDER row that is never deployed.
	 */
	void diffStepOrder() {
		List<String> laneKeys = new List<String>();
		Map<String, List<Map<String, Object>>> srcLanes = byLane(src.steps, laneKeys, new Map<String, String>());
		Map<String, List<Map<String, Object>>> tgtLanes = byLane(tgt.steps, new List<String>(), laneRenames());
		Map<String, String> tgtLaneOf = new Map<String, String>();
		for (Map<String, Object> t : tgt.steps) {
			tgtLaneOf.put(WD_RecordUtil.strVal(t, 'Id'), WD_RecordUtil.strVal(t, '_group'));
		}
		for (String laneKey : laneKeys) {
			List<Map<String, Object>> sLane = srcLanes.get(laneKey);
			List<Map<String, Object>> tLane = tgtLanes.containsKey(laneKey)
				? tgtLanes.get(laneKey)
				: new List<Map<String, Object>>();
			String note = laneOrderNote(
				new LaneView(sLane, src.dependencies),
				new LaneView(tLane, tgt.dependencies),
				stepTwin,
				tgtLaneOf
			);
			if (note == null) {
				continue;
			}
			String lane = WD_RecordUtil.strVal(sLane[0], '_group');
			addRow(
				new Draft()
					.typed('Swimlane', 'FulfillmentStepDefinition', WD_Constants.CHANGE_ORDER)
					.pair(sLane[0], tLane.isEmpty() ? null : tLane[0])
					.named(lane, lane + ' (step order)')
					.withFields(new List<String>())
					.note(note)
			);
		}
	}

	/**
	 * @description A swimlane as the designer draws it: a step sits one column right of the latest same-lane step it
	 * depends on. Inside a column a step sits level with the highest step it depends on, and creation order only
	 * breaks ties.
	 */
	@TestVisible
	class LaneView {
		final List<Map<String, Object>> steps;
		final Map<String, Integer> column = new Map<String, Integer>();
		final Map<String, List<String>> parents = new Map<String, List<String>>();
		final Map<String, Integer> row = new Map<String, Integer>();
		@TestVisible
		final List<String> drawn = new List<String>();

		@TestVisible
		LaneView(List<Map<String, Object>> steps, List<Map<String, Object>> deps) {
			this.steps = steps;
			for (Map<String, Object> step : steps) {
				parents.put(WD_RecordUtil.strVal(step, 'Id'), new List<String>());
			}
			for (Map<String, Object> dep : deps) {
				String child = WD_RecordUtil.strVal(dep, 'FulfillmentStepDefinitionId');
				String parent = WD_RecordUtil.strVal(dep, 'DependsOnStepDefinitionId');
				if (parents.containsKey(child) && parents.containsKey(parent)) {
					parents.get(child).add(parent);
				}
			}
			Integer lastCol = -1;
			for (String stepId : parents.keySet()) {
				lastCol = Math.max(lastCol, columnOf(stepId, new Set<String>()));
			}
			for (Integer col = 0; col <= lastCol; col++) {
				List<String> members = new List<String>();
				for (Map<String, Object> step : steps) {
					String stepId = WD_RecordUtil.strVal(step, 'Id');
					if (column.get(stepId) == col) {
						place(members, stepId);
					}
				}
				for (Integer r = 0; r < members.size(); r++) {
					row.put(members[r], r);
				}
				drawn.addAll(members);
			}
		}

		void place(List<String> members, String stepId) {
			Integer key = anchor(stepId);
			for (Integer i = 0; i < members.size(); i++) {
				if (anchor(members[i]) > key) {
					members.add(i, stepId);
					return;
				}
			}
			members.add(stepId);
		}

		Integer anchor(String stepId) {
			Integer best = -1;
			for (String parent : parents.get(stepId)) {
				Integer r = row.get(parent);
				if (r != null && (best == -1 || r < best)) {
					best = r;
				}
			}
			return best;
		}

		Integer columnOf(String stepId, Set<String> path) {
			if (column.containsKey(stepId)) {
				return column.get(stepId);
			}
			if (path.contains(stepId)) {
				return 0;
			}
			path.add(stepId);
			Integer col = 0;
			for (String parent : parents.get(stepId)) {
				col = Math.max(col, columnOf(parent, path) + 1);
			}
			path.remove(stepId);
			column.put(stepId, col);
			return col;
		}
	}

	/**
	 * @description Null when the designer draws the matched steps the same way. Otherwise names the source steps
	 * whose target twin sits in another swimlane, and per column the same-column steps drawn in a different order
	 * plus the target steps only a delete and recreate would move. Steps whose column differs are left to the
	 * dependency rows.
	 */
	@TestVisible
	static String laneOrderNote(
		LaneView sLane,
		LaneView tLane,
		Map<String, String> twinOf,
		Map<String, String> tgtLaneOf
	) {
		Map<Integer, List<String>> srcCols = new Map<Integer, List<String>>();
		Map<String, String> nameOf = new Map<String, String>();
		List<String> moved = new List<String>();
		Map<String, Map<String, Object>> srcById = new Map<String, Map<String, Object>>();
		for (Map<String, Object> s : sLane.steps) {
			srcById.put(WD_RecordUtil.strVal(s, 'Id'), s);
		}
		for (String sid : sLane.drawn) {
			Map<String, Object> s = srcById.get(sid);
			String tid = twinOf.get(sid);
			if (tid == null) {
				continue;
			}
			if (!tLane.column.containsKey(tid)) {
				moved.add(WD_RecordUtil.strVal(s, 'Name') + ' (in ' + tgtLaneOf.get(tid) + ')');
				continue;
			}
			Integer col = sLane.column.get(sid);
			if (col != tLane.column.get(tid)) {
				continue;
			}
			if (!srcCols.containsKey(col)) {
				srcCols.put(col, new List<String>());
			}
			srcCols.get(col).add(tid);
			nameOf.put(tid, WD_RecordUtil.strVal(s, 'Name'));
		}
		List<String> swaps = new List<String>();
		List<String> redo = new List<String>();
		List<Integer> cols = new List<Integer>(srcCols.keySet());
		cols.sort();
		for (Integer col : cols) {
			List<String> expected = srcCols.get(col);
			Set<String> wanted = new Set<String>(expected);
			List<String> actual = new List<String>();
			for (String tid : tLane.drawn) {
				if (wanted.contains(tid)) {
					actual.add(tid);
				}
			}
			Integer first = 0;
			while (first < expected.size() && expected[first].equals(actual[first])) {
				first++;
			}
			if (first == expected.size()) {
				continue;
			}
			swaps.add('column ' + (col + 1) + ': source ' + names(expected, nameOf) + ', target ' + names(actual, nameOf));
			for (Integer i = first; i < actual.size(); i++) {
				redo.add(nameOf.get(actual[i]));
			}
		}
		if (swaps.isEmpty() && moved.isEmpty()) {
			return null;
		}
		String note = 'Designer layout differs (cosmetic only: orders run by dependencies, not by this layout).';
		if (!moved.isEmpty()) {
			note += ' Steps that sit in another swimlane on the target: ' + String.join(moved, ', ') +
				'. Their Step UPDATE rows (StepDefinitionGroupId) move them.';
		}
		if (!swaps.isEmpty()) {
			note += ' Steps that wait for the same step are drawn in creation order; ' + String.join(swaps, '; ') +
				'. Deploy cannot reorder steps. Only deleting and recreating these target steps with their dependencies' +
				' changes the layout, which is not advised on an org with live orders: ' + String.join(redo, ', ') + '.';
		}
		return note;
	}

	static String names(List<String> ids, Map<String, String> nameOf) {
		List<String> out = new List<String>();
		for (String stepId : ids) {
			out.add(nameOf.get(stepId));
		}
		return String.join(out, ', ');
	}

	static Map<String, List<Map<String, Object>>> byLane(
		List<Map<String, Object>> steps,
		List<String> laneKeys,
		Map<String, String> renamed
	) {
		Map<String, List<Map<String, Object>>> out = new Map<String, List<Map<String, Object>>>();
		for (Map<String, Object> step : steps) {
			String key = WD_RecordUtil.normKey(WD_RecordUtil.strVal(step, '_group'));
			if (renamed.containsKey(key)) {
				key = renamed.get(key);
			}
			if (!out.containsKey(key)) {
				out.put(key, new List<Map<String, Object>>());
				laneKeys.add(key);
			}
			out.get(key).add(step);
		}
		return out;
	}

	void diffDependencies() {
		Map<String, Map<String, Object>> byGkey = indexByGkey(tgt.dependencies);
		Map<String, Map<String, Object>> byName = indexDeps(tgt.dependencies);
		Map<String, Map<String, Object>> byEnds = new Map<String, Map<String, Object>>();
		Map<String, Map<String, Object>> byStepKeys = new Map<String, Map<String, Object>>();
		Map<String, Map<String, Object>> byStepEnds = new Map<String, Map<String, Object>>();
		for (Map<String, Object> row : tgt.dependencies) {
			byEnds.put(depEnds(row), row);
			String ends = stepKeyEnds(row);
			if (ends != null) {
				byStepKeys.put(ends + '|' + scopeOf(row), row);
				byStepEnds.put(ends, row);
			}
		}
		Set<String> seenDepKeys = new Set<String>();
		for (Map<String, Object> sDep : src.dependencies) {
			String identity = depKey(sDep);
			String ends = stepKeyEnds(sDep);
			// Different swimlanes can share a name (RRLM in WML and Change), so names alone are not one link.
			if (!seenDepKeys.add(ends == null ? 'n|' + identity : 'k|' + ends + '|' + scopeOf(sDep))) {
				continue;
			}
			String gkey = WD_RecordUtil.globKey(WD_RecordUtil.strVal(sDep, 'Global_Key__c'));
			Map<String, Object> tDep = firstFree(
				new List<Map<String, Object>>{
					String.isBlank(gkey) ? null : byGkey.get(gkey),
					ends == null ? null : byStepKeys.get(ends + '|' + scopeOf(sDep)),
					byName.get(identity)
				}
			);
			Boolean sameEnds = false;
			if (tDep == null) {
				tDep = firstFree(
					new List<Map<String, Object>>{ ends == null ? null : byStepEnds.get(ends), byEnds.get(depEnds(sDep)) }
				);
				sameEnds = tDep != null;
			}
			String lane = WD_RecordUtil.strVal(sDep, '_dependent_group');
			String name = depName(sDep);
			if (tDep == null) {
				addRow(
					new Draft()
						.typed('Dependency', 'FulfillmentStepDependencyDef', WD_Constants.CHANGE_CREATE)
						.pair(sDep, null)
						.named(lane, name)
						.withFields(new List<String>{ 'DependencyScope' })
						.note('Missing dependency')
				);
				continue;
			}
			remember(tDep);
			List<String> fields = differing(
				sDep,
				tDep,
				new List<String>{ 'Name', 'DependencyScope', 'IsCompensateInReverse', 'PropagateStateToDependentStep' }
			);
			fields.addAll(extraDiffs(sDep, tDep, 'FulfillmentStepDependencyDef'));
			if (sameEnds && keyDiffers(sDep, tDep)) {
				fields.add('Global_Key__c');
			}
			if (!fields.isEmpty()) {
				addRow(
					new Draft()
						.typed('Dependency', 'FulfillmentStepDependencyDef', WD_Constants.CHANGE_UPDATE)
						.pair(sDep, tDep)
						.named(lane, name)
						.withFields(fields)
						.note(sameEnds && fields.contains('DependencyScope') ? scopeNote(sDep, tDep) : 'Dependency fields differ')
				);
			}
		}
		addDependencyExtras();
	}

	void addDependencyExtras() {
		for (Map<String, Object> tDep : tgt.dependencies) {
			tDep.put('_dep_name', depName(tDep));
		}
		addExtras(new Draft().typed('Dependency', 'FulfillmentStepDependencyDef', WD_Constants.CHANGE_EXTRA), tgt.dependencies, '_dep_name');
	}

	/**
	 * @description Reads in run order, like the arrow in the designer: the step that finishes first, then the step
	 * that waits for it.
	 * @param dep Dependency row with stamped step names
	 * @return "depends-on step → dependent step"
	 */
	@TestVisible
	static String depName(Map<String, Object> dep) {
		return WD_RecordUtil.strVal(dep, '_depends_on_step') + ' → ' + WD_RecordUtil.strVal(dep, '_dependent_step');
	}

	void diffScenarios() {
		Index idx = new Index();
		idx.byGkey = indexByGkey(tgt.scenarios);
		idx.byName = indexByScenario(tgt.scenarios);
		for (Map<String, Object> sSc : src.scenarios) {
			Map<String, Object> tSc = matchRow(sSc, idx, WD_RecordUtil.scenarioIdentityKey(sSc));
			String lane = WD_RecordUtil.strVal(sSc, '_group');
			String name = WD_RecordUtil.strVal(sSc, 'Name');
			if (tSc == null) {
				addRow(
					new Draft()
						.typed('Scenario', 'ProductFulfillmentScenario', WD_Constants.CHANGE_CREATE)
						.pair(sSc, null)
						.named(lane, name)
						.withFields(SCENARIO_FIELDS)
						.note('Missing scenario (includes rule JSON)')
				);
				continue;
			}
			remember(tSc);
			List<String> header = differing(sSc, tSc, SCENARIO_UPDATE_FIELDS);
			header.addAll(extraDiffs(sSc, tSc, 'ProductFulfillmentScenario'));
			if (keyDiffers(sSc, tSc)) {
				header.add('Global_Key__c');
			}
			List<String> gaps = new List<String>();
			if (catalogDiffers(sSc, tSc, 'ProductClassification.Code', 'ProductClassification.Name')) {
				String gap = catalogGap(sSc, tSc, 'ProductClassification', 'Code', tgt.classificationCodes, 'classification');
				if (gap == null) {
					header.add('ProductClassificationId');
				} else {
					gaps.add(gap);
				}
			}
			if (catalogDiffers(sSc, tSc, 'Product.ProductCode', 'Product.Name')) {
				String gap = catalogGap(sSc, tSc, 'Product', 'ProductCode', tgt.productCodes, 'product');
				if (gap == null) {
					header.add('ProductId');
				} else {
					gaps.add(gap);
				}
			}
			if (!gaps.isEmpty()) {
				addRow(
					new Draft()
						.typed('Context', 'ProductFulfillmentScenario', WD_Constants.CHANGE_CONTEXT)
						.pair(sSc, tSc)
						.named(lane, name)
						.withFields(new List<String>())
						.note(CATALOG_NOTE + String.join(gaps, ' ') + ' Deploy cannot fix this: add it on the target or change the source scenario, then Compare again.')
				);
			}
			List<String> idNotes = new List<String>{ 'Scenario fields differ; rule JSON is a separate row' };
			for (String field : new List<String>{ 'SourceClassIdentifier', 'SourceIdentifier' }) {
				String note = identifierNote(sSc, tSc, field);
				if (note != null) {
					header.add(field);
					idNotes.add(note);
				}
			}
			if (!header.isEmpty()) {
				addRow(
					new Draft()
						.typed('Scenario', 'ProductFulfillmentScenario', WD_Constants.CHANGE_UPDATE)
						.pair(sSc, tSc)
						.named(lane, name)
						.withFields(header)
						.note(String.join(idNotes, '. '))
				);
			}
			addCondition(new Draft().typed('ScenarioRule', 'ProductFulfillmentScenario', WD_Constants.CHANGE_UPDATE).pair(sSc, tSc).named(lane, name).withFields(new List<String>{ 'ConditionData' }));
		}
		addExtras(new Draft().typed('Scenario', 'ProductFulfillmentScenario', WD_Constants.CHANGE_EXTRA), tgt.scenarios, 'Name');
	}

	/**
	 * @description Amend/Cancel group links compare by the group's Global_Key__c, else its Name; raw Ids differ per org.
	 */
	@TestVisible
	static Boolean groupRefDiffers(Map<String, Object> srcRow, Map<String, Object> tgtRow, String rel) {
		Boolean srcBlank = String.isBlank(WD_RecordUtil.strVal(srcRow, rel + 'Id'));
		Boolean tgtBlank = String.isBlank(WD_RecordUtil.strVal(tgtRow, rel + 'Id'));
		if (srcBlank || tgtBlank) {
			return srcBlank != tgtBlank;
		}
		String srcKey = WD_RecordUtil.globKey(WD_RecordUtil.strVal(srcRow, rel + '.Global_Key__c'));
		String tgtKey = WD_RecordUtil.globKey(WD_RecordUtil.strVal(tgtRow, rel + '.Global_Key__c'));
		if (String.isNotBlank(srcKey) && String.isNotBlank(tgtKey)) {
			return srcKey != tgtKey;
		}
		return WD_RecordUtil.normKey(WD_RecordUtil.strVal(srcRow, rel + '.Name')) !=
			WD_RecordUtil.normKey(WD_RecordUtil.strVal(tgtRow, rel + '.Name'));
	}

	void addCondition(Draft seed) {
		String field = seed.fields[0];
		String leftRaw = WD_RecordUtil.strVal(seed.srcRow, field);
		String rightRaw = WD_RecordUtil.strVal(seed.tgtRow, field);
		List<String> want = WD_BreCompiler.desiredKeys(leftRaw);
		List<String> have = WD_BreCompiler.desiredKeys(rightRaw);
		Boolean stale =
			seed.tgtRow != null &&
			(seed.tgtRow.get('_breMismatch') == true || seed.tgtRow.get(WD_BreCompiler.STALE_PREFIX + field) == true);
		Boolean logicDiffers = WD_BreCompiler.logicKeys(leftRaw) != WD_BreCompiler.logicKeys(rightRaw);
		List<String> srcCategories = WD_BreCompiler.categoryKeys(leftRaw);
		List<String> tgtCategories = WD_BreCompiler.categoryKeys(rightRaw);
		Boolean categoryDiffers = srcCategories != tgtCategories;
		Boolean jsonDiffers = want != have || logicDiffers || categoryDiffers;
		if (!want.isEmpty() && !jsonDiffers && !stale) {
			return;
		}
		String left = WD_RecordUtil.conditionFingerprint(leftRaw);
		String right = WD_RecordUtil.conditionFingerprint(rightRaw);
		if (left == right && !stale) {
			return;
		}
		if (stale && !jsonDiffers) {
			seed.note(staleNote(field, seed.tgtRow) + WD_RuleText.extraRules(field, leftRaw, seed.tgtRow));
		} else if (want.isEmpty()) {
			seed.note(WD_RuleText.noSourceRule(field, seed.tgtRow));
		} else if (want == have && !logicDiffers) {
			seed.note(categoryNote(srcCategories, tgtCategories) + WD_RuleText.extraRules(field, leftRaw, seed.tgtRow));
		} else {
			seed.note(conditionNote(want, have, leftRaw, rightRaw) + WD_RuleText.extraRules(field, leftRaw, seed.tgtRow));
		}
		addRow(seed);
	}

	@TestVisible
	static String categoryNote(List<String> srcCategories, List<String> tgtCategories) {
		List<String> parts = new List<String>();
		List<String> onlySource = without(srcCategories, tgtCategories);
		List<String> onlyTarget = without(tgtCategories, srcCategories);
		if (!onlySource.isEmpty()) {
			parts.add('source ' + String.join(onlySource, ', ').replace('|', ' in '));
		}
		if (!onlyTarget.isEmpty()) {
			parts.add('target ' + String.join(onlyTarget, ', ').replace('|', ' in '));
		}
		return ('Same conditions; variable category differs: ' + String.join(parts, '; ') +
			'. Deploy copies the source JSON; the compiled rule does not change.').left(4000);
	}

	static final Map<String, String> RULE_FIELD = new Map<String, String>{
		'ExecuteOnConditionData' => 'ExecuteOnRuleId',
		'ResumeOnConditionData' => 'ResumeOnRuleId',
		'ConditionData' => 'ScenarioRuleId'
	};

	@TestVisible
	static String staleNote(String field, Map<String, Object> tgtRow) {
		if (tgtRow != null && tgtRow.get(WD_BreCompiler.NO_RULE_PREFIX + field) == true) {
			return 'The target has no compiled Lightning rule for these conditions (JSON already matches). ' +
				'Deploy this row to build it.';
		}
		String ruleField = RULE_FIELD.get(field);
		if (ruleField != null && String.isBlank(WD_RecordUtil.strVal(tgtRow, ruleField))) {
			return ruleField + ' is blank on the target: the conditions are saved but no Lightning rule was built. ' +
				'Deploy this row to build it.';
		}
		return 'The Lightning rule on the target does not match its conditions (JSON already matches). ' +
			'Deploy this row to rebuild it.';
	}

	/**
	 * @description Names the conditions each side has that the other lacks, else the logic that differs.
	 */
	@TestVisible
	static String conditionNote(List<String> want, List<String> have, String leftRaw, String rightRaw) {
		List<String> onlySource = without(want, have);
		List<String> onlyTarget = without(have, want);
		List<String> parts = new List<String>();
		if (have.isEmpty()) {
			parts.add('Target has no conditions. Source: ' + String.join(readable(want), '; '));
		} else {
			if (!onlySource.isEmpty()) {
				parts.add('Source only: ' + String.join(readable(onlySource), '; '));
			}
			if (!onlyTarget.isEmpty()) {
				parts.add('Target only: ' + String.join(readable(onlyTarget), '; '));
			}
		}
		String srcLogic = logicOf(leftRaw);
		String tgtLogic = logicOf(rightRaw);
		if (!have.isEmpty() && srcLogic != tgtLogic) {
			parts.add('Condition logic: source "' + srcLogic + '", target "' + tgtLogic + '"');
		}
		if (parts.isEmpty()) {
			parts.add('Same conditions in a different order or data type');
		}
		return ('Rule conditions differ. ' + String.join(parts, '. ') + '.').left(4000);
	}

	static List<String> without(List<String> left, List<String> right) {
		Set<String> drop = new Set<String>(right);
		List<String> out = new List<String>();
		for (String key : left) {
			if (!drop.contains(key)) {
				out.add(key);
			}
		}
		return out;
	}

	static List<String> readable(List<String> keys) {
		List<String> out = new List<String>();
		for (String key : keys) {
			List<String> bits = key.split('\\|', 3);
			out.add(bits.size() == 3 ? bits[0] + ' ' + bits[1] + ' ' + (bits[2] == '' ? '(blank)' : bits[2]) : key);
		}
		return out;
	}

	static final Pattern LOGIC = Pattern.compile('"ConditionLogic"\\s*:\\s*"([^"]*)"');

	static String logicOf(String raw) {
		if (String.isBlank(raw)) {
			return '';
		}
		List<String> found = new List<String>();
		Matcher m = LOGIC.matcher(raw);
		while (m.find()) {
			found.add(m.group(1));
		}
		return String.join(found, ' | ');
	}

	void addExtras(Draft seed, List<Map<String, Object>> targetRows, String nameField) {
		for (Map<String, Object> tRow : targetRows) {
			String recId = WD_RecordUtil.strVal(tRow, 'Id');
			if (matchedTargetIds.contains(recId)) {
				continue;
			}
			String lane = WD_RecordUtil.strVal(tRow, '_group');
			if (String.isBlank(lane)) {
				lane = WD_RecordUtil.strVal(tRow, '_dependent_group');
			}
			addRow(
				new Draft()
					.typed(seed.kind, seed.objectApi, WD_Constants.CHANGE_EXTRA)
					.pair(null, tRow)
					.named(lane, WD_RecordUtil.strVal(tRow, nameField))
					.withFields(new List<String>())
					.note('Target only — tick and Unlink to remove from this workspace')
			);
		}
	}

	void addRow(Draft d) {
		WD_Diff_Item__c row = new WD_Diff_Item__c();
		row.Session__c = sessionId;
		row.Kind__c = d.kind;
		row.Object_Api_Name__c = d.objectApi;
		row.Change_Type__c = d.change;
		row.Swimlane__c = d.lane;
		row.Record_Name__c = d.name;
		row.Differing_Fields__c = d.fields == null ? '' : String.join(d.fields, ', ');
		row.Notes__c = d.notes;
		row.Selected__c = false;
		row.Sort_Order__c = sortOrder;
		sortOrder++;
		row.Source_Id__c = d.srcRow == null ? null : WD_RecordUtil.strVal(d.srcRow, 'Id');
		row.Target_Id__c = d.tgtRow == null ? null : WD_RecordUtil.strVal(d.tgtRow, 'Id');
		row.Global_Key__c = d.srcRow == null
			? WD_RecordUtil.globKey(WD_RecordUtil.strVal(d.tgtRow, 'Global_Key__c'))
			: WD_RecordUtil.globKey(WD_RecordUtil.strVal(d.srcRow, 'Global_Key__c'));
		row.Item_Key__c = (d.kind + '|' + d.change + '|' + d.lane + '|' + d.name + '|' + row.Global_Key__c).left(255);
		if (d.srcRow != null) {
			row.Created_By_Name__c = WD_RecordUtil.strVal(d.srcRow, 'CreatedBy.Name');
			row.Last_Modified_By_Name__c = WD_RecordUtil.strVal(d.srcRow, 'LastModifiedBy.Name');
			row.Last_Modified_At__c = formatWhen(d.srcRow.get('LastModifiedDate'));
		}
		if (d.tgtRow != null) {
			row.Target_Created_By_Name__c = WD_RecordUtil.strVal(d.tgtRow, 'CreatedBy.Name');
			row.Target_Last_Modified_By_Name__c = WD_RecordUtil.strVal(d.tgtRow, 'LastModifiedBy.Name');
			row.Target_Last_Modified_At__c = formatWhen(d.tgtRow.get('LastModifiedDate'));
		}
		items.add(row);
	}

	void remember(Map<String, Object> row) {
		if (row != null) {
			matchedTargetIds.add(WD_RecordUtil.strVal(row, 'Id'));
		}
	}

	static String formatWhen(Object value) {
		if (value == null) {
			return '';
		}
		if (value instanceof Datetime) {
			return ((Datetime) value).format('yyyy-MM-dd HH:mm');
		}
		String raw = String.valueOf(value);
		return raw.length() > 16 ? raw.substring(0, 16).replace('T', ' ') : raw;
	}

	static Boolean keyDiffers(Map<String, Object> srcRow, Map<String, Object> tgtRow) {
		String left = WD_RecordUtil.globKey(WD_RecordUtil.strVal(srcRow, 'Global_Key__c'));
		String right = WD_RecordUtil.globKey(WD_RecordUtil.strVal(tgtRow, 'Global_Key__c'));
		return String.isNotBlank(left) && left != right;
	}

	static Boolean catalogDiffers(
		Map<String, Object> srcRow,
		Map<String, Object> tgtRow,
		String codeField,
		String nameField
	) {
		String srcCode = WD_RecordUtil.normKey(WD_RecordUtil.strVal(srcRow, codeField));
		String tgtCode = WD_RecordUtil.normKey(WD_RecordUtil.strVal(tgtRow, codeField));
		if (String.isNotBlank(srcCode) || String.isNotBlank(tgtCode)) {
			return srcCode != tgtCode;
		}
		return WD_RecordUtil.normKey(WD_RecordUtil.strVal(srcRow, nameField)) !=
			WD_RecordUtil.normKey(WD_RecordUtil.strVal(tgtRow, nameField));
	}

	static String moveNote(String srcLane, String tgtLane) {
		return 'Step sits in swimlane "' + tgtLane + '" on the target and "' + srcLane + '" on the source.' +
			' Deploy moves this same step (Id, dependencies and rules stay) into "' + srcLane + '", so new orders' +
			' get it when "' + srcLane + '" scenarios match instead of "' + tgtLane + '" scenarios.';
	}

	@TestVisible
	static String stepNote(List<String> header, Set<String> missingOnTarget) {
		List<String> absent = new List<String>();
		List<String> real = new List<String>();
		for (String field : header) {
			if (missingOnTarget != null && missingOnTarget.contains(field)) {
				absent.add(field);
			} else {
				real.add(field);
			}
		}
		if (absent.isEmpty()) {
			return 'Step fields differ; execution JSON is a separate row';
		}
		String missing =
			'Field not in target org: ' + String.join(absent, ', ') +
			'. The target has no such field (often a DRO setting is off there), so deploy cannot copy it;' +
			' turn the setting on in the target and compare again.';
		return real.isEmpty()
			? missing
			: 'Step fields differ: ' + String.join(real, ', ') + '. ' + missing;
	}

	public static final String CATALOG_NOTE = 'Catalog: ';

	/**
	 * @description When the source scenario's code is not on the target at all, deploy has nothing to point at.
	 * @param srcRow Source scenario
	 * @param tgtRow Target scenario
	 * @param rel Product or ProductClassification
	 * @param codeField ProductCode or Code
	 * @param onTarget Source codes found on the target; null when not checked
	 * @param what Label for the note
	 * @return Gap text, or null when deploy can set the source record
	 */
	@TestVisible
	static String catalogGap(
		Map<String, Object> srcRow,
		Map<String, Object> tgtRow,
		String rel,
		String codeField,
		Set<String> onTarget,
		String what
	) {
		String code = WD_RecordUtil.strVal(srcRow, rel + '.' + codeField);
		if (onTarget == null || String.isBlank(code) || onTarget.contains(code.toLowerCase())) {
			return null;
		}
		String tgtCode = WD_RecordUtil.strVal(tgtRow, rel + '.' + codeField);
		String tgtName = WD_RecordUtil.strVal(tgtRow, rel + '.Name');
		return 'source ' + what + ' ' + WD_RecordUtil.strVal(srcRow, rel + '.Name') + ' (' + code + ') is not on the target' +
			(String.isBlank(tgtName) && String.isBlank(tgtCode)
				? '.'
				: '; the target scenario uses ' + tgtName + (String.isBlank(tgtCode) ? '' : ' (' + tgtCode + ')') + '.');
	}

	/**
	 * @description SourceClassIdentifier / SourceIdentifier hold the scenario's own classification / product Id, so
	 * they never match across orgs. Differs when the target holds some other Id, or is blank while the source fills it.
	 * @param srcRow Source scenario
	 * @param tgtRow Target scenario
	 * @param field SourceClassIdentifier or SourceIdentifier
	 * @return Row note, or null when the target is right
	 */
	@TestVisible
	static String identifierNote(Map<String, Object> srcRow, Map<String, Object> tgtRow, String field) {
		Boolean isClass = field == 'SourceClassIdentifier';
		String lookupId = WD_RecordUtil.strVal(tgtRow, isClass ? 'ProductClassificationId' : 'ProductId');
		String have = WD_RecordUtil.strVal(tgtRow, field);
		if (String.isBlank(have) ? String.isBlank(WD_RecordUtil.strVal(srcRow, field)) : WD_RecordUtil.id15(have) == WD_RecordUtil.id15(lookupId)) {
			return null;
		}
		String what = isClass ? 'classification' : 'product';
		String code = WD_RecordUtil.strVal(tgtRow, isClass ? 'ProductClassification.Code' : 'Product.ProductCode');
		return field + (String.isBlank(have) ? ' is blank on the target' : ' on the target is ' + have + ', not its own ' + what + ' Id') +
			'; deploy sets the target org\'s own ' + what + ' Id' + (String.isBlank(code) ? '' : ' (' + code + ')');
	}

	/**
	 * @description Differences in fields the app has no rule for, when both orgs have the field. Record Ids are skipped:
	 * they always differ between orgs.
	 */
	List<String> extraDiffs(Map<String, Object> srcRow, Map<String, Object> tgtRow, String objectApi) {
		List<String> out = new List<String>();
		Set<String> onSource = src.extraFields.get(objectApi);
		Set<String> onTarget = tgt.extraFields.get(objectApi);
		if (onSource == null || onTarget == null) {
			return out;
		}
		for (String field : onSource) {
			if (!onTarget.contains(field)) {
				continue;
			}
			Object left = WD_RecordUtil.valueOf(srcRow, field);
			Object right = WD_RecordUtil.valueOf(tgtRow, field);
			if (WD_RecordUtil.looksLikeId(left) || WD_RecordUtil.looksLikeId(right) || WD_RecordUtil.valuesEqual(left, right)) {
				continue;
			}
			String key = WD_RecordUtil.keyIn(srcRow, field);
			out.add(key == null ? WD_RecordUtil.keyIn(tgtRow, field) : key);
		}
		out.sort();
		return out;
	}

	static List<String> differing(Map<String, Object> srcRow, Map<String, Object> tgtRow, List<String> fields) {
		List<String> out = new List<String>();
		for (String field : fields) {
			if (!WD_RecordUtil.valuesEqual(srcRow.get(field), tgtRow.get(field))) {
				out.add(field);
			}
		}
		return out;
	}

	static Map<String, Map<String, Object>> indexByGkey(List<Map<String, Object>> rows) {
		return WD_KeyField.indexUnique(rows);
	}

	static Map<String, Map<String, Object>> indexByGroupName(List<Map<String, Object>> rows) {
		Map<String, Map<String, Object>> idx = new Map<String, Map<String, Object>>();
		for (Map<String, Object> row : rows) {
			idx.put(groupNameKey(row), row);
		}
		return idx;
	}

	static Map<String, Map<String, Object>> indexByScenario(List<Map<String, Object>> rows) {
		Map<String, Map<String, Object>> idx = new Map<String, Map<String, Object>>();
		for (Map<String, Object> row : rows) {
			idx.put(WD_RecordUtil.scenarioIdentityKey(row), row);
		}
		return idx;
	}

	static Map<String, Map<String, Object>> indexItemsByName(List<Map<String, Object>> rows) {
		Map<String, Map<String, Object>> idx = new Map<String, Map<String, Object>>();
		for (Map<String, Object> row : rows) {
			idx.put(WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, '_group')), row);
		}
		return idx;
	}

	/**
	 * @description One WorkspaceItem per group. Extra source FWI auto-numbers are not CREATE.
	 */
	static List<Map<String, Object>> uniqueItems(
		List<Map<String, Object>> rows,
		List<Map<String, Object>> peers
	) {
		List<Map<String, Object>> out = new List<Map<String, Object>>();
		if (rows == null) {
			return out;
		}
		Map<String, List<Map<String, Object>>> buckets = new Map<String, List<Map<String, Object>>>();
		List<String> order = new List<String>();
		for (Map<String, Object> row : rows) {
			String key = swimlaneGroupKey(row);
			if (!buckets.containsKey(key)) {
				buckets.put(key, new List<Map<String, Object>>());
				order.add(key);
			}
			buckets.get(key).add(row);
		}
		Map<String, Map<String, Object>> peerByKey = new Map<String, Map<String, Object>>();
		if (peers != null) {
			for (Map<String, Object> peer : peers) {
				String key = swimlaneGroupKey(peer);
				if (!peerByKey.containsKey(key)) {
					peerByKey.put(key, peer);
				}
			}
		}
		for (String key : order) {
			out.add(pickSwimlane(buckets.get(key), peerByKey.get(key)));
		}
		return out;
	}

	static Map<String, Object> pickSwimlane(List<Map<String, Object>> rows, Map<String, Object> peer) {
		Map<String, Object> best = rows[0];
		for (Integer i = 1; i < rows.size(); i++) {
			if (isBetterSwimlane(rows[i], best, peer)) {
				best = rows[i];
			}
		}
		return best;
	}

	static Boolean isBetterSwimlane(
		Map<String, Object> cand,
		Map<String, Object> have,
		Map<String, Object> peer
	) {
		if (hasItemKey(cand) != hasItemKey(have)) {
			return hasItemKey(cand);
		}
		if (peer != null) {
			Boolean candPeer = WD_RecordUtil.valuesEqual(cand.get('ShowOrder'), peer.get('ShowOrder'));
			Boolean havePeer = WD_RecordUtil.valuesEqual(have.get('ShowOrder'), peer.get('ShowOrder'));
			if (candPeer != havePeer) {
				return candPeer;
			}
		}
		Integer orderCmp = compareShowOrder(cand, have);
		if (orderCmp != 0) {
			return orderCmp < 0;
		}
		return WD_RecordUtil.strVal(cand, 'Id') < WD_RecordUtil.strVal(have, 'Id');
	}

	static Boolean hasItemKey(Map<String, Object> row) {
		return String.isNotBlank(WD_RecordUtil.globKey(WD_RecordUtil.strVal(row, 'Global_Key__c')));
	}

	static Integer compareShowOrder(Map<String, Object> left, Map<String, Object> right) {
		Decimal a = showOrderOf(left);
		Decimal b = showOrderOf(right);
		if (a == b) {
			return 0;
		}
		if (a == null) {
			return 1;
		}
		if (b == null) {
			return -1;
		}
		return a < b ? -1 : 1;
	}

	static Decimal showOrderOf(Map<String, Object> row) {
		Object raw = row == null ? null : row.get('ShowOrder');
		if (raw instanceof Decimal) {
			return (Decimal) raw;
		}
		if (raw instanceof Integer) {
			return Decimal.valueOf((Integer) raw);
		}
		return null;
	}

	static String swimlaneGroupKey(Map<String, Object> row) {
		String gkey = WD_RecordUtil.globKey(
			WD_RecordUtil.strVal(row, 'FulfillmentStepDefinitionGroup.Global_Key__c')
		);
		if (String.isNotBlank(gkey)) {
			return 'k|' + gkey;
		}
		String gid = WD_RecordUtil.strVal(row, 'FulfillmentStepDefinitionGroupId');
		if (String.isNotBlank(gid)) {
			return 'i|' + WD_RecordUtil.id15(gid);
		}
		return 'n|' + WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, '_group'));
	}

	static Map<String, Map<String, Object>> indexDeps(List<Map<String, Object>> rows) {
		Map<String, Map<String, Object>> idx = new Map<String, Map<String, Object>>();
		for (Map<String, Object> row : rows) {
			idx.put(depKey(row), row);
		}
		return idx;
	}

	static Map<String, Object> matchRow(Map<String, Object> srcRow, Index idx, String nameKey) {
		String gkey = WD_RecordUtil.globKey(WD_RecordUtil.strVal(srcRow, 'Global_Key__c'));
		Map<String, Object> found;
		if (String.isNotBlank(gkey) && idx.byGkey.containsKey(gkey)) {
			found = idx.byGkey.remove(gkey);
		} else {
			found = idx.byName.remove(nameKey);
		}
		if (found == null) {
			return null;
		}
		String foundKey = WD_RecordUtil.globKey(WD_RecordUtil.strVal(found, 'Global_Key__c'));
		if (String.isNotBlank(foundKey)) {
			idx.byGkey.remove(foundKey);
		}
		idx.byName.remove(nameKey);
		return found;
	}

	static String groupNameKey(Map<String, Object> row) {
		return WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, '_group')) + '|' + WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, 'Name'));
	}

	Map<String, Object> firstFree(List<Map<String, Object>> candidates) {
		for (Map<String, Object> row : candidates) {
			if (row != null && !matchedTargetIds.contains(WD_RecordUtil.strVal(row, 'Id'))) {
				return row;
			}
		}
		return null;
	}

	/**
	 * @description Both step Global Keys, which stay put when a step is renamed or moved to another swimlane.
	 * @param row Dependency row
	 * @return "dependentKey|dependsOnKey", or null when either step has no key
	 */
	@TestVisible
	static String stepKeyEnds(Map<String, Object> row) {
		String dep = WD_RecordUtil.globKey(WD_RecordUtil.strVal(row, 'FulfillmentStepDefinition.Global_Key__c'));
		String onStep = WD_RecordUtil.globKey(WD_RecordUtil.strVal(row, 'DependsOnStepDefinition.Global_Key__c'));
		return String.isBlank(dep) || String.isBlank(onStep) ? null : dep + '|' + onStep;
	}

	static String scopeOf(Map<String, Object> row) {
		return WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, 'DependencyScope'));
	}

	static String scopeNote(Map<String, Object> sDep, Map<String, Object> tDep) {
		return 'Same two steps; scope is ' + WD_RecordUtil.strVal(tDep, 'DependencyScope') + ' on the target and ' +
			WD_RecordUtil.strVal(sDep, 'DependencyScope') +
			' on the source. Salesforce allows one dependency between two steps, so Deploy edits this one in place.';
	}

	static String depEnds(Map<String, Object> row) {
		return WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, '_dependent_group')) +
			'|' +
			WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, '_dependent_step')) +
			'|' +
			WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, '_depends_on_group')) +
			'|' +
			WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, '_depends_on_step'));
	}

	static String depKey(Map<String, Object> row) {
		return WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, '_dependent_group')) +
			'|' +
			WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, '_dependent_step')) +
			'|' +
			WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, '_depends_on_group')) +
			'|' +
			WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, '_depends_on_step')) +
			'|' +
			WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, 'DependencyScope'));
	}

	class Index {
		Map<String, Map<String, Object>> byGkey;
		Map<String, Map<String, Object>> byName;
	}

	class Draft {
		String kind;
		String objectApi;
		String change;
		Map<String, Object> srcRow;
		Map<String, Object> tgtRow;
		String lane;
		String name;
		List<String> fields;
		String notes;

		Draft typed(String kindValue, String objectApiValue, String changeValue) {
			kind = kindValue;
			objectApi = objectApiValue;
			change = changeValue;
			return this;
		}

		Draft pair(Map<String, Object> sourceRow, Map<String, Object> targetRow) {
			srcRow = sourceRow;
			tgtRow = targetRow;
			return this;
		}

		Draft named(String swimlane, String recordName) {
			lane = swimlane;
			name = recordName;
			return this;
		}

		Draft withFields(List<String> fieldNames) {
			fields = fieldNames;
			return this;
		}

		Draft note(String text) {
			notes = text;
			return this;
		}
	}
}
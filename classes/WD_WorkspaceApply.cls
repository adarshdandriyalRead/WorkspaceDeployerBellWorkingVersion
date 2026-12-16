/**
 * Applies selected CREATE/UPDATE diffs only. Never deletes EXTRA.
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 */
public with sharing class WD_WorkspaceApply {
	final WD_OrgPort sourcePort;
	final WD_OrgPort targetPort;
	final WD_GraphExtractor.Graph src;
	@TestVisible
	WD_GraphExtractor.Graph tgtGraph;
	final Map<String, String> idMap = new Map<String, String>();
	final Map<String, String> holdingGroups = new Map<String, String>();
	Integer created = 0;
	Integer updated = 0;
	Integer skipped = 0;
	Integer errored = 0;
	String lastError = '';
	String workspaceName;
	@TestVisible
	WD_WorkspaceApply(WD_OrgPort sourcePort, WD_OrgPort targetPort, WD_GraphExtractor.Graph src) {
		this.sourcePort = sourcePort;
		this.targetPort = targetPort;
		this.src = src;
	}
	public static String apply(WD_Deploy_Session__c session, List<WD_Diff_Item__c> selected) {
		WD_OrgPort sourcePort = WD_HostApi.sourcePortFor(session.Source_Connection__c);
		WD_OrgPort targetPort = WD_OrgGateway.portFor(session.Target_Connection__c);
		Boolean onlyBind = WD_RecordUtil.isBindOnly(selected);
		WD_GraphExtractor.Graph src = onlyBind
			? new WD_GraphExtractor.Graph()
			: WD_GraphExtractor.extract(sourcePort, session.Workspace_Name__c);
		WD_WorkspaceApply job = new WD_WorkspaceApply(sourcePort, targetPort, src);
		if (!onlyBind) {
			job.tgtGraph = WD_GraphExtractor.extractOptional(targetPort, session.Workspace_Name__c);
			job.seedMap(job.tgtGraph);
		}
		if (onlyBind) {
			job.bindSelected(selected);
		} else {
			Boolean progressed = false;
			for (WD_Diff_Item__c item : ordered(selected)) {
				if (progressed && calloutLow()) {
					break;
				}
				job.applyOne(item);
				if (job.callAfterWrite) {
					break;
				}
				progressed = true;
			}
		}
		session.Create_Count__c = job.created;
		session.Update_Count__c = job.updated;
		session.Skip_Count__c = job.skipped;
		session.Error_Count__c = job.errored;
		session.Result_Summary__c =
			'CREATE ' + job.created + ', UPDATE ' + job.updated + ', SKIP ' + job.skipped + ', ERROR ' + job.errored;
		if (job.errored > 0) {
			session.Error_Message__c = job.lastError;
		}
		return session.Result_Summary__c;
	}
	public static String unlink(WD_Deploy_Session__c session, List<WD_Diff_Item__c> selected) {
		WD_OrgPort targetPort = WD_OrgGateway.portFor(session.Target_Connection__c);
		WD_WorkspaceApply job = new WD_WorkspaceApply(null, targetPort, null);
		job.workspaceName = session.Workspace_Name__c;
		for (WD_Diff_Item__c item : unlinkOrder(selected)) {
			job.unlinkOne(item);
		}
		session.Create_Count__c = job.created;
		session.Update_Count__c = job.updated;
		session.Skip_Count__c = job.skipped;
		session.Error_Count__c = job.errored;
		session.Result_Summary__c =
			'UNLINK UPDATE ' + job.updated + ', DELETE ' + job.created + ', SKIP ' + job.skipped + ', ERROR ' + job.errored;
		if (job.errored > 0) {
			session.Error_Message__c = job.lastError;
		}
		return session.Result_Summary__c;
	}
	/** @description Deploy_Status__c of a row whose record is saved but whose Lightning rule is not yet. */
	public static final String STATUS_PENDING = 'Pending';
	/** @description Deploy_Message__c suffix of a row left for finishRules. */
	public static final String PENDING_NOTE = 'Lightning rule pending';
	/**
	 * @description Callouts kept free per row: session hand-off, getRuleset, a createRules or editRule per rule, and a
	 * deleteRule per extra target rule plus the read-back after deleting.
	 */
	@TestVisible
	static Integer ruleCalloutReserve = 15;

	/**
	 * @description True for a row an earlier batch saved and left for finishRules.
	 * @param row Diff row
	 * @return Whether its Lightning rule is still to be saved
	 */
	public static Boolean rulePending(WD_Diff_Item__c row) {
		return row.Deploy_Status__c == STATUS_PENDING && (row.Deploy_Message__c + '').contains(PENDING_NOTE);
	}

	/**
	 * @description Saves the Lightning rules that earlier batches left pending. Makes no write before its callouts,
	 * so it must run alone in its job. Rows the callout limit does not reach stay pending for the next job.
	 * @param session Deploy session
	 * @param rows Pending rows
	 * @return Result summary
	 */
	public static String finishRules(WD_Deploy_Session__c session, List<WD_Diff_Item__c> rows) {
		WD_OrgPort targetPort = WD_OrgGateway.portFor(session.Target_Connection__c);
		WD_WorkspaceApply job = new WD_WorkspaceApply(null, targetPort, null);
		Boolean progressed = false;
		for (WD_Diff_Item__c item : rows) {
			if (progressed && Limits.getLimitCallouts() - Limits.getCallouts() < ruleCalloutReserve) {
				break;
			}
			job.finishRule(item);
			progressed = true;
		}
		if (job.errored > 0) {
			session.Error_Message__c = job.lastError;
		}
		return 'Lightning rules: ERROR ' + job.errored;
	}

	void finishRule(WD_Diff_Item__c item) {
		String base = (item.Deploy_Message__c == null ? '' : item.Deploy_Message__c)
			.remove('; ' + PENDING_NOTE)
			.remove(PENDING_NOTE)
			.trim();
		String status = base.startsWith('Inserted') ? 'Created' : 'Updated';
		String outcome;
		try {
			outcome = lightningOutcome(item, status);
		} catch (Exception ex) {
			outcome = 'compile-error: ' + ex.getMessage();
		}
		String text = (String.isBlank(base) ? '' : base + '; ') + 'Lightning rule ' + outcome;
		if (compileFailed(outcome)) {
			mark(item, 'Error', text);
			errored++;
			lastError = item.Record_Name__c + ': ' + outcome;
			return;
		}
		mark(item, status, text);
	}

	String lightningOutcome(WD_Diff_Item__c item, String status) {
		if (!(targetPort instanceof WD_LightningRules) || String.isBlank(item.Target_Id__c)) {
			return 'compile-error: the target cannot save Lightning rules for this row';
		}
		WD_LightningRules rules = (WD_LightningRules) targetPort;
		String recId = item.Target_Id__c;
		if (item.Kind__c == 'Scenario' || item.Kind__c == 'ScenarioRule') {
			List<Map<String, Object>> rows = targetPort.query(
				'SELECT ConditionData, ScenarioRuleId FROM ProductFulfillmentScenario WHERE Id = ' +
				WD_RecordUtil.soqlQuote(recId) +
				' LIMIT 1'
			);
			if (rows.isEmpty()) {
				return 'compile-error: scenario ' + recId + ' is not on the target';
			}
			String json = WD_RecordUtil.stripDfoApiNames(WD_RecordUtil.strVal(rows[0], 'ConditionData'));
			if (WD_BreCompiler.desiredKeys(json).isEmpty()) {
				return 'skip-empty';
			}
			if (String.isBlank(WD_RecordUtil.strVal(rows[0], 'ScenarioRuleId'))) {
				return 'created-rule ' + rules.mintScenarioRule(recId, json);
			}
			return rules.syncScenarioRule(recId, json);
		}
		List<Map<String, Object>> steps = targetPort.query(
			'SELECT ExecuteOnConditionData, ResumeOnConditionData FROM FulfillmentStepDefinition WHERE Id = ' +
			WD_RecordUtil.soqlQuote(recId) +
			' LIMIT 1'
		);
		if (steps.isEmpty()) {
			return 'compile-error: step ' + recId + ' is not on the target';
		}
		List<String> parts = new List<String>();
		Boolean changed = false;
		for (String field : stepRuleFields(item, status)) {
			String json = WD_RecordUtil.stripDfoApiNames(WD_RecordUtil.strVal(steps[0], field));
			if (WD_BreCompiler.desiredKeys(json).isEmpty()) {
				continue;
			}
			String outcome = rules.syncStepRule(recId, json, field == WD_BreCompiler.RESUME_ON);
			changed = changed || outcome != 'already-matches';
			parts.add((field == WD_BreCompiler.RESUME_ON ? 'Resume On: ' : 'Execution: ') + outcome.removeStart('rebuilt-rule '));
		}
		if (parts.isEmpty()) {
			return 'skip-empty';
		}
		return changed ? 'rebuilt-rule ' + String.join(parts, '; ') : 'already-matches';
	}

	public static List<WD_Diff_Item__c> expand(List<WD_Diff_Item__c> allRows, Set<Id> selectedIds) {
		Map<String, WD_Diff_Item__c> createByKindLane = new Map<String, WD_Diff_Item__c>();
		Map<String, List<WD_Diff_Item__c>> scenariosByLane = new Map<String, List<WD_Diff_Item__c>>();
		Map<String, List<WD_Diff_Item__c>> stepByName = new Map<String, List<WD_Diff_Item__c>>();
		WD_Diff_Item__c workspaceCreate;
		List<WD_Diff_Item__c> chosen = new List<WD_Diff_Item__c>();
		for (WD_Diff_Item__c row : allRows) {
			if (row.Change_Type__c == WD_Constants.CHANGE_CREATE && row.Kind__c == 'Workspace') {
				workspaceCreate = row;
			}
			if (row.Change_Type__c == WD_Constants.CHANGE_CREATE) {
				createByKindLane.put(row.Kind__c + '|' + WD_RecordUtil.normKey(row.Swimlane__c), row);
			}
			if (row.Kind__c == 'Step' && row.Change_Type__c != WD_Constants.CHANGE_EXTRA) {
				String stepKey = WD_RecordUtil.normKey(row.Record_Name__c);
				if (!stepByName.containsKey(stepKey)) {
					stepByName.put(stepKey, new List<WD_Diff_Item__c>());
				}
				stepByName.get(stepKey).add(row);
			}
			if (
				(row.Kind__c == 'Scenario' || row.Kind__c == 'ScenarioRule') &&
				row.Change_Type__c != WD_Constants.CHANGE_EXTRA
			) {
				String lane = WD_RecordUtil.normKey(row.Swimlane__c);
				if (!scenariosByLane.containsKey(lane)) {
					scenariosByLane.put(lane, new List<WD_Diff_Item__c>());
				}
				scenariosByLane.get(lane).add(row);
			}
			if (selectedIds.contains(row.Id) && WD_RecordUtil.isDeployable(row)) {
				chosen.add(row);
			}
		}
		Set<Id> seen = new Set<Id>();
		List<WD_Diff_Item__c> out = new List<WD_Diff_Item__c>();
		for (WD_Diff_Item__c row : chosen) {
			addParent(out, seen, workspaceCreate);
			if (row.Kind__c != 'Workspace' && row.Kind__c != 'Swimlane') {
				addParent(out, seen, createByKindLane.get('Swimlane|' + WD_RecordUtil.normKey(row.Swimlane__c)));
			}
			if (row.Kind__c == 'Step') {
				List<WD_Diff_Item__c> laneScenarios = scenariosByLane.get(
					WD_RecordUtil.normKey(row.Swimlane__c)
				);
				if (laneScenarios != null) {
					for (WD_Diff_Item__c sc : laneScenarios) {
						addParent(out, seen, sc);
					}
				}
			}
			if (row.Kind__c == 'Dependency' && String.isNotBlank(row.Record_Name__c)) {
				addParents(out, seen, stepByName.get(WD_RecordUtil.normKey(row.Record_Name__c.substringBefore(' → '))));
				addParents(out, seen, stepByName.get(WD_RecordUtil.normKey(row.Record_Name__c.substringAfter(' → '))));
			}
			addParent(out, seen, row);
		}
		return out;
	}
	void seedMap(WD_GraphExtractor.Graph tgt) {
		if (tgt == null) {
			return;
		}
		putGraphIds(src.workspace, tgt.workspace);
		putList(src.items, tgt.items);
		putList(src.steps, tgt.steps);
		putList(src.scenarios, tgt.scenarios);
		putList(src.dependencies, tgt.dependencies);
		for (String gid : src.groups.keySet()) {
			Map<String, Object> sGrp = src.groups.get(gid);
			for (Map<String, Object> tGrp : tgt.groups.values()) {
				if (sameKeyOrName(sGrp, tGrp)) {
					WD_RecordUtil.putIds(idMap, gid, WD_RecordUtil.strVal(tGrp, 'Id'));
				}
			}
		}
	}
	void unlinkOne(WD_Diff_Item__c item) {
		try {
			if (item.Change_Type__c != WD_Constants.CHANGE_EXTRA) {
				mark(item, 'Skipped', 'Only EXTRA rows can be unlinked');
				skipped++;
				return;
			}
			if (String.isBlank(item.Target_Id__c)) {
				throw new WD_Types.AppException('EXTRA row has no target Id');
			}
			if (item.Kind__c == 'Step') {
				unlinkStep(item);
				return;
			}
			targetPort.deleteRecord(item.Object_Api_Name__c, item.Target_Id__c);
			mark(item, 'Updated', 'Removed from this workspace');
			created++;
		} catch (Exception ex) {
			String msg = ex.getMessage();
			lastError = item.Kind__c + ' ' + item.Record_Name__c + ': ' + msg;
			mark(item, 'Error', msg);
			errored++;
			logError(lastError, item.Id, ex);
		}
	}
	void unlinkStep(WD_Diff_Item__c item) {
		List<Map<String, Object>> rows = targetPort.query(
			'SELECT Id, Scope FROM FulfillmentStepDefinition WHERE Id = ' +
			WD_RecordUtil.soqlQuote(item.Target_Id__c) +
			' LIMIT 1'
		);
		String scope = rows.isEmpty() ? 'Mixed' : WD_RecordUtil.strVal(rows[0], 'Scope');
		if (String.isBlank(scope)) {
			scope = 'Mixed';
		}
		String groupId = holdingGroupId(scope);
		targetPort.updateRecord(
			'FulfillmentStepDefinition',
			item.Target_Id__c,
			new Map<String, Object>{ 'StepDefinitionGroupId' => groupId }
		);
		mark(item, 'Updated', 'Unlinked from workspace into leftover ' + scope);
		updated++;
	}
	String holdingGroupId(String scope) {
		if (holdingGroups.containsKey(scope)) {
			return holdingGroups.get(scope);
		}
		String name = ((workspaceName == null ? 'DRO' : workspaceName) + ' leftover ' + scope).left(80);
		List<Map<String, Object>> rows = targetPort.query(
			'SELECT Id FROM FulfillmentStepDefinitionGroup WHERE Name = ' +
			WD_RecordUtil.soqlQuote(name) +
			' LIMIT 1'
		);
		String gid = rows.isEmpty() ? null : WD_RecordUtil.strVal(rows[0], 'Id');
		if (String.isBlank(gid)) {
			gid = targetPort.createRecord(
				'FulfillmentStepDefinitionGroup',
				new Map<String, Object>{ 'Name' => name, 'UsageType' => 'Fulfillment' }
			);
		}
		holdingGroups.put(scope, gid);
		return gid;
	}
	static List<WD_Diff_Item__c> unlinkOrder(List<WD_Diff_Item__c> rows) {
		List<WD_Diff_Item__c> deps = new List<WD_Diff_Item__c>();
		List<WD_Diff_Item__c> scenarios = new List<WD_Diff_Item__c>();
		List<WD_Diff_Item__c> steps = new List<WD_Diff_Item__c>();
		List<WD_Diff_Item__c> lanes = new List<WD_Diff_Item__c>();
		List<WD_Diff_Item__c> other = new List<WD_Diff_Item__c>();
		if (rows == null) {
			return other;
		}
		for (WD_Diff_Item__c row : rows) {
			if (row.Kind__c == 'Dependency') {
				deps.add(row);
			} else if (row.Kind__c == 'Scenario' || row.Kind__c == 'ScenarioRule') {
				scenarios.add(row);
			} else if (row.Kind__c == 'Step') {
				steps.add(row);
			} else if (row.Kind__c == 'Swimlane') {
				lanes.add(row);
			} else {
				other.add(row);
			}
		}
		List<WD_Diff_Item__c> out = new List<WD_Diff_Item__c>();
		out.addAll(deps);
		out.addAll(scenarios);
		out.addAll(steps);
		out.addAll(lanes);
		out.addAll(other);
		return out;
	}
	/** @description True once a row needed a callout after an earlier row's write; the batch stops there. */
	@TestVisible
	Boolean callAfterWrite = false;

	@TestVisible
	static Boolean isCallAfterWrite(String msg) {
		return msg != null && msg.containsIgnoreCase('uncommitted work pending');
	}

	Integer attempted = 0;
	Integer writesBeforeRow = 0;

	// Only an earlier row's write counts; a row that trips over its own write would fail the same way on retry.
	Boolean progressedWrite() {
		return attempted > 1 && writesBeforeRow > 0;
	}

	@TestVisible
	void applyOne(WD_Diff_Item__c item) {
		attempted++;
		writesBeforeRow = Limits.getDmlStatements();
		try {
			if (!WD_RecordUtil.isDeployable(item)) {
				mark(item, 'Skipped', item.Change_Type__c + ' is never deployed');
				skipped++;
				return;
			}
			if (item.Change_Type__c == WD_Constants.CHANGE_CREATE) {
				createOne(item);
				return;
			}
			updateOne(item);
		} catch (Exception ex) {
			String msg = ex.getMessage();
			// Its source lookups run before its own write, so the row is retried untouched by the next batch.
			if (progressedWrite() && isCallAfterWrite(msg)) {
				callAfterWrite = true;
				return;
			}
			lastError = item.Kind__c + ' ' + item.Record_Name__c + ': ' + msg;
			mark(item, 'Error', msg);
			errored++;
			logError(lastError, item.Id, ex);
		}
	}
	@TestVisible
	void createOne(WD_Diff_Item__c item) {
		Map<String, Object> srcRow = sourceRow(item);
		if (srcRow == null) {
			throw new WD_Types.AppException('Source row not in extract');
		}
		Map<String, Object> payload;
		if (item.Kind__c == 'Swimlane') {
			String groupId = ensureGroup(srcRow);
			payload = itemPayload(srcRow);
			payload.put('FulfillmentStepDefinitionGroupId', groupId);
		} else {
			payload = createPayload(item, srcRow);
		}
		addExtraFields(payload, srcRow, item.Object_Api_Name__c);
		String existing = findByGlobalKey(item.Object_Api_Name__c, WD_RecordUtil.strVal(srcRow, 'Global_Key__c'));
		if (String.isBlank(existing)) {
			existing = findExistingByName(item, srcRow);
		}
		String newId;
		if (String.isNotBlank(existing)) {
			newId = existing;
			assertSameDepEnds(item, newId, payload);
			Map<String, Object> patch = new Map<String, Object>(payload);
			patch.remove('FulfillmentWorkspaceId');
			patch.remove('FulfillmentStepDefinitionGroupId');
			if (!patch.isEmpty()) {
				targetPort.updateRecord(item.Object_Api_Name__c, newId, patch);
			}
			mark(item, 'Updated', 'Reused existing ' + WD_KeyField.name() + ' ' + newId);
			updated++;
		} else {
			try {
				newId = targetPort.createRecord(item.Object_Api_Name__c, payload);
				mark(item, 'Created', 'Inserted with ' + WD_KeyField.name());
				created++;
			} catch (Exception ex) {
				String dupId = duplicateId(ex.getMessage());
				if (String.isBlank(dupId)) {
					throw ex;
				}
				newId = dupId;
				assertSameDepEnds(item, newId, payload);
				mark(item, 'Updated', 'Reused duplicate Global_Key on ' + newId);
				updated++;
			}
		}
		WD_RecordUtil.putIds(idMap, WD_RecordUtil.strVal(srcRow, 'Id'), newId);
		item.Target_Id__c = newId;
		appendCompile(item, srcRow);
	}
	void assertSameDepEnds(WD_Diff_Item__c item, String existingId, Map<String, Object> payload) {
		if (item.Kind__c != 'Dependency') {
			return;
		}
		List<Map<String, Object>> rows = targetPort.query(
			'SELECT Id, FulfillmentStepDefinitionId, DependsOnStepDefinitionId, FulfillmentStepDefinition.Name, ' +
			'FulfillmentStepDefinition.StepDefinitionGroup.Name, DependsOnStepDefinition.Name, ' +
			'DependsOnStepDefinition.StepDefinitionGroup.Name FROM FulfillmentStepDependencyDef WHERE Id = ' +
			WD_RecordUtil.soqlQuote(existingId) +
			' LIMIT 1'
		);
		String conflict = rows.isEmpty() ? null : WD_RecordUtil.depEndsConflict(rows[0], payload);
		if (String.isNotBlank(conflict)) {
			throw new WD_Types.AppException(conflict);
		}
	}
	String ensureGroup(Map<String, Object> itemRow) {
		String groupSrcId = WD_RecordUtil.strVal(itemRow, 'FulfillmentStepDefinitionGroupId');
		if (String.isBlank(groupSrcId)) {
			throw new WD_Types.AppException('Swimlane is missing StepDefinitionGroupId');
		}
		String mappedGroup = mapped(groupSrcId);
		if (String.isNotBlank(mappedGroup)) {
			return mappedGroup;
		}
		Map<String, Object> grp = src.groups.get(groupSrcId);
		if (grp == null) {
			throw new WD_Types.AppException('Source swimlane group was not extracted');
		}
		String gkey = WD_RecordUtil.globKey(WD_RecordUtil.strVal(grp, 'Global_Key__c'));
		String existing = adoptGroup(groupSrcId, WD_RecordUtil.strVal(grp, 'Name'), gkey);
		if (String.isNotBlank(existing)) {
			stampKey('FulfillmentStepDefinitionGroup', existing, gkey);
			WD_RecordUtil.putIds(idMap, groupSrcId, existing);
			return existing;
		}
		Map<String, Object> payload = new Map<String, Object>{
			'Name' => grp.get('Name'),
			'UsageType' => grp.get('UsageType'),
			'Global_Key__c' => grp.get('Global_Key__c')
		};
		addExtraFields(payload, grp, 'FulfillmentStepDefinitionGroup');
		String gid;
		try {
			gid = targetPort.createRecord('FulfillmentStepDefinitionGroup', payload);
		} catch (Exception ex) {
			gid = duplicateId(ex.getMessage());
			if (String.isBlank(gid)) {
				throw ex;
			}
			stampKey('FulfillmentStepDefinitionGroup', gid, gkey);
		}
		WD_RecordUtil.putIds(idMap, groupSrcId, gid);
		return gid;
	}
	@TestVisible
	void updateOne(WD_Diff_Item__c item) {
		Map<String, Object> srcRow = sourceRow(item);
		if (srcRow == null || String.isBlank(item.Target_Id__c)) {
			throw new WD_Types.AppException('Cannot update without source and target Ids');
		}
		WD_RecordUtil.putIds(idMap, WD_RecordUtil.strVal(srcRow, 'Id'), item.Target_Id__c);
		Map<String, Object> payload = new Map<String, Object>();
		for (String field : splitFields(item.Differing_Fields__c)) {
			if (field == 'ExecuteOnRuleId' || field == 'ResumeOnRuleId' || field == 'ScenarioRuleId') {
				continue;
			}
			if (field == 'ProductClassificationId' || field == 'SourceClassIdentifier') {
				payload.put(field, remapClassification(srcRow));
				continue;
			}
			if (field == 'ProductId' || field == 'SourceIdentifier') {
				payload.put(field, remapProduct(srcRow));
				continue;
			}
			if (field == 'IntegrationDefinitionNameId') {
				payload.put(field, remapIntegration(srcRow));
				continue;
			}
			if (field == 'AmendGroupId' || field == 'CancelledGroupId') {
				payload.put(field, remapGroupRef(srcRow, field.removeEnd('Id'), true));
				continue;
			}
			if (field == 'StepDefinitionGroupId') {
				String laneId = stepGroup(srcRow);
				if (String.isBlank(laneId)) {
					throw new WD_Types.AppException('Source step has no swimlane to move into');
				}
				payload.put(field, laneId);
				continue;
			}
			payload.put(field, remapField(field, srcRow.get(field)));
		}
		if (payload.isEmpty()) {
			String breOnly = compileRule(item, srcRow);
			if (breOnly == WD_BindCache.LIGHTNING_PENDING) {
				mark(item, STATUS_PENDING, PENDING_NOTE);
				return;
			}
			if (compileFailed(breOnly)) {
				mark(item, 'Error', 'Lightning rule ' + breOnly);
				errored++;
				return;
			}
			if (compiled(breOnly)) {
				mark(item, 'Updated', 'Lightning rule ' + breOnly);
				updated++;
				return;
			}
			mark(item, 'Skipped', 'No delta fields after remap');
			skipped++;
			return;
		}
		WD_RuleRestore.Snapshot before = WD_RuleRestore.before(targetPort, item, payload.keySet());
		targetPort.updateRecord(item.Object_Api_Name__c, item.Target_Id__c, payload);
		String bre = compileRule(item, srcRow);
		if (bre == WD_BindCache.LIGHTNING_PENDING) {
			mark(item, STATUS_PENDING, String.join(new List<String>(payload.keySet()), ', ') + '; ' + PENDING_NOTE);
			return;
		}
		if (compileFailed(bre)) {
			bre += WD_RuleRestore.afterFailure(targetPort, before);
			mark(item, 'Error', String.join(new List<String>(payload.keySet()), ', ') + '; Lightning rule ' + bre);
			errored++;
			return;
		}
		String msg = String.join(new List<String>(payload.keySet()), ', ');
		if (String.isNotBlank(bre)) {
			msg += '; Lightning rule ' + bre;
		}
		mark(item, 'Updated', msg);
		updated++;
	}

	void bindSelected(List<WD_Diff_Item__c> items) {
		if (targetPort instanceof WD_RemoteOrgPort) {
			String err = WD_BindCache.bindRemote(sourcePort, (WD_RemoteOrgPort) targetPort, items);
			for (WD_Diff_Item__c item : items) {
				if (String.isBlank(item.Deploy_Status__c)) {
					continue;
				}
				if (item.Deploy_Status__c == 'Updated') {
					updated++;
				} else if (item.Deploy_Status__c == 'Skipped') {
					skipped++;
				} else {
					errored++;
					if (String.isBlank(lastError)) {
						lastError = item.Record_Name__c + ': ' + item.Deploy_Message__c;
					}
				}
			}
			if (String.isNotBlank(err) && String.isBlank(lastError)) {
				lastError = err;
			}
			return;
		}
		// Read every source row before the first write: a remote source cannot be called after a write on this org.
		Map<String, Map<String, Object>> bySource = sourceConditions(items);
		for (WD_Diff_Item__c item : items) {
			Map<String, Object> srcRow = bySource.get(WD_RecordUtil.id15(item.Source_Id__c));
			bindOne(item, srcRow == null ? new Map<String, Object>() : srcRow);
		}
	}

	Map<String, Map<String, Object>> sourceConditions(List<WD_Diff_Item__c> items) {
		Map<String, Map<String, Object>> out = new Map<String, Map<String, Object>>();
		List<String> ids = new List<String>();
		for (WD_Diff_Item__c item : items) {
			if (String.isNotBlank(item.Source_Id__c)) {
				ids.add(item.Source_Id__c);
			}
		}
		for (List<String> part : WD_RecordUtil.chunkIds(ids)) {
			for (Map<String, Object> row : sourcePort.query(
				'SELECT Id, ConditionData FROM ProductFulfillmentScenario WHERE Id IN ' + WD_RecordUtil.inClause(part)
			)) {
				out.put(WD_RecordUtil.id15(WD_RecordUtil.strVal(row, 'Id')), row);
			}
		}
		return out;
	}

	void bindOne(WD_Diff_Item__c item, Map<String, Object> srcRow) {
		String bre = compileRule(item, srcRow);
		if (String.isNotBlank(WD_BindCache.remintedScenarioId)) {
			item.Target_Id__c = WD_BindCache.remintedScenarioId;
		}
		if (bre == WD_BindCache.LIGHTNING_PENDING) {
			mark(item, STATUS_PENDING, PENDING_NOTE);
			return;
		}
		if (compileFailed(bre)) {
			mark(item, 'Error', 'Lightning rule ' + bre);
			errored++;
			lastError = item.Record_Name__c + ': ' + bre;
			return;
		}
		mark(item, 'Updated', String.isBlank(bre) ? 'Lightning rule' : 'Lightning rule ' + bre);
		updated++;
	}
	static Boolean calloutLow() {
		return Limits.getLimitCallouts() - Limits.getCallouts() < 40;
	}
	String compileRule(WD_Diff_Item__c item, Map<String, Object> srcRow) {
		try {
			if (item.Kind__c == 'ScenarioRule' || item.Kind__c == 'Scenario') {
				String outcome = WD_BreCompiler.syncScenario(
					targetPort,
					item.Target_Id__c,
					WD_RecordUtil.strVal(srcRow, 'ConditionData'),
					item.Global_Key__c
				);
				// A ConditionData write never recompiles a Ruleset the scenario already has.
				if (outcome == 'already-bound' && WD_BindCache.deferredRules(targetPort) && conditionWritten(item)) {
					return WD_BindCache.LIGHTNING_PENDING;
				}
				return outcome;
			}
			return syncStepRules(item, srcRow);
		} catch (Exception ex) {
			return 'compile-error: ' + ex.getMessage();
		}
	}
	static Boolean conditionWritten(WD_Diff_Item__c item) {
		return item.Kind__c == 'ScenarioRule' ||
			item.Change_Type__c == WD_Constants.CHANGE_CREATE ||
			splitFields(item.Differing_Fields__c).contains('ConditionData');
	}
	String syncStepRules(WD_Diff_Item__c item, Map<String, Object> srcRow) {
		List<String> parts = new List<String>();
		Boolean changed = false;
		for (String field : stepRuleFields(item, item.Deploy_Status__c)) {
			String outcome = WD_BreCompiler.syncStep(targetPort, item.Target_Id__c, field, WD_RecordUtil.strVal(srcRow, field));
			if (outcome == WD_BindCache.LIGHTNING_PENDING) {
				return outcome;
			}
			if (String.isBlank(outcome)) {
				continue;
			}
			changed = changed || outcome != 'already-matches';
			parts.add((field == WD_BreCompiler.RESUME_ON ? 'Resume On: ' : 'Execution: ') + outcome.removeStart('rebuilt-rule '));
		}
		if (parts.isEmpty()) {
			return '';
		}
		return changed ? 'rebuilt-rule ' + String.join(parts, '; ') : 'already-matches';
	}
	// A fresh step insert compiles its rules; a PATCH of an existing step does not.
	static List<String> stepRuleFields(WD_Diff_Item__c item, String status) {
		if (item.Kind__c == 'ExecutionRule') {
			return new List<String>{ WD_BreCompiler.EXECUTE_ON };
		}
		if (item.Kind__c == 'ResumeRule') {
			return new List<String>{ WD_BreCompiler.RESUME_ON };
		}
		if (item.Kind__c == 'Step' && item.Change_Type__c == WD_Constants.CHANGE_CREATE && status == 'Updated') {
			return new List<String>{ WD_BreCompiler.EXECUTE_ON, WD_BreCompiler.RESUME_ON };
		}
		return new List<String>();
	}
	@TestVisible
	void appendCompile(WD_Diff_Item__c item, Map<String, Object> srcRow) {
		String bre = compileRule(item, srcRow);
		if (bre == WD_BindCache.LIGHTNING_PENDING) {
			if (item.Deploy_Status__c == 'Created') {
				created--;
			} else if (item.Deploy_Status__c == 'Updated') {
				updated--;
			}
			item.Deploy_Status__c = STATUS_PENDING;
			item.Deploy_Message__c = item.Deploy_Message__c + '; ' + PENDING_NOTE;
			return;
		}
		if (compileFailed(bre)) {
			if (item.Deploy_Status__c == 'Created') {
				created--;
			} else if (item.Deploy_Status__c == 'Updated') {
				updated--;
			}
			mark(item, 'Error', item.Deploy_Message__c + '; Lightning rule ' + bre);
			errored++;
			return;
		}
		if (compiled(bre)) {
			item.Deploy_Message__c = item.Deploy_Message__c + '; Lightning rule ' + bre;
		}
	}
	static Boolean compiled(String token) {
		return token == 'synced' || token == 'already-matches' || token == 'reused' ||
			token == 'split-synced' || token == 'bound-ruleset' ||
			token == 'already-bound' || token == 'created-rule' ||
			(token != null && (token.startsWith('rebuilt-rule') || token.startsWith('created-rule ')));
	}
	static Boolean compileFailed(String token) {
		return String.isNotBlank(token) &&
			(token.startsWith('compile-error') || token == 'missing-graph' || token == 'skip-no-shell');
	}
	/**
	 * @description Adds the source's values for fields the app has no rule for. A lookup is re-pointed to the matched
	 * target record, or left out when there is none. The target port drops fields it cannot write.
	 */
	@TestVisible
	void addExtraFields(Map<String, Object> payload, Map<String, Object> srcRow, String objectApi) {
		Set<String> extras = src == null || srcRow == null ? null : src.extraFields.get(objectApi);
		if (extras == null || extras.isEmpty()) {
			return;
		}
		for (String key : srcRow.keySet()) {
			Object value = srcRow.get(key);
			if (value == null || !extras.contains(key.toLowerCase()) || WD_RecordUtil.keyIn(payload, key) != null) {
				continue;
			}
			if (WD_RecordUtil.looksLikeId(value)) {
				value = mapped(String.valueOf(value));
				if (String.isBlank((String) value)) {
					continue;
				}
			}
			payload.put(key, value);
		}
	}

	@TestVisible
	Map<String, Object> createPayload(WD_Diff_Item__c item, Map<String, Object> srcRow) {
		if (item.Kind__c == 'Workspace') {
			return headerPayload(srcRow);
		}
		if (item.Kind__c == 'Swimlane') {
			return itemPayload(srcRow);
		}
		if (item.Kind__c == 'Step') {
			return stepPayload(srcRow);
		}
		if (item.Kind__c == 'Scenario') {
			return scenarioPayload(srcRow);
		}
		return dependencyPayload(srcRow);
	}
	Map<String, Object> headerPayload(Map<String, Object> srcRow) {
		return new Map<String, Object>{
			'Name' => srcRow.get('Name'),
			'Description' => srcRow.get('Description'),
			'Global_Key__c' => srcRow.get('Global_Key__c')
		};
	}
	Map<String, Object> itemPayload(Map<String, Object> srcRow) {
		Map<String, Object> payload = new Map<String, Object>{
			'ShowOrder' => srcRow.get('ShowOrder'),
			'Global_Key__c' => srcRow.get('Global_Key__c'),
			'FulfillmentWorkspaceId' => mapped(WD_RecordUtil.strVal(src.workspace, 'Id'))
		};
		String gid = mapped(WD_RecordUtil.strVal(srcRow, 'FulfillmentStepDefinitionGroupId'));
		if (String.isNotBlank(gid)) {
			payload.put('FulfillmentStepDefinitionGroupId', gid);
		}
		return payload;
	}
	Map<String, Object> stepPayload(Map<String, Object> srcRow) {
		Set<String> allowed = targetPort.fieldNames('FulfillmentStepDefinition');
		Map<String, Object> payload = new Map<String, Object>();
		for (String field : new List<String>{
			'Name', 'Scope', 'StepType', 'UsageType', 'FlowDefinitionName', 'OmniscriptName',
			'IsSkipBranch', 'TaskAllocationType', 'PointOfNoReturn', 'ExecuteOn', 'DelayOf',
			'DelayUnit', 'ForcePlanFreezeDuringExecution', 'CustomBaseExecutionDate',
			'CustomFulfillmentScope', 'CustomConfigParameter', 'ExecuteOnConditionData',
			'ResumeOnConditionData', 'Global_Key__c'
		}) {
			if (srcRow.get(field) == null) {
				continue;
			}
			if (!allowed.isEmpty() && !allowed.contains(WD_KeyField.physical(field).toLowerCase())) {
				continue;
			}
			payload.put(field, srcRow.get(field));
		}
		payload.put('StepDefinitionGroupId', stepGroup(srcRow));
		String integrationId = remapIntegration(srcRow);
		if (String.isNotBlank(integrationId)) {
			payload.put('IntegrationDefinitionNameId', integrationId);
		} else if (WD_RecordUtil.strVal(srcRow, 'StepType') == 'Callout') {
			throw new WD_Types.AppException(
				'Callout step "' +
				WD_RecordUtil.strVal(srcRow, 'Name') +
				'" needs IntegrationProviderDef ' +
				WD_RecordUtil.strVal(srcRow, 'IntegrationDefinitionName.DeveloperName') +
				' on the target org'
			);
		}
		for (String rel : new List<String>{ 'AmendGroup', 'CancelledGroup' }) {
			String groupId = remapGroupRef(srcRow, rel, false);
			if (String.isNotBlank(groupId)) {
				payload.put(rel + 'Id', groupId);
			}
		}
		addAssignee(payload, srcRow);
		return payload;
	}
	void addAssignee(Map<String, Object> payload, Map<String, Object> srcRow) {
		String assignee = remapAssignee(WD_RecordUtil.strVal(srcRow, 'AssignedToId'));
		if (String.isNotBlank(assignee)) {
			payload.put('AssignedToId', assignee);
		}
	}
	@TestVisible
	String stepGroup(Map<String, Object> srcRow) {
		return laneGroup(srcRow, 'StepDefinitionGroupId');
	}
	/**
	 * @description Target swimlane for a scenario; never blank, or the scenario would fall outside every workspace.
	 */
	@TestVisible
	String scenarioGroup(Map<String, Object> srcRow) {
		String laneId = laneGroup(srcRow, 'FulfillmentStepDefnGroupId');
		if (String.isBlank(laneId)) {
			throw new WD_Types.AppException('Source scenario has no swimlane');
		}
		return laneId;
	}
	String laneGroup(Map<String, Object> srcRow, String field) {
		String srcGroupId = WD_RecordUtil.strVal(srcRow, field);
		String hit = mapped(srcGroupId);
		if (String.isNotBlank(hit) || String.isBlank(srcGroupId)) {
			return hit;
		}
		Map<String, Object> grp = src.groups.get(srcGroupId);
		String name = grp == null ? WD_RecordUtil.strVal(srcRow, '_group') : WD_RecordUtil.strVal(grp, 'Name');
		String found = adoptGroup(srcGroupId, name, grp == null ? '' : WD_RecordUtil.strVal(grp, 'Global_Key__c'));
		if (String.isBlank(found)) {
			throw new WD_Types.AppException('Swimlane group "' + name + '" is not on the target org: ' + noGroupReason);
		}
		return found;
	}

	/**
	 * @description Target FulfillmentStepDefinitionGroup for a step's Amend/Cancel link: Global_Key__c, then a unique Name.
	 */
	String remapGroupRef(Map<String, Object> srcRow, String rel, Boolean required) {
		String sourceId = WD_RecordUtil.strVal(srcRow, rel + 'Id');
		if (String.isBlank(sourceId)) {
			return null;
		}
		String hit = mapped(sourceId);
		if (String.isNotBlank(hit)) {
			return hit;
		}
		String name = WD_RecordUtil.strVal(srcRow, rel + '.Name');
		String found = adoptGroup(sourceId, name, WD_RecordUtil.strVal(srcRow, rel + '.Global_Key__c'));
		if (String.isBlank(found)) {
			if (required) {
				throw new WD_Types.AppException(
					(rel == 'AmendGroup' ? 'Amend' : 'Cancel') + ' group "' + name + '" is not on the target org: ' + noGroupReason
				);
			}
			return null;
		}
		return found;
	}

	/** @description Why the last adoptGroup call found nothing; shown in the row message. */
	@TestVisible
	String noGroupReason = '';
	/** @description Groups re-keyed while applying the current row; appended to its Deploy_Message__c. */
	static List<String> rekeyed = new List<String>();

	/**
	 * @description Target group for a source group: Global_Key__c first, then the one same-Name group (narrowed to
	 * the workspace that owns the source group when several share the Name). A match whose key differs is re-keyed
	 * to the source key, unless its key belongs to another source group.
	 * @param srcGroupId Source FulfillmentStepDefinitionGroup Id
	 * @param name Group Name
	 * @param wantKey Source Global_Key__c
	 * @return Target group Id, or null (reason in noGroupReason)
	 */
	@TestVisible
	String adoptGroup(String srcGroupId, String name, String wantKey) {
		String gkey = WD_RecordUtil.globKey(wantKey);
		String byKey = findByGlobalKey('FulfillmentStepDefinitionGroup', gkey);
		if (String.isNotBlank(byKey)) {
			WD_RecordUtil.putIds(idMap, srcGroupId, byKey);
			return byKey;
		}
		if (String.isBlank(name)) {
			noGroupReason = 'the source group has no Name';
			return null;
		}
		List<Map<String, Object>> rows = targetPort.query(
			'SELECT Id, Global_Key__c FROM FulfillmentStepDefinitionGroup WHERE Name = ' + WD_RecordUtil.soqlQuote(name) + ' LIMIT 50'
		);
		Boolean shared = rows.size() > 1;
		if (shared) {
			rows = sameWorkspace(srcGroupId, rows);
		}
		if (rows.size() != 1) {
			noGroupReason = shared
				? 'several groups share that Name and none is the only one in the same workspace'
				: 'no group with that ' + WD_KeyField.name() + ' or Name';
			return null;
		}
		String targetId = WD_RecordUtil.strVal(rows[0], 'Id');
		String have = WD_RecordUtil.globKey(WD_RecordUtil.strVal(rows[0], 'Global_Key__c'));
		if (String.isNotBlank(have) && have != gkey && String.isNotBlank(gkey)) {
			if (!sourcePort.query(
					'SELECT Id FROM FulfillmentStepDefinitionGroup WHERE Global_Key__c = ' + WD_RecordUtil.soqlQuote(have) + ' LIMIT 1'
				).isEmpty()) {
				noGroupReason = 'the only "' + name + '" on the target carries the ' + WD_KeyField.name() + ' of a different source group';
				return null;
			}
			rekeyed.add('re-keyed group "' + name + '" ' + have + ' → ' + gkey);
		}
		stampKey('FulfillmentStepDefinitionGroup', targetId, gkey);
		WD_RecordUtil.putIds(idMap, srcGroupId, targetId);
		return targetId;
	}

	// Same-Name groups: keep the ones linked to a workspace with the Name of the workspace that owns the source group.
	List<Map<String, Object>> sameWorkspace(String srcGroupId, List<Map<String, Object>> rows) {
		List<Map<String, Object>> out = new List<Map<String, Object>>();
		List<String> owners = new List<String>();
		for (Map<String, Object> row : sourcePort.query(
			'SELECT FulfillmentWorkspace.Name FROM FulfillmentWorkspaceItem WHERE FulfillmentStepDefinitionGroupId = ' +
			WD_RecordUtil.soqlQuote(srcGroupId)
		)) {
			owners.add(WD_RecordUtil.soqlQuote(WD_RecordUtil.strVal(row, 'FulfillmentWorkspace.Name')));
		}
		if (owners.isEmpty()) {
			return out;
		}
		List<String> ids = new List<String>();
		for (Map<String, Object> row : rows) {
			ids.add(WD_RecordUtil.strVal(row, 'Id'));
		}
		Set<String> linked = new Set<String>();
		for (Map<String, Object> item : targetPort.query(
			'SELECT FulfillmentStepDefinitionGroupId FROM FulfillmentWorkspaceItem WHERE FulfillmentStepDefinitionGroupId IN ' +
			WD_RecordUtil.inClause(ids) + ' AND FulfillmentWorkspace.Name IN (' + String.join(owners, ',') + ')'
		)) {
			linked.add(WD_RecordUtil.id15(WD_RecordUtil.strVal(item, 'FulfillmentStepDefinitionGroupId')));
		}
		for (Map<String, Object> row : rows) {
			if (linked.contains(WD_RecordUtil.id15(WD_RecordUtil.strVal(row, 'Id')))) {
				out.add(row);
			}
		}
		return out;
	}
	Map<String, Object> scenarioPayload(Map<String, Object> srcRow) {
		Map<String, Object> payload = new Map<String, Object>{
			'Name' => srcRow.get('Name'),
			'Action' => srcRow.get('Action'),
			'Type' => srcRow.get('Type'),
			'UsageType' => srcRow.get('UsageType'),
			'ConditionData' => WD_RecordUtil.stripDfoApiNames(WD_RecordUtil.strVal(srcRow, 'ConditionData')),
			'Global_Key__c' => srcRow.get('Global_Key__c'),
			'FulfillmentStepDefnGroupId' => scenarioGroup(srcRow)
		};
		payload.remove('ScenarioRuleId');
		String classId = remapClassification(srcRow);
		if (String.isNotBlank(classId)) {
			payload.put('ProductClassificationId', classId);
			if (String.isNotBlank(WD_RecordUtil.strVal(srcRow, 'SourceClassIdentifier'))) {
				payload.put('SourceClassIdentifier', classId);
			}
		}
		String productId = remapProduct(srcRow);
		if (String.isNotBlank(productId)) {
			payload.put('ProductId', productId);
			if (String.isNotBlank(WD_RecordUtil.strVal(srcRow, 'SourceIdentifier'))) {
				payload.put('SourceIdentifier', productId);
			}
		}
		return payload;
	}
	Map<String, Object> dependencyPayload(Map<String, Object> srcRow) {
		String dep = mappedStep(
			WD_RecordUtil.strVal(srcRow, 'FulfillmentStepDefinitionId'),
			WD_RecordUtil.strVal(srcRow, 'FulfillmentStepDefinition.Global_Key__c')
		);
		String onStep = mappedStep(
			WD_RecordUtil.strVal(srcRow, 'DependsOnStepDefinitionId'),
			WD_RecordUtil.strVal(srcRow, 'DependsOnStepDefinition.Global_Key__c')
		);
		if (String.isBlank(dep) || String.isBlank(onStep)) {
			throw new WD_Types.AppException(WD_RecordUtil.missingDepEnds(srcRow, dep, onStep));
		}
		return new Map<String, Object>{
			'Name' => srcRow.get('Name'),
			'FulfillmentStepDefinitionId' => dep,
			'DependsOnStepDefinitionId' => onStep,
			'DependencyScope' => srcRow.get('DependencyScope'),
			'IsCompensateInReverse' => srcRow.get('IsCompensateInReverse'),
			'Global_Key__c' => srcRow.get('Global_Key__c')
		};
	}
	Map<String, Object> sourceRow(WD_Diff_Item__c item) {
		String sourceId = item.Source_Id__c;
		if (item.Object_Api_Name__c == 'FulfillmentWorkspace') {
			return src.workspace;
		}
		if (item.Object_Api_Name__c == 'FulfillmentStepDefinitionGroup' && item.Change_Type__c == WD_Constants.CHANGE_UPDATE) {
			return WD_RecordUtil.rowById(src.groups.values(), sourceId);
		}
		List<Map<String, Object>> pool = src.steps;
		if (item.Kind__c == 'Swimlane') {
			pool = src.items;
		} else if (item.Kind__c == 'Scenario' || item.Kind__c == 'ScenarioRule') {
			pool = src.scenarios;
		} else if (item.Kind__c == 'Dependency') {
			pool = src.dependencies;
		}
		return WD_RecordUtil.rowById(pool, sourceId);
	}
	Object remapField(String field, Object value) {
		if (value == null) {
			return null;
		}
		if (field == 'AssignedToId') {
			return remapAssignee(String.valueOf(value));
		}
		if (field != null && field.endsWith('Id')) {
			String mapped = mapped(String.valueOf(value));
			return String.isBlank(mapped) ? value : mapped;
		}
		return value;
	}
	// A source Id that is neither a queue nor a user, or that the source cannot read, is kept as it is.
	String remapAssignee(String sourceId) {
		if (String.isBlank(sourceId)) {
			return null;
		}
		String hit = mapped(sourceId);
		if (String.isNotBlank(hit)) {
			return hit;
		}
		String found;
		if (sourceId.startsWith('00G')) {
			found = targetQueue(sourceId);
		} else if (sourceId.startsWith('005')) {
			found = targetUser(sourceId);
		}
		String out = String.isBlank(found) ? sourceId : found;
		WD_RecordUtil.putIds(idMap, sourceId, out);
		return out;
	}
	String targetQueue(String sourceId) {
		List<Map<String, Object>> rows = sourcePort.query(
			'SELECT DeveloperName FROM Group WHERE Id = ' + WD_RecordUtil.soqlQuote(sourceId) + ' LIMIT 1'
		);
		String devName = rows.isEmpty() ? null : WD_RecordUtil.strVal(rows[0], 'DeveloperName');
		if (String.isBlank(devName)) {
			return null;
		}
		List<Map<String, Object>> hits = targetPort.query(
			'SELECT Id FROM Group WHERE Type = \'Queue\' AND DeveloperName = ' + WD_RecordUtil.soqlQuote(devName) + ' LIMIT 1'
		);
		if (hits.isEmpty()) {
			throw new WD_Types.AppException(
				'Queue ' + devName + ' is not on the target. Create it for Fulfillment Step, then deploy again.'
			);
		}
		return WD_RecordUtil.strVal(hits[0], 'Id');
	}
	// Sandbox refreshes append .invalid to user emails, so both forms are matched.
	String targetUser(String sourceId) {
		List<Map<String, Object>> rows = sourcePort.query(
			'SELECT Name, Email FROM User WHERE Id = ' + WD_RecordUtil.soqlQuote(sourceId) + ' LIMIT 1'
		);
		String email = rows.isEmpty() ? null : WD_RecordUtil.strVal(rows[0], 'Email');
		if (String.isBlank(email)) {
			return null;
		}
		String base = email.removeEndIgnoreCase('.invalid');
		List<Map<String, Object>> hits = targetPort.query(
			'SELECT Id FROM User WHERE IsActive = true AND Email IN (' + WD_RecordUtil.soqlQuote(base) + ', ' +
				WD_RecordUtil.soqlQuote(base + '.invalid') + ') LIMIT 2'
		);
		if (hits.size() != 1) {
			throw new WD_Types.AppException(
				'Assigned user ' + WD_RecordUtil.strVal(rows[0], 'Name') + ' (' + base + ') ' +
					(hits.isEmpty() ? 'is not an active user' : 'matches more than one active user') +
					' on the target. Fix the user there, then deploy again.'
			);
		}
		return WD_RecordUtil.strVal(hits[0], 'Id');
	}
	String mapped(String sourceId) {
		return WD_RecordUtil.mappedId(idMap, sourceId);
	}
	String mappedStep(String sourceId, String relKey) {
		String hit = mapped(sourceId);
		if (String.isNotBlank(hit)) {
			return hit;
		}
		Map<String, Object> srcStep = src == null ? null : WD_RecordUtil.rowById(src.steps, sourceId);
		if (srcStep != null && tgtGraph != null) {
			String byKey = matchTgtStep(srcStep, true);
			if (String.isNotBlank(byKey)) {
				WD_RecordUtil.putIds(idMap, sourceId, byKey);
				return byKey;
			}
			String byName = matchTgtStep(srcStep, false);
			if (String.isNotBlank(byName)) {
				WD_RecordUtil.putIds(idMap, sourceId, byName);
				return byName;
			}
			if (String.isBlank(relKey)) {
				relKey = WD_RecordUtil.strVal(srcStep, 'Global_Key__c');
			}
		}
		String orgId = findByGlobalKey('FulfillmentStepDefinition', relKey);
		if (String.isNotBlank(orgId)) {
			WD_RecordUtil.putIds(idMap, sourceId, orgId);
		}
		return orgId;
	}
	String matchTgtStep(Map<String, Object> srcStep, Boolean byKey) {
		String gkey = WD_RecordUtil.globKey(WD_RecordUtil.strVal(srcStep, 'Global_Key__c'));
		String want = WD_RecordUtil.nameGroupKey(srcStep);
		Integer n = 0;
		String onlyId;
		if (byKey && String.isBlank(gkey)) {
			return null;
		}
		for (Map<String, Object> tStep : tgtGraph.steps) {
			Boolean hit = byKey
				? gkey == WD_RecordUtil.globKey(WD_RecordUtil.strVal(tStep, 'Global_Key__c'))
				: WD_RecordUtil.nameGroupKey(tStep) == want;
			if (hit) {
				n++;
				onlyId = WD_RecordUtil.strVal(tStep, 'Id');
			}
		}
		return n == 1 ? onlyId : null;
	}
	String findByGlobalKey(String objectApi, String key) {
		List<Map<String, Object>> rows = keyHolders(objectApi, key);
		return rows.size() == 1 ? WD_RecordUtil.strVal(rows[0], 'Id') : null;
	}
	List<Map<String, Object>> keyHolders(String objectApi, String key) {
		String gkey = WD_RecordUtil.globKey(key);
		if (String.isBlank(gkey) || !WD_KeyField.has(targetPort, objectApi)) {
			return new List<Map<String, Object>>();
		}
		return targetPort.query(
			'SELECT Id FROM ' +
			objectApi +
			' WHERE Global_Key__c = ' +
			WD_RecordUtil.soqlQuote(gkey) +
			' LIMIT 2'
		);
	}
	String findExistingByName(WD_Diff_Item__c item, Map<String, Object> srcRow) {
		String name = WD_RecordUtil.strVal(srcRow, 'Name');
		String lane = WD_RecordUtil.strVal(srcRow, '_group');
		String wantKey = WD_RecordUtil.strVal(srcRow, 'Global_Key__c');
		if (item.Kind__c == 'Step') {
			return oneReusableId(
				targetPort.query(
					'SELECT Id, Global_Key__c FROM FulfillmentStepDefinition WHERE Name = ' +
					WD_RecordUtil.soqlQuote(name) +
					' AND StepDefinitionGroup.Name = ' +
					WD_RecordUtil.soqlQuote(lane) +
					' LIMIT 2'
				),
				wantKey
			);
		}
		if (item.Kind__c == 'Scenario') {
			return oneReusableId(
				targetPort.query(
					'SELECT Id, Global_Key__c FROM ProductFulfillmentScenario WHERE ' +
					WD_RecordUtil.scenarioMatchClause(name, lane, srcRow) +
					' LIMIT 2'
				),
				wantKey
			);
		}
		if (item.Kind__c == 'Swimlane') {
			String wsId = mapped(WD_RecordUtil.strVal(src.workspace, 'Id'));
			if (String.isBlank(wsId)) {
				return null;
			}
			return oneReusableId(
				targetPort.query(
					'SELECT Id, Global_Key__c FROM FulfillmentWorkspaceItem WHERE FulfillmentWorkspaceId = ' +
					WD_RecordUtil.soqlQuote(wsId) +
					' AND FulfillmentStepDefinitionGroup.Name = ' +
					WD_RecordUtil.soqlQuote(lane) +
					' LIMIT 2'
				),
				wantKey
			);
		}
		return null;
	}
	static String oneReusableId(List<Map<String, Object>> rows, String wantKey) {
		if (rows == null || rows.size() != 1) {
			return null;
		}
		String have = WD_RecordUtil.globKey(WD_RecordUtil.strVal(rows[0], 'Global_Key__c'));
		String want = WD_RecordUtil.globKey(wantKey);
		if (String.isNotBlank(have) && String.isNotBlank(want) && have != want) {
			return null;
		}
		return WD_RecordUtil.strVal(rows[0], 'Id');
	}
	void stampKey(String objectApi, String recordId, String gkey) {
		if (String.isBlank(recordId) || String.isBlank(gkey) || !WD_KeyField.has(targetPort, objectApi)) {
			return;
		}
		for (Map<String, Object> other : keyHolders(objectApi, gkey)) {
			if (WD_RecordUtil.strVal(other, 'Id') != recordId) {
				return;
			}
		}
		targetPort.updateRecord(objectApi, recordId, new Map<String, Object>{ 'Global_Key__c' => gkey });
	}
	String remapClassification(Map<String, Object> srcRow) {
		String sourceId = WD_RecordUtil.strVal(srcRow, 'ProductClassificationId');
		if (String.isBlank(sourceId)) {
			return null;
		}
		String mappedClass = mapped(sourceId);
		if (String.isNotBlank(mappedClass)) {
			return mappedClass;
		}
		String code = WD_RecordUtil.strVal(srcRow, 'ProductClassification.Code');
		String name = WD_RecordUtil.strVal(srcRow, 'ProductClassification.Name');
		if (String.isBlank(code) && String.isBlank(name)) {
			List<Map<String, Object>> srcRows = sourcePort.query(
				'SELECT Id, Name, Code FROM ProductClassification WHERE Id = ' +
				WD_RecordUtil.soqlQuote(sourceId) +
				' LIMIT 1'
			);
			if (!srcRows.isEmpty()) {
				code = WD_RecordUtil.strVal(srcRows[0], 'Code');
				name = WD_RecordUtil.strVal(srcRows[0], 'Name');
			}
		}
		String existing = findByField('ProductClassification', 'Code', code);
		if (String.isBlank(existing)) {
			existing = byNameSameCode('ProductClassification', 'Code', name, code, 'Classification');
		}
		if (String.isNotBlank(existing)) {
			WD_RecordUtil.putIds(idMap, sourceId, existing);
			return existing;
		}
		if (String.isBlank(name) || String.isBlank(code)) {
			throw new WD_Types.AppException(
				'Cannot copy ProductClassification ' + sourceId + ' — Name and Code are required on the source.'
			);
		}
		String created = createCatalog(
			'ProductClassification',
			new Map<String, Object>{ 'Name' => name, 'Code' => code, 'Status' => 'Active' }
		);
		WD_RecordUtil.putIds(idMap, sourceId, created);
		return created;
	}
	String remapProduct(Map<String, Object> srcRow) {
		String sourceId = WD_RecordUtil.strVal(srcRow, 'ProductId');
		if (String.isBlank(sourceId)) {
			return null;
		}
		String mappedProduct = mapped(sourceId);
		if (String.isNotBlank(mappedProduct)) {
			return mappedProduct;
		}
		String productCode = WD_RecordUtil.strVal(srcRow, 'Product.ProductCode');
		String name = WD_RecordUtil.strVal(srcRow, 'Product.Name');
		if (String.isBlank(productCode) && String.isBlank(name)) {
			List<Map<String, Object>> srcRows = sourcePort.query(
				'SELECT Id, Name, ProductCode, IsActive FROM Product2 WHERE Id = ' +
				WD_RecordUtil.soqlQuote(sourceId) +
				' LIMIT 1'
			);
			if (!srcRows.isEmpty()) {
				productCode = WD_RecordUtil.strVal(srcRows[0], 'ProductCode');
				name = WD_RecordUtil.strVal(srcRows[0], 'Name');
			}
		}
		String existing = activeProductFor(productCode);
		if (String.isBlank(existing)) {
			existing = byNameSameCode('Product2', 'ProductCode', name, productCode, 'Product');
		}
		if (String.isNotBlank(existing)) {
			WD_RecordUtil.putIds(idMap, sourceId, existing);
			return existing;
		}
		if (String.isBlank(name)) {
			throw new WD_Types.AppException('Cannot copy Product2 ' + sourceId + ' — Name is missing on the source.');
		}
		Map<String, Object> payload = new Map<String, Object>{ 'Name' => name, 'IsActive' => true };
		if (String.isNotBlank(productCode)) {
			payload.put('ProductCode', productCode);
		}
		String created = createCatalog('Product2', payload);
		WD_RecordUtil.putIds(idMap, sourceId, created);
		return created;
	}
	// Orgs keep retired copies under the same ProductCode, so the active one wins, then the latest changed.
	static final String PRODUCT_ORDER = ' ORDER BY IsActive DESC, LastModifiedDate DESC';

	String activeProductFor(String productCode) {
		if (String.isBlank(productCode)) {
			return null;
		}
		List<Map<String, Object>> rows = targetPort.query(
			'SELECT Id FROM Product2 WHERE ProductCode = ' + WD_RecordUtil.soqlQuote(productCode) + PRODUCT_ORDER + ' LIMIT 1'
		);
		return rows.isEmpty() ? null : WD_RecordUtil.strVal(rows[0], 'Id');
	}

	/**
	 * @description Name lookup for a catalog record whose code is not on the target. A same-named record with another
	 * code is a different catalog item, so pointing at it would report an update that changes nothing.
	 */
	String byNameSameCode(String objectApi, String codeField, String name, String code, String label) {
		if (String.isBlank(name)) {
			return null;
		}
		List<Map<String, Object>> rows = targetPort.query(
			'SELECT Id, ' + codeField + ' FROM ' + objectApi + ' WHERE Name = ' + WD_RecordUtil.soqlQuote(name) +
			(objectApi == 'Product2' ? PRODUCT_ORDER : '') + ' LIMIT 1'
		);
		if (rows.isEmpty()) {
			return null;
		}
		String found = WD_RecordUtil.strVal(rows[0], codeField);
		if (String.isNotBlank(code) && String.isNotBlank(found) && !found.equalsIgnoreCase(code)) {
			throw new WD_Types.AppException(
				label + ' ' + name + ' (' + code + ') is not on the target; the target has ' + name + ' (' + found +
				') under that name. Fix the catalog, then Compare again.'
			);
		}
		return WD_RecordUtil.strVal(rows[0], 'Id');
	}
	String findByField(String objectApi, String field, String value) {
		if (String.isBlank(value)) {
			return null;
		}
		List<Map<String, Object>> rows = targetPort.query(
			'SELECT Id FROM ' +
			objectApi +
			' WHERE ' +
			field +
			' = ' +
			WD_RecordUtil.soqlQuote(value) +
			' LIMIT 1'
		);
		return rows.isEmpty() ? null : WD_RecordUtil.strVal(rows[0], 'Id');
	}
	String createCatalog(String objectApi, Map<String, Object> payload) {
		try {
			return targetPort.createRecord(objectApi, payload);
		} catch (Exception ex) {
			String dupId = duplicateId(ex.getMessage());
			if (String.isNotBlank(dupId)) {
				return dupId;
			}
			throw new WD_Types.AppException('Could not copy ' + objectApi + ' to the target: ' + ex.getMessage());
		}
	}
	String remapIntegration(Map<String, Object> srcRow) {
		String sourceId = WD_RecordUtil.strVal(srcRow, 'IntegrationDefinitionNameId');
		if (String.isBlank(sourceId)) {
			return null;
		}
		String mappedDef = mapped(sourceId);
		if (String.isNotBlank(mappedDef)) {
			return mappedDef;
		}
		String devName = WD_RecordUtil.strVal(srcRow, 'IntegrationDefinitionName.DeveloperName');
		if (String.isBlank(devName)) {
			List<Map<String, Object>> srcRows = sourcePort.query(
				'SELECT Id, DeveloperName FROM IntegrationProviderDef WHERE Id = ' +
				WD_RecordUtil.soqlQuote(sourceId) +
				' LIMIT 1'
			);
			if (!srcRows.isEmpty()) {
				devName = WD_RecordUtil.strVal(srcRows[0], 'DeveloperName');
			}
		}
		if (String.isBlank(devName)) {
			return null;
		}
		List<Map<String, Object>> tgtRows = targetPort.query(
			'SELECT Id FROM IntegrationProviderDef WHERE DeveloperName = ' +
			WD_RecordUtil.soqlQuote(devName) +
			' LIMIT 1'
		);
		if (tgtRows.isEmpty()) {
			return null;
		}
		String tgtId = WD_RecordUtil.strVal(tgtRows[0], 'Id');
		WD_RecordUtil.putIds(idMap, sourceId, tgtId);
		return tgtId;
	}
	@TestVisible
	static String duplicateId(String message) {
		if (String.isBlank(message)) {
			return null;
		}
		Matcher found = Pattern.compile('(?i)duplicates value on record with id:\\s*([0-9A-Za-z]{15,18})')
			.matcher(message);
		return found.find() ? found.group(1) : null;
	}
	static void logError(String message, Id recordId, Exception ex) {
		try {
			BellLogger.error('WD_WorkspaceApply', message, recordId, ex);
		} catch (Exception ignore) {
			// Logging must never fail the deploy.
		}
	}
	void putGraphIds(Map<String, Object> sRow, Map<String, Object> tRow) {
		if (sRow != null && tRow != null) {
			WD_RecordUtil.putIds(idMap, WD_RecordUtil.strVal(sRow, 'Id'), WD_RecordUtil.strVal(tRow, 'Id'));
		}
	}
	void putList(List<Map<String, Object>> sRows, List<Map<String, Object>> tRows) {
		Map<String, Map<String, Object>> tgtByKey = WD_KeyField.indexUnique(tRows);
		Map<String, Map<String, Object>> tgtByName = new Map<String, Map<String, Object>>();
		if (tRows != null) {
			for (Map<String, Object> tRow : tRows) {
				tgtByName.put(WD_RecordUtil.scenarioIdentityKey(tRow), tRow);
				tgtByName.put(WD_RecordUtil.nameGroupKey(tRow), tRow);
			}
		}
		if (sRows == null) {
			return;
		}
		for (Map<String, Object> sRow : sRows) {
			Map<String, Object> tRow = tgtByKey.get(WD_RecordUtil.globKey(WD_RecordUtil.strVal(sRow, 'Global_Key__c')));
			if (tRow == null) {
				tRow = tgtByName.get(WD_RecordUtil.scenarioIdentityKey(sRow));
			}
			if (tRow == null) {
				tRow = tgtByName.get(WD_RecordUtil.nameGroupKey(sRow));
			}
			putGraphIds(sRow, tRow);
		}
	}
	Boolean sameKeyOrName(Map<String, Object> left, Map<String, Object> right) {
		String gLeft = WD_RecordUtil.globKey(WD_RecordUtil.strVal(left, 'Global_Key__c'));
		String gRight = WD_RecordUtil.globKey(WD_RecordUtil.strVal(right, 'Global_Key__c'));
		if (String.isNotBlank(gLeft) && String.isNotBlank(gRight)) {
			return gLeft == gRight;
		}
		return WD_RecordUtil.normKey(WD_RecordUtil.strVal(left, 'Name')) == WD_RecordUtil.normKey(WD_RecordUtil.strVal(right, 'Name'));
	}
	public static List<WD_Diff_Item__c> ordered(List<WD_Diff_Item__c> rows) {
		List<WD_Diff_Item__c> copy = new List<WD_Diff_Item__c>(rows);
		copy.sort(new KindOrder());
		return copy;
	}
	static void addParent(List<WD_Diff_Item__c> out, Set<Id> seen, WD_Diff_Item__c row) {
		if (row == null || seen.contains(row.Id)) {
			return;
		}
		seen.add(row.Id);
		out.add(row);
	}
	static void addParents(List<WD_Diff_Item__c> out, Set<Id> seen, List<WD_Diff_Item__c> rows) {
		if (rows == null) {
			return;
		}
		for (WD_Diff_Item__c row : rows) {
			addParent(out, seen, row);
		}
	}
	static List<String> splitFields(String csv) {
		List<String> out = new List<String>();
		if (String.isBlank(csv)) {
			return out;
		}
		for (String part : csv.split(',')) {
			String trimmed = part.trim();
			if (String.isNotBlank(trimmed)) {
				out.add(trimmed);
			}
		}
		return out;
	}
	@TestVisible
	static void mark(WD_Diff_Item__c item, String status, String message) {
		item.Deploy_Status__c = status;
		String text = message == null ? '' : message;
		if (!rekeyed.isEmpty()) {
			text += (String.isBlank(text) ? '' : ' · ') + String.join(rekeyed, '; ');
			rekeyed.clear();
		}
		item.Deploy_Message__c = text;
	}
	class KindOrder implements Comparator<WD_Diff_Item__c> {
		public Integer compare(WD_Diff_Item__c left, WD_Diff_Item__c right) {
			Integer a = rank(left);
			Integer b = rank(right);
			if (a != b) {
				return a > b ? 1 : -1;
			}
			Decimal x = sortOf(left);
			Decimal y = sortOf(right);
			if (x == y) {
				return 0;
			}
			return x > y ? 1 : -1;
		}
		Decimal sortOf(WD_Diff_Item__c row) {
			Object v = row.getPopulatedFieldsAsMap().get('Sort_Order__c');
			return v == null ? 0 : (Decimal) v;
		}
		Integer rank(WD_Diff_Item__c row) {
			String k = row.Kind__c;
			if (k == 'Workspace') {
				return 0;
			}
			if (k == 'Swimlane') {
				return 1;
			}
			if (k == 'Scenario') {
				return 2;
			}
			if (k == 'ScenarioRule') {
				return 3;
			}
			if (k == 'Step') {
				return row.Change_Type__c == WD_Constants.CHANGE_CREATE ? 4 : 5;
			}
			if (k == 'ExecutionRule' || k == 'ResumeRule') {
				return 6;
			}
			return k == 'Dependency' ? 7 : 8;
		}
	}
}
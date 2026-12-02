/**
 * Async compare and deploy for Workspace Deployer.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 * @description Queueable with callouts so large ConditionData stays off the LWC thread.
 */
public with sharing class WD_JobQueueable implements Queueable, Database.AllowsCallouts {
	final Id sessionId;
	final Boolean deployRun;
	Set<Id> appliedBefore;

	/**
	 * @description Compare job for one session.
	 * @param sessionId WD_Deploy_Session__c Id
	 */
	public WD_JobQueueable(Id sessionId) {
		this(sessionId, false);
	}

	/**
	 * @description Compare or deploy job for one session.
	 * @param sessionId WD_Deploy_Session__c Id
	 * @param deployRun True to apply selected diffs
	 */
	public WD_JobQueueable(Id sessionId, Boolean deployRun) {
		this(sessionId, deployRun, null);
	}

	/**
	 * @description Next deploy batch of the same run.
	 * @param sessionId WD_Deploy_Session__c Id
	 * @param deployRun True to apply selected diffs
	 * @param appliedBefore Rows a previous deploy in this session already applied; null on the first batch
	 */
	public WD_JobQueueable(Id sessionId, Boolean deployRun, Set<Id> appliedBefore) {
		this.sessionId = sessionId;
		this.deployRun = deployRun;
		this.appliedBefore = appliedBefore;
	}

	/**
	 * @description Extracts both orgs and writes WD_Diff_Item__c rows.
	 * @param context Queueable context
	 */
	public void execute(QueueableContext context) {
		if (deployRun) {
			runDeploy();
			return;
		}
		WD_RecordUtil.assertRead(WD_Deploy_Session__c.SObjectType);
		WD_RecordUtil.assertUpdate(WD_Deploy_Session__c.SObjectType);
		WD_Deploy_Session__c session = [
			SELECT Id, Source_Connection__c, Target_Connection__c, Workspace_Name__c, Status__c
			FROM WD_Deploy_Session__c
			WHERE Id = :sessionId
			LIMIT 1
		];
		BellLogger.setScenario('Workspace Deployer');
		try {
			runCompare(session);
		} catch (Exception ex) {
			session.Status__c = WD_Constants.SESSION_ERROR;
			session.Error_Message__c = WD_RecordUtil.redactTokens(ex.getMessage());
			update session;
			try {
				BellLogger.error(
					'WD_JobQueueable',
					'Compare failed for ' + session.Workspace_Name__c + ': ' + WD_RecordUtil.redactTokens(ex.getMessage()),
					session.Id,
					ex
				);
			} catch (Exception ignore) {
				// Logging must never fail compare.
			}
		} finally {
			try {
				BellLogger.save();
			} catch (Exception ignore) {
				// Logging must never fail compare.
			}
		}
	}

	void runCompare(WD_Deploy_Session__c session) {
		Timer timer = new Timer();
		WD_OrgPort sourcePort = WD_HostApi.sourcePortFor(session.Source_Connection__c);
		WD_OrgPort targetPort = WD_OrgGateway.portFor(session.Target_Connection__c);
		WD_GraphExtractor.Graph src = WD_GraphExtractor.extract(sourcePort, session.Workspace_Name__c);
		timer.lap('source read');
		WD_GraphExtractor.Graph tgt = WD_GraphExtractor.extractOptional(targetPort, session.Workspace_Name__c);
		String unseen = WD_GraphExtractor.hostBlindNote(sourcePort, targetPort);
		WD_GraphExtractor.loadCatalogCodes(targetPort, src, tgt);
		timer.lap('target read');
		WD_BreCompiler.markStaleLightning(targetPort, tgt.scenarios);
		timer.lap('scenario rule check');
		WD_BreCompiler.markStaleStepLightning(targetPort, tgt.steps);
		timer.lap('step rule check');
		WD_ContextCheck.Result context = WD_ContextCheck.run(sourcePort, targetPort, src);
		timer.lap('context tags');
		List<String> skipped = new List<String>(WD_BreCompiler.ruleChecksSkipped);
		if (String.isNotBlank(context.skipped)) {
			skipped.add(context.skipped);
		}
		WD_RecordUtil.assertDelete(WD_Diff_Item__c.SObjectType);
		delete [SELECT Id FROM WD_Diff_Item__c WHERE Session__c = :session.Id];
		List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt, context.notes);
		WD_RecordUtil.assertCreate(WD_Diff_Item__c.SObjectType);
		if (!rows.isEmpty()) {
			insert rows;
		}
		Integer creates = 0;
		Integer updates = 0;
		Integer extras = 0;
		Integer orders = 0;
		Integer contexts = 0;
		Integer catalogs = 0;
		for (WD_Diff_Item__c row : rows) {
			if (row.Change_Type__c == WD_Constants.CHANGE_CREATE) {
				creates++;
			} else if (row.Change_Type__c == WD_Constants.CHANGE_UPDATE) {
				updates++;
			} else if (row.Change_Type__c == WD_Constants.CHANGE_ORDER) {
				orders++;
			} else if (row.Change_Type__c == WD_Constants.CHANGE_CONTEXT && (row.Notes__c + '').startsWith(WD_DiffEngine.CATALOG_NOTE)) {
				catalogs++;
			} else if (row.Change_Type__c == WD_Constants.CHANGE_CONTEXT) {
				contexts++;
			} else {
				extras++;
			}
		}
		session.Create_Count__c = creates;
		session.Update_Count__c = updates;
		session.Skip_Count__c = extras;
		session.Error_Count__c = 0;
		session.Status__c = WD_Constants.SESSION_READY;
		session.Error_Message__c = '';
		session.Unlink_Run__c = false;
		session.Source_Workspace_Id__c = src.workspace == null ? null : WD_RecordUtil.strVal(src.workspace, 'Id');
		session.Target_Workspace_Id__c = tgt.workspace == null ? null : WD_RecordUtil.strVal(tgt.workspace, 'Id');
		String mapJson = jsonFor(src, tgt, rows);
		session.Workspace_Map_Json__c = mapJson != null && mapJson.length() > 131000 ? mapJson.substring(0, 131000) : mapJson;
		session.Result_Summary__c =
			creates +
			' missing, ' +
			updates +
			' field diffs, ' +
			extras +
			' target-only' +
			(orders > 0 ? ', ' + orders + ' swimlane(s) in a different step order' : '') +
			(contexts > 0 ? ', ' + contexts + ' rule(s) read context tags the target does not hydrate' : '') +
			(catalogs > 0 ? ', ' + catalogs + ' scenario(s) use a product or classification the target does not have' : '') +
			(tgt.workspace == null ? '. Workspace is new on the target — confirm the component list before deploy.' : '') +
			(skipped.isEmpty() ? '' : '. Not checked: ' + String.join(skipped, '; ')) +
			unseen +
			'. ' + timer.summary(Limits.getCallouts());
		update session;
	}

	class Timer {
		final Long started;
		Long last;
		final List<String> laps = new List<String>();
		Timer() {
			started = System.currentTimeMillis();
			last = started;
		}
		void lap(String phase) {
			Long now = System.currentTimeMillis();
			laps.add(phase + ' ' + seconds(now - last));
			last = now;
		}
		String summary(Integer callouts) {
			return 'Took ' + seconds(System.currentTimeMillis() - started) + ' (' + String.join(laps, ', ') + '; ' + callouts + ' callouts)';
		}
		String seconds(Long millis) {
			return (Decimal.valueOf(millis) / 1000).setScale(1) + 's';
		}
	}


	static final String DEPLOY_CLS = 'WD_JobQueueable';
	/**
	 * @description Mixed-graph rows per Queueable. Bind-only ScenarioRules run in one Bulk job.
	 */
	@TestVisible
	static Integer batchSize = 6;
	/** @description Bind-only rows per Queueable; each Lightning createRules costs 2-3 callouts. */
	static final Integer BIND_BATCH = 40;

	/**
	 * @description Applies one batch, then enqueues the next when rows remain.
	 */
	void runDeploy() {
		WD_RecordUtil.assertRead(WD_Deploy_Session__c.SObjectType);
		WD_RecordUtil.assertUpdate(WD_Deploy_Session__c.SObjectType);
		WD_Deploy_Session__c session = [
			SELECT Id, Source_Connection__c, Target_Connection__c, Workspace_Name__c, Status__c,
				Create_Count__c, Update_Count__c, Skip_Count__c, Error_Count__c, Selected_Count__c,
				Result_Summary__c, Error_Message__c, Async_Job_Id__c, Unlink_Run__c
			FROM WD_Deploy_Session__c
			WHERE Id = :sessionId
			LIMIT 1
		];
		BellLogger.setScenario('Workspace Deployer');
		if (session.Status__c == WD_Constants.SESSION_ERROR || session.Status__c == WD_Constants.SESSION_DONE) {
			return;
		}
		try {
			runBatch(session);
		} catch (Exception ex) {
			session.Status__c = WD_Constants.SESSION_ERROR;
			session.Error_Message__c = WD_RecordUtil.redactTokens(ex.getMessage());
			update session;
			logError('Deploy failed for ' + session.Workspace_Name__c + ': ' + WD_RecordUtil.redactTokens(ex.getMessage()), session.Id, ex);
		} finally {
			saveLog();
		}
	}

	void runBatch(WD_Deploy_Session__c session) {
		WD_RecordUtil.assertRead(WD_Diff_Item__c.SObjectType);
		WD_RecordUtil.assertUpdate(WD_Diff_Item__c.SObjectType);
		List<WD_Diff_Item__c> allRows = [
			SELECT
				Id, Item_Key__c, Object_Api_Name__c, Kind__c, Swimlane__c, Record_Name__c,
				Change_Type__c, Global_Key__c, Source_Id__c, Target_Id__c, Differing_Fields__c,
				Notes__c, Selected__c, Sort_Order__c, Deploy_Status__c, Deploy_Message__c
			FROM WD_Diff_Item__c
			WHERE Session__c = :session.Id
			ORDER BY Sort_Order__c
		];
		if (session.Unlink_Run__c != true && appliedBefore == null) {
			appliedBefore = appliedIds(allRows);
		}
		List<WD_Diff_Item__c> moving = runRows(allRows, session.Unlink_Run__c == true, appliedBefore);
		List<WD_Diff_Item__c> pending = new List<WD_Diff_Item__c>();
		for (WD_Diff_Item__c row : moving) {
			if (!alreadyApplied(row)) {
				pending.add(row);
			}
		}
		if (pending.isEmpty()) {
			clearSuccessfulTicks(allRows);
			stampCounts(session, moving, moving.size());
			session.Status__c =
				session.Error_Count__c != null && session.Error_Count__c > 0
					? WD_Constants.SESSION_ERROR
					: WD_Constants.SESSION_DONE;
			if (session.Status__c == WD_Constants.SESSION_DONE) {
				session.Error_Message__c = '';
			}
			update session;
			logFinish(session);
			return;
		}
		// Rules left pending by the last batch go first and alone: their Lightning callouts cannot follow a write.
		List<WD_Diff_Item__c> rulePass = new List<WD_Diff_Item__c>();
		for (WD_Diff_Item__c row : pending) {
			if (WD_WorkspaceApply.rulePending(row) && rulePass.size() < BIND_BATCH) {
				rulePass.add(row);
			}
		}
		List<WD_Diff_Item__c> slice = new List<WD_Diff_Item__c>();
		Integer take;
		if (!rulePass.isEmpty()) {
			slice = rulePass;
			take = rulePass.size();
		} else {
			Integer cap = batchSize;
			if (session.Unlink_Run__c != true && WD_RecordUtil.isBindOnly(pending)) {
				cap = Math.min(BIND_BATCH, pending.size());
			}
			take = Math.min(cap, pending.size());
			for (Integer i = 0; i < take; i++) {
				slice.add(pending[i]);
			}
		}
		if (session.Unlink_Run__c == true) {
			WD_WorkspaceApply.unlink(session, slice);
		} else if (!rulePass.isEmpty()) {
			WD_WorkspaceApply.finishRules(session, slice);
		} else {
			WD_WorkspaceApply.apply(session, slice);
		}
		update slice;
		Map<Id, WD_Diff_Item__c> byId = new Map<Id, WD_Diff_Item__c>(allRows);
		for (WD_Diff_Item__c row : slice) {
			byId.put(row.Id, row);
		}
		Boolean more = pending.size() > take;
		for (WD_Diff_Item__c row : slice) {
			if (!alreadyApplied(row)) {
				more = true;
				break;
			}
		}
		if (!more) {
			clearSuccessfulTicks(byId.values());
		}
		List<WD_Diff_Item__c> thisRun = new List<WD_Diff_Item__c>();
		for (WD_Diff_Item__c row : moving) {
			thisRun.add(byId.get(row.Id));
		}
		stampCounts(session, thisRun, moving.size());
		if (more) {
			session.Status__c = WD_Constants.SESSION_DEPLOYING;
			session.Async_Job_Id__c = System.enqueueJob(new WD_JobQueueable(session.Id, true, appliedBefore));
			session.Result_Summary__c =
				(session.Result_Summary__c == null ? '' : session.Result_Summary__c + ' · ') +
				'next batch queued';
			update session;
			try {
				BellLogger.info(
					DEPLOY_CLS,
					session.Workspace_Name__c +
					' deploy batch: ' +
					session.Result_Summary__c,
					session.Id
				);
			} catch (Exception ignore) {
				// Logging must never fail the deploy.
			}
			return;
		}
		session.Status__c =
			session.Error_Count__c != null && session.Error_Count__c > 0
				? WD_Constants.SESSION_ERROR
				: WD_Constants.SESSION_DONE;
		if (session.Status__c == WD_Constants.SESSION_DONE) {
			session.Error_Message__c = '';
		}
		update session;
		logFinish(session);
	}

	void logFinish(WD_Deploy_Session__c session) {
		if (session.Status__c == WD_Constants.SESSION_ERROR) {
			logError(
				session.Workspace_Name__c + ' deploy: ' + session.Result_Summary__c + ' | ' + session.Error_Message__c,
				session.Id,
				null
			);
			return;
		}
		try {
			BellLogger.info(DEPLOY_CLS, session.Workspace_Name__c + ' deploy: ' + session.Result_Summary__c, session.Id);
		} catch (Exception ignore) {
			// Logging must never fail the deploy.
		}
	}

	/**
	 * @description Rows one deploy or unlink run moves, in apply order. The spinner total and every batch use this list.
	 * @param allRows Session rows
	 * @param unlink True for an unlink run
	 * @param appliedBefore Rows a previous deploy in this session already applied
	 * @return Rows of this run
	 */
	public static List<WD_Diff_Item__c> runRows(List<WD_Diff_Item__c> allRows, Boolean unlink, Set<Id> appliedBefore) {
		Set<Id> selectedIds = new Set<Id>();
		List<WD_Diff_Item__c> extras = new List<WD_Diff_Item__c>();
		for (WD_Diff_Item__c row : allRows) {
			if (row.Selected__c) {
				selectedIds.add(row.Id);
				if (row.Change_Type__c == WD_Constants.CHANGE_EXTRA) {
					extras.add(row);
				}
			}
		}
		if (unlink == true) {
			return extras;
		}
		return withoutEarlierParents(
			WD_WorkspaceApply.ordered(WD_WorkspaceApply.expand(allRows, selectedIds)),
			selectedIds,
			appliedBefore == null ? appliedIds(allRows) : appliedBefore
		);
	}

	/**
	 * @description Stamps this run's outcome counts and "N of M applied" on the session.
	 * @param session Deploy session
	 * @param rows Rows of this run
	 * @param selected Row count of this run
	 */
	public static void stampCounts(WD_Deploy_Session__c session, List<WD_Diff_Item__c> rows, Integer selected) {
		Integer created = 0;
		Integer updated = 0;
		Integer skipped = 0;
		Integer errored = 0;
		Integer waiting = 0;
		for (WD_Diff_Item__c row : rows) {
			if (WD_WorkspaceApply.rulePending(row)) {
				waiting++;
			} else if (row.Deploy_Status__c == 'Created') {
				created++;
			} else if (row.Deploy_Status__c == 'Updated') {
				updated++;
			} else if (row.Deploy_Status__c == 'Skipped') {
				skipped++;
			} else if (row.Deploy_Status__c == 'Error') {
				errored++;
			}
		}
		Integer applied = created + updated + skipped + errored;
		session.Create_Count__c = created;
		session.Update_Count__c = updated;
		session.Skip_Count__c = skipped;
		session.Error_Count__c = errored;
		session.Selected_Count__c = selected;
		session.Result_Summary__c =
			'CREATE ' +
			created +
			', UPDATE ' +
			updated +
			', SKIP ' +
			skipped +
			', ERROR ' +
			errored +
			' · ' +
			applied +
			' of ' +
			selected +
			' applied' +
			(waiting > 0 ? ' · ' + waiting + ' waiting for Lightning rules' : '');
	}

	/**
	 * @description Rows that already carry a deploy outcome.
	 * @param rows Session rows
	 * @return Their Ids
	 */
	public static Set<Id> appliedIds(List<WD_Diff_Item__c> rows) {
		Set<Id> out = new Set<Id>();
		for (WD_Diff_Item__c row : rows) {
			if (alreadyApplied(row)) {
				out.add(row.Id);
			}
		}
		return out;
	}

	/**
	 * @description Drops parent rows expand() pulled in that an earlier deploy in this session already applied.
	 * @param moving Expanded rows
	 * @param selectedIds Ticked rows
	 * @param appliedBefore Rows applied before this deploy run
	 * @return Rows that belong to this run
	 */
	public static List<WD_Diff_Item__c> withoutEarlierParents(
		List<WD_Diff_Item__c> moving,
		Set<Id> selectedIds,
		Set<Id> appliedBefore
	) {
		List<WD_Diff_Item__c> out = new List<WD_Diff_Item__c>();
		for (WD_Diff_Item__c row : moving) {
			if (selectedIds.contains(row.Id) || !appliedBefore.contains(row.Id)) {
				out.add(row);
			}
		}
		return out;
	}

	static Boolean alreadyApplied(WD_Diff_Item__c row) {
		return row.Deploy_Status__c == 'Created' ||
			row.Deploy_Status__c == 'Updated' ||
			row.Deploy_Status__c == 'Skipped' ||
			row.Deploy_Status__c == 'Error';
	}

	@TestVisible
	static void clearSuccessfulTicks(List<WD_Diff_Item__c> rows) {
		List<WD_Diff_Item__c> updates = new List<WD_Diff_Item__c>();
		for (WD_Diff_Item__c row : rows) {
			if (row.Selected__c != true || row.Deploy_Status__c == 'Error' || !alreadyApplied(row)) {
				continue;
			}
			row.Selected__c = false;
			updates.add(row);
		}
		if (!updates.isEmpty()) {
			update updates;
		}
	}

	static void logError(String message, Id recordId, Exception ex) {
		try {
			BellLogger.error(DEPLOY_CLS, message, recordId, ex);
		} catch (Exception ignore) {
			// Logging must never fail the deploy.
		}
	}

	static void saveLog() {
		try {
			BellLogger.save();
		} catch (Exception ignore) {
			// Logging must never fail the deploy.
		}
	}


	/**
	 * @description JSON lanes for the LWC drawing.
	 * @param src Source graph
	 * @param tgt Target graph
	 * @param diffs Compare rows
	 * @return JSON object string
	 */
	public static String jsonFor(
		WD_GraphExtractor.Graph src,
		WD_GraphExtractor.Graph tgt,
		List<WD_Diff_Item__c> diffs
	) {
		MapBuild build = new MapBuild();
		build.src = src;
		build.tgt = tgt;
		build.byKey = indexDiffs(diffs);
		List<Object> lanes = new List<Object>();
		Set<String> seenLanes = new Set<String>();
		List<Map<String, Object>> srcItems = src.items == null ? new List<Map<String, Object>>() : src.items;
		for (Map<String, Object> item : srcItems) {
			String lane = WD_RecordUtil.strVal(item, '_group');
			if (String.isBlank(lane) || !seenLanes.add(lane)) {
				continue;
			}
			lanes.add(laneMap(item, build, false));
		}
		if (tgt.items != null) {
			for (Map<String, Object> item : tgt.items) {
				String lane = WD_RecordUtil.strVal(item, '_group');
				if (String.isBlank(lane) || !seenLanes.add(lane)) {
					continue;
				}
				lanes.add(laneMap(item, build, true));
			}
		}
		return JSON.serialize(new Map<String, Object>{ 'lanes' => lanes });
	}

	static Map<String, List<WD_Diff_Item__c>> indexDiffs(List<WD_Diff_Item__c> diffs) {
		Map<String, List<WD_Diff_Item__c>> byKey = new Map<String, List<WD_Diff_Item__c>>();
		if (diffs == null) {
			return byKey;
		}
		for (WD_Diff_Item__c row : diffs) {
			String key = WD_RecordUtil.normKey(row.Kind__c) + '|' + WD_RecordUtil.normKey(row.Swimlane__c) + '|' + WD_RecordUtil.normKey(row.Record_Name__c);
			if (!byKey.containsKey(key)) {
				byKey.put(key, new List<WD_Diff_Item__c>());
			}
			byKey.get(key).add(row);
		}
		return byKey;
	}

	static Map<String, Object> laneMap(Map<String, Object> item, MapBuild build, Boolean extraLane) {
		String lane = WD_RecordUtil.strVal(item, '_group');
		WD_Diff_Item__c laneDiff = firstDiff(build.byKey, diffKey('swimlane', lane, lane));
		String laneChange = extraLane ? 'EXTRA' : changeOf(laneDiff);
		List<Object> nodes = new List<Object>();
		for (Map<String, Object> step : orderedSteps(build.src.steps, build.src.dependencies, lane)) {
			nodes.add(
				withTarget(
					stepNode(step, build, false),
					idOn(build.tgt.steps, lane, WD_RecordUtil.strVal(step, 'Name'))
				)
			);
		}
		addExtraSteps(nodes, build, lane);
		for (Map<String, Object> sc : scenariosFor(build.src.scenarios, lane)) {
			nodes.add(
				withTarget(
					scenarioNode(sc, build, false),
					idOn(build.tgt.scenarios, lane, WD_RecordUtil.strVal(sc, 'Name'))
				)
			);
		}
		addExtraScenarios(nodes, build, lane);
		return new Map<String, Object>{
			'name' => lane,
			'order' => item.get('ShowOrder'),
			'change' => laneChange,
			'nodes' => nodes
		};
	}

	static void addExtraSteps(List<Object> nodes, MapBuild build, String lane) {
		if (build.tgt.steps == null) {
			return;
		}
		Set<String> srcNames = srcStepNames(build.src.steps, lane);
		for (Map<String, Object> step : build.tgt.steps) {
			if (WD_RecordUtil.normKey(WD_RecordUtil.strVal(step, '_group')) != WD_RecordUtil.normKey(lane)) {
				continue;
			}
			if (srcNames.contains(WD_RecordUtil.normKey(WD_RecordUtil.strVal(step, 'Name')))) {
				continue;
			}
			nodes.add(stepNode(step, build, true));
		}
	}

	static void addExtraScenarios(List<Object> nodes, MapBuild build, String lane) {
		if (build.tgt.scenarios == null) {
			return;
		}
		Set<String> srcSc = srcStepNames(build.src.scenarios, lane);
		for (Map<String, Object> sc : build.tgt.scenarios) {
			if (WD_RecordUtil.normKey(WD_RecordUtil.strVal(sc, '_group')) != WD_RecordUtil.normKey(lane)) {
				continue;
			}
			if (srcSc.contains(WD_RecordUtil.normKey(WD_RecordUtil.strVal(sc, 'Name')))) {
				continue;
			}
			nodes.add(scenarioNode(sc, build, true));
		}
	}

	static Map<String, Object> stepNode(Map<String, Object> step, MapBuild build, Boolean extra) {
		String name = WD_RecordUtil.strVal(step, 'Name');
		String lane = WD_RecordUtil.strVal(step, '_group');
		List<Object> details = new List<Object>();
		String change = extra ? 'EXTRA' : 'MATCH';
		addDetail(details, firstDiff(build.byKey, diffKey('step', lane, name)));
		addDetail(details, firstDiff(build.byKey, diffKey('executionrule', lane, name)));
		addDetail(details, firstDiff(build.byKey, diffKey('resumerule', lane, name)));
		addDetail(details, firstDiff(build.byKey, diffKey('context', lane, name)));
		if (!details.isEmpty() && change == 'MATCH') {
			change = (String) ((Map<String, Object>) details[0]).get('change');
		}
		return new Map<String, Object>{
			'kind' => 'Step',
			'name' => name,
			'change' => change,
			'objectApi' => 'FulfillmentStepDefinition',
			'sourceId' => extra ? null : WD_RecordUtil.strVal(step, 'Id'),
			'targetId' => extra ? WD_RecordUtil.strVal(step, 'Id') : matchedId(build.byKey, diffKey('step', lane, name)),
			'details' => details
		};
	}

	static Map<String, Object> scenarioNode(Map<String, Object> sc, MapBuild build, Boolean extra) {
		String name = WD_RecordUtil.strVal(sc, 'Name');
		String lane = WD_RecordUtil.strVal(sc, '_group');
		List<Object> details = new List<Object>();
		String change = extra ? 'EXTRA' : 'MATCH';
		addDetail(details, firstDiff(build.byKey, diffKey('scenario', lane, name)));
		addDetail(details, firstDiff(build.byKey, diffKey('scenariorule', lane, name)));
		addDetail(details, firstDiff(build.byKey, diffKey('context', lane, name)));
		if (!details.isEmpty() && change == 'MATCH') {
			change = (String) ((Map<String, Object>) details[0]).get('change');
		}
		return new Map<String, Object>{
			'kind' => 'Scenario',
			'name' => name,
			'change' => change,
			'objectApi' => 'ProductFulfillmentScenario',
			'sourceId' => extra ? null : WD_RecordUtil.strVal(sc, 'Id'),
			'targetId' => extra ? WD_RecordUtil.strVal(sc, 'Id') : matchedId(build.byKey, diffKey('scenario', lane, name)),
			'details' => details
		};
	}

	static void addDetail(List<Object> details, WD_Diff_Item__c row) {
		if (row == null) {
			return;
		}
		details.add(
			new Map<String, Object>{
				'change' => row.Change_Type__c,
				'kind' => row.Kind__c,
				'fields' => row.Differing_Fields__c,
				'note' => row.Notes__c
			}
		);
	}

	static Map<String, Object> withTarget(Map<String, Object> node, String targetId) {
		if (node != null && String.isBlank((String) node.get('targetId')) && String.isNotBlank(targetId)) {
			node.put('targetId', targetId);
		}
		return node;
	}

	static String idOn(List<Map<String, Object>> rows, String lane, String name) {
		if (rows == null) {
			return null;
		}
		String wantLane = WD_RecordUtil.normKey(lane);
		String wantName = WD_RecordUtil.normKey(name);
		for (Map<String, Object> row : rows) {
			if (
				WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, '_group')) == wantLane &&
				WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, 'Name')) == wantName
			) {
				return WD_RecordUtil.strVal(row, 'Id');
			}
		}
		return null;
	}

	static String matchedId(Map<String, List<WD_Diff_Item__c>> byKey, String key) {
		WD_Diff_Item__c diff = firstDiff(byKey, key);
		return diff == null ? null : diff.Target_Id__c;
	}

	static String changeOf(WD_Diff_Item__c row) {
		return row == null ? 'MATCH' : row.Change_Type__c;
	}

	static String diffKey(String kind, String lane, String name) {
		return kind + '|' + WD_RecordUtil.normKey(lane) + '|' + WD_RecordUtil.normKey(name);
	}

	static WD_Diff_Item__c firstDiff(Map<String, List<WD_Diff_Item__c>> byKey, String key) {
		List<WD_Diff_Item__c> rows = byKey.get(key);
		return rows == null || rows.isEmpty() ? null : rows[0];
	}

	static Set<String> srcStepNames(List<Map<String, Object>> rows, String lane) {
		Set<String> names = new Set<String>();
		if (rows == null) {
			return names;
		}
		String want = WD_RecordUtil.normKey(lane);
		for (Map<String, Object> row : rows) {
			if (WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, '_group')) == want) {
				names.add(WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, 'Name')));
			}
		}
		return names;
	}

	static List<Map<String, Object>> scenariosFor(List<Map<String, Object>> rows, String lane) {
		List<Map<String, Object>> out = new List<Map<String, Object>>();
		if (rows == null) {
			return out;
		}
		String want = WD_RecordUtil.normKey(lane);
		for (Map<String, Object> row : rows) {
			if (WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, '_group')) == want) {
				out.add(row);
			}
		}
		return out;
	}

	static List<Map<String, Object>> orderedSteps(
		List<Map<String, Object>> steps,
		List<Map<String, Object>> deps,
		String lane
	) {
		StepGraph graph = laneGraph(steps, lane);
		addLaneEdges(graph, deps, lane);
		return topoSteps(graph);
	}

	static StepGraph laneGraph(List<Map<String, Object>> steps, String lane) {
		StepGraph graph = new StepGraph();
		String want = WD_RecordUtil.normKey(lane);
		if (steps == null) {
			return graph;
		}
		for (Map<String, Object> step : steps) {
			if (WD_RecordUtil.normKey(WD_RecordUtil.strVal(step, '_group')) != want) {
				continue;
			}
			graph.mine.add(step);
			String name = WD_RecordUtil.normKey(WD_RecordUtil.strVal(step, 'Name'));
			graph.byName.put(name, step);
			graph.incoming.put(name, 0);
			graph.edges.put(name, new List<String>());
		}
		return graph;
	}

	static void addLaneEdges(StepGraph graph, List<Map<String, Object>> deps, String lane) {
		if (deps == null) {
			return;
		}
		String want = WD_RecordUtil.normKey(lane);
		for (Map<String, Object> dep : deps) {
			String fromLane = WD_RecordUtil.normKey(WD_RecordUtil.strVal(dep, '_depends_on_group'));
			String toLane = WD_RecordUtil.normKey(WD_RecordUtil.strVal(dep, '_dependent_group'));
			if (fromLane != want || toLane != want) {
				continue;
			}
			String fromName = WD_RecordUtil.normKey(WD_RecordUtil.strVal(dep, '_depends_on_step'));
			String toName = WD_RecordUtil.normKey(WD_RecordUtil.strVal(dep, '_dependent_step'));
			if (!graph.incoming.containsKey(fromName) || !graph.incoming.containsKey(toName)) {
				continue;
			}
			graph.edges.get(fromName).add(toName);
			graph.incoming.put(toName, graph.incoming.get(toName) + 1);
		}
	}

	static List<Map<String, Object>> topoSteps(StepGraph graph) {
		List<String> ready = new List<String>();
		for (String name : graph.incoming.keySet()) {
			if (graph.incoming.get(name) == 0) {
				ready.add(name);
			}
		}
		ready.sort();
		List<Map<String, Object>> ordered = new List<Map<String, Object>>();
		Set<String> seen = new Set<String>();
		while (!ready.isEmpty()) {
			String name = ready.remove(0);
			if (!seen.add(name)) {
				continue;
			}
			ordered.add(graph.byName.get(name));
			List<String> next = new List<String>();
			for (String child : graph.edges.get(name)) {
				graph.incoming.put(child, graph.incoming.get(child) - 1);
				if (graph.incoming.get(child) == 0) {
					next.add(child);
				}
			}
			next.sort();
			ready.addAll(next);
		}
		for (Map<String, Object> step : graph.mine) {
			String name = WD_RecordUtil.normKey(WD_RecordUtil.strVal(step, 'Name'));
			if (seen.add(name)) {
				ordered.add(step);
			}
		}
		return ordered;
	}

	class MapBuild {
		WD_GraphExtractor.Graph src;
		WD_GraphExtractor.Graph tgt;
		Map<String, List<WD_Diff_Item__c>> byKey;
	}

	class StepGraph {
		List<Map<String, Object>> mine = new List<Map<String, Object>>();
		Map<String, Map<String, Object>> byName = new Map<String, Map<String, Object>>();
		Map<String, Integer> incoming = new Map<String, Integer>();
		Map<String, List<String>> edges = new Map<String, List<String>>();
	}

}
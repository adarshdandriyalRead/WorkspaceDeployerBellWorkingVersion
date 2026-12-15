/**
 * Async check and deploy for the Decomposition Rule Deployer.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-05
 * @group P2O Team
 * @description Reuses WD_Deploy_Session__c (status, counts, summary) and WD_Diff_Item__c (one row per rule). The run
 * settings live in the session's Workspace_Map_Json__c as {"type":"decomp","mode":..}. Deploy re-reads both orgs and
 * re-plans the ticked rules, so it always writes against the target as it is now, and leaves out the parts the user
 * unticked. Every callout runs before the first DML of the job.
 */
public with sharing class WD_DecompJob implements Queueable, Database.AllowsCallouts {
	/** @description Workspace_Map_Json__c type marker for decomposition sessions. */
	public static final String SESSION_TYPE = 'decomp';
	/** @description WD_Diff_Item__c.Kind__c of a decomposition rule row. */
	public static final String KIND = 'DecompRule';

	final Id sessionId;
	final Boolean deployRun;

	/**
	 * @description Check or deploy job for one session.
	 * @param sessionId WD_Deploy_Session__c Id
	 * @param deployRun True to apply the ticked rows
	 */
	public WD_DecompJob(Id sessionId, Boolean deployRun) {
		this.sessionId = sessionId;
		this.deployRun = deployRun == true;
	}

	/**
	 * @description Run settings stored on the session.
	 */
	public class Config {
		/** @description Always decomp. */
		public String type = SESSION_TYPE;
		/** @description create, modify or delete. */
		public String mode;
	}

	/**
	 * @description Reads the run settings of a decomposition session.
	 * @param raw Workspace_Map_Json__c
	 * @return Config, or null when the session is not a decomposition session
	 */
	public static Config config(String raw) {
		if (String.isBlank(raw)) {
			return null;
		}
		try {
			Config cfg = (Config) JSON.deserialize(raw, Config.class);
			return cfg != null && cfg.type == SESSION_TYPE ? cfg : null;
		} catch (Exception ex) {
			return null;
		}
	}

	/**
	 * @description Runs the check or the deploy.
	 * @param context Queueable context
	 */
	public void execute(QueueableContext context) {
		WD_RecordUtil.assertRead(WD_Deploy_Session__c.SObjectType);
		WD_RecordUtil.assertUpdate(WD_Deploy_Session__c.SObjectType);
		WD_Deploy_Session__c session = [
			SELECT Id, Source_Connection__c, Target_Connection__c, Workspace_Map_Json__c, Status__c, Selected_Count__c
			FROM WD_Deploy_Session__c
			WHERE Id = :sessionId
			LIMIT 1
		];
		BellLogger.setScenario('Workspace Deployer');
		try {
			Config cfg = config(session.Workspace_Map_Json__c);
			if (cfg == null) {
				throw new WD_Types.AppException('This session is not a Decomposition Rule Deployer run.');
			}
			if (deployRun) {
				deploy(session, cfg);
			} else {
				check(session, cfg);
			}
		} catch (Exception ex) {
			fail(session, ex);
		} finally {
			try {
				BellLogger.save();
			} catch (Exception logFailure) {
				System.debug(LoggingLevel.WARN, 'Workspace Deployer log save failed: ' + logFailure.getMessage());
			}
		}
	}

	void fail(WD_Deploy_Session__c session, Exception ex) {
		String msg = WD_RecordUtil.redactTokens(ex.getMessage());
		session.Status__c = WD_Constants.SESSION_ERROR;
		session.Error_Message__c = msg;
		session.Error_Count__c = 1;
		update session;
		try {
			BellLogger.error('WD_DecompJob', 'Decomposition ' + (deployRun ? 'deploy' : 'check') + ' failed: ' + msg, session.Id, ex);
		} catch (Exception logFailure) {
			System.debug(LoggingLevel.WARN, 'Workspace Deployer log failed: ' + logFailure.getMessage());
		}
	}

	static WD_OrgPort sourcePort(WD_Deploy_Session__c session, String mode) {
		return mode == WD_Constants.CONTEXT_MODE_DELETE ? null : WD_HostApi.sourcePortFor(session.Source_Connection__c);
	}

	void check(WD_Deploy_Session__c session, Config cfg) {
		WD_DecompPlanner.Result result = WD_DecompPlanner.build(
			new WD_DecompPlanner.Scope(cfg.mode, null),
			sourcePort(session, cfg.mode),
			WD_OrgGateway.portFor(session.Target_Connection__c)
		);
		WD_RecordUtil.assertDelete(WD_Diff_Item__c.SObjectType);
		delete [SELECT Id FROM WD_Diff_Item__c WHERE Session__c = :session.Id];
		List<WD_Diff_Item__c> rows = new List<WD_Diff_Item__c>();
		Map<String, Integer> counts = new Map<String, Integer>{
			WD_Constants.CHANGE_CREATE => 0,
			WD_Constants.CHANGE_UPDATE => 0,
			WD_Constants.CHANGE_DELETE => 0,
			WD_Constants.CHANGE_HOLD => 0
		};
		for (WD_DecompPlanner.Plan one : result.plans) {
			rows.add(WD_DecompRows.toRow(session.Id, one, rows.size() + 1));
			counts.put(one.change, counts.get(one.change) + 1);
		}
		WD_RecordUtil.assertCreate(WD_Diff_Item__c.SObjectType);
		if (!rows.isEmpty()) {
			insert rows;
		}
		Integer changing = counts.get(WD_Constants.CHANGE_CREATE) + counts.get(WD_Constants.CHANGE_UPDATE) +
			counts.get(WD_Constants.CHANGE_DELETE);
		session.Create_Count__c = counts.get(WD_Constants.CHANGE_CREATE);
		session.Update_Count__c = counts.get(WD_Constants.CHANGE_UPDATE) + counts.get(WD_Constants.CHANGE_DELETE);
		session.Skip_Count__c = counts.get(WD_Constants.CHANGE_HOLD);
		session.Error_Count__c = 0;
		session.Selected_Count__c = 0;
		session.Error_Message__c = '';
		session.Status__c = WD_Constants.SESSION_READY;
		session.Result_Summary__c = WD_DecompRows.checkSummary(cfg.mode, changing, counts.get(WD_Constants.CHANGE_HOLD));
		update session;
	}

	void deploy(WD_Deploy_Session__c session, Config cfg) {
		WD_RecordUtil.assertRead(WD_Diff_Item__c.SObjectType);
		WD_RecordUtil.assertUpdate(WD_Diff_Item__c.SObjectType);
		List<WD_Diff_Item__c> rows = new List<WD_Diff_Item__c>();
		Set<String> keys = new Set<String>();
		Map<String, Set<String>> skipped = new Map<String, Set<String>>();
		for (WD_Diff_Item__c row : [
			SELECT Id, Item_Key__c, Record_Name__c, Change_Type__c, Selected__c, Deploy_Status__c, Target_Id__c, Parts_Json__c
			FROM WD_Diff_Item__c
			WHERE Session__c = :session.Id AND Selected__c = true
			ORDER BY Sort_Order__c
		]) {
			if (WD_DecompRows.isDeployable(row)) {
				rows.add(row);
				keys.add(row.Item_Key__c);
				skipped.put(row.Item_Key__c, WD_DecompParts.skipped(row.Parts_Json__c));
			}
		}
		if (rows.isEmpty()) {
			throw new WD_Types.AppException('Tick at least one row, then deploy.');
		}
		WD_OrgPort targetPort = WD_OrgGateway.portFor(session.Target_Connection__c);
		WD_DecompPlanner.Scope scope = new WD_DecompPlanner.Scope(cfg.mode, keys);
		scope.skipped = skipped;
		WD_DecompPlanner.Result result = WD_DecompPlanner.build(scope, sourcePort(session, cfg.mode), targetPort);
		List<WD_DecompPlanner.Plan> plans = new List<WD_DecompPlanner.Plan>();
		for (WD_DecompPlanner.Plan one : result.plans) {
			if (one.change != WD_Constants.CHANGE_HOLD) {
				plans.add(one);
			}
		}
		if (WD_DecompApply.compileCount(plans) > WD_DecompApply.MAX_COMPILES) {
			throw new WD_Types.AppException(
				'Tick at most ' + WD_DecompApply.MAX_COMPILES + ' rules with a condition per deploy. Nothing was changed.'
			);
		}
		WD_DecompApply.run(writePort(targetPort), plans);
		finishDeploy(session, rows, result);
	}

	void finishDeploy(WD_Deploy_Session__c session, List<WD_Diff_Item__c> rows, WD_DecompPlanner.Result result) {
		Integer done = 0;
		Integer failed = 0;
		for (WD_Diff_Item__c row : rows) {
			if (WD_DecompRows.applyResult(row, result.byKey.get(row.Item_Key__c))) {
				done++;
			} else if (row.Deploy_Status__c == 'Error') {
				failed++;
			}
		}
		update rows;
		session.Error_Count__c = failed;
		session.Status__c = failed > 0 ? WD_Constants.SESSION_ERROR : WD_Constants.SESSION_DONE;
		session.Error_Message__c = failed > 0 ? failed + ' row(s) failed. See the Message column.' : '';
		session.Result_Summary__c = WD_DecompRows.deploySummary(done, rows.size(), failed);
		update session;
	}

	// The host's own API saves the rules, so the Lightning compile can call out after the writes.
	@TestVisible
	static WD_OrgPort writePort(WD_OrgPort targetPort) {
		return targetPort instanceof WD_LocalOrgPort ? WD_OrgGateway.hostRestPort() : targetPort;
	}
}
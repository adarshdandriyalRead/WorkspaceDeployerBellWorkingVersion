/**
 * Async check and deploy for the Context Attribute Deployer.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-06
 * @group P2O Team
 * @description Reuses WD_Deploy_Session__c (status, counts, summary) and WD_Diff_Item__c (one row per attribute).
 * The run settings live in the session's Workspace_Map_Json__c as {"type":"context","mode":..,"definition":..,"mapping":..}.
 * Deploy re-reads both orgs and re-plans the ticked attributes, so it always writes against the target as it is now.
 * Every callout runs before the first DML of the job.
 */
public with sharing class WD_ContextJob implements Queueable, Database.AllowsCallouts {
	/** @description Workspace_Map_Json__c type marker for context sessions. */
	public static final String SESSION_TYPE = 'context';

	final Id sessionId;
	final Boolean deployRun;

	/**
	 * @description Check or deploy job for one session.
	 * @param sessionId WD_Deploy_Session__c Id
	 * @param deployRun True to apply the ticked rows
	 */
	public WD_ContextJob(Id sessionId, Boolean deployRun) {
		this.sessionId = sessionId;
		this.deployRun = deployRun == true;
	}

	/**
	 * @description Run settings stored on the session.
	 */
	public class Config {
		/** @description Always context. */
		public String type = SESSION_TYPE;
		/** @description create, modify or delete. */
		public String mode;
		/** @description ContextDefinition.DeveloperName. */
		public String definition;
		/** @description ContextMapping title or blank. */
		public String mapping;
		/** @description Target ContextDefinition.DeveloperName; blank means the same as definition. */
		public String targetDefinition;
		/** @description Target ContextMapping title paired with mapping; blank means the same title. */
		public String targetMapping;
		/** @description With every mapping: source title to target title; a blank target skips that mapping. */
		public Map<String, String> mappingPairs;

		/**
		 * @description Definitions and mappings per org for the planner.
		 * @return Selection
		 */
		public WD_ContextPlanner.Selection selection() {
			WD_ContextPlanner.Selection sel = new WD_ContextPlanner.Selection(definition, mapping, targetDefinition, targetMapping);
			if (mappingPairs != null) {
				sel.mappingPairs = mappingPairs;
			}
			return sel;
		}

		/**
		 * @description Definition / mapping, with the target side when it differs.
		 * @return Label
		 */
		public String label() {
			WD_ContextPlanner.Selection sel = selection();
			String left = sel.sourceDefinition + (sel.sourceMapping == null ? '' : ' / ' + sel.sourceMapping);
			String right = sel.targetDefinition + (sel.targetMapping == null ? '' : ' / ' + sel.targetMapping);
			return WD_RecordUtil.normKey(left) == WD_RecordUtil.normKey(right) ? left : left + ' → ' + right;
		}
	}

	/**
	 * @description Reads the run settings of a context session.
	 * @param raw Workspace_Map_Json__c
	 * @return Config, or null when the session is not a context session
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
			SELECT Id, Source_Connection__c, Target_Connection__c, Workspace_Name__c, Workspace_Map_Json__c, Status__c,
				Selected_Count__c
			FROM WD_Deploy_Session__c
			WHERE Id = :sessionId
			LIMIT 1
		];
		BellLogger.setScenario('Workspace Deployer');
		try {
			Config cfg = config(session.Workspace_Map_Json__c);
			if (cfg == null) {
				throw new WD_Types.AppException('This session is not a Context Attribute Deployer run.');
			}
			if (deployRun) {
				deploy(session, cfg);
			} else {
				check(session, cfg);
			}
		} catch (Exception ex) {
			String msg = WD_RecordUtil.redactTokens(ex.getMessage());
			session.Status__c = WD_Constants.SESSION_ERROR;
			session.Error_Message__c = msg;
			session.Error_Count__c = 1;
			update session;
			try {
				BellLogger.error('WD_ContextJob', 'Context ' + (deployRun ? 'deploy' : 'check') + ' failed: ' + msg, session.Id, ex);
			} catch (Exception ignore) {
				// Logging must never hide the original error.
			}
		} finally {
			try {
				BellLogger.save();
			} catch (Exception ignore) {
				// Logging must never hide the original error.
			}
		}
	}

	void check(WD_Deploy_Session__c session, Config cfg) {
		WD_ContextPlanner.Result result = WD_ContextPlanner.build(
			cfg.mode,
			cfg.selection(),
			WD_OrgGateway.portFor(session.Source_Connection__c),
			WD_OrgGateway.portFor(session.Target_Connection__c),
			null
		);
		WD_RecordUtil.assertDelete(WD_Diff_Item__c.SObjectType);
		delete [SELECT Id FROM WD_Diff_Item__c WHERE Session__c = :session.Id];
		List<WD_Diff_Item__c> rows = new List<WD_Diff_Item__c>();
		Integer creates = 0;
		Integer updates = 0;
		Integer deletes = 0;
		Integer holds = 0;
		for (WD_ContextPlanner.Plan plan : result.plans) {
			rows.add(toRow(session.Id, plan, rows.size() + 1));
			if (plan.change == WD_Constants.CHANGE_CREATE) {
				creates++;
			} else if (plan.change == WD_Constants.CHANGE_UPDATE) {
				updates++;
			} else if (plan.change == WD_Constants.CHANGE_DELETE) {
				deletes++;
			} else {
				holds++;
			}
		}
		WD_RecordUtil.assertCreate(WD_Diff_Item__c.SObjectType);
		if (!rows.isEmpty()) {
			insert rows;
		}
		List<String> parts = new List<String>();
		if (cfg.mode == WD_Constants.CONTEXT_MODE_DELETE) {
			parts.add(deletes + ' attribute(s) with custom mappings');
		} else if (cfg.mode == WD_Constants.CONTEXT_MODE_CREATE) {
			parts.add(creates + ' missing on the target');
		} else {
			parts.add(updates + ' different on the target');
		}
		parts.add(holds + ' on hold');
		parts.addAll(result.notes);
		session.Create_Count__c = creates;
		session.Update_Count__c = updates + deletes;
		session.Skip_Count__c = holds;
		session.Error_Count__c = 0;
		session.Selected_Count__c = 0;
		session.Error_Message__c = '';
		session.Status__c = WD_Constants.SESSION_READY;
		session.Result_Summary__c = (cfg.label() + ': ' + String.join(parts, ', ') + '.').left(32000);
		update session;
	}

	void deploy(WD_Deploy_Session__c session, Config cfg) {
		WD_RecordUtil.assertRead(WD_Diff_Item__c.SObjectType);
		WD_RecordUtil.assertUpdate(WD_Diff_Item__c.SObjectType);
		List<WD_Diff_Item__c> rows = new List<WD_Diff_Item__c>();
		Set<String> keys = new Set<String>();
		for (WD_Diff_Item__c row : [
			SELECT Id, Swimlane__c, Record_Name__c, Change_Type__c, Selected__c, Deploy_Status__c, Target_Id__c
			FROM WD_Diff_Item__c
			WHERE Session__c = :session.Id AND Selected__c = true
			ORDER BY Sort_Order__c
		]) {
			if (isDeployable(row)) {
				rows.add(row);
				keys.add(WD_ContextGraph.attrKey(row.Swimlane__c, row.Record_Name__c));
			}
		}
		if (rows.isEmpty()) {
			throw new WD_Types.AppException('Tick at least one row, then deploy.');
		}
		WD_OrgPort targetPort = WD_OrgGateway.portFor(session.Target_Connection__c);
		WD_ContextPlanner.Result result = WD_ContextPlanner.build(
			cfg.mode,
			cfg.selection(),
			cfg.mode == WD_Constants.CONTEXT_MODE_DELETE ? null : WD_OrgGateway.portFor(session.Source_Connection__c),
			targetPort,
			keys
		);
		List<WD_ContextApply.Op> ops = new List<WD_ContextApply.Op>();
		for (WD_ContextPlanner.Plan plan : result.plans) {
			if (plan.change != WD_Constants.CHANGE_HOLD) {
				ops.addAll(plan.ops);
			}
		}
		WD_ContextApply.run(writePort(targetPort), ops);
		Integer done = 0;
		Integer failed = 0;
		for (WD_Diff_Item__c row : rows) {
			WD_ContextPlanner.Plan plan = result.byKey.get(WD_ContextGraph.attrKey(row.Swimlane__c, row.Record_Name__c));
			if (applyResult(row, plan)) {
				done++;
			} else if (row.Deploy_Status__c == 'Error') {
				failed++;
			}
		}
		update rows;
		session.Error_Count__c = failed;
		session.Status__c = failed > 0 ? WD_Constants.SESSION_ERROR : WD_Constants.SESSION_DONE;
		session.Error_Message__c = failed > 0 ? failed + ' row(s) failed. See the Message column.' : '';
		session.Result_Summary__c =
			'Deploy on ' + cfg.selection().targetDefinition + ': ' + done + ' of ' + rows.size() + ' row(s) applied' +
			(failed > 0 ? ', ' + failed + ' failed' : '') +
			'. If a rule does not pick up the change, deactivate and re-activate the target definition version in Setup.';
		update session;
	}

	// Context Service objects reject Apex DML ("No access to entity"), so this org is written through its own API.
	@TestVisible
	static WD_OrgPort writePort(WD_OrgPort targetPort) {
		return targetPort instanceof WD_LocalOrgPort ? WD_OrgGateway.hostRestPort() : targetPort;
	}

	static Boolean isDeployable(WD_Diff_Item__c row) {
		Boolean deployType =
			row.Change_Type__c == WD_Constants.CHANGE_CREATE ||
			row.Change_Type__c == WD_Constants.CHANGE_UPDATE ||
			row.Change_Type__c == WD_Constants.CHANGE_DELETE;
		Boolean applied = row.Deploy_Status__c == 'Created' || row.Deploy_Status__c == 'Updated' || row.Deploy_Status__c == 'Deleted';
		return deployType && !applied;
	}

	// True when every write of the row saved.
	static Boolean applyResult(WD_Diff_Item__c row, WD_ContextPlanner.Plan plan) {
		if (plan == null) {
			row.Deploy_Status__c = 'Skipped';
			row.Deploy_Message__c = 'Nothing to change any more: the target already matches.';
			return false;
		}
		if (plan.change == WD_Constants.CHANGE_HOLD) {
			row.Deploy_Status__c = 'Skipped';
			row.Deploy_Message__c = 'Now on hold: ' + String.join(plan.blockers, ' ');
			return false;
		}
		List<String> errors = new List<String>();
		Integer saved = 0;
		for (WD_ContextApply.Op op : plan.ops) {
			if (op.ok()) {
				saved++;
			} else {
				errors.add(op.label + ': ' + op.error);
			}
		}
		if (plan.attributeOp != null && plan.attributeOp.ok()) {
			row.Target_Id__c = plan.attributeOp.resultId;
		}
		if (!errors.isEmpty()) {
			row.Deploy_Status__c = 'Error';
			row.Deploy_Message__c = (saved > 0 ? saved + ' of ' + plan.ops.size() + ' writes saved. ' : '') + String.join(errors, '\n');
			return false;
		}
		row.Deploy_Status__c = plan.change == WD_Constants.CHANGE_CREATE
			? 'Created'
			: (plan.change == WD_Constants.CHANGE_DELETE ? 'Deleted' : 'Updated');
		row.Deploy_Message__c = String.join(plan.actions, '\n');
		return true;
	}

	static WD_Diff_Item__c toRow(Id sessionId, WD_ContextPlanner.Plan plan, Integer order) {
		List<String> notes = new List<String>();
		notes.addAll(plan.blockers);
		notes.addAll(plan.notes);
		return new WD_Diff_Item__c(
			Session__c = sessionId,
			Kind__c = WD_Constants.KIND_CONTEXT_ATTRIBUTE,
			Object_Api_Name__c = 'ContextAttribute',
			Item_Key__c = plan.key.left(255),
			Swimlane__c = plan.node.left(255),
			Record_Name__c = plan.attribute.left(255),
			Change_Type__c = plan.change,
			Source_Id__c = plan.sourceId,
			Target_Id__c = plan.targetId,
			Differing_Fields__c = String.join(plan.actions, '\n').left(32000),
			Notes__c = String.join(notes, '\n').left(32000),
			Selected__c = false,
			Sort_Order__c = order,
			Deploy_Status__c = 'Pending'
		);
	}
}
/**
 * Lightning controller for the Context Attribute Deployer modal.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-06
 * @group P2O Team
 * @description Uses the Workspace Deployer's saved org connections and session polling
 * (WD_WorkspaceDeployerCtrl.getSession / listDiffs). Independent of the workspace compare.
 */
public with sharing class WD_ContextDeployerCtrl {
	/**
	 * @description Active context definitions and their mappings on one org.
	 * @param connectionId WD_Org_Connection__c Id
	 * @return Definitions
	 */
	@AuraEnabled
	public static List<WD_ContextGraph.Definition> listDefinitions(Id connectionId) {
		try {
			if (connectionId == null) {
				throw new WD_Types.AppException('Select a source and target org first.');
			}
			return WD_ContextGraph.definitions(WD_OrgGateway.portFor(connectionId));
		} catch (Exception ex) {
			throw WD_WorkspaceDeployerCtrl.aura(ex);
		}
	}

	/**
	 * @description Starts the background check of the target.
	 * @param sourceConnectionId Source connection
	 * @param targetConnectionId Target connection
	 * @param mode create, modify or delete
	 * @param definition ContextDefinition.DeveloperName
	 * @param mapping ContextMapping title, or blank for every active mapping
	 * @return Session view
	 */
	@AuraEnabled
	public static WD_Types.SessionView startCheck(
		Id sourceConnectionId,
		Id targetConnectionId,
		String mode,
		String definition,
		String mapping
	) {
		try {
			return begin(sourceConnectionId, targetConnectionId, settings(mode, definition, mapping, null, null, null));
		} catch (Exception ex) {
			throw WD_WorkspaceDeployerCtrl.aura(ex);
		}
	}

	/**
	 * @description Starts the background check when the target definition or mappings have other names than the source.
	 * @param sourceConnectionId Source connection
	 * @param targetConnectionId Target connection
	 * @param mode create, modify or delete
	 * @param definition Source ContextDefinition.DeveloperName (the target's in delete mode)
	 * @param mapping Source ContextMapping title, or blank for every active mapping
	 * @param targetDefinition Target ContextDefinition.DeveloperName; blank for the same name
	 * @param targetMapping Target mapping paired with mapping; blank for the same title
	 * @param mappingPairs With every mapping: source title to target title; blank skips that mapping
	 * @return Session view
	 */
	@AuraEnabled
	public static WD_Types.SessionView startPairedCheck(
		Id sourceConnectionId,
		Id targetConnectionId,
		String mode,
		String definition,
		String mapping,
		String targetDefinition,
		String targetMapping,
		Map<String, String> mappingPairs
	) {
		try {
			return begin(
				sourceConnectionId,
				targetConnectionId,
				settings(mode, definition, mapping, targetDefinition, targetMapping, mappingPairs)
			);
		} catch (Exception ex) {
			throw WD_WorkspaceDeployerCtrl.aura(ex);
		}
	}

	static WD_ContextJob.Config settings(
		String mode,
		String definition,
		String mapping,
		String targetDefinition,
		String targetMapping,
		Map<String, String> mappingPairs
	) {
		WD_ContextJob.Config cfg = new WD_ContextJob.Config();
		cfg.mode = mode;
		cfg.definition = definition;
		cfg.mapping = String.isBlank(mapping) ? null : mapping;
		if (mode == WD_Constants.CONTEXT_MODE_DELETE) {
			return cfg;
		}
		cfg.targetDefinition = String.isBlank(targetDefinition) ? null : targetDefinition;
		cfg.targetMapping = cfg.mapping == null || String.isBlank(targetMapping) ? null : targetMapping;
		if (cfg.mapping == null && mappingPairs != null && !mappingPairs.isEmpty()) {
			cfg.mappingPairs = new Map<String, String>();
			for (String title : mappingPairs.keySet()) {
				cfg.mappingPairs.put(title, String.isBlank(mappingPairs.get(title)) ? '' : mappingPairs.get(title));
			}
		}
		return cfg;
	}

	static WD_Types.SessionView begin(Id sourceConnectionId, Id targetConnectionId, WD_ContextJob.Config cfg) {
		validate(sourceConnectionId, targetConnectionId, cfg);
		WD_RecordUtil.assertCreate(WD_Deploy_Session__c.SObjectType);
		WD_Deploy_Session__c session = new WD_Deploy_Session__c(
			Source_Connection__c = sourceConnectionId,
			Target_Connection__c = targetConnectionId,
			Workspace_Name__c = ('Context: ' + cfg.label() + ' (' + cfg.mode + ')').left(255),
			Workspace_Map_Json__c = JSON.serialize(cfg),
			Status__c = WD_Constants.SESSION_COMPARING
		);
		insert session;
		session.Async_Job_Id__c = System.enqueueJob(new WD_ContextJob(session.Id, false));
		update session;
		return WD_WorkspaceDeployerCtrl.getSession(session.Id);
	}

	/**
	 * @description Saves which rows are ticked. HOLD rows are never ticked.
	 * @param sessionId Session Id
	 * @param itemIds Ticked WD_Diff_Item__c Ids; every other row is cleared
	 * @return Session view
	 */
	@AuraEnabled
	public static WD_Types.SessionView saveSelection(Id sessionId, List<Id> itemIds) {
		try {
			contextSession(sessionId);
			WD_RecordUtil.assertUpdate(WD_Diff_Item__c.SObjectType);
			Set<Id> wanted = itemIds == null ? new Set<Id>() : new Set<Id>(itemIds);
			List<WD_Diff_Item__c> changed = new List<WD_Diff_Item__c>();
			Integer count = 0;
			for (WD_Diff_Item__c row : [
				SELECT Id, Selected__c, Change_Type__c
				FROM WD_Diff_Item__c
				WHERE Session__c = :sessionId
			]) {
				Boolean flag = wanted.contains(row.Id) && row.Change_Type__c != WD_Constants.CHANGE_HOLD;
				if (flag) {
					count++;
				}
				if (row.Selected__c != flag) {
					row.Selected__c = flag;
					changed.add(row);
				}
			}
			if (!changed.isEmpty()) {
				update changed;
			}
			WD_RecordUtil.assertUpdate(WD_Deploy_Session__c.SObjectType);
			update new WD_Deploy_Session__c(Id = sessionId, Selected_Count__c = count);
			return WD_WorkspaceDeployerCtrl.getSession(sessionId);
		} catch (Exception ex) {
			throw WD_WorkspaceDeployerCtrl.aura(ex);
		}
	}

	/**
	 * @description Starts the background deploy of the ticked rows.
	 * @param sessionId Session Id
	 * @return Session view
	 */
	@AuraEnabled
	public static WD_Types.SessionView startApply(Id sessionId) {
		try {
			WD_Types.SessionView view = WD_WorkspaceDeployerCtrl.getSession(sessionId);
			WD_Deploy_Session__c session = contextSession(sessionId);
			if (view.status == WD_Constants.SESSION_COMPARING || view.status == WD_Constants.SESSION_DEPLOYING) {
				throw new WD_Types.AppException('A check or deploy is already running. Wait for it to finish.');
			}
			if (session.Selected_Count__c == null || session.Selected_Count__c == 0) {
				throw new WD_Types.AppException('Tick at least one row, then deploy.');
			}
			session.Status__c = WD_Constants.SESSION_DEPLOYING;
			session.Error_Message__c = '';
			session.Async_Job_Id__c = System.enqueueJob(new WD_ContextJob(session.Id, true));
			update session;
			return WD_WorkspaceDeployerCtrl.getSession(sessionId);
		} catch (Exception ex) {
			throw WD_WorkspaceDeployerCtrl.aura(ex);
		}
	}

	static void validate(Id sourceConnectionId, Id targetConnectionId, WD_ContextJob.Config cfg) {
		if (sourceConnectionId == null || targetConnectionId == null) {
			throw new WD_Types.AppException('Select a source and target org first.');
		}
		if (sourceConnectionId == targetConnectionId) {
			throw new WD_Types.AppException('Source and target must be different orgs.');
		}
		if (
			cfg.mode != WD_Constants.CONTEXT_MODE_CREATE &&
			cfg.mode != WD_Constants.CONTEXT_MODE_MODIFY &&
			cfg.mode != WD_Constants.CONTEXT_MODE_DELETE
		) {
			throw new WD_Types.AppException('Pick Create, Modify or Delete.');
		}
		if (String.isBlank(cfg.definition)) {
			throw new WD_Types.AppException('Pick a context definition.');
		}
		if (cfg.mappingPairs != null) {
			Map<String, String> usedBy = new Map<String, String>();
			Integer kept = 0;
			for (String title : cfg.mappingPairs.keySet()) {
				String to = WD_RecordUtil.normKey(cfg.mappingPairs.get(title));
				if (String.isBlank(to)) {
					continue;
				}
				kept++;
				if (usedBy.containsKey(to)) {
					throw new WD_Types.AppException(
						usedBy.get(to) + ' and ' + title + ' both point to target mapping ' + cfg.mappingPairs.get(title) +
						'. Pick another target mapping for one of them, or skip it.'
					);
				}
				usedBy.put(to, title);
			}
			if (kept == 0) {
				throw new WD_Types.AppException('Every mapping is skipped. Pick a target mapping for at least one.');
			}
		}
		WD_WorkspaceDeployerCtrl.assertDifferentOrgs(sourceConnectionId, targetConnectionId);
	}

	static WD_Deploy_Session__c contextSession(Id sessionId) {
		WD_RecordUtil.assertRead(WD_Deploy_Session__c.SObjectType);
		List<WD_Deploy_Session__c> rows = [
			SELECT Id, Status__c, Selected_Count__c, Workspace_Map_Json__c, Error_Message__c, Async_Job_Id__c
			FROM WD_Deploy_Session__c
			WHERE Id = :sessionId
			LIMIT 1
		];
		if (rows.isEmpty() || WD_ContextJob.config(rows[0].Workspace_Map_Json__c) == null) {
			throw new WD_Types.AppException('Context session not found. Run Check target again.');
		}
		return rows[0];
	}
}
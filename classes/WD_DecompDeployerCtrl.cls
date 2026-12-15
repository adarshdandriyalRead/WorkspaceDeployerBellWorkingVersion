/**
 * Lightning controller for the Decomposition Rule Deployer modal.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-05
 * @group P2O Team
 * @description Uses the Workspace Deployer's saved org connections and session polling
 * (WD_WorkspaceDeployerCtrl.getSession / listDiffs). Independent of the workspace compare.
 */
public with sharing class WD_DecompDeployerCtrl {
	/** @description Error shown without the Workspace Deployer permission set. */
	public static final String NO_ACCESS = 'You need the Workspace Deployer permission set to run the Decomposition Rule Deployer.';
	static final Set<String> MODES = new Set<String>{
		WD_Constants.CONTEXT_MODE_CREATE,
		WD_Constants.CONTEXT_MODE_MODIFY,
		WD_Constants.CONTEXT_MODE_DELETE
	};

	/**
	 * @description Starts the background check of the target.
	 * @param sourceConnectionId Source connection
	 * @param targetConnectionId Target connection
	 * @param mode create, modify or delete
	 * @return Session view
	 */
	@AuraEnabled
	public static WD_Types.SessionView startCheck(Id sourceConnectionId, Id targetConnectionId, String mode) {
		try {
			validate(sourceConnectionId, targetConnectionId, mode);
			WD_DecompJob.Config cfg = new WD_DecompJob.Config();
			cfg.mode = mode;
			WD_Deploy_Session__c session = new WD_Deploy_Session__c(
				Source_Connection__c = sourceConnectionId,
				Target_Connection__c = targetConnectionId,
				Workspace_Name__c = 'Decomposition rules (' + mode + ')',
				Workspace_Map_Json__c = JSON.serialize(cfg),
				Status__c = WD_Constants.SESSION_COMPARING
			);
			WD_DecompRows.insertSession(session);
			session.Async_Job_Id__c = System.enqueueJob(new WD_DecompJob(session.Id, false));
			WD_DecompRows.updateSession(session);
			return WD_WorkspaceDeployerCtrl.getSession(session.Id);
		} catch (Exception ex) {
			throw WD_WorkspaceDeployerCtrl.aura(ex);
		}
	}

	/**
	 * @description Saves which rows are ticked. HOLD rows are never ticked. Every part of a ticked row is deployed.
	 * @param sessionId Session Id
	 * @param itemIds Ticked WD_Diff_Item__c Ids; every other row is cleared
	 * @return Session view
	 */
	@AuraEnabled
	public static WD_Types.SessionView saveSelection(Id sessionId, List<Id> itemIds) {
		return saveChoices(sessionId, itemIds, null);
	}

	/**
	 * @description Saves which rows are ticked and, per ticked row, which of its parts the user unticked.
	 * @param sessionId Session Id
	 * @param itemIds Ticked WD_Diff_Item__c Ids; every other row is cleared
	 * @param skippedJson Unticked part Ids by row Id, as {"rowId": ["partId", ..]}; blank deploys every part
	 * @return Session view
	 */
	@AuraEnabled
	public static WD_Types.SessionView saveChoices(Id sessionId, List<Id> itemIds, String skippedJson) {
		try {
			decompSession(sessionId);
			Set<Id> wanted = itemIds == null ? new Set<Id>() : new Set<Id>(itemIds);
			Map<Id, Set<String>> offByRow = WD_DecompParts.offByRow(skippedJson);
			List<WD_Diff_Item__c> changed = new List<WD_Diff_Item__c>();
			Integer count = 0;
			for (WD_Diff_Item__c row : WD_DecompRows.itemsOf(sessionId)) {
				Boolean flag = wanted.contains(row.Id) && row.Change_Type__c != WD_Constants.CHANGE_HOLD;
				count += flag ? 1 : 0;
				if (WD_DecompParts.chooseRow(row, flag, offByRow.get(row.Id))) {
					changed.add(row);
				}
			}
			WD_DecompRows.updateItems(changed);
			WD_DecompRows.updateSession(new WD_Deploy_Session__c(Id = sessionId, Selected_Count__c = count));
			return WD_WorkspaceDeployerCtrl.getSession(sessionId);
		} catch (Exception ex) {
			throw WD_WorkspaceDeployerCtrl.aura(ex);
		}
	}

	/**
	 * @description The parts of every row that has them, for the parts panel.
	 * @param sessionId Session Id
	 * @return Parts_Json__c by row Id
	 */
	@AuraEnabled
	public static Map<Id, String> listParts(Id sessionId) {
		try {
			decompSession(sessionId);
			Map<Id, String> out = new Map<Id, String>();
			for (WD_Diff_Item__c row : WD_DecompRows.itemsOf(sessionId)) {
				if (String.isNotBlank(row.Parts_Json__c)) {
					out.put(row.Id, row.Parts_Json__c);
				}
			}
			return out;
		} catch (Exception ex) {
			throw WD_WorkspaceDeployerCtrl.aura(ex);
		}
	}

	/**
	 * @description Starts the background deploy (or delete) of the ticked rows.
	 * @param sessionId Session Id
	 * @return Session view
	 */
	@AuraEnabled
	public static WD_Types.SessionView startApply(Id sessionId) {
		try {
			WD_Deploy_Session__c session = decompSession(sessionId);
			if (session.Status__c == WD_Constants.SESSION_COMPARING || session.Status__c == WD_Constants.SESSION_DEPLOYING) {
				throw new WD_Types.AppException('A check or deploy is already running. Wait for it to finish.');
			}
			if (session.Selected_Count__c == null || session.Selected_Count__c == 0) {
				throw new WD_Types.AppException('Tick at least one row, then deploy.');
			}
			session.Status__c = WD_Constants.SESSION_DEPLOYING;
			session.Error_Message__c = '';
			session.Async_Job_Id__c = System.enqueueJob(new WD_DecompJob(session.Id, true));
			WD_DecompRows.updateSession(session);
			return WD_WorkspaceDeployerCtrl.getSession(sessionId);
		} catch (Exception ex) {
			throw WD_WorkspaceDeployerCtrl.aura(ex);
		}
	}

	static void validate(Id sourceConnectionId, Id targetConnectionId, String mode) {
		if (sourceConnectionId == null || targetConnectionId == null) {
			throw new WD_Types.AppException('Select a source and target org first.');
		}
		if (sourceConnectionId == targetConnectionId) {
			throw new WD_Types.AppException('Source and target must be different orgs.');
		}
		if (!MODES.contains(mode)) {
			throw new WD_Types.AppException('Pick Create, Modify or Delete.');
		}
		WD_WorkspaceDeployerCtrl.assertDifferentOrgs(sourceConnectionId, targetConnectionId);
	}

	static WD_Deploy_Session__c decompSession(Id sessionId) {
		if (!Schema.sObjectType.WD_Deploy_Session__c.isAccessible()) {
			throw new WD_Types.AppException(NO_ACCESS);
		}
		List<WD_Deploy_Session__c> rows = [
			SELECT Id, Status__c, Selected_Count__c, Workspace_Map_Json__c, Error_Message__c, Async_Job_Id__c
			FROM WD_Deploy_Session__c
			WHERE Id = :sessionId
			LIMIT 1
		];
		if (rows.isEmpty() || WD_DecompJob.config(rows[0].Workspace_Map_Json__c) == null) {
			throw new WD_Types.AppException('Decomposition session not found. Run Check target again.');
		}
		return rows[0];
	}
}
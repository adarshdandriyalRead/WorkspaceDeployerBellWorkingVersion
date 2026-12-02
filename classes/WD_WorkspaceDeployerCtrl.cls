/**
 * Lightning controller for the Workspace Deployer app.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 * @description AuraEnabled facade. Secrets never leave Apex.
 */
public with sharing class WD_WorkspaceDeployerCtrl {
	/**
	 * @description Org bar bootstrap.
	 * @return Connections and host alias
	 */
	@AuraEnabled
	public static WD_Types.Bootstrap getBootstrap() {
		try {
			return WD_OrgGateway.bootstrap();
		} catch (Exception ex) {
			throw aura(ex);
		}
	}

	/**
	 * @description Checks whether a saved org session still works.
	 * @param connectionId WD_Org_Connection__c Id
	 * @return Connection view; needsReauth when the token is dead
	 */
	@AuraEnabled
	public static WD_Types.ConnectionView pingConnection(Id connectionId) {
		try {
			return WD_OrgGateway.ping(connectionId);
		} catch (Exception ex) {
			throw aura(ex);
		}
	}

	/**
	 * @description SOAP username/password authorize.
	 * @param alias Org alias
	 * @param username Integration username
	 * @param password Password
	 * @param securityToken Security token
	 * @return Connection view
	 */
	@AuraEnabled
	public static WD_Types.ConnectionView authorizePassword(
		String alias,
		String username,
		String password,
		String securityToken
	) {
		try {
			WD_Types.AuthRequest req = new WD_Types.AuthRequest();
			req.alias = alias;
			req.username = username;
			req.password = password;
			req.securityToken = securityToken;
			req.loginUrl = 'https://test.salesforce.com';
			return WD_OrgGateway.authorizePassword(req);
		} catch (Exception ex) {
			throw aura(ex);
		}
	}

	/**
	 * @description Pasted session token authorize.
	 * @param alias Org alias
	 * @param instanceUrl My Domain URL
	 * @param accessToken Bearer token from sf org display
	 * @return Connection view
	 */
	@AuraEnabled
	public static WD_Types.ConnectionView authorizeSession(String alias, String instanceUrl, String accessToken) {
		try {
			WD_Types.AuthRequest req = new WD_Types.AuthRequest();
			req.alias = alias;
			req.instanceUrl = instanceUrl;
			req.accessToken = accessToken;
			return WD_OrgGateway.authorizeSession(req);
		} catch (Exception ex) {
			throw aura(ex);
		}
	}

	/**
	 * @description Salesforce login URL that returns an access token to WD_OAuthCallback.
	 * @param alias Org alias
	 * @return Authorize URL
	 */
	@AuraEnabled
	public static String oauthStartUrl(String alias) {
		try {
			return WD_OrgGateway.oauthAuthorizeUrl(alias);
		} catch (Exception ex) {
			throw aura(ex);
		}
	}

	/**
	 * @description Workspace names on the source org.
	 * @param connectionId Source connection
	 * @return Names
	 */
	@AuraEnabled
	public static List<String> listWorkspaces(Id connectionId) {
		try {
			return WD_GraphExtractor.workspaceNames(WD_OrgGateway.portFor(connectionId));
		} catch (Exception ex) {
			throw aura(ex);
		}
	}

	/**
	 * @description Starts an async compare.
	 * @param sourceConnectionId Source connection
	 * @param targetConnectionId Target connection
	 * @param workspaceName FulfillmentWorkspace.Name
	 * @return Session view
	 */
	@AuraEnabled
	public static WD_Types.SessionView startCompare(
		Id sourceConnectionId,
		Id targetConnectionId,
		String workspaceName
	) {
		try {
			CompareRequest req = new CompareRequest();
			req.sourceConnectionId = sourceConnectionId;
			req.targetConnectionId = targetConnectionId;
			req.workspaceName = workspaceName;
			return enqueueCompare(req);
		} catch (Exception ex) {
			throw aura(ex);
		}
	}

	/**
	 * @description Polls session header.
	 * @param sessionId Session Id
	 * @return View
	 */
	@AuraEnabled
	public static WD_Types.SessionView getSession(Id sessionId) {
		try {
			recoverFailedJob(sessionId);
			return toSession(sessionById(sessionId));
		} catch (Exception ex) {
			throw aura(ex);
		}
	}

	/**
	 * @description Diff rows for the datatable.
	 * @param sessionId Session Id
	 * @return Views
	 */
	@AuraEnabled
	public static List<WD_Types.DiffView> listDiffs(Id sessionId) {
		try {
			return toDiffs(diffRows(sessionId));
		} catch (Exception ex) {
			throw aura(ex);
		}
	}

	/**
	 * @description Sets Selected__c on specific rows.
	 * @param sessionId Session Id
	 * @param itemIds Diff Ids
	 * @param selected New Selected__c value
	 * @param selectAll When true, apply to every CREATE/UPDATE row
	 * @return Updated session
	 */
	@AuraEnabled
	public static WD_Types.SessionView setSelected(
		Id sessionId,
		List<Id> itemIds,
		Boolean selected,
		Boolean selectAll
	) {
		try {
			SelectionRequest req = new SelectionRequest();
			req.sessionId = sessionId;
			req.itemIds = itemIds;
			req.selected = selected;
			req.selectAll = selectAll;
			return applySelection(req);
		} catch (Exception ex) {
			throw aura(ex);
		}
	}

	/**
	 * @description Confirm-modal payload including implied parents.
	 * @param sessionId Session Id
	 * @return Preview
	 */
	@AuraEnabled
	public static WD_Types.Preview previewDeploy(Id sessionId) {
		try {
			return buildPreview(sessionId);
		} catch (Exception ex) {
			throw aura(ex);
		}
	}

	/**
	 * @description Enqueues cherry-pick DML on the target.
	 * @param sessionId Session Id
	 * @return Session view
	 */
	@AuraEnabled
	public static WD_Types.SessionView startDeploy(Id sessionId) {
		try {
			return enqueueJob(sessionId, false);
		} catch (Exception ex) {
			throw aura(ex);
		}
	}

	/**
	 * @description Enqueues unlink of selected EXTRA rows on the target.
	 * @param sessionId Session Id
	 * @return Session view
	 */
	@AuraEnabled
	public static WD_Types.SessionView startUnlink(Id sessionId) {
		try {
			return enqueueJob(sessionId, true);
		} catch (Exception ex) {
			throw aura(ex);
		}
	}

	/**
	 * @description Compare inputs from LWC.
	 */
	public class CompareRequest {
		/** @description Source connection Id. */
		@AuraEnabled
		public Id sourceConnectionId { get; set; }
		/** @description Target connection Id. */
		@AuraEnabled
		public Id targetConnectionId { get; set; }
		/** @description FulfillmentWorkspace.Name. */
		@AuraEnabled
		public String workspaceName { get; set; }
	}

	/**
	 * @description Row selection payload.
	 */
	public class SelectionRequest {
		/** @description Session Id. */
		@AuraEnabled
		public Id sessionId { get; set; }
		/** @description Diff Ids. Empty means select-all non-EXTRA. */
		@AuraEnabled
		public List<Id> itemIds { get; set; }
		/** @description New Selected__c value. */
		@AuraEnabled
		public Boolean selected { get; set; }
		/** @description When true, apply to every CREATE/UPDATE row. */
		@AuraEnabled
		public Boolean selectAll { get; set; }
	}

	static WD_Types.SessionView enqueueCompare(CompareRequest req) {
		if (req == null || req.sourceConnectionId == null || req.targetConnectionId == null) {
			throw new WD_Types.AppException('Source and target orgs are required.');
		}
		if (req.sourceConnectionId == req.targetConnectionId) {
			throw new WD_Types.AppException('Source and target must be different orgs.');
		}
		if (String.isBlank(req.workspaceName)) {
			throw new WD_Types.AppException('Workspace name is required.');
		}
		assertDifferentOrgs(req.sourceConnectionId, req.targetConnectionId);
		WD_RecordUtil.assertCreate(WD_Deploy_Session__c.SObjectType);
		WD_Deploy_Session__c session = new WD_Deploy_Session__c(
			Source_Connection__c = req.sourceConnectionId,
			Target_Connection__c = req.targetConnectionId,
			Workspace_Name__c = req.workspaceName,
			Status__c = WD_Constants.SESSION_COMPARING
		);
		insert session;
		Id jobId = System.enqueueJob(new WD_JobQueueable(session.Id));
		session.Async_Job_Id__c = jobId;
		update session;
		return toSession(sessionById(session.Id));
	}

	/**
	 * @description Rejects two connections that log in to the same org, for example This Org and an API login to it.
	 * @param sourceConnectionId Source connection
	 * @param targetConnectionId Target connection
	 */
	public static void assertDifferentOrgs(Id sourceConnectionId, Id targetConnectionId) {
		WD_Org_Connection__c source = WD_OrgGateway.connectionById(sourceConnectionId);
		WD_Org_Connection__c target = WD_OrgGateway.connectionById(targetConnectionId);
		if (
			String.isNotBlank(source.Org_Id__c) &&
			String.isNotBlank(target.Org_Id__c) &&
			WD_RecordUtil.id15(source.Org_Id__c) == WD_RecordUtil.id15(target.Org_Id__c)
		) {
			throw new WD_Types.AppException(
				source.Alias__c + ' and ' + target.Alias__c + ' are the same org. Pick a different target.'
			);
		}
	}

	static WD_Types.SessionView enqueueJob(Id sessionId, Boolean unlink) {
		recoverFailedJob(sessionId);
		WD_Deploy_Session__c session = sessionById(sessionId);
		if (session.Status__c == WD_Constants.SESSION_DEPLOYING || session.Status__c == WD_Constants.SESSION_COMPARING) {
			throw new WD_Types.AppException('A compare or deploy is already running. Wait for it to finish.');
		}
		if (
			session.Status__c != WD_Constants.SESSION_READY &&
			session.Status__c != WD_Constants.SESSION_DONE &&
			session.Status__c != WD_Constants.SESSION_ERROR
		) {
			throw new WD_Types.AppException('Compare must finish before deploy.');
		}
		if (unlink == true) {
			Boolean anyExtra = false;
			for (WD_Diff_Item__c row : diffRows(sessionId)) {
				if (row.Selected__c && row.Change_Type__c == WD_Constants.CHANGE_EXTRA) {
					anyExtra = true;
					break;
				}
			}
			if (!anyExtra) {
				throw new WD_Types.AppException('Tick EXTRA rows first, then confirm unlink.');
			}
		}
		List<WD_Diff_Item__c> run = WD_JobQueueable.runRows(diffRows(sessionId), unlink == true, null);
		WD_JobQueueable.stampCounts(session, run, run.size());
		session.Status__c = WD_Constants.SESSION_DEPLOYING;
		session.Unlink_Run__c = unlink == true;
		session.Async_Job_Id__c = System.enqueueJob(new WD_JobQueueable(session.Id, true));
		update session;
		return toSession(session);
	}

	static void recoverFailedJob(Id sessionId) {
		WD_Deploy_Session__c session = sessionById(sessionId);
		if (
			session.Status__c != WD_Constants.SESSION_DEPLOYING &&
			session.Status__c != WD_Constants.SESSION_COMPARING
		) {
			return;
		}
		if (session.Async_Job_Id__c == null) {
			return;
		}
		List<AsyncApexJob> jobs = [
			SELECT Status, ExtendedStatus
			FROM AsyncApexJob
			WHERE Id = :session.Async_Job_Id__c
			LIMIT 1
		];
		if (jobs.isEmpty()) {
			return;
		}
		String jobStatus = jobs[0].Status;
		if (jobStatus != 'Failed' && jobStatus != 'Aborted') {
			return;
		}
		String detail = String.isBlank(jobs[0].ExtendedStatus)
			? 'Apex job ' + jobStatus
			: jobs[0].ExtendedStatus;
		session.Status__c = WD_Constants.SESSION_ERROR;
		session.Error_Message__c = detail;
		session.Error_Count__c = session.Error_Count__c == null || session.Error_Count__c == 0
			? 1
			: session.Error_Count__c;
		session.Result_Summary__c =
			(session.Result_Summary__c == null ? '' : session.Result_Summary__c + ' · ') +
			'job ' +
			jobStatus +
			': ' +
			detail;
		update session;
	}

	static WD_Types.SessionView applySelection(SelectionRequest req) {
		if (req == null || req.sessionId == null) {
			throw new WD_Types.AppException('Session is required.');
		}
		WD_RecordUtil.assertUpdate(WD_Diff_Item__c.SObjectType);
		Boolean flag = req.selected == true;
		List<WD_Diff_Item__c> rows = diffRows(req.sessionId);
		List<WD_Diff_Item__c> updates = new List<WD_Diff_Item__c>();
		Set<Id> wanted = req.itemIds == null ? new Set<Id>() : new Set<Id>(req.itemIds);
		for (WD_Diff_Item__c row : rows) {
			Boolean match = req.selectAll == true
				? (flag ? WD_RecordUtil.isDeployable(row) && !WD_RecordUtil.isOptIn(row) : true)
				: wanted.contains(row.Id) && (!flag || row.Change_Type__c != WD_Constants.CHANGE_ORDER);
			if (match) {
				row.Selected__c = flag;
				updates.add(row);
			}
		}
		if (!updates.isEmpty()) {
			update updates;
		}
		return toSession(sessionById(req.sessionId));
	}

	static WD_Types.Preview buildPreview(Id sessionId) {
		List<WD_Diff_Item__c> rows = diffRows(sessionId);
		Set<Id> selectedIds = new Set<Id>();
		Map<Id, WD_Diff_Item__c> byId = new Map<Id, WD_Diff_Item__c>();
		for (WD_Diff_Item__c row : rows) {
			byId.put(row.Id, row);
			if (row.Selected__c) {
				selectedIds.add(row.Id);
			}
		}
		List<WD_Diff_Item__c> moving = WD_JobQueueable.withoutEarlierParents(
			WD_WorkspaceApply.expand(rows, selectedIds),
			selectedIds,
			WD_JobQueueable.appliedIds(rows)
		);
		WD_Types.Preview preview = new WD_Types.Preview();
		preview.moving = new List<WD_Types.DiffView>();
		preview.impliedParents = new List<WD_Types.DiffView>();
		for (WD_Diff_Item__c row : moving) {
			WD_Types.DiffView view = toDiff(row);
			preview.moving.add(view);
			if (!selectedIds.contains(row.Id)) {
				preview.impliedParents.add(view);
			}
		}
		return preview;
	}

	static WD_Deploy_Session__c sessionById(Id sessionId) {
		WD_RecordUtil.assertRead(WD_Deploy_Session__c.SObjectType);
		List<WD_Deploy_Session__c> rows = [
			SELECT
				Id, Name, Workspace_Name__c, Status__c, Error_Message__c, Result_Summary__c,
				Create_Count__c, Update_Count__c, Skip_Count__c, Error_Count__c, Selected_Count__c,
				Async_Job_Id__c, Source_Workspace_Id__c, Target_Workspace_Id__c,
				Unlink_Run__c, Workspace_Map_Json__c,
				Source_Connection__r.Alias__c, Target_Connection__r.Alias__c,
				Source_Connection__r.Instance_Url__c, Target_Connection__r.Instance_Url__c
			FROM WD_Deploy_Session__c
			WHERE Id = :sessionId
			LIMIT 1
		];
		if (rows.isEmpty()) {
			throw new WD_Types.AppException('Session not found.');
		}
		return rows[0];
	}

	static List<WD_Diff_Item__c> diffRows(Id sessionId) {
		WD_RecordUtil.assertRead(WD_Diff_Item__c.SObjectType);
		return [
			SELECT
				Id, Item_Key__c, Object_Api_Name__c, Kind__c, Swimlane__c, Record_Name__c,
				Change_Type__c, Global_Key__c, Source_Id__c, Target_Id__c, Differing_Fields__c,
				Notes__c, Selected__c, Sort_Order__c, Deploy_Status__c, Deploy_Message__c,
				Created_By_Name__c, Last_Modified_By_Name__c, Last_Modified_At__c,
				Target_Created_By_Name__c, Target_Last_Modified_By_Name__c, Target_Last_Modified_At__c
			FROM WD_Diff_Item__c
			WHERE Session__c = :sessionId
			ORDER BY Sort_Order__c
		];
	}

	static WD_Types.SessionView toSession(WD_Deploy_Session__c row) {
		WD_Types.SessionView view = new WD_Types.SessionView();
		view.id = row.Id;
		view.name = row.Name;
		view.workspaceName = row.Workspace_Name__c;
		view.status = row.Status__c;
		view.errorMessage = row.Error_Message__c;
		view.resultSummary = row.Result_Summary__c;
		view.createCount = intVal(row.Create_Count__c);
		view.updateCount = intVal(row.Update_Count__c);
		view.skipCount = intVal(row.Skip_Count__c);
		view.errorCount = intVal(row.Error_Count__c);
		view.selectedCount = intVal(row.Selected_Count__c);
		view.sourceAlias = row.Source_Connection__r == null ? null : row.Source_Connection__r.Alias__c;
		view.targetAlias = row.Target_Connection__r == null ? null : row.Target_Connection__r.Alias__c;
		view.sourceWorkspaceId = row.Source_Workspace_Id__c;
		view.targetWorkspaceId = row.Target_Workspace_Id__c;
		view.sourceInstanceUrl = row.Source_Connection__r == null ? null : row.Source_Connection__r.Instance_Url__c;
		view.targetInstanceUrl = row.Target_Connection__r == null ? null : row.Target_Connection__r.Instance_Url__c;
		view.workspaceMissingOnTarget = String.isBlank(row.Target_Workspace_Id__c);
		view.workspaceMapJson = row.Workspace_Map_Json__c;
		view.unlinkRun = row.Unlink_Run__c == true;
		return view;
	}

	static List<WD_Types.DiffView> toDiffs(List<WD_Diff_Item__c> rows) {
		List<WD_Types.DiffView> views = new List<WD_Types.DiffView>();
		for (WD_Diff_Item__c row : rows) {
			views.add(toDiff(row));
		}
		return views;
	}

	@TestVisible
	static WD_Types.DiffView toDiff(WD_Diff_Item__c row) {
		WD_Types.DiffView view = new WD_Types.DiffView();
		view.id = row.Id;
		view.itemKey = row.Item_Key__c;
		view.kind = row.Kind__c;
		view.swimlane = row.Swimlane__c;
		view.recordName = row.Record_Name__c;
		view.changeType = row.Change_Type__c;
		view.globalKey = row.Global_Key__c;
		view.differingFields = row.Differing_Fields__c;
		view.notes = row.Notes__c;
		view.selected = row.Selected__c;
		view.sortOrder = intVal(row.Sort_Order__c);
		view.deployStatus = row.Deploy_Status__c;
		view.deployMessage = row.Deploy_Message__c;
		view.objectApiName = row.Object_Api_Name__c;
		view.sourceId = row.Source_Id__c;
		view.targetId = row.Target_Id__c;
		view.createdByName = row.Created_By_Name__c;
		view.lastModifiedByName = row.Last_Modified_By_Name__c;
		view.lastModifiedAt = row.Last_Modified_At__c;
		view.targetCreatedByName = row.Target_Created_By_Name__c;
		view.targetLastModifiedByName = row.Target_Last_Modified_By_Name__c;
		view.targetLastModifiedAt = row.Target_Last_Modified_At__c;
		if (isOldExtra(row)) {
			view.targetCreatedByName = row.Created_By_Name__c;
			view.targetLastModifiedByName = row.Last_Modified_By_Name__c;
			view.targetLastModifiedAt = row.Last_Modified_At__c;
			view.createdByName = null;
			view.lastModifiedByName = null;
			view.lastModifiedAt = null;
		}
		return view;
	}

	// Compares saved before the target columns existed kept an EXTRA row's target values in the source fields.
	@TestVisible
	static Boolean isOldExtra(WD_Diff_Item__c row) {
		return row.Change_Type__c == WD_Constants.CHANGE_EXTRA &&
			String.isBlank(row.Target_Created_By_Name__c) &&
			String.isBlank(row.Target_Last_Modified_At__c) &&
			(String.isNotBlank(row.Created_By_Name__c) || String.isNotBlank(row.Last_Modified_At__c));
	}

	static Integer intVal(Decimal value) {
		return value == null ? 0 : value.intValue();
	}

	/**
	 * @description Logs the error and returns it as an AuraHandledException with tokens hidden.
	 * @param ex Original error
	 * @return Exception for the LWC
	 */
	public static AuraHandledException aura(Exception ex) {
		String msg = WD_RecordUtil.redactTokens(ex.getMessage());
		try {
			BellLogger.setScenario('Workspace Deployer');
			BellLogger.error('WD_WorkspaceDeployerCtrl', msg, null, ex);
			BellLogger.save();
		} catch (Exception ignore) {
			// Logging must never hide the original error.
		}
		AuraHandledException handled = new AuraHandledException(msg);
		handled.setMessage(msg);
		return handled;
	}
}
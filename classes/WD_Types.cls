/**
 * DTOs returned to the Workspace Deployer LWC. No tokens, passwords, or ciphers.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 * @description Serializable views for connections, sessions, and diff rows.
 */
public with sharing class WD_Types {
	/** @description User-facing failure. */
	public class AppException extends Exception {
	}

	/**
	 * @description Inputs for Authorize (password, session, or OAuth client).
	 */
	public class AuthRequest {
		/** @description Org alias the user typed. */
		@AuraEnabled
		public String alias { get; set; }
		/** @description Login host, usually https://test.salesforce.com. */
		@AuraEnabled
		public String loginUrl { get; set; }
		/** @description My Domain after login. */
		@AuraEnabled
		public String instanceUrl { get; set; }
		/** @description Integration username. */
		@AuraEnabled
		public String username { get; set; }
		/** @description Password without token. */
		@AuraEnabled
		public String password { get; set; }
		/** @description Security token appended to password for SOAP. */
		@AuraEnabled
		public String securityToken { get; set; }
		/** @description Bearer token from sf org display. */
		@AuraEnabled
		public String accessToken { get; set; }
		/** @description Connected App consumer key. */
		@AuraEnabled
		public String clientId { get; set; }
		/** @description Connected App consumer secret. */
		@AuraEnabled
		public String clientSecret { get; set; }
	}

	/**
	 * @description Safe connection row for the org bar.
	 */
	public class ConnectionView {
		/** @description Custom object Id. */
		@AuraEnabled
		public Id id;
		/** @description Alias shown in the picker. */
		@AuraEnabled
		public String alias;
		/** @description New, Connected, Expired, Error. */
		@AuraEnabled
		public String status;
		/** @description Host, Password, Session, OAuth. */
		@AuraEnabled
		public String authType;
		/** @description Authorized username if known. */
		@AuraEnabled
		public String username;
		/** @description Salesforce org Id. */
		@AuraEnabled
		public String orgId;
		/** @description REST instance. */
		@AuraEnabled
		public String instanceUrl;
		/** @description True when this is the app host. */
		@AuraEnabled
		public Boolean isHost;
		/** @description Sandbox vs production login. */
		@AuraEnabled
		public Boolean isSandbox;
		/** @description Last successful auth. */
		@AuraEnabled
		public Datetime lastAuthorizedAt;
		/** @description Last auth or callout error. */
		@AuraEnabled
		public String lastError;
		/** @description Named Credential developer name. */
		@AuraEnabled
		public String namedCredential;
		/** @description True when the saved session is still inside its expiry window. */
		@AuraEnabled
		public Boolean tokenValid;
		/** @description True when this user must paste a token or log in again. */
		@AuraEnabled
		public Boolean needsReauth;
	}

	/**
	 * @description First paint of the app.
	 */
	public class Bootstrap {
		/** @description Known orgs plus saved connections. */
		@AuraEnabled
		public List<ConnectionView> connections;
		/** @description Host organization Id. */
		@AuraEnabled
		public String hostOrgId;
		/** @description Host alias from CMDT. */
		@AuraEnabled
		public String hostAlias;
		/** @description Field the deployer matches records by, from WD_Rule_Api__mdt. */
		@AuraEnabled
		public String keyField;
	}

	/**
	 * @description Compare/deploy session header.
	 */
	public class SessionView {
		/** @description Session Id. */
		@AuraEnabled
		public Id id;
		/** @description Auto number name. */
		@AuraEnabled
		public String name;
		/** @description FulfillmentWorkspace.Name. */
		@AuraEnabled
		public String workspaceName;
		/** @description New through Done/Error. */
		@AuraEnabled
		public String status;
		/** @description Async failure text. */
		@AuraEnabled
		public String errorMessage;
		/** @description CREATE/UPDATE counts after deploy. */
		@AuraEnabled
		public String resultSummary;
		/** @description Missing-in-target count. */
		@AuraEnabled
		public Integer createCount;
		/** @description Field-diff count. */
		@AuraEnabled
		public Integer updateCount;
		/** @description Extra-in-target count. */
		@AuraEnabled
		public Integer skipCount;
		/** @description Deploy errors. */
		@AuraEnabled
		public Integer errorCount;
		/** @description Currently checked rows. */
		@AuraEnabled
		public Integer selectedCount;
		/** @description Source alias. */
		@AuraEnabled
		public String sourceAlias;
		/** @description Target alias. */
		@AuraEnabled
		public String targetAlias;
		/** @description Source FulfillmentWorkspace Id. */
		@AuraEnabled
		public String sourceWorkspaceId;
		/** @description Target FulfillmentWorkspace Id when the plan exists. */
		@AuraEnabled
		public String targetWorkspaceId;
		/** @description Source my-domain URL. */
		@AuraEnabled
		public String sourceInstanceUrl;
		/** @description Target my-domain URL. */
		@AuraEnabled
		public String targetInstanceUrl;
		/** @description True when the workspace Name is absent on the target. */
		@AuraEnabled
		public Boolean workspaceMissingOnTarget;
		/** @description Compact swimlane drawing JSON. */
		@AuraEnabled
		public String workspaceMapJson;
		/** @description True when the running job is unlink extras. */
		@AuraEnabled
		public Boolean unlinkRun;
	}

	/**
	 * @description One cherry-pick row.
	 */
	public class DiffView {
		/** @description Diff item Id. */
		@AuraEnabled
		public Id id;
		/** @description Stable key. */
		@AuraEnabled
		public String itemKey;
		/** @description Swimlane, Step, ExecutionRule, Scenario, etc. */
		@AuraEnabled
		public String kind;
		/** @description Parent swimlane name. */
		@AuraEnabled
		public String swimlane;
		/** @description Record Name. */
		@AuraEnabled
		public String recordName;
		/** @description CREATE, UPDATE, or EXTRA. */
		@AuraEnabled
		public String changeType;
		/** @description Global_Key__c. */
		@AuraEnabled
		public String globalKey;
		/** @description Comma-separated field diffs. */
		@AuraEnabled
		public String differingFields;
		/** @description Why this row exists. */
		@AuraEnabled
		public String notes;
		/** @description User selection. */
		@AuraEnabled
		public Boolean selected;
		/** @description Display order. */
		@AuraEnabled
		public Integer sortOrder;
		/** @description Last deploy action. */
		@AuraEnabled
		public String deployStatus;
		/** @description Last deploy error. */
		@AuraEnabled
		public String deployMessage;
		/** @description sObject API name. */
		@AuraEnabled
		public String objectApiName;
		/** @description Source record Id. */
		@AuraEnabled
		public String sourceId;
		/** @description Target record Id when matched. */
		@AuraEnabled
		public String targetId;
		/** @description CreatedBy.Name on the source. */
		@AuraEnabled
		public String createdByName;
		/** @description LastModifiedBy.Name on the source. */
		@AuraEnabled
		public String lastModifiedByName;
		/** @description LastModifiedDate on the source. */
		@AuraEnabled
		public String lastModifiedAt;
		/** @description CreatedBy.Name on the target. */
		@AuraEnabled
		public String targetCreatedByName;
		/** @description LastModifiedBy.Name on the target. */
		@AuraEnabled
		public String targetLastModifiedByName;
		/** @description LastModifiedDate on the target. */
		@AuraEnabled
		public String targetLastModifiedAt;
	}

	/**
	 * @description Confirm-modal payload: selected rows plus required parents.
	 */
	public class Preview {
		/** @description Rows the user checked. */
		@AuraEnabled
		public List<DiffView> moving;
		/** @description Parents that must be created first. */
		@AuraEnabled
		public List<DiffView> impliedParents;
	}
}
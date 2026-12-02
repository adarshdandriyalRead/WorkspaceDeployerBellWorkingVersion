/**
 * Reads Current Org through its own API when a saved login for it is live.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-04
 * @group P2O Team
 * @description Apex only sees fields up to the class API version, so a field Salesforce adds later is invisible to
 * WD_LocalOrgPort. The API port asks the org for its newest version, so those fields are read and copied.
 */
public with sharing class WD_HostApi {
	@TestVisible
	static String mockOrgDomain;

	/**
	 * @description Port for reading a workspace source. Current Org uses a live saved login for this same org when
	 * there is one; otherwise, and for every other org, the port is the one WD_OrgGateway.portFor returns.
	 * @param connectionId WD_Org_Connection__c Id
	 * @return Org port
	 */
	public static WD_OrgPort sourcePortFor(Id connectionId) {
		WD_OrgPort port = WD_OrgGateway.portFor(connectionId);
		if (!(port instanceof WD_LocalOrgPort)) {
			return port;
		}
		WD_OrgPort viaApi = livePort();
		return viaApi == null ? port : viaApi;
	}

	// No refresh and no DML: callouts follow in the same job. A token that fails one query is not used.
	@TestVisible
	static WD_OrgPort livePort() {
		WD_RecordUtil.assertRead(WD_Org_Connection__c.SObjectType);
		for (WD_Org_Connection__c row : [
			SELECT Org_Id__c, Status__c, Named_Credential__c, Instance_Url__c, Token_Cipher__c, Token_Expires_At__c,
				Last_Error__c
			FROM WD_Org_Connection__c
			WHERE OwnerId = :UserInfo.getUserId() AND Auth_Type__c != :WD_Constants.AUTH_HOST
			WITH SYSTEM_MODE
			ORDER BY Last_Authorized_At__c DESC NULLS LAST
		]) {
			WD_OrgPort port = usable(row) ? opened(row) : null;
			if (port != null) {
				return port;
			}
		}
		return null;
	}

	@TestVisible
	static Boolean usable(WD_Org_Connection__c row) {
		String err = row.Last_Error__c == null ? '' : row.Last_Error__c.toLowerCase();
		return WD_RecordUtil.id15(row.Org_Id__c) == WD_RecordUtil.id15(UserInfo.getOrganizationId()) &&
			row.Status__c == WD_Constants.STATUS_CONNECTED &&
			String.isNotBlank(row.Token_Cipher__c) &&
			!err.contains('expired') &&
			!err.contains('unauthorized') &&
			!err.contains('invalid_session') &&
			(row.Token_Expires_At__c == null || row.Token_Expires_At__c > Datetime.now().addMinutes(2)) &&
			pointsHere(row.Named_Credential__c);
	}

	static WD_OrgPort opened(WD_Org_Connection__c row) {
		WD_RemoteOrgPort port = new WD_RemoteOrgPort(
				row.Named_Credential__c,
				WD_OrgGateway.decrypt(row.Token_Cipher__c),
				WD_Constants.API_VERSION,
				row.Instance_Url__c
			)
			.asHost();
		try {
			port.query('SELECT Id FROM Organization LIMIT 1');
			return port;
		} catch (Exception ex) {
			return null;
		}
	}

	static Boolean pointsHere(String credential) {
		if (String.isBlank(credential)) {
			return false;
		}
		List<NamedCredential> rows = [
			SELECT Endpoint
			FROM NamedCredential
			WHERE DeveloperName = :credential
			WITH SYSTEM_MODE
			LIMIT 1
		];
		if (rows.isEmpty() || String.isBlank(rows[0].Endpoint)) {
			return false;
		}
		String domain = String.isNotBlank(mockOrgDomain) ? mockOrgDomain : URL.getOrgDomainUrl().toExternalForm();
		return hostOf(rows[0].Endpoint) == hostOf(domain);
	}

	static String hostOf(String url) {
		return url.toLowerCase().removeStart('https://').removeStart('http://').substringBefore('/');
	}
}
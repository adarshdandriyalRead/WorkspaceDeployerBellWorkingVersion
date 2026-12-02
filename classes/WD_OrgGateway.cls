/**
 * Org bar: host auto-connect, password/session authorize, Named Credential ports.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 * @description Builds WD_OrgPort instances; never returns ciphers to the UI.
 */
public with sharing class WD_OrgGateway {
	@TestVisible
	static WD_OrgPort mockPort;
	@TestVisible
	static Map<Id, WD_OrgPort> mockPorts = new Map<Id, WD_OrgPort>();
	@TestVisible
	static String mockConsumerKey;
	@TestVisible
	static String mockHostOrgId;

	/**
	 * @description Known orgs plus this user's saved connections.
	 * @return Bootstrap for the LWC org bar
	 */
	public static WD_Types.Bootstrap bootstrap() {
		WD_RecordUtil.assertRead(WD_Org_Connection__c.SObjectType);
		WD_Types.Bootstrap boot = new WD_Types.Bootstrap();
		boot.hostOrgId = UserInfo.getOrganizationId();
		boot.hostAlias = hostAlias();
		boot.keyField = WD_KeyField.name();
		ensureHostConnection();
		boot.connections = mergeViews();
		return boot;
	}

	/**
	 * @description SOAP login and encrypted token store.
	 * @param req Alias, login URL, username, password, token
	 * @return Saved connection view
	 */
	public static WD_Types.ConnectionView authorizePassword(WD_Types.AuthRequest req) {
		validateAlias(req);
		if (String.isBlank(req.username) || String.isBlank(req.password)) {
			throw new WD_Types.AppException('Username and password are required.');
		}
		String loginUrl = defaultLogin(req.loginUrl);
		String combined = req.password + (req.securityToken == null ? '' : req.securityToken);
		Map<String, String> login = soapLogin(loginUrl, req.username, combined);
		String orgId = verifyLogin(req.alias, login.get('sessionId'), login.get('instanceUrl'));
		String loginOrg = login.get('organizationId');
		if (String.isNotBlank(loginOrg) && WD_RecordUtil.id15(loginOrg) != WD_RecordUtil.id15(orgId)) {
			throw new WD_Types.AppException(
				req.username + ' logs in to org ' + loginOrg + ', but ' + namedCredentialForAlias(req.alias) +
					' points at org ' + orgId + '. Check the alias and login URL.'
			);
		}
		login.put('organizationId', orgId);
		AuthBundle bundle = new AuthBundle();
		bundle.req = req;
		bundle.login = login;
		bundle.authType = WD_Constants.AUTH_PASSWORD;
		bundle.secretPlain = combined;
		return persistAuth(bundle);
	}

	/**
	 * @description Stores a pasted access token (sf org display).
	 * @param req Alias, instance URL, access token
	 * @return Saved connection view
	 */
	public static WD_Types.ConnectionView authorizeSession(WD_Types.AuthRequest req) {
		validateAlias(req);
		if (String.isBlank(req.accessToken) || String.isBlank(req.instanceUrl)) {
			throw new WD_Types.AppException('Instance URL and access token are required.');
		}
		String token = req.accessToken.trim();
		String instanceUrl = trimInstance(req.instanceUrl.trim());
		Map<String, String> login = new Map<String, String>{
			'sessionId' => token,
			'instanceUrl' => instanceUrl,
			'organizationId' => verifyLogin(req.alias, token, instanceUrl),
			'userName' => req.username
		};
		AuthBundle bundle = new AuthBundle();
		bundle.req = req;
		bundle.login = login;
		bundle.authType = WD_Constants.AUTH_SESSION;
		return persistAuth(bundle);
	}

	/**
	 * @description Port for an authorized connection. Host uses local DML.
	 * @param connectionId WD_Org_Connection__c Id
	 * @return Org port
	 */
	public static WD_OrgPort portFor(Id connectionId) {
		if (mockPorts.containsKey(connectionId)) {
			return mockPorts.get(connectionId);
		}
		if (mockPort != null) {
			return mockPort;
		}
		WD_Org_Connection__c row = connectionById(connectionId);
		if (row.Auth_Type__c == WD_Constants.AUTH_HOST) {
			return new WD_LocalOrgPort();
		}
		if (row.Status__c != WD_Constants.STATUS_CONNECTED) {
			throw new WD_Types.AppException(
				row.Alias__c +
					' is not connected. Open Org status, Authorize ' +
					row.Alias__c +
					', paste Access Token and Instance URL from sf org display, then Connect with access token.'
			);
		}
		String token = refreshToken(row);
		return new WD_RemoteOrgPort(namedCredentialFor(row), token, apiVersion(), row.Instance_Url__c);
	}

	/** @description What to do when this org cannot open a Lightning session to itself. */
	public static final String HOST_LIGHTNING_HINT =
		'To save Lightning rules on this org, open Org status and connect this org under its own alias with an ' +
		'Access Token and Instance URL from sf org display, then deploy again';

	/**
	 * @description Session for Lightning calls back into this org. A saved, unexpired token for this org wins,
	 * because it is a full API session; else the running user's session. Never refreshes, since a refresh writes
	 * the connection row and Lightning calls must run before any write in the job.
	 * @return Session Id or access token
	 */
	public static String hostLightningToken() {
		WD_RecordUtil.assertRead(WD_Org_Connection__c.SObjectType);
		String hostId = WD_RecordUtil.id15(UserInfo.getOrganizationId());
		for (WD_Org_Connection__c row : [
			SELECT Org_Id__c, Auth_Type__c, Status__c, Token_Cipher__c, Token_Expires_At__c
			FROM WD_Org_Connection__c
			WHERE OwnerId = :UserInfo.getUserId() AND Auth_Type__c != :WD_Constants.AUTH_HOST
		]) {
			if (
				WD_RecordUtil.id15(row.Org_Id__c) == hostId &&
				row.Status__c == WD_Constants.STATUS_CONNECTED &&
				String.isNotBlank(row.Token_Cipher__c) &&
				(row.Token_Expires_At__c == null || row.Token_Expires_At__c > Datetime.now().addMinutes(2))
			) {
				return decrypt(row.Token_Cipher__c);
			}
		}
		String sid = String.isNotBlank(mockHostSession) ? mockHostSession : UserInfo.getSessionId();
		if (String.isBlank(sid)) {
			throw new WD_Types.AppException('Lightning session: this job has no session. ' + HOST_LIGHTNING_HINT);
		}
		return sid;
	}

	@TestVisible
	static String mockHostSession;

	/**
	 * @description Port that writes this org through its own REST API. Apex DML cannot save Context Service
	 * records (ContextAttribute, ContextTag, mappings), so context deploys to this org go through the API like any
	 * connected org, using the WD_ Named Credential whose endpoint is this org's My Domain.
	 * @return Remote port bound to this org
	 */
	public static WD_OrgPort hostRestPort() {
		String domain = String.isNotBlank(mockOrgDomain) ? mockOrgDomain : URL.getOrgDomainUrl().toExternalForm();
		String credential = selfCredential(domain);
		if (credential == null) {
			throw new WD_Types.AppException(
				'Context records cannot be saved with Apex on this org, so the app saves them through this org\'s ' +
					'API and needs a WD_ Named Credential (and Remote Site Setting) for ' + domain +
					'. Deploy one, then deploy again. Nothing was changed.'
			);
		}
		return new WD_RemoteOrgPort(credential, hostLightningToken(), apiVersion(), domain);
	}

	@TestVisible
	static String selfCredential(String domain) {
		// Filtered here: a LIKE 'WD\_%' filter on NamedCredential returns no rows from Apex.
		for (NamedCredential nc : [SELECT DeveloperName, Endpoint FROM NamedCredential ORDER BY DeveloperName]) {
			if (
				nc.DeveloperName.startsWithIgnoreCase('WD_') &&
				String.isNotBlank(nc.Endpoint) &&
				hostOf(nc.Endpoint) == hostOf(domain)
			) {
				return nc.DeveloperName;
			}
		}
		return null;
	}

	/**
	 * @description Loads a connection the user can read.
	 * @param connectionId Record Id
	 * @return Row
	 */
	public static WD_Org_Connection__c connectionById(Id connectionId) {
		WD_RecordUtil.assertRead(WD_Org_Connection__c.SObjectType);
		List<WD_Org_Connection__c> rows = [
			SELECT
				Id, Name, Alias__c, Login_Url__c, Instance_Url__c, Org_Id__c, Username__c,
				Auth_Type__c, Named_Credential__c, Token_Cipher__c, Refresh_Cipher__c,
				Secret_Cipher__c, Token_Expires_At__c, Last_Authorized_At__c, Status__c,
				Last_Error__c, Is_Sandbox__c
			FROM WD_Org_Connection__c
			WHERE Id = :connectionId
			LIMIT 1
		];
		if (rows.isEmpty()) {
			throw new WD_Types.AppException('Connection not found.');
		}
		return rows[0];
	}

	/**
	 * @description Maps a connection row to a UI view (no secrets).
	 * @param row Connection
	 * @return View
	 */
	public static WD_Types.ConnectionView toView(WD_Org_Connection__c row) {
		WD_Types.ConnectionView view = new WD_Types.ConnectionView();
		view.id = row.Id;
		view.alias = row.Alias__c;
		view.status = row.Status__c;
		view.authType = row.Auth_Type__c;
		view.username = row.Username__c;
		view.orgId = row.Org_Id__c;
		view.instanceUrl = row.Instance_Url__c;
		view.isHost = row.Auth_Type__c == WD_Constants.AUTH_HOST;
		view.isSandbox = row.Is_Sandbox__c;
		view.lastAuthorizedAt = row.Last_Authorized_At__c;
		view.lastError = row.Last_Error__c;
		view.namedCredential = row.Named_Credential__c;
		view.tokenValid = tokenIsValid(row);
		view.needsReauth = !view.isHost && !view.tokenValid;
		if (view.needsReauth && row.Id != null && row.Status__c == WD_Constants.STATUS_CONNECTED) {
			view.status = 'Expired';
		}
		return view;
	}

	/**
	 * @description Live-checks a saved remote session. Does not prompt; the LWC opens Authorize.
	 * @param connectionId WD_Org_Connection__c Id
	 * @return Updated view (Expired when the token is dead)
	 */
	public static WD_Types.ConnectionView ping(Id connectionId) {
		WD_Org_Connection__c row = connectionById(connectionId);
		if (row.Auth_Type__c == WD_Constants.AUTH_HOST) {
			return toView(row);
		}
		if (String.isBlank(row.Token_Cipher__c) || row.Status__c != WD_Constants.STATUS_CONNECTED) {
			return toView(row);
		}
		try {
			portFor(connectionId).query('SELECT Id FROM User LIMIT 1');
			return toView(connectionById(connectionId));
		} catch (Exception ex) {
			markExpired(connectionById(connectionId), ex.getMessage());
			return toView(connectionById(connectionId));
		}
	}

	static void markExpired(WD_Org_Connection__c row, String message) {
		if (row == null || row.Id == null) {
			return;
		}
		row.Status__c = 'Expired';
		row.Last_Error__c = String.isBlank(message) ? 'session expired' : message;
		update row;
	}

	static Boolean tokenIsValid(WD_Org_Connection__c row) {
		if (row == null) {
			return false;
		}
		if (row.Auth_Type__c == WD_Constants.AUTH_HOST) {
			return true;
		}
		if (row.Id == null || row.Status__c != WD_Constants.STATUS_CONNECTED || String.isBlank(row.Token_Cipher__c) || hasAuthError(row)) {
			return false;
		}
		if (canSilentRefresh(row)) {
			return true;
		}
		return row.Token_Expires_At__c == null || row.Token_Expires_At__c > Datetime.now();
	}

	static Boolean hasAuthError(WD_Org_Connection__c row) {
		String err = row.Last_Error__c == null ? '' : row.Last_Error__c.toLowerCase();
		return err.contains('expired') || err.contains('unauthorized') || err.contains('invalid_session');
	}

	static Boolean canSilentRefresh(WD_Org_Connection__c row) {
		return (row.Auth_Type__c == WD_Constants.AUTH_OAUTH && String.isNotBlank(row.Refresh_Cipher__c)) ||
			(row.Auth_Type__c == WD_Constants.AUTH_PASSWORD && String.isNotBlank(row.Secret_Cipher__c));
	}

	@TestVisible
	static Map<String, String> soapLogin(String loginUrl, String username, String password) {
		HttpRequest req = new HttpRequest();
		req.setEndpoint('callout:' + loginCredential(loginUrl) + '/services/Soap/u/' + WD_Constants.API_VERSION);
		req.setMethod('POST');
		req.setHeader('Content-Type', 'text/xml; charset=UTF-8');
		req.setHeader('SOAPAction', 'login');
		req.setTimeout(120000);
		req.setBody(loginEnvelope(username, password));
		HttpResponse res = new Http().send(req);
		if (res.getStatusCode() >= 300 || (res.getBody() != null && res.getBody().contains('<faultcode>'))) {
			throw new WD_Types.AppException(loginFault(username, xmlTag(res.getBody(), 'faultstring'), res.getStatusCode()));
		}
		return parseLogin(res.getBody());
	}

	@TestVisible
	static String loginFault(String username, String fault, Integer status) {
		String reason = String.isBlank(fault) ? 'HTTP ' + status : fault;
		String advice = 'Check the username, password and security token.';
		if (reason.containsIgnoreCase('INVALID_LOGIN')) {
			advice =
				'Check the sandbox username (it ends in the sandbox name), the password, and the security token. ' +
				'If ' + username + ' signs in with SSO only, use Access token or Log in to this org instead.';
		} else if (reason.containsIgnoreCase('login()') || reason.containsIgnoreCase('INVALID_OPERATION')) {
			advice = 'SOAP login is turned off for that org. Use Access token or Log in to this org instead.';
		} else if (reason.containsIgnoreCase('LOGIN_MUST_USE_SECURITY_TOKEN')) {
			advice = 'Add the security token for ' + username + ' (Settings > Reset My Security Token).';
		}
		return 'Salesforce rejected the login for ' + username + ': ' + reason + '. ' + advice + ' Nothing was saved.';
	}

	static WD_Types.ConnectionView persistAuth(AuthBundle bundle) {
		WD_RecordUtil.assertCreate(WD_Org_Connection__c.SObjectType);
		WD_RecordUtil.assertUpdate(WD_Org_Connection__c.SObjectType);
		WD_Org_Connection__c row = existingByAlias(bundle.req.alias);
		if (row.Id == null) {
			row.Alias__c = bundle.req.alias;
			row.Name = bundle.req.alias;
		}
		applyLogin(row, bundle);
		if (row.Id == null) {
			insert row;
		} else {
			update row;
		}
		return toView(row);
	}

	static void applyLogin(WD_Org_Connection__c row, AuthBundle bundle) {
		row.Auth_Type__c = bundle.authType;
		row.Login_Url__c = defaultLogin(bundle.req.loginUrl);
		row.Instance_Url__c = bundle.login.get('instanceUrl');
		row.Org_Id__c = bundle.login.get('organizationId');
		row.Username__c = firstNonBlank(bundle.login.get('userName'), bundle.req.username);
		row.Token_Cipher__c = WD_OrgGateway.encrypt(bundle.login.get('sessionId'));
		row.Refresh_Cipher__c = WD_OrgGateway.encrypt(bundle.refreshPlain);
		row.Secret_Cipher__c = WD_OrgGateway.encrypt(bundle.secretPlain);
		row.Token_Expires_At__c = Datetime.now().addMinutes(90);
		row.Last_Authorized_At__c = Datetime.now();
		row.Status__c = WD_Constants.STATUS_CONNECTED;
		row.Last_Error__c = '';
		row.Is_Sandbox__c = WD_RecordUtil.isSandboxOrg(row.Instance_Url__c, row.Login_Url__c);
		row.Named_Credential__c = namedCredentialFor(row);
	}

	class AuthBundle {
		WD_Types.AuthRequest req;
		Map<String, String> login;
		String authType;
		String secretPlain;
		String refreshPlain;
	}

	static void ensureHostConnection() {
		WD_RecordUtil.assertCreate(WD_Org_Connection__c.SObjectType);
		String alias = hostAlias();
		WD_Org_Connection__c row = existingHost();
		row.Name = alias;
		row.Alias__c = alias;
		row.Auth_Type__c = WD_Constants.AUTH_HOST;
		row.Status__c = WD_Constants.STATUS_CONNECTED;
		row.Org_Id__c = UserInfo.getOrganizationId();
		row.Username__c = UserInfo.getUserName();
		row.Instance_Url__c = URL.getOrgDomainUrl().toExternalForm();
		Organization org = [SELECT IsSandbox FROM Organization LIMIT 1];
		row.Is_Sandbox__c = org.IsSandbox;
		row.Login_Url__c = org.IsSandbox ? 'https://test.salesforce.com' : 'https://login.salesforce.com';
		row.Last_Authorized_At__c = Datetime.now();
		row.Named_Credential__c = '';
		if (row.Id == null) {
			insert row;
		} else {
			update row;
		}
	}

	static List<WD_Types.ConnectionView> mergeViews() {
		Map<String, WD_Types.ConnectionView> byAlias = new Map<String, WD_Types.ConnectionView>();
		for (WD_Org_Connection__c row : [
			SELECT
				Id, Alias__c, Status__c, Auth_Type__c, Username__c, Org_Id__c, Instance_Url__c,
				Is_Sandbox__c, Last_Authorized_At__c, Last_Error__c, Named_Credential__c,
				Token_Expires_At__c, Token_Cipher__c, Refresh_Cipher__c, Secret_Cipher__c
			FROM WD_Org_Connection__c
			WHERE OwnerId = :UserInfo.getUserId()
			ORDER BY Alias__c
		]) {
			byAlias.put(WD_RecordUtil.normKey(row.Alias__c), toView(row));
		}
		List<WD_Types.ConnectionView> out = new List<WD_Types.ConnectionView>(byAlias.values());
		out.addAll(credentialPlaceholders(byAlias));
		return out;
	}

	static WD_Org_Connection__c existingByAlias(String alias) {
		List<WD_Org_Connection__c> rows = [
			SELECT
				Id, Name, Alias__c, Login_Url__c, Instance_Url__c, Org_Id__c, Username__c,
				Auth_Type__c, Named_Credential__c, Token_Cipher__c, Refresh_Cipher__c, Secret_Cipher__c,
				Token_Expires_At__c, Last_Authorized_At__c, Status__c, Last_Error__c, Is_Sandbox__c
			FROM WD_Org_Connection__c
			WHERE Alias__c = :alias AND OwnerId = :UserInfo.getUserId()
			LIMIT 1
		];
		return rows.isEmpty() ? new WD_Org_Connection__c() : rows[0];
	}

	static String refreshToken(WD_Org_Connection__c row) {
		if (row.Token_Expires_At__c != null && row.Token_Expires_At__c > Datetime.now().addMinutes(2)) {
			return WD_OrgGateway.decrypt(row.Token_Cipher__c);
		}
		if (row.Auth_Type__c == WD_Constants.AUTH_PASSWORD && String.isNotBlank(row.Secret_Cipher__c)) {
			Map<String, String> login = soapLogin(
				row.Login_Url__c,
				row.Username__c,
				WD_OrgGateway.decrypt(row.Secret_Cipher__c)
			);
			row.Token_Cipher__c = WD_OrgGateway.encrypt(login.get('sessionId'));
			row.Instance_Url__c = login.get('instanceUrl');
			row.Token_Expires_At__c = Datetime.now().addMinutes(90);
			row.Status__c = WD_Constants.STATUS_CONNECTED;
			update row;
			return login.get('sessionId');
		}
		if (row.Auth_Type__c == WD_Constants.AUTH_OAUTH && String.isNotBlank(row.Refresh_Cipher__c)) {
			return refreshOAuth(row);
		}
		throw new WD_Types.AppException(
			row.Alias__c +
				' session expired. Open Org status, Authorize ' +
				row.Alias__c +
				', paste a fresh Access Token and Instance URL from sf org display, then Connect with access token.'
		);
	}

	/**
	 * @description Proves a new session works on the alias's Named Credential before it is saved.
	 * @param alias Org alias
	 * @param sessionId Access token or SOAP session Id
	 * @param instanceUrl My Domain URL for Lightning calls
	 * @return Org Id the session belongs to
	 */
	@TestVisible
	static String verifyLogin(String alias, String sessionId, String instanceUrl) {
		String credential = namedCredentialForAlias(alias);
		if (!credentialExists(credential)) {
			throw new WD_Types.AppException(
				'No Named Credential ' + credential + ' on this org, so the app cannot call ' + alias +
					'. Deploy ' + credential + ' and its Remote Site Settings for ' + alias +
					' (or pick the alias from the list), then connect again. Nothing was saved.'
			);
		}
		List<Map<String, Object>> rows;
		try {
			rows = new WD_RemoteOrgPort(credential, sessionId, apiVersion(), instanceUrl)
				.query('SELECT Id FROM Organization LIMIT 1');
		} catch (Exception ex) {
			String reason = ex.getMessage() == null ? '' : ex.getMessage();
			if (reason.contains('session expired')) {
				reason = 'Salesforce rejected it (invalid, expired, or for a different org)';
			}
			throw new WD_Types.AppException(
				'Could not connect to ' + alias + ' through ' + credential + ': ' + reason +
					'. Nothing was saved. Run sf org display -o ' + alias +
					' and paste a fresh Access Token and Instance URL, or check the username and password.'
			);
		}
		String orgId = rows.isEmpty() ? '' : WD_RecordUtil.strVal(rows[0], 'Id');
		if (String.isBlank(orgId)) {
			throw new WD_Types.AppException(
				'Could not connect to ' + alias + ' through ' + credential + ': no org was returned. Nothing was saved.'
			);
		}
		if (isHostOrg(orgId) && !credentialPointsHere(credential)) {
			throw new WD_Types.AppException(
				'That login is for this org, not ' + alias + '. Use a ' + alias + ' user or token.'
			);
		}
		return orgId;
	}

	@TestVisible
	static String mockOrgDomain;

	/**
	 * @description True when the Named Credential calls this org's own My Domain, so a login for this org under that
	 * alias is used through the API like any other org.
	 */
	static Boolean credentialPointsHere(String credential) {
		List<NamedCredential> rows = [SELECT Endpoint FROM NamedCredential WHERE DeveloperName = :credential LIMIT 1];
		if (rows.isEmpty() || String.isBlank(rows[0].Endpoint)) {
			return false;
		}
		String domain = String.isNotBlank(mockOrgDomain) ? mockOrgDomain : URL.getOrgDomainUrl().toExternalForm();
		return hostOf(rows[0].Endpoint) == hostOf(domain);
	}

	static String hostOf(String url) {
		return url.toLowerCase().removeStart('https://').removeStart('http://').substringBefore('/');
	}

	static String namedCredentialForAlias(String alias) {
		WD_Org_Connection__c row = existingByAlias(alias);
		return row.Id == null ? credentialName(alias) : namedCredentialFor(row);
	}

	static String namedCredentialFor(WD_Org_Connection__c row) {
		if (String.isNotBlank(row.Named_Credential__c)) {
			return row.Named_Credential__c;
		}
		return credentialName(row.Alias__c);
	}

	/**
	 * @description WD_ + alias with non-alphanumerics as underscores, spelled the way the Named Credential is.
	 * Callouts match the credential name case-sensitively, so Bell-QAatlantic must still reach WD_Bell_QaAtlantic.
	 */
	static String credentialName(String alias) {
		String token = alias == null ? '' : alias.trim().replaceAll('[^a-zA-Z0-9]', '_');
		if (String.isBlank(token)) {
			throw new WD_Types.AppException('Alias is required.');
		}
		String wanted = 'WD_' + token;
		for (NamedCredential nc : [SELECT DeveloperName FROM NamedCredential WHERE DeveloperName = :wanted LIMIT 1]) {
			return nc.DeveloperName;
		}
		return wanted;
	}

	static Boolean credentialExists(String name) {
		return String.isNotBlank(name) && ![SELECT Id FROM NamedCredential WHERE DeveloperName = :name LIMIT 1].isEmpty();
	}

	/**
	 * @description Not-yet-connected rows for every WD_ Named Credential without a saved connection, so an org
	 * whose credential was deployed shows up in the pickers as Needs token.
	 */
	static List<WD_Types.ConnectionView> credentialPlaceholders(Map<String, WD_Types.ConnectionView> saved) {
		Set<String> taken = new Set<String>();
		for (WD_Types.ConnectionView view : saved.values()) {
			taken.add(WD_RecordUtil.normKey(view.namedCredential));
			taken.add(WD_RecordUtil.normKey('WD_' + (view.alias == null ? '' : view.alias.trim().replaceAll('[^a-zA-Z0-9]', '_'))));
		}
		List<WD_Types.ConnectionView> out = new List<WD_Types.ConnectionView>();
		for (NamedCredential nc : [SELECT DeveloperName, Endpoint FROM NamedCredential ORDER BY DeveloperName]) {
			if (
				!nc.DeveloperName.startsWithIgnoreCase('WD_') ||
				nc.DeveloperName == WD_Constants.NC_TEST_LOGIN ||
				nc.DeveloperName == WD_Constants.NC_PROD_LOGIN ||
				taken.contains(WD_RecordUtil.normKey(nc.DeveloperName))
			) {
				continue;
			}
			WD_Types.ConnectionView view = new WD_Types.ConnectionView();
			view.alias = nc.DeveloperName.removeStart('WD_').replace('_', '-');
			view.status = 'Not connected';
			view.instanceUrl = nc.Endpoint;
			view.namedCredential = nc.DeveloperName;
			view.isHost = false;
			view.tokenValid = false;
			view.needsReauth = true;
			out.add(view);
		}
		return out;
	}

	/** @description Name of the org the app runs in, in the org bar and every list. */
	public static final String HOST_ALIAS = 'Current Org';

	static String hostAlias() {
		return HOST_ALIAS;
	}

	// Older rows are called This Org; they are renamed in place so sessions that point at them keep working.
	static WD_Org_Connection__c existingHost() {
		List<WD_Org_Connection__c> rows = [
			SELECT
				Id, Name, Alias__c, Login_Url__c, Instance_Url__c, Org_Id__c, Username__c,
				Auth_Type__c, Named_Credential__c, Token_Cipher__c, Refresh_Cipher__c, Secret_Cipher__c,
				Token_Expires_At__c, Last_Authorized_At__c, Status__c, Last_Error__c, Is_Sandbox__c
			FROM WD_Org_Connection__c
			WHERE Auth_Type__c = :WD_Constants.AUTH_HOST AND OwnerId = :UserInfo.getUserId()
			ORDER BY CreatedDate
			LIMIT 1
		];
		return rows.isEmpty() ? new WD_Org_Connection__c() : rows[0];
	}

	static Boolean isHostOrg(String orgId) {
		if (String.isBlank(orgId)) {
			return false;
		}
		return Id.valueOf(orgId) == UserInfo.getOrganizationId();
	}

	static void validateAlias(WD_Types.AuthRequest req) {
		if (req == null || String.isBlank(req.alias)) {
			throw new WD_Types.AppException('Alias is required.');
		}
		if (WD_RecordUtil.normKey(req.alias) == WD_RecordUtil.normKey(hostAlias())) {
			throw new WD_Types.AppException('The host org is already connected.');
		}
	}

	static String defaultLogin(String loginUrl) {
		return String.isBlank(loginUrl) ? 'https://test.salesforce.com' : loginUrl.trim();
	}

	static String loginCredential(String loginUrl) {
		String url = defaultLogin(loginUrl).toLowerCase();
		if (url.contains('login.salesforce.com')) {
			return WD_Constants.NC_PROD_LOGIN;
		}
		return WD_Constants.NC_TEST_LOGIN;
	}

	static String loginEnvelope(String username, String password) {
		return ''
			+ '<?xml version="1.0" encoding="utf-8"?>'
			+ '<env:Envelope xmlns:xsd="http://www.w3.org/2001/XMLSchema" '
			+ 'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" '
			+ 'xmlns:env="http://schemas.xmlsoap.org/soap/envelope/">'
			+ '<env:Body><n1:login xmlns:n1="urn:partner.soap.sforce.com">'
			+ '<n1:username>' + xmlEscape(username) + '</n1:username>'
			+ '<n1:password>' + xmlEscape(password) + '</n1:password>'
			+ '</n1:login></env:Body></env:Envelope>';
	}

	static Map<String, String> parseLogin(String xmlBody) {
		Map<String, String> parsed = new Map<String, String>();
		parsed.put('sessionId', xmlTag(xmlBody, 'sessionId'));
		String serverUrl = xmlTag(xmlBody, 'serverUrl');
		parsed.put('instanceUrl', trimInstance(serverUrl));
		parsed.put('organizationId', xmlTag(xmlBody, 'organizationId'));
		parsed.put('userName', xmlTag(xmlBody, 'userName'));
		if (String.isBlank(parsed.get('sessionId'))) {
			throw new WD_Types.AppException('Login succeeded but no session Id was returned.');
		}
		return parsed;
	}

	static String xmlTag(String xmlBody, String tag) {
		if (String.isBlank(xmlBody)) {
			return '';
		}
		Pattern p = Pattern.compile('<' + tag + '>([^<]*)</' + tag + '>');
		Matcher m = p.matcher(xmlBody);
		return m.find() ? m.group(1) : '';
	}

	static String xmlEscape(String value) {
		if (value == null) {
			return '';
		}
		return value.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;');
	}

	static String trimInstance(String serverUrl) {
		if (String.isBlank(serverUrl)) {
			return '';
		}
		Integer idx = serverUrl.indexOf('/services/');
		return idx < 0 ? serverUrl : serverUrl.substring(0, idx);
	}

	static String firstNonBlank(String left, String right) {
		return String.isNotBlank(left) ? left : right;
	}

	static String apiVersion() {
		WD_Deployer_Config__c cfg = WD_Deployer_Config__c.getOrgDefaults();
		String ver =
			cfg != null && String.isNotBlank(cfg.Api_Version__c)
				? cfg.Api_Version__c
				: WD_Constants.API_VERSION;
		try {
			if (Decimal.valueOf(ver) < 67) {
				return WD_Constants.API_VERSION;
			}
		} catch (Exception ignore) {
			return WD_Constants.API_VERSION;
		}
		return ver;
	}

	/**
	 * @description Salesforce authorize URL for the alias. Browser login returns an access token.
	 * @param alias Org alias the user typed
	 * @return Full /services/oauth2/authorize URL
	 */
	public static String oauthAuthorizeUrl(String alias) {
		WD_Types.AuthRequest req = new WD_Types.AuthRequest();
		req.alias = alias;
		validateAlias(req);
		String verifier = newCodeVerifier();
		return authorizeHost(alias)
			+ '/services/oauth2/authorize'
			+ '?response_type=code'
			+ '&client_id=' + EncodingUtil.urlEncode(consumerKey(), 'UTF-8')
			+ '&redirect_uri=' + EncodingUtil.urlEncode(callbackUrl(), 'UTF-8')
			+ '&scope=' + EncodingUtil.urlEncode('api refresh_token web', 'UTF-8')
			+ '&state=' + packState(alias.trim(), verifier)
			+ '&code_challenge=' + EncodingUtil.urlEncode(codeChallenge(verifier), 'UTF-8')
			+ '&code_challenge_method=S256'
			+ '&prompt=login';
	}

	/**
	 * @description Exchanges the OAuth code and stores the encrypted session.
	 * @param code Authorization code
	 * @param state Packed alias + user Id + PKCE verifier
	 */
	public static void completeOAuth(String code, String state) {
		if (String.isBlank(code)) {
			throw new WD_Types.AppException('Salesforce login did not return a code.');
		}
		PackedState packed = unpackState(state);
		persistOAuthToken(packed.alias, exchangeAuthCode(code, packed.alias, packed.verifier));
	}

	static String packState(String alias, String verifier) {
		return EncodingUtil.convertToHex(
			Blob.valueOf(
				WD_OrgGateway.encrypt(alias + '\n' + String.valueOf(UserInfo.getUserId()) + '\n' + verifier)
			)
		);
	}

	static PackedState unpackState(String state) {
		if (String.isBlank(state)) {
			throw new WD_Types.AppException('Salesforce login state was missing.');
		}
		String packed = WD_OrgGateway.decrypt(EncodingUtil.convertFromHex(state).toString());
		List<String> parts = packed.split('\n', 3);
		if (parts.size() < 3 || parts[1] != String.valueOf(UserInfo.getUserId())) {
			throw new WD_Types.AppException('Salesforce login did not match this user.');
		}
		if (String.isBlank(parts[0]) || String.isBlank(parts[2])) {
			throw new WD_Types.AppException('Salesforce login did not include an org alias.');
		}
		PackedState parsed = new PackedState();
		parsed.alias = parts[0];
		parsed.verifier = parts[2];
		return parsed;
	}

	static String newCodeVerifier() {
		return EncodingUtil.convertToHex(Crypto.generateAesKey(256));
	}

	static String codeChallenge(String verifier) {
		String b64 = EncodingUtil.base64Encode(Crypto.generateDigest('SHA-256', Blob.valueOf(verifier)));
		return b64.replace('+', '-').replace('/', '_').replace('=', '');
	}

	static Map<String, Object> exchangeAuthCode(String code, String alias, String verifier) {
		return postToken(
			tokenCredential(alias),
			'grant_type=authorization_code'
				+ '&code=' + EncodingUtil.urlEncode(code, 'UTF-8')
				+ '&client_id=' + EncodingUtil.urlEncode(consumerKey(), 'UTF-8')
				+ '&redirect_uri=' + EncodingUtil.urlEncode(callbackUrl(), 'UTF-8')
				+ '&code_verifier=' + EncodingUtil.urlEncode(verifier, 'UTF-8')
		);
	}

	static String refreshOAuth(WD_Org_Connection__c row) {
		Map<String, Object> token = postToken(
			namedCredentialFor(row),
			'grant_type=refresh_token'
				+ '&refresh_token=' + EncodingUtil.urlEncode(WD_OrgGateway.decrypt(row.Refresh_Cipher__c), 'UTF-8')
				+ '&client_id=' + EncodingUtil.urlEncode(consumerKey(), 'UTF-8')
		);
		String access = strVal(token.get('access_token'));
		if (String.isBlank(access)) {
			throw new WD_Types.AppException(
			row.Alias__c +
				' session expired. Open Org status, Authorize ' +
				row.Alias__c +
				', paste a fresh Access Token and Instance URL from sf org display, then Connect with access token.'
		);
		}
		row.Token_Cipher__c = WD_OrgGateway.encrypt(access);
		String rotated = strVal(token.get('refresh_token'));
		if (String.isNotBlank(rotated)) {
			row.Refresh_Cipher__c = WD_OrgGateway.encrypt(rotated);
		}
		String instanceUrl = strVal(token.get('instance_url'));
		if (String.isNotBlank(instanceUrl)) {
			row.Instance_Url__c = trimInstance(instanceUrl);
		}
		row.Token_Expires_At__c = Datetime.now().addMinutes(110);
		row.Status__c = WD_Constants.STATUS_CONNECTED;
		row.Last_Error__c = '';
		update row;
		return access;
	}

	static Map<String, Object> postToken(String namedCredential, String body) {
		HttpRequest req = new HttpRequest();
		req.setEndpoint('callout:' + namedCredential + '/services/oauth2/token');
		req.setMethod('POST');
		req.setHeader('Content-Type', 'application/x-www-form-urlencoded');
		req.setTimeout(120000);
		req.setBody(body);
		HttpResponse res = new Http().send(req);
		Map<String, Object> payload = parseJsonObject(res.getBody());
		if (res.getStatusCode() >= 300 || payload.get('access_token') == null) {
			throw new WD_Types.AppException(oauthError(payload, res.getBody()));
		}
		return payload;
	}

	static void persistOAuthToken(String alias, Map<String, Object> token) {
		String access = strVal(token.get('access_token'));
		String instanceUrl = trimInstance(strVal(token.get('instance_url')));
		String orgId = orgIdFromIdentity(strVal(token.get('id')));
		assertOrgMatches(alias, instanceUrl);
		WD_Types.AuthRequest req = new WD_Types.AuthRequest();
		req.alias = alias;
		req.instanceUrl = instanceUrl;
		req.loginUrl = WD_RecordUtil.isSandboxOrg(instanceUrl, 'https://test.salesforce.com') ? 'https://test.salesforce.com' : 'https://login.salesforce.com';
		AuthBundle bundle = new AuthBundle();
		bundle.req = req;
		bundle.login = new Map<String, String>{
			'sessionId' => access,
			'instanceUrl' => instanceUrl,
			'organizationId' => orgId,
			'userName' => ''
		};
		bundle.authType = WD_Constants.AUTH_OAUTH;
		bundle.refreshPlain = strVal(token.get('refresh_token'));
		persistAuth(bundle);
	}

	static void assertOrgMatches(String alias, String instanceUrl) {
		WD_Org_Connection__c row = existingByAlias(alias);
		if (String.isBlank(row.Instance_Url__c) || String.isBlank(instanceUrl)) {
			return;
		}
		String got = instanceUrl.toLowerCase().replace('https://', '');
		String want = row.Instance_Url__c.toLowerCase().replace('https://', '');
		if (!got.contains(want) && !want.contains(got)) {
			throw new WD_Types.AppException(
				'That Salesforce login was not ' + alias + '. Sign in with a ' + alias + ' user.'
			);
		}
	}

	static String orgIdFromIdentity(String identityUrl) {
		if (String.isBlank(identityUrl)) {
			return '';
		}
		Integer marker = identityUrl.indexOf('/id/');
		if (marker < 0) {
			return '';
		}
		String rest = identityUrl.substring(marker + 4);
		Integer slash = rest.indexOf('/');
		return slash < 0 ? rest : rest.substring(0, slash);
	}

	@TestVisible
	static String consumerKey() {
		if (String.isNotBlank(mockConsumerKey)) {
			return mockConsumerKey;
		}
		WD_Deployer_Config__c cfg = WD_Deployer_Config__c.getOrgDefaults();
		if (cfg != null && String.isNotBlank(cfg.OAuth_Consumer_Key__c)) {
			return cfg.OAuth_Consumer_Key__c.trim();
		}
		if (String.isNotBlank(WD_Constants.OAUTH_CONSUMER_KEY) && hostOrgId15() == WD_Constants.OAUTH_CONSUMER_KEY_ORG_ID) {
			return WD_Constants.OAUTH_CONSUMER_KEY;
		}
		throw new WD_Types.AppException(
			'Salesforce login is not set up on this org. In Setup → Custom Settings → WD Deployer Config → Manage, ' +
			'set OAuth Consumer Key (org default) to the Consumer Key of this org\'s Workspace Deployer OAuth connected app, then try again.'
		);
	}

	static String hostOrgId15() {
		String orgId = String.isNotBlank(mockHostOrgId) ? mockHostOrgId : UserInfo.getOrganizationId();
		return orgId.left(15);
	}

	static String callbackUrl() {
		return URL.getOrgDomainUrl().toExternalForm() + '/apex/WD_OAuthCallback';
	}

	static String authorizeHost(String alias) {
		WD_Org_Connection__c row = existingByAlias(alias);
		if (String.isNotBlank(row.Instance_Url__c)) {
			return row.Instance_Url__c.trim().removeEnd('/');
		}
		String endpoint = WD_RecordUtil.credentialEndpoint(credentialName(alias));
		return String.isBlank(endpoint) ? 'https://test.salesforce.com' : endpoint;
	}

	static String tokenCredential(String alias) {
		return credentialName(alias);
	}

	static Map<String, Object> parseJsonObject(String body) {
		if (String.isBlank(body)) {
			return new Map<String, Object>();
		}
		try {
			Object parsed = JSON.deserializeUntyped(body);
			if (parsed instanceof Map<String, Object>) {
				return (Map<String, Object>) parsed;
			}
		} catch (Exception ignore) {
			return new Map<String, Object>();
		}
		return new Map<String, Object>();
	}

	static String oauthError(Map<String, Object> payload, String raw) {
		String described = strVal(payload.get('error_description'));
		if (String.isNotBlank(described)) {
			return described;
		}
		String code = strVal(payload.get('error'));
		if (String.isNotBlank(code)) {
			return code;
		}
		return String.isBlank(raw) ? 'Salesforce login failed.' : raw.left(200);
	}

	static String strVal(Object value) {
		return value == null ? '' : String.valueOf(value);
	}

	/**
	 * @description Encrypts a token or secret for WD_Org_Connection__c.
	 * @param plain Password, session id, or refresh token
	 * @return Base64 ciphertext
	 */
	public static String encrypt(String plain) {
		if (String.isBlank(plain)) {
			return '';
		}
		Blob cipher = Crypto.encryptWithManagedIV('AES256', aesKey(), Blob.valueOf(plain));
		return EncodingUtil.base64Encode(cipher);
	}

	/**
	 * @description Decrypts a cipher stored on a connection.
	 * @param cipherText Base64 ciphertext
	 * @return Plaintext
	 */
	public static String decrypt(String cipherText) {
		if (String.isBlank(cipherText)) {
			return '';
		}
		Blob plain = Crypto.decryptWithManagedIV(
			'AES256',
			aesKey(),
			EncodingUtil.base64Decode(cipherText)
		);
		return plain.toString();
	}

	static Blob aesKey() {
		WD_Deployer_Config__c cfg = WD_Deployer_Config__c.getOrgDefaults();
		if (cfg != null && String.isNotBlank(cfg.Aes_Key__c)) {
			return EncodingUtil.base64Decode(cfg.Aes_Key__c);
		}
		Blob generated = Crypto.generateAesKey(256);
		WD_Deployer_Config__c row = cfg == null ? new WD_Deployer_Config__c() : cfg;
		row.SetupOwnerId = UserInfo.getOrganizationId();
		row.Aes_Key__c = EncodingUtil.base64Encode(generated);
		if (String.isBlank(row.Api_Version__c)) {
			row.Api_Version__c = WD_Constants.API_VERSION;
		}
		upsert row;
		return generated;
	}

	class PackedState {
		String alias;
		String verifier;
	}
}
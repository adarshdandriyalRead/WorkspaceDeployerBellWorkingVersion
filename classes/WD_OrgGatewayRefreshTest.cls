/**
 * Token refresh, OAuth code exchange, ping and login parsing in the org gateway.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-06
 * @group P2O Team
 */
@IsTest
private class WD_OrgGatewayRefreshTest {
    static final String SOAP_OK =
        '<loginResponse><sessionId>SOAPNEW</sessionId>' +
        '<serverUrl>https://qa.my.salesforce.com/services/Soap/u/67.0/x</serverUrl>' +
        '<organizationId>00DAq000009PEFVMA4</organizationId><userName>qa@example.com</userName></loginResponse>';

    static WD_Org_Connection__c conn(String alias, String authType, String credential) {
        return new WD_Org_Connection__c(
            Name = alias,
            Alias__c = alias,
            Auth_Type__c = authType,
            Named_Credential__c = credential,
            Status__c = WD_Constants.STATUS_CONNECTED,
            Token_Cipher__c = WD_OrgGateway.encrypt('OLD'),
            Token_Expires_At__c = Datetime.now().addMinutes(-5),
            Instance_Url__c = 'https://' + alias.toLowerCase() + '.my.salesforce.com',
            Login_Url__c = 'https://test.salesforce.com',
            Username__c = 'u@example.com'
        );
    }

    static String failure(Id connectionId) {
        try {
            WD_OrgGateway.portFor(connectionId);
        } catch (Exception ex) {
            return ex.getMessage();
        }
        return null;
    }

    @IsTest
    static void expiredPasswordTokenRefreshesThroughSoap() {
        WD_OrgGateway.mockConsumerKey = 'KEY';
        WD_Org_Connection__c soap = conn('Soap-Org', WD_Constants.AUTH_PASSWORD, 'WD_Soap');
        soap.Secret_Cipher__c = WD_OrgGateway.encrypt('pw');
        WD_Org_Connection__c blank = conn('Blank-Org', WD_Constants.AUTH_OAUTH, 'WD_Blank');
        blank.Refresh_Cipher__c = WD_OrgGateway.encrypt('RT');
        WD_Org_Connection__c idle = conn('Idle-Org', WD_Constants.AUTH_SESSION, 'WD_Idle');
        idle.Status__c = 'Expired';
        insert new List<WD_Org_Connection__c>{ soap, blank, idle };
        Test.setMock(
            HttpCalloutMock.class,
            new WD_HttpRouteMock()
                .route('POST', 'callout:' + WD_Constants.NC_TEST_LOGIN + '/services/Soap', 200, SOAP_OK)
                .route('POST', 'callout:WD_Blank/services/oauth2/token', 200, '{"access_token":""}')
        );
        Test.startTest();
        String blankError = failure(blank.Id);
        String idleError = failure(idle.Id);
        WD_OrgPort soapPort = WD_OrgGateway.portFor(soap.Id);
        Test.stopTest();
        System.assertEquals(false, soapPort.isHost());
        WD_Org_Connection__c soapRow = WD_OrgGateway.connectionById(soap.Id);
        System.assertEquals('SOAPNEW', WD_OrgGateway.decrypt(soapRow.Token_Cipher__c));
        System.assertEquals('https://qa.my.salesforce.com', soapRow.Instance_Url__c);
        System.assertEquals(true, blankError.contains('session expired'), blankError);
        System.assertEquals(true, idleError.contains('is not connected'), idleError);
    }

    @IsTest
    static void expiredOAuthTokenRefreshesWithTheRefreshToken() {
        WD_OrgGateway.mockConsumerKey = 'KEY';
        WD_Org_Connection__c oauth = conn('OAuth-Org', WD_Constants.AUTH_OAUTH, 'WD_OAuth');
        oauth.Refresh_Cipher__c = WD_OrgGateway.encrypt('RT');
        insert oauth;
        Test.setMock(
            HttpCalloutMock.class,
            new WD_HttpRouteMock()
                .route(
                    'POST',
                    'callout:WD_OAuth/services/oauth2/token',
                    200,
                    '{"access_token":"ATNEW","refresh_token":"RT2","instance_url":"https://oauth.my.salesforce.com/services/x"}'
                )
        );
        Test.startTest();
        WD_OrgPort oauthPort = WD_OrgGateway.portFor(oauth.Id);
        Test.stopTest();
        System.assertEquals(false, oauthPort.isHost());
        WD_Org_Connection__c oauthRow = WD_OrgGateway.connectionById(oauth.Id);
        System.assertEquals('ATNEW', WD_OrgGateway.decrypt(oauthRow.Token_Cipher__c));
        System.assertEquals('RT2', WD_OrgGateway.decrypt(oauthRow.Refresh_Cipher__c));
        System.assertEquals('https://oauth.my.salesforce.com', oauthRow.Instance_Url__c);
    }

    @IsTest
    static void tokenErrorsExplainThemselves() {
        WD_OrgGateway.mockConsumerKey = 'KEY';
        List<WD_Org_Connection__c> rows = new List<WD_Org_Connection__c>();
        for (String name : new List<String>{ 'Desc', 'Code', 'Text', 'Empty', 'List' }) {
            WD_Org_Connection__c row = conn(name + '-Org', WD_Constants.AUTH_OAUTH, 'WD_' + name);
            row.Refresh_Cipher__c = WD_OrgGateway.encrypt('RT');
            rows.add(row);
        }
        insert rows;
        Test.setMock(
            HttpCalloutMock.class,
            new WD_HttpRouteMock()
                .route('POST', 'callout:WD_Desc/', 400, '{"error":"invalid_grant","error_description":"expired access/refresh token"}')
                .route('POST', 'callout:WD_Code/', 400, '{"error":"invalid_grant"}')
                .route('POST', 'callout:WD_Text/', 500, 'gateway down')
                .route('POST', 'callout:WD_Empty/', 500, '')
                .route('POST', 'callout:WD_List/', 400, '[1]')
        );
        Test.startTest();
        List<String> errors = new List<String>();
        for (WD_Org_Connection__c row : rows) {
            errors.add(failure(row.Id));
        }
        Test.stopTest();
        System.assertEquals('expired access/refresh token', errors[0]);
        System.assertEquals('invalid_grant', errors[1]);
        System.assertEquals('gateway down', errors[2]);
        System.assertEquals('Salesforce login failed.', errors[3]);
        System.assertEquals('[1]', errors[4]);
    }

    @IsTest
    static void completeOAuthChecksStateAndStoresTheToken() {
        WD_OrgGateway.mockConsumerKey = 'KEY';
        String url = WD_OrgGateway.oauthAuthorizeUrl('Bell-Qa');
        String state = url.substringAfter('&state=').substringBefore('&');
        Test.setMock(
            HttpCalloutMock.class,
            new WD_HttpRouteMock()
                .route(
                    'POST',
                    '/services/oauth2/token',
                    200,
                    '{"access_token":"AT","refresh_token":"R","instance_url":"","id":"https://test.salesforce.com/id/00DAq000009PEFVMA4/005xx"}'
                )
        );
        Test.startTest();
        List<String> errors = new List<String>{
            oauthFailure('', state),
            oauthFailure('code', ''),
            oauthFailure('code', packed('Bell-Qa\nnot-me')),
            oauthFailure('code', packed('\n' + UserInfo.getUserId() + '\nverifier'))
        };
        WD_OrgGateway.completeOAuth('code', state);
        Test.stopTest();
        System.assertEquals('Salesforce login did not return a code.', errors[0]);
        System.assertEquals('Salesforce login state was missing.', errors[1]);
        System.assertEquals('Salesforce login did not match this user.', errors[2]);
        System.assertEquals('Salesforce login did not include an org alias.', errors[3]);
        WD_Org_Connection__c row = [SELECT Auth_Type__c, Org_Id__c, Refresh_Cipher__c FROM WD_Org_Connection__c WHERE Alias__c = 'Bell-Qa'];
        System.assertEquals(WD_Constants.AUTH_OAUTH, row.Auth_Type__c);
        System.assertEquals('00DAq000009PEFVMA4', row.Org_Id__c);
        System.assertEquals('R', WD_OrgGateway.decrypt(row.Refresh_Cipher__c));
    }

    @IsTest
    static void completeOAuthRejectsAnotherOrgsLogin() {
        WD_OrgGateway.mockConsumerKey = 'KEY';
        insert conn('Bell-Qa', WD_Constants.AUTH_SESSION, 'WD_Bell_Qa');
        String url = WD_OrgGateway.oauthAuthorizeUrl('Bell-Qa');
        System.assertEquals(true, url.startsWith('https://bell-qa.my.salesforce.com/services/oauth2/authorize'), url);
        Test.setMock(
            HttpCalloutMock.class,
            new WD_HttpRouteMock()
                .route('POST', '/services/oauth2/token', 200, '{"access_token":"AT","instance_url":"https://other.my.salesforce.com","id":"no-marker"}')
        );
        Test.startTest();
        String error = oauthFailure('code', url.substringAfter('&state=').substringBefore('&'));
        Test.stopTest();
        System.assertEquals('That Salesforce login was not Bell-Qa. Sign in with a Bell-Qa user.', error);
    }

    @IsTest
    static void pingCoversHostIdleAndLiveRows() {
        WD_Org_Connection__c host = conn('Host-Org', WD_Constants.AUTH_HOST, '');
        WD_Org_Connection__c idle = conn('Idle-Org', WD_Constants.AUTH_SESSION, 'WD_Idle');
        idle.Token_Cipher__c = '';
        WD_Org_Connection__c live = conn('Live-Org', WD_Constants.AUTH_SESSION, 'WD_Live');
        live.Token_Expires_At__c = Datetime.now().addMinutes(60);
        insert new List<WD_Org_Connection__c>{ host, idle, live };
        Test.setMock(HttpCalloutMock.class, new WD_HttpRouteMock().route('GET', 'FROM User', 200, '{"done":true,"records":[{"Id":"005x"}]}'));
        Test.startTest();
        WD_Types.ConnectionView hostView = WD_OrgGateway.ping(host.Id);
        WD_Types.ConnectionView idleView = WD_OrgGateway.ping(idle.Id);
        WD_Types.ConnectionView liveView = WD_OrgGateway.ping(live.Id);
        Test.stopTest();
        System.assertEquals(true, hostView.isHost);
        System.assertEquals(false, idleView.tokenValid);
        System.assertEquals(true, liveView.tokenValid);
        System.assertEquals(WD_Constants.STATUS_CONNECTED, liveView.status);
    }

    static Integer queriesAtFloorVersion(String setting) {
        WD_Org_Connection__c live = conn('Live-Org', WD_Constants.AUTH_SESSION, 'WD_Live');
        live.Token_Expires_At__c = Datetime.now().addMinutes(60);
        insert live;
        WD_Deployer_Config__c cfg = WD_Deployer_Config__c.getOrgDefaults();
        cfg.Api_Version__c = setting;
        upsert cfg;
        WD_HttpRouteMock mock = new WD_HttpRouteMock().route('GET', '/query/', 200, '{"done":true,"records":[]}');
        Test.setMock(HttpCalloutMock.class, mock);
        Test.startTest();
        WD_OrgGateway.portFor(live.Id).query('SELECT Id FROM User');
        Test.stopTest();
        return mock.count('/services/data/v' + WD_Constants.API_VERSION + '/query/');
    }

    @IsTest
    static void oldApiVersionSettingIsFloored() {
        System.assertEquals(1, queriesAtFloorVersion('60.0'));
    }

    @IsTest
    static void unreadableApiVersionSettingFallsBack() {
        System.assertEquals(1, queriesAtFloorVersion('abc'));
    }

    @IsTest
    static void loginParsingEdges() {
        Test.setMock(
            HttpCalloutMock.class,
            new WD_HttpRouteMock().route('POST', 'callout:' + WD_Constants.NC_PROD_LOGIN + '/services/Soap', 200, '')
        );
        String noSession;
        try {
            WD_OrgGateway.soapLogin('https://login.salesforce.com', null, 'pw');
        } catch (WD_Types.AppException ex) {
            noSession = ex.getMessage();
        }
        System.assertEquals('Login succeeded but no session Id was returned.', noSession);
        String noAlias;
        try {
            WD_OrgGateway.verifyLogin('  ', 'tok', 'https://x.my.salesforce.com');
        } catch (WD_Types.AppException ex) {
            noAlias = ex.getMessage();
        }
        System.assertEquals('Alias is required.', noAlias);
        WD_Types.AuthRequest req = new WD_Types.AuthRequest();
        req.alias = 'Bell-Qa';
        String missing;
        try {
            WD_OrgGateway.authorizeSession(req);
        } catch (WD_Types.AppException ex) {
            missing = ex.getMessage();
        }
        System.assertEquals('Instance URL and access token are required.', missing);
    }

    @IsTest
    static void verifyLoginNeedsAnOrgBack() {
        Test.setMock(HttpCalloutMock.class, new WD_HttpRouteMock().route('GET', 'FROM Organization', 200, '{"done":true,"records":[]}'));
        String error;
        try {
            WD_OrgGateway.verifyLogin('Bell-Qa', 'tok', 'https://qa.my.salesforce.com');
        } catch (WD_Types.AppException ex) {
            error = ex.getMessage();
        }
        System.assertEquals(true, error.contains('no org was returned'), error);
    }

    @IsTest
    static void hostAliasCannotBeReconnected() {
        WD_OrgGateway.bootstrap();
        WD_Org_Connection__c host = [SELECT Alias__c FROM WD_Org_Connection__c WHERE Auth_Type__c = :WD_Constants.AUTH_HOST LIMIT 1];
        WD_Types.AuthRequest req = new WD_Types.AuthRequest();
        req.alias = host.Alias__c;
        req.accessToken = 'tok';
        req.instanceUrl = 'https://x.my.salesforce.com';
        String error;
        try {
            WD_OrgGateway.authorizeSession(req);
        } catch (WD_Types.AppException ex) {
            error = ex.getMessage();
        }
        System.assertEquals('The host org is already connected.', error);
    }

    /** @description A host row saved as This Org is renamed in place, so sessions that point at it keep their Id. */
    @IsTest
    static void oldHostRowIsRenamedToCurrentOrg() {
        WD_Org_Connection__c old = new WD_Org_Connection__c(
            Name = 'This Org',
            Alias__c = 'This Org',
            Auth_Type__c = WD_Constants.AUTH_HOST,
            Status__c = WD_Constants.STATUS_CONNECTED,
            Org_Id__c = UserInfo.getOrganizationId()
        );
        insert old;
        Test.startTest();
        WD_Types.Bootstrap boot = WD_OrgGateway.bootstrap();
        Test.stopTest();
        List<WD_Org_Connection__c> hosts = [SELECT Id, Name, Alias__c FROM WD_Org_Connection__c WHERE Auth_Type__c = :WD_Constants.AUTH_HOST];
        System.assertEquals(1, hosts.size(), 'no second host row');
        System.assertEquals(old.Id, hosts[0].Id);
        System.assertEquals('Current Org', hosts[0].Alias__c);
        System.assertEquals('Current Org', hosts[0].Name);
        System.assertEquals('Current Org', boot.hostAlias);
    }

    static String packed(String plain) {
        return EncodingUtil.convertToHex(Blob.valueOf(WD_OrgGateway.encrypt(plain)));
    }

    static String oauthFailure(String code, String state) {
        try {
            WD_OrgGateway.completeOAuth(code, state);
        } catch (Exception ex) {
            return ex.getMessage();
        }
        return null;
    }
}
/**
 * Current Org as a source: API reads through a live saved login, Apex fallback, hidden-field note, and
 * dependency names in run order.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-04
 * @group P2O Team
 */
@IsTest
private class WD_CurrentOrgSourceTest {
    static final String QUERY_OK = '{"done":true,"records":[]}';

    /**
     * @description Admin used by runAs.
     */
    @TestSetup
    static void setup() {
        TestDataFactory.createAndInsertTestUser(Constants.PROFILE_SYSTEM_ADMIN);
    }

    static User admin() {
        return [
            SELECT Id
            FROM User
            WHERE Profile.Name = :Constants.PROFILE_SYSTEM_ADMIN AND IsActive = true
            ORDER BY CreatedDate DESC
            LIMIT 1
        ];
    }

    /**
     * @description A live saved login for this org is used, still treated as Current Org.
     */
    @IsTest
    static void liveLoginForThisOrgIsUsed() {
        System.runAs(admin()) {
            NamedCredential self = selfCredential();
            WD_Org_Connection__c host = hostRow();
            WD_Org_Connection__c login = login('Self-Org', credentialOf(self), 60);
            insert new List<WD_Org_Connection__c>{ host, login };
            WD_HostApi.mockOrgDomain = domainOf(self);
            Test.setMock(HttpCalloutMock.class, new WD_HttpRouteMock().route('GET', '/query', 200, QUERY_OK));
            Test.startTest();
            WD_OrgPort port = WD_HostApi.sourcePortFor(host.Id);
            Test.stopTest();
            Boolean viaApi = port instanceof WD_RemoteOrgPort;
            System.assertEquals(self != null, viaApi, 'API only when a WD_ credential points at this org');
            System.assertEquals(true, port.isHost(), 'Still treated as Current Org');
        }
    }

    /**
     * @description Rejected, expired, foreign-credential and error-marked logins fall back to Apex.
     */
    @IsTest
    static void unusableLoginsFallBackToApex() {
        System.runAs(admin()) {
            NamedCredential self = selfCredential();
            WD_Org_Connection__c host = hostRow();
            WD_Org_Connection__c rejected = login('Rejected-Org', credentialOf(self), 60);
            WD_Org_Connection__c stale = login('Stale-Org', credentialOf(self), -5);
            WD_Org_Connection__c elsewhere = login('Elsewhere-Org', 'WD_Missing', 60);
            WD_Org_Connection__c flagged = login('Flagged-Org', credentialOf(self), 60);
            flagged.Last_Error__c = 'session expired';
            insert new List<WD_Org_Connection__c>{ host, rejected, stale, elsewhere, flagged };
            WD_HostApi.mockOrgDomain = domainOf(self);
            Test.setMock(
                HttpCalloutMock.class,
                new WD_HttpRouteMock().route('GET', '/query', 401, '[{"errorCode":"INVALID_SESSION_ID"}]')
            );
            Test.startTest();
            WD_OrgPort port = WD_HostApi.sourcePortFor(host.Id);
            Test.stopTest();
            System.assert(port instanceof WD_LocalOrgPort, 'Apex exactly as before');
            System.assertEquals(false, WD_HostApi.usable(stale), 'Expired token');
            System.assertEquals(false, WD_HostApi.usable(elsewhere), 'Credential is not this org');
            System.assertEquals(false, WD_HostApi.usable(flagged), 'Marked expired');
        }
    }

    /**
     * @description Other orgs get the same port as before.
     */
    @IsTest
    static void otherOrgsAreUnchanged() {
        System.runAs(admin()) {
            WD_Org_Connection__c remote = login('Qa-Org', 'WD_Qa', 60);
            remote.Org_Id__c = 'OtherOrg';
            insert remote;
            Test.startTest();
            WD_OrgPort port = WD_HostApi.sourcePortFor(remote.Id);
            Test.stopTest();
            System.assert(port instanceof WD_RemoteOrgPort, 'Remote connection');
            System.assertEquals(false, port.isHost(), 'Not Current Org');
        }
    }

    /**
     * @description Standard fields the other org has but Current Org through Apex cannot see are named.
     */
    @IsTest
    static void hiddenFieldsAreNamed() {
        System.runAs(admin()) {
            List<String> hidden = WD_GraphExtractor.unseenFields(
                'FulfillmentStepDependencyDef',
                new Set<String>{ 'id', 'name', 'dependencyscope' },
                new Set<String>{ 'Name', 'DependencyScope', 'CustomScope', 'Owner_Team__c' }
            );
            System.assertEquals(
                new List<String>{ 'FulfillmentStepDependencyDef.CustomScope' },
                hidden,
                'Custom fields do not depend on the API version'
            );
            System.assertEquals(0, WD_GraphExtractor.unseenFields('X', new Set<String>(), new Set<String>{ 'a' }).size());
            System.assertEquals(0, WD_GraphExtractor.unseenFields('X', new Set<String>{ 'a' }, null).size());
            String note = WD_GraphExtractor.blindNote(hidden);
            System.assert(note.startsWith('. Current Org'), note);
            System.assert(note.contains('FulfillmentStepDependencyDef.CustomScope'), note);
            System.assertEquals('', WD_GraphExtractor.blindNote(new List<String>()));
            List<String> many = new List<String>();
            for (Integer i = 0; i < 12; i++) {
                many.add('Obj.Field' + i);
            }
            System.assert(WD_GraphExtractor.blindNote(many).contains('and 2 more'), WD_GraphExtractor.blindNote(many));
        }
    }

    /**
     * @description The note is only built when exactly one side is Current Org read through Apex.
     */
    @IsTest
    static void hiddenFieldNoteNeedsOneApexSide() {
        System.runAs(admin()) {
            WD_TestMock remote = new WD_TestMock();
            WD_OrgPort local = new WD_LocalOrgPort();
            System.assertEquals('', WD_GraphExtractor.hostBlindNote(remote, remote), 'Neither side is Current Org');
            System.assertEquals('', WD_GraphExtractor.hostBlindNote(null, remote), 'No source');
            System.assertEquals('', WD_GraphExtractor.hostBlindNote(local, remote), 'Mock target has no writable fields');
            System.assertEquals('', WD_GraphExtractor.hostBlindNote(remote, local), 'Mock source has no writable fields');
            WD_OrgPort api = new WD_RemoteOrgPort('WD_Self', 'T', '67.0').asHost();
            System.assertEquals('', WD_GraphExtractor.hostBlindNote(api, remote), 'API read sees every field');
        }
    }

    /**
     * @description Dependency rows read in run order: the step that finishes first, then the step that waits.
     */
    @IsTest
    static void dependencyNamesReadInRunOrder() {
        System.runAs(admin()) {
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = new Map<String, Object>{ 'Id' => 'ws1', 'Name' => 'Plan', 'Global_Key__c' => 'gk-ws' };
            src.dependencies.add(dep('d1', 'Resolve_BillingSubs', 'Submit Order to BPP'));
            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = new Map<String, Object>{ 'Id' => 'ws2', 'Name' => 'Plan', 'Global_Key__c' => 'gk-ws' };
            tgt.dependencies.add(dep('t1', 'Assetization', 'Verify Update Subscriber Needed'));
            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(null, src, tgt);
            Test.stopTest();
            Map<String, String> nameByChange = new Map<String, String>();
            for (WD_Diff_Item__c row : rows) {
                if (row.Kind__c == 'Dependency') {
                    nameByChange.put(row.Change_Type__c, row.Record_Name__c);
                }
            }
            System.assertEquals(
                'Submit Order to BPP → Resolve_BillingSubs',
                nameByChange.get(WD_Constants.CHANGE_CREATE),
                'Missing dependency names the depends-on step first'
            );
            System.assertEquals(
                'Verify Update Subscriber Needed → Assetization',
                nameByChange.get(WD_Constants.CHANGE_EXTRA),
                'Target-only dependency uses the same order'
            );
        }
    }

    static Map<String, Object> dep(String recId, String dependent, String dependsOn) {
        return new Map<String, Object>{
            'Id' => recId,
            'Name' => 'Depends on ' + dependsOn,
            'Global_Key__c' => 'gk-' + recId,
            'DependencyScope' => 'Plan',
            '_dependent_group' => 'BPP',
            '_dependent_step' => dependent,
            '_depends_on_group' => 'BPP',
            '_depends_on_step' => dependsOn
        };
    }

    static WD_Org_Connection__c hostRow() {
        return new WD_Org_Connection__c(
            Name = 'Current Org',
            Alias__c = 'Current Org',
            Auth_Type__c = WD_Constants.AUTH_HOST,
            Status__c = WD_Constants.STATUS_CONNECTED,
            Org_Id__c = UserInfo.getOrganizationId()
        );
    }

    static WD_Org_Connection__c login(String alias, String credential, Integer minutesLeft) {
        return new WD_Org_Connection__c(
            Name = alias,
            Alias__c = alias,
            Auth_Type__c = WD_Constants.AUTH_SESSION,
            Named_Credential__c = credential,
            Status__c = WD_Constants.STATUS_CONNECTED,
            Org_Id__c = UserInfo.getOrganizationId(),
            Token_Cipher__c = WD_OrgGateway.encrypt('TOKEN'),
            Token_Expires_At__c = Datetime.now().addMinutes(minutesLeft),
            Instance_Url__c = 'https://self.my.salesforce.com'
        );
    }

    static NamedCredential selfCredential() {
        for (NamedCredential nc : [SELECT DeveloperName, Endpoint FROM NamedCredential ORDER BY DeveloperName]) {
            if (
                nc.DeveloperName.startsWithIgnoreCase('WD_') &&
                String.isNotBlank(nc.Endpoint) &&
                nc.DeveloperName != WD_Constants.NC_TEST_LOGIN &&
                nc.DeveloperName != WD_Constants.NC_PROD_LOGIN
            ) {
                return nc;
            }
        }
        return null;
    }

    static String credentialOf(NamedCredential nc) {
        return nc == null ? 'WD_None' : nc.DeveloperName;
    }

    static String domainOf(NamedCredential nc) {
        return nc == null ? 'https://none.example.com' : nc.Endpoint;
    }
}
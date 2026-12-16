/**
 * Tests for remote ConditionData binding and the unused DFO ruleset inventory.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-06
 * @group P2O Team
 */
@IsTest
private class WD_BindCacheTest {
    static final String COND =
        '{"apiName":"DFO_src_RS","Rules":[{"apiName":"DFO_src_RS_Rule_1","SequenceNumber":1,"Variables":[{"name":"STITags_X","dataType":"boolean","contextTag":"X"}],' +
        '"Criteria":[{"ConditionLogic":"1","Conditions":[{"variableName":"STITags_X","operator":"Equals","value":"true","sequenceNumber":"1"}]}]}]}';
    static final String DESCRIBE = '{"fields":[{"name":"Id","updateable":true},{"name":"ConditionData","updateable":true}]}';

    static WD_Diff_Item__c item(Integer n, String sourceId, String targetId) {
        String prefix = Schema.SObjectType.WD_Diff_Item__c.getKeyPrefix();
        return new WD_Diff_Item__c(
            Id = Id.valueOf(prefix + String.valueOf(n).leftPad(12, '0')),
            Source_Id__c = sourceId,
            Target_Id__c = targetId
        );
    }

    static WD_RoutePort source() {
        return new WD_RoutePort()
            .answer(
                'SELECT Id, ConditionData FROM ProductFulfillmentScenario',
                new List<Map<String, Object>>{
                    new Map<String, Object>{ 'Id' => 'S1', 'ConditionData' => '' },
                    new Map<String, Object>{ 'Id' => 'S2', 'ConditionData' => COND },
                    new Map<String, Object>{ 'Id' => 'S3', 'ConditionData' => COND },
                    new Map<String, Object>{ 'Id' => 'S4', 'ConditionData' => COND }
                }
            );
    }

    static final String SAVED = '[{"id":"T3","success":true,"errors":[]},{"id":"T4","success":true,"errors":[]}]';

    static WD_HttpRouteMock target(Integer saveStatus) {
        return target(saveStatus, saveStatus < 300 ? SAVED : '[{"message":"update down"}]');
    }

    static WD_HttpRouteMock target(Integer saveStatus, String saveBody) {
        WD_HttpRouteMock mock = new WD_HttpRouteMock()
            .route('PATCH', '/composite/sobjects', saveStatus, saveBody)
            .route(
                'GET',
                'FROM ProductFulfillmentScenario WHERE Id IN',
                200,
                '{"done":true,"records":[{"Id":"T3","ScenarioRuleId":"0lR000000000003"},{"Id":"T4","ScenarioRuleId":null}]}'
            )
            .route('GET', 'FROM Ruleset WHERE Id IN', 200, '{"done":true,"records":[{"Id":"0lR000000000003","Name":"DFO_r3_RS"}]}')
            .route('GET', '/describe', 200, DESCRIBE)
            .route('PATCH', '/sobjects/ProductFulfillmentScenario/', 204, '');
        Test.setMock(HttpCalloutMock.class, mock);
        return mock;
    }

    static List<WD_Diff_Item__c> items() {
        return new List<WD_Diff_Item__c>{ item(1, 'S1', 'T1'), item(2, 'S2', 'T2'), item(3, 'S3', 'T3'), item(4, 'S4', 'T4') };
    }

    @IsTest
    static void bindRemoteWritesJsonThenCompilesEachRow() {
        WD_HttpRouteMock mock = target(200);
        List<WD_Diff_Item__c> rows = items();
        Test.startTest();
        String error = WD_BindCache.bindRemote(source(), new WD_RemoteOrgPort('WD_Target', 'tok', '67.0'), rows);
        Test.stopTest();
        System.assertEquals(null, error);
        System.assertEquals('Skipped', rows[0].Deploy_Status__c);
        System.assertEquals('Lightning rule skip-empty', rows[0].Deploy_Message__c);
        System.assertEquals('Lightning rule need-scenario', rows[1].Deploy_Message__c);
        System.assertEquals('Error', rows[2].Deploy_Status__c);
        System.assertEquals(true, rows[2].Deploy_Message__c.contains('editRule'), rows[2].Deploy_Message__c);
        System.assertEquals(true, rows[3].Deploy_Message__c.contains('createRules'), rows[3].Deploy_Message__c);
        System.assert(rows[2].Deploy_Message__c.contains('The old conditions were put back'), rows[2].Deploy_Message__c);
        System.assertEquals(1, mock.count('/composite/sobjects'));
        System.assertEquals(0, mock.count('/jobs/ingest'));
    }

    @IsTest
    static void bindRemoteStopsWhenCalloutsRunShort() {
        target(200);
        WD_BindCache.mintCalloutReserve = 1000;
        List<WD_Diff_Item__c> rows = items();
        Test.startTest();
        WD_BindCache.bindRemote(source(), new WD_RemoteOrgPort('WD_Target', 'tok', '67.0'), rows);
        Test.stopTest();
        System.assertEquals('Lightning rule compile-error: callout limit reached before editRule', rows[2].Deploy_Message__c);
        System.assertEquals('Lightning rule compile-error: callout limit reached before createRules', rows[3].Deploy_Message__c);
    }

    @IsTest
    static void bindRemoteFailsOpenWhenUpdateFails() {
        target(400);
        List<WD_Diff_Item__c> rows = items();
        Test.startTest();
        String error = WD_BindCache.bindRemote(source(), new WD_RemoteOrgPort('WD_Target', 'tok', '67.0'), rows);
        Test.stopTest();
        System.assertEquals('update ProductFulfillmentScenario: update down', error);
        System.assertEquals('Error', rows[2].Deploy_Status__c);
        System.assertEquals('Lightning rule compile-error: ' + error, rows[3].Deploy_Message__c);
        System.assertEquals('Skipped', rows[0].Deploy_Status__c);
    }

    @IsTest
    static void bindRemoteStopsOnlyTheRefusedRow() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            target(200, '[{"id":"T3","success":false,"errors":[{"message":"locked"}]},{"id":"T4","success":true,"errors":[]}]');
            List<WD_Diff_Item__c> rows = items();
            Test.startTest();
            String error = WD_BindCache.bindRemote(source(), new WD_RemoteOrgPort('WD_Target', 'tok', '67.0'), rows);
            Test.stopTest();
            System.assertEquals(null, error);
            System.assertEquals('Lightning rule compile-error: update ProductFulfillmentScenario: locked', rows[2].Deploy_Message__c);
            System.assert(rows[3].Deploy_Message__c.contains('createRules'), rows[3].Deploy_Message__c);
        }
    }

    @IsTest
    static void bindRemoteFailsRowsWithoutAResult() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            target(200, '[]');
            List<WD_Diff_Item__c> rows = items();
            Test.startTest();
            WD_BindCache.bindRemote(source(), new WD_RemoteOrgPort('WD_Target', 'tok', '67.0'), rows);
            Test.stopTest();
            System.assertEquals('Lightning rule compile-error: update ProductFulfillmentScenario: no result returned', rows[3].Deploy_Message__c);
        }
    }

    @IsTest
    static void bindRemoteWithoutIdsSkips() {
        target(200);
        WD_RemoteOrgPort remote = new WD_RemoteOrgPort('WD_Target', 'tok', '67.0');
        List<WD_Diff_Item__c> sourceOnly = new List<WD_Diff_Item__c>{ item(5, 'S5', null) };
        List<WD_Diff_Item__c> targetOnly = new List<WD_Diff_Item__c>{ item(6, null, 'T3') };
        Test.startTest();
        System.assertEquals(null, WD_BindCache.bindRemote(null, remote, sourceOnly));
        System.assertEquals(null, WD_BindCache.bindRemote(source(), remote, targetOnly));
        System.assertEquals(null, WD_BindCache.bindRemote(source(), remote, new List<WD_Diff_Item__c>()));
        Test.stopTest();
        System.assertEquals('Skipped', sourceOnly[0].Deploy_Status__c);
        System.assertEquals('Skipped', targetOnly[0].Deploy_Status__c);
    }

    @IsTest
    static void mintConditionBranches() {
        WD_RoutePort bound = new WD_RoutePort()
            .answer('WHERE Id = \'S1\'', new List<Map<String, Object>>{ new Map<String, Object>{ 'ScenarioRuleId' => '0lR000000000001' } });
        WD_RoutePort locked = new WD_RoutePort();
        locked.failUpdate = true;
        WD_HttpRouteMock mock = new WD_HttpRouteMock()
            .route('GET', '/query/', 200, '{"done":true,"records":[]}')
            .route('GET', '/describe', 200, DESCRIBE)
            .route('PATCH', '/sobjects/ProductFulfillmentScenario/S9', 204, '');
        Test.setMock(HttpCalloutMock.class, mock);
        Test.startTest();
        String existing = WD_BindCache.mintCondition(bound, 'S1', COND);
        String failed = WD_BindCache.mintCondition(locked, 'S2', COND);
        String remote = WD_BindCache.mintCondition(new WD_RemoteOrgPort('WD_Target', 'tok', '67.0'), 'S9', COND);
        Test.stopTest();
        System.assertEquals('0lR000000000001', existing);
        System.assertEquals('compile-error: update failed', failed);
        System.assertEquals('compile-error: Lightning createRules: connection has no Instance URL', remote);
        System.assertEquals(false, WD_BindCache.lightningMinted);
    }

    @IsTest
    static void inventorySkipsReservedAndStepOwnedShells() {
        WD_RoutePort port = new WD_RoutePort()
            .answer(
                'FROM Ruleset WHERE Name LIKE',
                new List<Map<String, Object>>{
                    new Map<String, Object>{ 'Id' => '0lR000000000001', 'Name' => 'DFO_a_RS' },
                    new Map<String, Object>{ 'Id' => '0lR000000000002', 'Name' => 'DFO_0qDx_RS' },
                    new Map<String, Object>{ 'Id' => '', 'Name' => 'DFO_blank_RS' }
                }
            )
            .answer(
                'FROM FulfillmentStepDefinition WHERE ExecuteOnRuleId IN',
                new List<Map<String, Object>>{ new Map<String, Object>{ 'ExecuteOnRuleId' => '0lR000000000001', 'ResumeOnRuleId' => '' } }
            )
            .answer('SELECT Name FROM Ruleset WHERE Id', new List<Map<String, Object>>{ new Map<String, Object>{ 'Name' => 'DFO_z_RS' } });
        Test.startTest();
        String unused = WD_BindCache.takeUnused(port);
        Boolean owned = WD_BindCache.stepOwns(port, '0lR000000000001');
        String blank = WD_BindCache.apiName(port, '');
        String looked = WD_BindCache.apiName(port, '0lR000000000009');
        Test.stopTest();
        System.assertEquals(null, unused);
        System.assertEquals(true, owned);
        System.assertEquals('', blank);
        System.assertEquals('DFO_z_RS', looked);
        System.assertEquals('DFO_a_RS', WD_BindCache.apiName(port, '0lR000000000001'));
    }

    @IsTest
    static void inventoryQueryFailureLeavesNoShells() {
        WD_RoutePort port = new WD_RoutePort();
        port.failing.add('FROM Ruleset WHERE Name LIKE');
        System.assertEquals(null, WD_BindCache.takeUnused(port));
        System.assertEquals(false, WD_BindCache.stepOwns(port, '0lR000000000001'));
    }

    @IsTest
    static void apiNamesLeaveOddJsonAlone() {
        System.assertEquals('[1]', WD_BindCache.withApiNames('[1]', 'DFO_x_RS'));
        System.assertEquals('{bad', WD_BindCache.withApiNames('{bad', 'DFO_x_RS'));
        System.assertEquals(COND, WD_BindCache.withApiNames(COND, ''));
        String named = WD_BindCache.withApiNames(COND, 'DFO_x_RS');
        System.assertEquals(true, named.contains('DFO_x_RS_Rule_1'), named);
    }
}
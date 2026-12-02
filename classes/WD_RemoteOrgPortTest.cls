/**
 * Remote REST port tests using Named Credential-shaped endpoints.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 */
@IsTest
private class WD_RemoteOrgPortTest {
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
     * @description Several queries and describes go in one Composite Batch call; a sub-error names the query.
     */
    @IsTest
    static void batchQueriesAndDescribes() {
        System.runAs(admin()) {
            WD_TestMock mock = new WD_TestMock();
            mock.bodyByPath.put(
                '/composite/batch',
                '{"hasErrors":false,"results":[' +
                '{"statusCode":200,"result":{"done":true,"records":[{"Id":"ws1","Name":"RMA Workspace"}]}},' +
                '{"statusCode":200,"result":{"done":true,"records":[{"Id":"i1"},{"Id":"i2"}]}}]}'
            );
            Test.setMock(HttpCalloutMock.class, mock);
            WD_RemoteOrgPort port = new WD_RemoteOrgPort('WD_Bell_Qa', 'TOKEN', '67.0');
            Test.startTest();
            List<List<Map<String, Object>>> rows = WD_RecordUtil.queryAll(
                port,
                new List<String>{ 'SELECT Id, Name FROM FulfillmentWorkspace', 'SELECT Id FROM FulfillmentWorkspaceItem' }
            );
            System.assertEquals(2, Limits.getCallouts(), 'one version check, then one round trip');
            System.assertEquals('RMA Workspace', rows[0][0].get('Name'));
            System.assertEquals(2, rows[1].size());
            System.assert(mock.lastBody.contains('FulfillmentWorkspaceItem'), mock.lastBody);

            mock.bodyByPath.put(
                '/composite/batch',
                '{"hasErrors":true,"results":[' +
                '{"statusCode":200,"result":{"name":"FulfillmentWorkspace","fields":[{"name":"Id","createable":false,"updateable":false},' +
                '{"name":"Name","createable":true,"updateable":true}]}},' +
                '{"statusCode":404,"result":[{"errorCode":"NOT_FOUND","message":"The requested resource does not exist"}]}]}'
            );
            WD_RecordUtil.prefetchDescribes(port, new List<String>{ 'FulfillmentWorkspace', 'NoSuchObject__c' });
            System.assertEquals(new Set<String>{ 'id', 'name' }, port.fieldNames('FulfillmentWorkspace'));

            mock.bodyByPath.put(
                '/composite/batch',
                '{"hasErrors":true,"results":[{"statusCode":400,"result":[{"errorCode":"INVALID_FIELD","message":"No such column Foo"}]}]}'
            );
            String failure;
            try {
                port.queryMany(new List<String>{ 'SELECT Foo FROM FulfillmentWorkspace' });
            } catch (WD_Types.AppException ex) {
                failure = ex.getMessage();
            }
            Test.stopTest();
            System.assertEquals('query: No such column Foo', failure);
        }
    }

    /**
     * @description An org that does not answer Composite Batch falls back to one query per call.
     */
    @IsTest
    static void batchFallsBackToSingleQueries() {
        System.runAs(admin()) {
            WD_TestMock mock = new WD_TestMock();
            mock.body = '{"done":true,"records":[{"Id":"x1"}]}';
            Test.setMock(HttpCalloutMock.class, mock);
            WD_RemoteOrgPort port = new WD_RemoteOrgPort('WD_Bell_Qa', 'TOKEN', '67.0');
            Test.startTest();
            List<List<Map<String, Object>>> rows = port.queryMany(new List<String>{ 'SELECT Id FROM A', 'SELECT Id FROM B' });
            Test.stopTest();
            System.assertEquals(2, rows.size());
            System.assertEquals('x1', rows[1][0].get('Id'));
            System.assertEquals(0, port.queryMany(new List<String>()).size());
        }
    }

    /**
     * @description Query flattens REST records; create returns id; patch succeeds.
     */
    @IsTest
    static void queryCreateUpdate() {
        System.runAs(admin()) {
            WD_TestMock mock = new WD_TestMock();
            mock.body =
                '{"done":true,"records":[{"Id":"ws1","Name":"RMA Workspace","attributes":{"type":"FulfillmentWorkspace"},' +
                '"Group":{"Name":"Shipping"}}]}';
            Test.setMock(HttpCalloutMock.class, mock);
            WD_RemoteOrgPort port = new WD_RemoteOrgPort('WD_Bell_Qa', 'TOKEN', '66.0');
            Test.startTest();
            List<Map<String, Object>> rows = port.query('SELECT Id, Name FROM FulfillmentWorkspace');
            mock.body = '{"id":"a01xx0000000001AAA","success":true}';
            String recId = port.createRecord('FulfillmentWorkspace', new Map<String, Object>{ 'Name' => 'X' });
            mock.statusCode = 204;
            mock.body = '';
            port.updateRecord('FulfillmentWorkspace', recId, new Map<String, Object>{ 'Description' => 'd' });
            Test.stopTest();
            System.assertEquals('RMA Workspace', rows[0].get('Name'));
            System.assertEquals('Shipping', rows[0].get('Group.Name'));
            System.assertEquals(false, port.isHost());
            System.assert(String.isNotBlank(recId));
            mock.statusCode = 200;
            mock.body =
                '{"fields":[{"name":"Id"},{"name":"Name"},{"name":"CustomFulfillmentScope"},' +
                '{"name":"ExecuteOnConditionData"},{"name":"ResumeOnConditionData"}]}';
            Set<String> names = port.fieldNames('FulfillmentStepDefinition');
            System.assertEquals(false, names.contains('customconfigparameter'));
            List<String> kept = WD_GraphExtractor.keepFields(
                names,
                new List<String>{ 'Id', 'CustomFulfillmentScope', 'CustomConfigParameter', 'ResumeOnConditionData' }
            );
            System.assertEquals(3, kept.size());
            System.assertEquals(false, String.join(kept, ',').contains('CustomConfigParameter'));
        }
    }

    /**
     * @description 401 becomes a session-expired error.
     */
    @IsTest
    static void queryUnauthorized() {
        System.runAs(admin()) {
            WD_TestMock mock = new WD_TestMock();
            mock.statusCode = 401;
            mock.body = '[{"message":"Session expired"}]';
            Test.setMock(HttpCalloutMock.class, mock);
            WD_RemoteOrgPort port = new WD_RemoteOrgPort('WD_Bell_Qa', 'TOKEN', '66.0');
            Test.startTest();
            try {
                port.query('SELECT Id FROM FulfillmentWorkspace');
                System.assert(false, 'should throw');
            } catch (WD_Types.AppException ex) {
                System.assert(ex.getMessage().contains('expired'), ex.getMessage());
            }
            mock.statusCode = 400;
            mock.body = '[{"message":"bad create"}]';
            try {
                port.createRecord('FulfillmentWorkspace', new Map<String, Object>{ 'Name' => 'X' });
                System.assert(false, 'create should throw');
            } catch (WD_Types.AppException ex) {
                System.assert(ex.getMessage().contains('create'), ex.getMessage());
            }
            mock.body = '[{"message":"bad update"}]';
            try {
                port.updateRecord('FulfillmentWorkspace', '001xx', new Map<String, Object>{ 'Name' => 'Y' });
                System.assert(false, 'update should throw');
            } catch (WD_Types.AppException ex) {
                System.assert(ex.getMessage().contains('update'), ex.getMessage());
            }
            Test.stopTest();
        }
    }

    /**
     * @description Fields only exist from the API version they shipped in, so the port uses the org's newest version.
     */
    @IsTest
    static void usesTheNewestVersionTheOrgOffers() {
        System.runAs(admin()) {
            WD_HttpRouteMock mock = new WD_HttpRouteMock()
                .route('GET', '/query/', 200, '{"done":true,"records":[]}')
                .route('GET', '/describe', 200, '{"fields":[{"name":"Name","createable":true,"updateable":true}]}')
                .route('POST', '/sobjects/ProductFulfillmentScenario/', 201, '{"id":"1axxx0000000001AAA"}')
                .route('GET', 'WD_Bell_Qa/services/data/', 200, '[{"version":"66.0"},{"version":"68.0"},"x",{}]');
            Test.setMock(HttpCalloutMock.class, mock);
            WD_RemoteOrgPort port = new WD_RemoteOrgPort('WD_Bell_Qa', 'TOKEN', '67.0');
            Test.startTest();
            port.query('SELECT Id, CustomScope FROM FulfillmentStepDependencyDef');
            port.query('SELECT Id FROM FulfillmentStepDependencyDef');
            port.createRecord('ProductFulfillmentScenario', new Map<String, Object>{ 'Name' => 'X', 'ConditionData' => '{}' });
            Test.stopTest();
            System.assertEquals(2, mock.count('/v68.0/query/'), String.join(mock.calls, '\n'));
            System.assertEquals(1, mock.count('/v68.0/sobjects/ProductFulfillmentScenario/describe'), 'condition objects too');
            System.assertEquals(1, mock.count('POST callout:WD_Bell_Qa/services/data/v68.0/sobjects/ProductFulfillmentScenario/'));
            System.assertEquals('GET callout:WD_Bell_Qa/services/data/', mock.calls[0]);
            System.assertEquals(5, mock.calls.size(), 'the org is asked once');
            System.assertEquals('67.0', WD_RemoteOrgPort.higherVersion('67.0', '66.0'), 'never below the configured version');
            System.assertEquals('67.0', WD_RemoteOrgPort.higherVersion('67.0', null));
            System.assertEquals('68.0', WD_RemoteOrgPort.higherVersion(null, '68.0'));
        }
    }

    @IsTest
    static void conditionCreateUsesApi67() {
        System.runAs(admin()) {
            WD_TestMock mock = new WD_TestMock();
            mock.body = '{"id":"1axxx0000000001AAA","success":true}';
            Test.setMock(HttpCalloutMock.class, mock);
            WD_RemoteOrgPort port = new WD_RemoteOrgPort('WD_Bell_Qa', 'TOKEN', '66.0');
            Test.startTest();
            String recId = port.createRecord('ProductFulfillmentScenario', new Map<String, Object>{ 'Name' => 'X' });
            Test.stopTest();
            System.assertEquals('1axxx0000000001AAA', recId);
            System.assert(mock.lastEndpoint.contains('/v67.0/sobjects/ProductFulfillmentScenario'), mock.lastEndpoint);
        }
    }

    @IsTest
    static void ingestUpdateCompletes() {
        System.runAs(admin()) {
            WD_TestMock mock = new WD_TestMock();
            mock.body = '{"fields":[{"name":"Id","updateable":true},{"name":"ConditionData","updateable":true}]}';
            Test.setMock(HttpCalloutMock.class, mock);
            WD_RemoteOrgPort port = new WD_RemoteOrgPort('WD_Bell_Qa', 'TOKEN', '66.0');
            Test.startTest();
            port.ingestUpdate(
                'ProductFulfillmentScenario',
                '1axxx0000000001AAA',
                new Map<String, Object>{ 'ConditionData' => '{"Rules":[]}' }
            );
            Test.stopTest();
            System.assert(mock.lastEndpoint.contains('/jobs/ingest'), mock.lastEndpoint);
            System.assertEquals('GET', mock.lastMethod);
        }
    }

    @IsTest
    static void ingestInsertReturnsId() {
        System.runAs(admin()) {
            WD_TestMock mock = new WD_TestMock();
            mock.body = '{"fields":[{"name":"Name","createable":true},{"name":"ConditionData","createable":true}]}';
            Test.setMock(HttpCalloutMock.class, mock);
            WD_RemoteOrgPort port = new WD_RemoteOrgPort('WD_Bell_Qa', 'TOKEN', '66.0');
            Test.startTest();
            String recId = port.ingestInsert(
                'ProductFulfillmentScenario',
                new Map<String, Object>{ 'Name' => 'X', 'ConditionData' => '{"Rules":[]}' }
            );
            Test.stopTest();
            System.assertEquals('1axBULK000000001AAA', recId);
            System.assert(mock.lastEndpoint.contains('successfulResults'), mock.lastEndpoint);
        }
    }

    @IsTest
    static void ingestManyUpdateCompletes() {
        System.runAs(admin()) {
            WD_TestMock mock = new WD_TestMock();
            mock.body = '{"fields":[{"name":"Id","updateable":true},{"name":"ConditionData","updateable":true}]}';
            Test.setMock(HttpCalloutMock.class, mock);
            WD_RemoteOrgPort port = new WD_RemoteOrgPort('WD_Bell_Qa', 'TOKEN', '66.0');
            Test.startTest();
            port.ingestMany(
                'ProductFulfillmentScenario',
                'update',
                new List<Map<String, Object>>{
                    new Map<String, Object>{ 'Id' => '1axxx0000000001AAA', 'ConditionData' => '{"Rules":[]}' },
                    new Map<String, Object>{ 'Id' => '1axxx0000000002AAA', 'ConditionData' => '{"Rules":[]}' }
                }
            );
            Test.stopTest();
            System.assert(mock.lastEndpoint.contains('/jobs/ingest'), mock.lastEndpoint);
        }
    }
}
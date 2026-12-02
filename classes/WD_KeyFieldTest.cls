/**
 * Tests for the configurable key field.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-19
 * @group P2O Team
 */
@IsTest
private class WD_KeyFieldTest {
    static final String STEP_DESCRIBE =
        '{"name":"FulfillmentStepDefinition","fields":[' +
        '{"name":"Id","createable":false,"updateable":false},' +
        '{"name":"Name","createable":true,"updateable":true},' +
        '{"name":"External_Key__c","createable":true,"updateable":true}]}';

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

    static Map<String, Object> row(String recordId, String key) {
        return new Map<String, Object>{ 'Id' => recordId, WD_KeyField.LOGICAL => key };
    }

    /**
     * @description The Default record names Global_Key__c; blank falls back to it; bad names are refused.
     */
    @IsTest
    static void settingIsReadAndChecked() {
        System.runAs(admin()) {
            WD_KeyField.configured = null;
            Assert.areEqual('Global_Key__c', WD_KeyField.name(), 'Default record names Global_Key__c');
            Assert.areEqual('Global_Key__c', WD_KeyField.validName('  '), 'blank uses Global_Key__c');
            Assert.areEqual('External_Key__c', WD_KeyField.validName(' External_Key__c '), 'value is trimmed');
            for (String bad : new List<String>{ 'Name', 'Bad__c WHERE Id != null', '1Key__c' }) {
                try {
                    WD_KeyField.validName(bad);
                    Assert.fail('should refuse ' + bad);
                } catch (WD_Types.AppException ex) {
                    Assert.isTrue(ex.getMessage().contains('custom field API name'), ex.getMessage());
                }
            }
        }
    }

    /**
     * @description Key columns the object or its lookup lacks are left out; WHERE text and app objects are untouched.
     */
    @IsTest
    static void missingKeyColumnsAreDropped() {
        System.runAs(admin()) {
            WD_KeyField.configured = 'Global_Key__c';
            WD_RoutePort port = new WD_RoutePort();
            port.fields.put('FulfillmentStepDefinition', new Set<String>{ 'id', 'name', 'global_key__c' });
            port.fields.put('FulfillmentStepDefinitionGroup', new Set<String>{ 'id', 'name' });
            port.fields.put('ValTfrmGrp', new Set<String>{ 'id', 'name' });
            Assert.areEqual(
                'SELECT Id, Name, Global_Key__c, AmendGroup.Name, Other.Global_Key__c FROM FulfillmentStepDefinition WHERE Name = \'A\'',
                WD_KeyField.forOrg(
                    port,
                    'SELECT Id, Name, Global_Key__c, AmendGroup.Global_Key__c, AmendGroup.Name, Other.Global_Key__c FROM FulfillmentStepDefinition WHERE Name = \'A\''
                ),
                'group key dropped, unknown lookup kept'
            );
            Assert.areEqual(
                'SELECT Id, Name FROM ValTfrmGrp',
                WD_KeyField.forOrg(port, 'SELECT Id, Name, Global_Key__c FROM ValTfrmGrp'),
                'object without the key queries by name'
            );
            String own = 'SELECT Id, Global_Key__c FROM WD_Diff_Item__c';
            Assert.areEqual(own, WD_KeyField.forOrg(port, own), 'app objects keep their own Global_Key__c');
            String plain = 'SELECT Id FROM FulfillmentStepDefinition';
            Assert.areEqual(plain, WD_KeyField.forOrg(port, plain), 'no key, no change');
            Assert.isFalse(WD_KeyField.has(port, 'ValTfrmGrp'), 'ValTfrmGrp has no key here');
            Assert.isTrue(WD_KeyField.has(new WD_RoutePort(), 'ValTfrmGrp'), 'no describe counts as present');
        }
    }

    /**
     * @description Another field name is used in SELECT, WHERE and lookups, and maps back to Global_Key__c.
     */
    @IsTest
    static void otherFieldNameIsTranslated() {
        System.runAs(admin()) {
            WD_KeyField.configured = 'External_Key__c';
            WD_RoutePort port = new WD_RoutePort();
            port.fields.put('FulfillmentStepDefinition', new Set<String>{ 'id', 'external_key__c' });
            Assert.areEqual(
                'SELECT Id, External_Key__c FROM FulfillmentStepDefinition WHERE External_Key__c = \'K\'',
                WD_KeyField.forOrg(port, 'SELECT Id, Global_Key__c FROM FulfillmentStepDefinition WHERE Global_Key__c = \'K\''),
                'configured name in the query'
            );
            Assert.areEqual('External_Key__c', WD_KeyField.physical('Global_Key__c'), 'key maps to the org field');
            Assert.areEqual('Name', WD_KeyField.physical('Name'), 'other fields stay');
            Map<String, Object> read = WD_KeyField.fromOrg(
                new Map<String, Object>{ 'Id' => 's1', 'External_Key__c' => 'K1', 'AmendGroup.External_Key__c' => 'G1' }
            );
            Assert.areEqual('K1', read.get('Global_Key__c'), 'row key renamed');
            Assert.areEqual('G1', read.get('AmendGroup.Global_Key__c'), 'lookup key renamed');
            Assert.isFalse(read.containsKey('External_Key__c'), 'org name removed');
            Map<String, Object> write = WD_KeyField.toOrg(new Map<String, Object>{ 'Name' => 'n', 'Global_Key__c' => 'K1' });
            Assert.areEqual('K1', write.get('External_Key__c'), 'payload uses the org field');
            Assert.isFalse(write.containsKey('Global_Key__c'), 'app name removed');

            WD_KeyField.configured = 'Global_Key__c';
            Map<String, Object> same = new Map<String, Object>{ 'Global_Key__c' => 'K1' };
            Assert.areEqual(same, WD_KeyField.toOrg(same), 'Global_Key__c payload unchanged');
            Assert.areEqual(same, WD_KeyField.fromOrg(same), 'Global_Key__c row unchanged');
        }
    }

    /**
     * @description A key on two records is not used for matching; the same record twice still is.
     */
    @IsTest
    static void sharedKeysAreNotIndexed() {
        System.runAs(admin()) {
            WD_KeyField.configured = 'Global_Key__c';
            Map<String, Map<String, Object>> idx = WD_KeyField.indexUnique(
                new List<Map<String, Object>>{
                    row('a', 'K'),
                    row('b', 'K'),
                    row('c', 'L'),
                    row('c', 'L'),
                    row('d', ''),
                    null
                }
            );
            Assert.areEqual(new Set<String>{ 'L' }, idx.keySet(), 'K is on two records');
            Assert.areEqual('c', idx.get('L').get('Id'), 'L maps to its record');
            Assert.isTrue(WD_KeyField.indexUnique(null).isEmpty(), 'null rows give an empty index');
        }
    }

    /**
     * @description The host port runs a query whose key field the object does not have, instead of failing.
     */
    @IsTest
    static void hostQuerySkipsMissingField() {
        System.runAs(admin()) {
            WD_KeyField.configured = 'Missing_Key__c';
            List<Map<String, Object>> rows = new WD_LocalOrgPort()
                .query('SELECT Id, Name, Global_Key__c FROM FulfillmentStepDefinitionGroup LIMIT 1');
            Assert.isNotNull(rows, 'query ran without the key column');
            WD_KeyField.configured = 'Global_Key__c';
            Assert.isNotNull(
                new WD_LocalOrgPort().query('SELECT Id, Global_Key__c FROM FulfillmentStepDefinitionGroup LIMIT 1'),
                'Global_Key__c still queried'
            );
        }
    }

    /**
     * @description The remote port asks for the org field, reads it back as Global_Key__c, and writes it by org name.
     */
    @IsTest
    static void remotePortTranslates() {
        System.runAs(admin()) {
            WD_KeyField.configured = 'External_Key__c';
            WD_TestMock mock = new WD_TestMock();
            mock.bodyByPath.put('/sobjects/FulfillmentStepDefinition/describe', STEP_DESCRIBE);
            mock.bodyByPath.put('/query/', '{"done":true,"records":[{"Id":"s1","External_Key__c":"K1"}]}');
            Test.setMock(HttpCalloutMock.class, mock);
            WD_RemoteOrgPort port = new WD_RemoteOrgPort('WD_Bell_Qa', 'TOKEN', '67.0');
            Test.startTest();
            List<Map<String, Object>> rows = port.query('SELECT Id, Global_Key__c FROM FulfillmentStepDefinition');
            String asked = EncodingUtil.urlDecode(mock.lastEndpoint, 'UTF-8');
            port.createRecord('FulfillmentStepDefinition', new Map<String, Object>{ 'Name' => 'Step', 'Global_Key__c' => 'K1' });
            Test.stopTest();
            Assert.isTrue(asked.contains('SELECT Id, External_Key__c FROM'), asked);
            Assert.areEqual('K1', rows[0].get('Global_Key__c'), 'read back as Global_Key__c');
            Assert.isTrue(mock.lastBody.contains('"External_Key__c":"K1"'), mock.lastBody);
            Assert.isFalse(mock.lastBody.contains('Global_Key__c'), mock.lastBody);
        }
    }

    /**
     * @description A describe that fails leaves the query as it was.
     */
    @IsTest
    static void unreadableDescribeKeepsKey() {
        System.runAs(admin()) {
            WD_KeyField.configured = 'Global_Key__c';
            WD_TestMock mock = new WD_TestMock();
            mock.statusCode = 500;
            Test.setMock(HttpCalloutMock.class, mock);
            Test.startTest();
            Boolean present = WD_KeyField.has(new WD_RemoteOrgPort('WD_Bell_Qa', 'TOKEN', '67.0'), 'ValTfrmGrp');
            Test.stopTest();
            Assert.isTrue(present, 'unknown counts as present');
        }
    }
}
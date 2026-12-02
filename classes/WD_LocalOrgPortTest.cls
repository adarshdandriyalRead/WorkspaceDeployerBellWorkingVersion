/**
 * Tests for the host-org port: delete, schema caches and value coercion.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-06
 * @group P2O Team
 */
@IsTest
private class WD_LocalOrgPortTest {
    @IsTest
    static void deleteRecordRemovesTheRow() {
        WD_Deployer_Config__c config = new WD_Deployer_Config__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            OAuth_Consumer_Key__c = 'KEY'
        );
        insert config;
        WD_LocalOrgPort port = new WD_LocalOrgPort();
        Test.startTest();
        port.deleteRecord('WD_Deployer_Config__c', config.Id);
        Test.stopTest();
        System.assertEquals(0, [SELECT COUNT() FROM WD_Deployer_Config__c]);
    }

    @IsTest
    static void schemaLookupsAreCached() {
        WD_LocalOrgPort port = new WD_LocalOrgPort();
        Set<String> first = port.fieldNames('WD_Deploy_Session__c');
        Set<String> createable = port.writableFields('WD_Deploy_Session__c', true);
        System.assertEquals(first, port.fieldNames('WD_Deploy_Session__c'));
        System.assertEquals(createable, port.writableFields('WD_Deploy_Session__c', true));
        System.assertEquals(true, first.contains('status__c'), first.toString());
        System.assertEquals(0, port.fieldNames('').size());
        System.assertEquals(0, port.writableFields('', false).size());
        System.assertEquals(0, port.query('').size());
    }

    @IsTest
    static void saveManySkipsUnknownAndDottedFields() {
        WD_LocalOrgPort port = new WD_LocalOrgPort();
        Test.startTest();
        List<Map<String, Object>> results = port.saveMany(
            'WD_Deployer_Config__c',
            new List<Map<String, Object>>{
                new Map<String, Object>{
                    'SetupOwnerId' => UserInfo.getOrganizationId(),
                    'OAuth_Consumer_Key__c' => 'KEY',
                    'Owner.Name' => 'ignored',
                    'No_Such_Field__c' => 'ignored'
                }
            },
            true
        );
        Test.stopTest();
        System.assertEquals(1, results.size());
        System.assertEquals(true, results[0].get('success'), String.valueOf(results[0].get('message')));
    }

    @IsTest
    static void coerceMatchesTheFieldType() {
        System.assertEquals(null, WD_LocalOrgPort.coerce(Schema.DisplayType.String, null));
        System.assertEquals(true, WD_LocalOrgPort.coerce(Schema.DisplayType.Boolean, 'TRUE'));
        System.assertEquals(false, WD_LocalOrgPort.coerce(Schema.DisplayType.Boolean, false));
        System.assertEquals(7, WD_LocalOrgPort.coerce(Schema.DisplayType.Integer, 7));
        System.assertEquals(8, WD_LocalOrgPort.coerce(Schema.DisplayType.Integer, Decimal.valueOf('8.6')));
        System.assertEquals(9, WD_LocalOrgPort.coerce(Schema.DisplayType.Integer, '9.0'));
        System.assertEquals(Decimal.valueOf('1.5'), WD_LocalOrgPort.coerce(Schema.DisplayType.Double, '1.5'));
        System.assertEquals(Decimal.valueOf('2'), WD_LocalOrgPort.coerce(Schema.DisplayType.Currency, Decimal.valueOf('2')));
        System.assertEquals('x', WD_LocalOrgPort.coerce(Schema.DisplayType.String, 'x'));
    }
}
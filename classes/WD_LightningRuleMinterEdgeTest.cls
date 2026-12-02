/**
 * Parsing edges of the Lightning rule minter: odd JSON, empty reads and cookie headers.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-06
 * @group P2O Team
 */
@IsTest
private class WD_LightningRuleMinterEdgeTest {
    @IsTest
    static void emptyReadsAndOddJsonReturnNothing() {
        System.assertEquals(0, WD_LightningRuleMinter.ruleKeysByScenario('https://x.my.salesforce.com', 'tok', new List<String>()).size());
        System.assertEquals(0, WD_LightningRuleMinter.compiledRules(new Map<String, Object>{ 'AllRulesData' => '[1]' }).size());
        System.assertEquals(0, WD_LightningRuleMinter.rulesOf('').size());
        System.assertEquals(0, WD_LightningRuleMinter.rulesOf('[1]').size());
        System.assertEquals(0, WD_LightningRuleMinter.rulesOf('{"Rules":{}}').size());
        System.assertEquals(0, WD_LightningRuleMinter.conditionKeys('{"Rules":[{"Criteria":{}}]}').size());
        System.assertEquals(0, WD_LightningRuleMinter.conditionKeys('{"Rules":[{"Criteria":[1,{"Conditions":[1]}]}]}').size());
        System.assertEquals(null, WD_LightningRuleMinter.encodedValue(null, 'fwuid'));
    }

    @IsTest
    static void cookiesIgnoreOtherAndBlankHeaders() {
        HttpResponse res = new HttpResponse();
        res.setHeader('X-Other', 'sid=nope');
        res.setHeader('Set-Cookie', '');
        System.assertEquals(0, WD_LightningRuleMinter.cookiesOf(res).size());
        res.setHeader('Set-Cookie', 'sid=abc; Path=/, oid=00D; Expires=Wed, 07 Oct 2026 10:00:00 GMT');
        Map<String, String> cookies = WD_LightningRuleMinter.cookiesOf(res);
        System.assertEquals('abc', cookies.get('sid'));
        System.assertEquals('00D', cookies.get('oid'));
    }

    @IsTest
    static void blankSettingsUseBuiltInNames() {
        WD_LightningRuleMinter.settings = new WD_Rule_Api__mdt();
        WD_LightningRuleMinter.renamed = null;
        System.assertEquals('createRules', WD_LightningRuleMinter.actionName('createRules'));
        System.assertEquals('editRule', WD_LightningRuleMinter.actionName('editRule'));
        System.assertEquals('getRuleset', WD_LightningRuleMinter.actionName('getRuleset'));
        System.assertEquals('other', WD_LightningRuleMinter.actionName('other'));
        System.assertEquals('/one/one.app', WD_LightningRuleMinter.setting(WD_Rule_Api__mdt.App_Page__c, '/one/one.app'));
        Map<String, Object> params = new Map<String, Object>{ 'recordId' => 'a' };
        System.assert(WD_LightningRuleMinter.toApi(params) === params, 'no overrides keeps the inputs');
        System.assertEquals(null, WD_LightningRuleMinter.fromApi(null));
    }

    @IsTest
    static void defaultRecordReadsLikeTheBuiltInNames() {
        WD_LightningRuleMinter.settings = null;
        WD_LightningRuleMinter.renamed = null;
        System.assertEquals('createRules', WD_LightningRuleMinter.actionName('createRules'));
        System.assertEquals('/aura?r=1', WD_LightningRuleMinter.setting(WD_Rule_Api__mdt.Aura_Path__c, '/aura?r=1'));
    }

    @IsTest
    static void settingsRenameActionsInputsAndOutputs() {
        WD_LightningRuleMinter.settings = new WD_Rule_Api__mdt(
            Create_Action__c = ' createRulesV2 ',
            Edit_Action__c = 'editRuleV2',
            Read_Action__c = 'getRulesetV2',
            Name_Overrides__c = '{"recordId":"targetId","RulesetId":"rulesetRef","ruleAPIName":"apiName","blank":""}'
        );
        WD_LightningRuleMinter.renamed = null;
        System.assertEquals('createRulesV2', WD_LightningRuleMinter.actionName('createRules'));
        System.assertEquals('editRuleV2', WD_LightningRuleMinter.actionName('editRule'));
        System.assertEquals('getRulesetV2', WD_LightningRuleMinter.actionName('getRuleset'));
        Map<String, Object> sent = WD_LightningRuleMinter.toApi(new Map<String, Object>{ 'recordId' => 'a1', 'isResumeOnRule' => true });
        System.assertEquals('a1', sent.get('targetId'));
        System.assertEquals(true, sent.get('isResumeOnRule'));
        System.assertEquals(false, sent.containsKey('recordId'));
        Map<String, Object> got = WD_LightningRuleMinter.fromApi(new Map<String, Object>{ 'rulesetRef' => '9Qw1' });
        System.assertEquals('9Qw1', got.get('RulesetId'));
        List<Map<String, Object>> rules = WD_LightningRuleMinter.compiledRules(
            new Map<String, Object>{ 'AllRulesData' => '{"r1":{"apiName":"Rule_1","ruleSequenceNumber":1}}' }
        );
        System.assertEquals('Rule_1', rules[0].get('ruleAPIName'));
        System.assertEquals(false, WD_LightningRuleMinter.renamedNames().containsKey('blank'));
    }

    @IsTest
    static void badOverridesJsonIsReported() {
        WD_LightningRuleMinter.settings = new WD_Rule_Api__mdt(Name_Overrides__c = '[1]');
        WD_LightningRuleMinter.renamed = null;
        String failure;
        try {
            WD_LightningRuleMinter.toApi(new Map<String, Object>());
        } catch (WD_Types.AppException ex) {
            failure = ex.getMessage();
        }
        System.assert(failure.contains('must be a JSON object'), failure);
        WD_LightningRuleMinter.settings = new WD_Rule_Api__mdt(Name_Overrides__c = 'not json');
        failure = null;
        try {
            WD_LightningRuleMinter.renamedNames();
        } catch (WD_Types.AppException ex) {
            failure = ex.getMessage();
        }
        System.assert(failure.contains('must be a JSON object'), failure);
    }
}
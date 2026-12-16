/**
 * Tests for WD_RuleSync: extra Lightning rules are deleted on the same Ruleset, step deletes follow the setting, and a
 * failed rule step puts the old condition JSON back.
 *
 * @author Adarsh Dandriyal
 * @date 2026-12-16
 * @group P2O Team
 */
@IsTest
private class WD_RuleSyncTest {
    static final String MY = 'https://acme--atlantic.sandbox.my.salesforce.com';
    static final String SCENARIO = '1axAu0000000001AAA';
    static final String STEP = '0qDAu0000000001AAA';
    static final String ONE_RULE = WD_LightningMock.ONE_RULE;
    static final String TWO_RULES = WD_LightningMock.TWO_RULES;

    /** @description Admin used by runAs. */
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

    /** @description No Ruleset yet falls back to createRules. */
    @IsTest
    static void syncCreatesMissingRuleset() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            Test.setMock(HttpCalloutMock.class, mock);
            Test.startTest();
            String created = WD_LightningRuleMinter.syncScenarioRules(MY, 'TOKEN', SCENARIO, ONE_RULE);
            Test.stopTest();
            System.assertEquals('created-rule 9QwAu0000000001AAA', created);
            System.assertEquals(true, WD_RuleSync.wrote(SCENARIO));
        }
    }

    /** @description A scenario with more target rules deletes the extras, re-reads the same Ruleset, then edits rule 1. */
    @IsTest
    static void syncDeletesExtraScenarioRules() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 2;
            mock.allRules = WD_LightningMock.twoCompiledRules('false');
            mock.rulesAfterDelete = WD_LightningMock.compiledRule('false');
            Test.setMock(HttpCalloutMock.class, mock);
            Test.startTest();
            String outcome = WD_LightningRuleMinter.syncScenarioRules(MY, 'TOKEN', SCENARIO, ONE_RULE);
            Test.stopTest();
            System.assertEquals(
                'rebuilt-rule 1 edited, 0 added, 1 deleted (Rule 2 [1]: STITags.Y equals SupplementalOrder)',
                outcome
            );
            System.assertEquals(new List<String>{ 'DFO_TGT_RS_Rule_2' }, mock.deletedRules);
            System.assertEquals(new List<String>{ 'DFO_TGT_RS_Rule_1' }, mock.editedRules);
            System.assertEquals(true, WD_RuleSync.wrote(SCENARIO));
        }
    }

    /** @description Extra step rules are left alone while Delete Extra Step Rules is off, and deleted once it is on. */
    @IsTest
    static void stepDeletesFollowTheSetting() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 2;
            mock.allRules = WD_LightningMock.twoCompiledRules('true');
            mock.rulesAfterDelete = WD_LightningMock.compiledRule('true');
            Test.setMock(HttpCalloutMock.class, mock);
            String message;
            Test.startTest();
            WD_LightningRuleMinter.settings = new WD_Rule_Api__mdt();
            try {
                WD_LightningRuleMinter.syncRules(MY, 'TOKEN', STEP, ONE_RULE, true);
            } catch (WD_Types.AppException ex) {
                message = ex.getMessage();
            }
            Integer deletesWhileOff = mock.deletedRules.size();
            WD_LightningRuleMinter.settings = new WD_Rule_Api__mdt(Delete_Extra_Step_Rules__c = true);
            String outcome = WD_LightningRuleMinter.syncRules(MY, 'TOKEN', STEP, ONE_RULE, true);
            Test.stopTest();
            System.assert(message != null && message.contains('switched off') && message.contains('rule 2 on the target Resume On'), message);
            System.assertEquals(0, deletesWhileOff);
            System.assertEquals('rebuilt-rule 0 edited, 0 added, 1 deleted (Rule 2 [1]: STITags.Y equals SupplementalOrder)', outcome);
            System.assert(mock.lastAuraRequest.contains('"isResumeOnRule":true'), mock.lastAuraRequest);
        }
    }

    /** @description A delete that leaves the record on another Ruleset, or with the wrong rule count, stops before editing. */
    @IsTest
    static void deleteStopsWhenTheRulesetChanges() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 2;
            mock.allRules = WD_LightningMock.twoCompiledRules('false');
            mock.rulesetIdAfterDelete = '9QwAu0000000099AAA';
            Test.setMock(HttpCalloutMock.class, mock);
            String moved;
            String kept;
            Test.startTest();
            try {
                WD_LightningRuleMinter.syncScenarioRules(MY, 'TOKEN', SCENARIO, ONE_RULE);
            } catch (WD_Types.AppException ex) {
                moved = ex.getMessage();
            }
            mock.existingRules = 2;
            mock.rulesetIdAfterDelete = null;
            mock.rulesAfterDelete = WD_LightningMock.twoCompiledRules('false');
            try {
                WD_LightningRuleMinter.syncScenarioRules(MY, 'TOKEN', '1axAu0000000002AAA', ONE_RULE);
            } catch (WD_Types.AppException ex) {
                kept = ex.getMessage();
            }
            Test.stopTest();
            System.assert(moved != null && moved.contains('now points at Ruleset 9QwAu0000000099AAA'), moved);
            System.assert(kept != null && kept.contains('still has 2 rules, expected 1'), kept);
            System.assertEquals(0, mock.editedRules.size());
        }
    }

    /** @description A delete the editor refuses changes nothing, so the record does not count as written. */
    @IsTest
    static void refusedDeleteIsNotAWrite() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 2;
            mock.allRules = WD_LightningMock.twoCompiledRules('false');
            mock.refuseDelete = true;
            Test.setMock(HttpCalloutMock.class, mock);
            String message;
            Test.startTest();
            try {
                WD_LightningRuleMinter.syncScenarioRules(MY, 'TOKEN', SCENARIO, ONE_RULE);
            } catch (WD_Types.AppException ex) {
                message = ex.getMessage();
            }
            Test.stopTest();
            System.assertEquals('Lightning deleteRule rule 2 of 2: Rule is in use', message);
            System.assertEquals(false, WD_RuleSync.wrote(SCENARIO));
            System.assertEquals(0, mock.editedRules.size());
        }
    }

    /** @description An appended rule that lands in another Ruleset is an error. */
    @IsTest
    static void appendMustStayInTheRuleset() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 1;
            mock.allRules = WD_LightningMock.compiledRule('true');
            mock.createReturn = '{"actions":[{"id":"1;a","state":"SUCCESS","returnValue":{"RulesetId":"9QwAu0000000077AAA"}}]}';
            Test.setMock(HttpCalloutMock.class, mock);
            String message;
            Test.startTest();
            try {
                WD_LightningRuleMinter.syncScenarioRules(MY, 'TOKEN', SCENARIO, TWO_RULES);
            } catch (WD_Types.AppException ex) {
                message = ex.getMessage();
            }
            Test.stopTest();
            System.assert(message != null && message.contains('went to Ruleset 9QwAu0000000077AAA'), message);
        }
    }

    /** @description A failed scenario rule step after the ConditionData write puts the old ConditionData back. */
    @IsTest
    static void bindRemotePutsOldConditionBack() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 2;
            mock.allRules = WD_LightningMock.twoCompiledRules('false');
            mock.refuseDelete = true;
            mock.rest.byObject.put(
                'scenario',
                new List<Map<String, Object>>{
                    new Map<String, Object>{ 'Id' => SCENARIO, 'ScenarioRuleId' => '9QwAu0000000001AAA', 'ConditionData' => '{"Rules":[],"old":"OLDJSON"}' }
                }
            );
            Test.setMock(HttpCalloutMock.class, mock);
            WD_TestMock source = new WD_TestMock();
            source.byObject.put(
                'scenario',
                new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => '1axAw0000000009AAA', 'ConditionData' => ONE_RULE } }
            );
            WD_Diff_Item__c item = new WD_Diff_Item__c(Kind__c = 'ScenarioRule', Source_Id__c = '1axAw0000000009AAA', Target_Id__c = SCENARIO);
            Test.startTest();
            WD_BindCache.bindRemote(source, new WD_RemoteOrgPort('WD_X', 'TOKEN', '68.0', MY), new List<WD_Diff_Item__c>{ item });
            Test.stopTest();
            System.assertEquals('Error', item.Deploy_Status__c);
            System.assert(item.Deploy_Message__c.contains('Rule is in use'), item.Deploy_Message__c);
            System.assert(item.Deploy_Message__c.contains('The old conditions were put back'), item.Deploy_Message__c);
            System.assertEquals('PATCH', mock.rest.lastMethod);
            System.assert(mock.rest.lastBody.contains('OLDJSON'), mock.rest.lastBody);
        }
    }

    /** @description A failed step rule step after the JSON write puts the old JSON back; a sent rule write keeps the new JSON. */
    @IsTest
    static void stepUpdatePutsOldConditionBack() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 2;
            mock.allRules = WD_LightningMock.twoCompiledRules('false');
            mock.rest.byObject.put(
                'step',
                new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => STEP, 'ExecuteOnConditionData' => '{"old":"OLDJSON"}' } }
            );
            Test.setMock(HttpCalloutMock.class, mock);
            WD_LightningRuleMinter.settings = new WD_Rule_Api__mdt();
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.steps.add(new Map<String, Object>{ 'Id' => '0qDAw0000000009AAA', 'ExecuteOnConditionData' => ONE_RULE });
            WD_RemoteOrgPort target = new WD_RemoteOrgPort('WD_X', 'TOKEN', '68.0', MY);
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), target, src);
            WD_Diff_Item__c item = new WD_Diff_Item__c(
                Kind__c = 'ExecutionRule',
                Change_Type__c = WD_Constants.CHANGE_UPDATE,
                Object_Api_Name__c = 'FulfillmentStepDefinition',
                Source_Id__c = '0qDAw0000000009AAA',
                Target_Id__c = STEP,
                Differing_Fields__c = 'ExecuteOnConditionData'
            );
            Test.startTest();
            job.updateOne(item);
            WD_RuleSync.begin(STEP);
            String kept = WD_RuleRestore.afterFailure(target, WD_RuleRestore.kept('FulfillmentStepDefinition', STEP, new Map<String, Object>{ 'ExecuteOnConditionData' => null }));
            Test.stopTest();
            System.assertEquals('Error', item.Deploy_Status__c);
            System.assert(item.Deploy_Message__c.contains('switched off'), item.Deploy_Message__c);
            System.assert(item.Deploy_Message__c.contains('The old conditions were put back'), item.Deploy_Message__c);
            System.assert(kept.contains('new conditions were kept'), kept);
            System.assertEquals('', WD_RuleRestore.afterFailure(target, null));
        }
    }

    /** @description An unreadable target gives no snapshot, and a failed put-back names the record to fix. */
    @IsTest
    static void restoreFailuresAreReported() {
        System.runAs(admin()) {
            Test.setMock(HttpCalloutMock.class, new WD_HttpRouteMock());
            WD_RemoteOrgPort target = new WD_RemoteOrgPort('WD_X', 'TOKEN', '68.0');
            WD_Diff_Item__c item = new WD_Diff_Item__c(
                Kind__c = 'ScenarioRule',
                Object_Api_Name__c = 'ProductFulfillmentScenario',
                Target_Id__c = SCENARIO
            );
            Test.startTest();
            WD_RuleRestore.Snapshot unread = WD_RuleRestore.before(target, item, new Set<String>{ 'ConditionData' });
            WD_RuleRestore.Snapshot skipped = WD_RuleRestore.before(target, item, new Set<String>{ 'Name' });
            String failed = WD_RuleRestore.afterFailure(
                target,
                WD_RuleRestore.kept('ProductFulfillmentScenario', SCENARIO, new Map<String, Object>{ 'ConditionData' => '{}' })
            );
            Test.stopTest();
            System.assertEquals(null, unread);
            System.assertEquals(null, skipped);
            System.assert(failed.startsWith('. Putting the old conditions back failed too'), failed);
            System.assert(failed.contains('open record ' + SCENARIO), failed);
        }
    }
}

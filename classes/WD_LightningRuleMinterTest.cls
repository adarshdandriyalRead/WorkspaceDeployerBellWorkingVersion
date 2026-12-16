/**
 * Tests for Lightning createRules minting of ProductFulfillmentScenario rules.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-27
 * @group P2O Team
 */
@IsTest
private class WD_LightningRuleMinterTest {
    static final String MY = 'https://acme--atlantic.sandbox.my.salesforce.com';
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

    static final String SCENARIO = '1axAu0000000001AAA';

    /** @description Single-rule scenario: session hand-off, one createRules, source apiName stripped. */
    @IsTest
    static void createsRuleThroughAura() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            Test.setMock(HttpCalloutMock.class, mock);
            Test.startTest();
            String rid = new WD_RemoteOrgPort('WD_X', 'TOKEN', '68.0', MY).mintScenarioRule('1axAu0000000001AAA', ONE_RULE);
            Test.stopTest();
            System.assertEquals('9QwAu0000000001AAA', rid);
            System.assertEquals(new List<String>{ '1' }, mock.createdRules);
            System.assert(mock.lastAuraRequest.contains('aura.token=CSRF=1'), mock.lastAuraRequest);
            System.assert(mock.lastAuraRequest.contains('"fwuid":"FW123"'), mock.lastAuraRequest);
            System.assertEquals(false, mock.lastAuraRequest.contains('DFO_1axSRC_RS'), 'source apiName must be stripped');
        }
    }

    /** @description Two-rule scenario appends both rules in SequenceNumber order to one Ruleset. */
    @IsTest
    static void createsEveryRuleInOrder() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            Test.setMock(HttpCalloutMock.class, mock);
            Test.startTest();
            String rid = WD_LightningRuleMinter.createScenarioRule(MY, 'TOKEN', '1axAu0000000001AAA', TWO_RULES);
            Test.stopTest();
            System.assertEquals('9QwAu0000000001AAA', rid);
            System.assertEquals(new List<String>{ '1', '2' }, mock.createdRules);
        }
    }

    /** @description A partly saved scenario only gets the missing rules. */
    @IsTest
    static void resumesAfterPartialSave() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 1;
            Test.setMock(HttpCalloutMock.class, mock);
            Test.startTest();
            WD_LightningRuleMinter.createScenarioRule(MY, 'TOKEN', '1axAu0000000001AAA', TWO_RULES);
            Test.stopTest();
            System.assertEquals(new List<String>{ '2' }, mock.createdRules);
        }
    }

    /** @description New cookies set ahead of sid or the CSRF cookie are learned and echoed until the real one arrives. */
    @IsTest
    static void learnsCookiesThatShadowSession() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.recsessionShadows.add('NewConsent');
            mock.oneAppShadows.add('AppPref');
            Test.setMock(HttpCalloutMock.class, mock);
            Test.startTest();
            String rid = WD_LightningRuleMinter.createScenarioRule(MY, 'TOKEN', '1axAu0000000001AAA', ONE_RULE);
            Test.stopTest();
            System.assertEquals('9QwAu0000000001AAA', rid);
            System.assert(mock.lastAuraCookie.contains('NewConsent=s1'), mock.lastAuraCookie);
            System.assert(mock.lastAuraCookie.contains('AppPref=a1'), mock.lastAuraCookie);
            System.assert(mock.lastAuraCookie.endsWith('sid=LXSID'), mock.lastAuraCookie);
        }
    }

    /** @description More shadowing cookies than retries ends with the cookie names in the error. */
    @IsTest
    static void givesUpWhenSidNeverArrives() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.recsessionShadows.addAll(new List<String>{ 'C1', 'C2', 'C3', 'C4' });
            Test.setMock(HttpCalloutMock.class, mock);
            String message;
            Test.startTest();
            try {
                WD_LightningRuleMinter.createScenarioRule(MY, 'TOKEN', '1axAu0000000001AAA', ONE_RULE);
            } catch (WD_Types.AppException ex) {
                message = ex.getMessage();
            }
            Test.stopTest();
            System.assert(message != null && message.contains('recsession set no sid cookie'), message);
        }
    }

    /** @description Exceptions and a rule landing on another Ruleset are raised. */
    @IsTest
    static void surfacesCreateRulesProblems() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            Test.setMock(HttpCalloutMock.class, mock);
            List<String> messages = new List<String>();
            Test.startTest();
            mock.createReturn = '{"actions":[{"state":"SUCCESS","returnValue":{"Exception":"bad tag"}}]}';
            try {
                WD_LightningRuleMinter.createScenarioRule(MY, 'TOKEN', '1axAu0000000001AAA', ONE_RULE);
            } catch (WD_Types.AppException ex) {
                messages.add(ex.getMessage());
            }
            mock.existingRules = 1;
            mock.createReturn = '{"actions":[{"state":"SUCCESS","returnValue":{"RulesetId":"9QwAu0000000009AAA"}}]}';
            try {
                WD_LightningRuleMinter.createScenarioRule(MY, 'TOKEN', '1axAu0000000001AAA', TWO_RULES);
            } catch (WD_Types.AppException ex) {
                messages.add(ex.getMessage());
            }
            Test.stopTest();
            System.assertEquals(2, messages.size(), messages);
            System.assert(messages[0].contains('bad tag'), messages[0]);
            System.assert(messages[1].contains('expected 9QwAu0000000001AAA'), messages[1]);
        }
    }

    /** @description Empty rules, bad hosts and missing Instance URL are refused before any callout. */
    @IsTest
    static void refusesUnsupportedInput() {
        System.runAs(admin()) {
            Integer refused = 0;
            Test.startTest();
            try {
                WD_LightningRuleMinter.createScenarioRule(MY, 'TOKEN', '1ax', '{"Rules":[]}');
            } catch (WD_Types.AppException ex) {
                refused++;
            }
            try {
                WD_LightningRuleMinter.lightningHost('https://example.com');
            } catch (WD_Types.AppException ex) {
                refused++;
            }
            try {
                new WD_RemoteOrgPort('WD_X', 'TOKEN', '68.0').mintScenarioRule('1ax', ONE_RULE);
            } catch (WD_Types.AppException ex) {
                refused++;
            }
            try {
                new WD_RemoteOrgPort('WD_X', 'TOKEN', '68.0').syncScenarioRule('1ax', ONE_RULE);
            } catch (WD_Types.AppException ex) {
                refused++;
            }
            try {
                WD_LightningRuleMinter.syncScenarioRules(MY, 'TOKEN', '1ax', '{"Rules":[]}');
            } catch (WD_Types.AppException ex) {
                refused++;
            }
            Test.stopTest();
            System.assertEquals(5, refused);
        }
    }

    /** @description Aura error envelopes and unreadable responses raise readable errors. */
    @IsTest
    static void parsesAuraFailures() {
        System.runAs(admin()) {
            Integer failed = 0;
            Test.startTest();
            for (String body : new List<String>{
                '*/{"event":{"descriptor":"markup://aura:invalidSession"}}/*ERROR*/',
                '{"actions":[{"state":"ERROR","error":[{"message":"nope"}]}]}',
                'not json'
            }) {
                HttpResponse res = new HttpResponse();
                res.setStatusCode(200);
                res.setBody(body);
                try {
                    WD_LightningRuleMinter.actionResult('createRules', res);
                } catch (WD_Types.AppException ex) {
                    failed++;
                }
            }
            Test.stopTest();
            System.assertEquals(3, failed);
        }
    }

    /** @description A bound rule whose value differs is re-saved through editRule under its target apiName. */
    @IsTest
    static void syncEditsDifferingRule() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 1;
            mock.allRules = WD_LightningMock.compiledRule('false');
            Test.setMock(HttpCalloutMock.class, mock);
            Test.startTest();
            String outcome = WD_LightningRuleMinter.syncScenarioRules(MY, 'TOKEN', SCENARIO, ONE_RULE);
            Test.stopTest();
            System.assertEquals('rebuilt-rule 1 edited, 0 added', outcome);
            System.assertEquals(new List<String>{ 'DFO_TGT_RS_Rule_1' }, mock.editedRules);
            System.assert(mock.lastAuraRequest.contains('"updatedRuleJsonString"'), mock.lastAuraRequest);
            System.assertEquals(false, mock.lastAuraRequest.contains('DFO_1axSRC_RS'), 'source apiName must be stripped');
        }
    }

    /** @description Same conditions but different logic is re-saved, and AND brackets are not a difference. */
    @IsTest
    static void syncEditsRuleWhenOnlyLogicDiffers() {
        String threeConds =
            '{"Rules":[{"SequenceNumber":"1","Criteria":[{"ConditionLogic":"#","Conditions":[' +
            '{"variableName":"STITags_A","operator":"Equals","value":"1","sequenceNumber":"1"},' +
            '{"variableName":"STITags_B","operator":"Equals","value":"2","sequenceNumber":"2"},' +
            '{"variableName":"STITags_C","operator":"Equals","value":"3","sequenceNumber":"3"}]}]}]}';
        Map<String, Object> compiled = new Map<String, Object>{
            'ruleSequenceNumber' => 1,
            'ruleAPIName' => 'DFO_TGT_RS_Rule_1',
            'expression' => '(1 OR 2) AND 3',
            'conditions' => new List<Object>{
                new Map<String, Object>{ 'sequence' => '1', 'resource' => 'STITags.A', 'operator' => 'equals', 'value' => '1' },
                new Map<String, Object>{ 'sequence' => '2', 'resource' => 'STITags.B', 'operator' => 'equals', 'value' => '2' },
                new Map<String, Object>{ 'sequence' => '3', 'resource' => 'STITags.C', 'operator' => 'equals', 'value' => '3' }
            }
        };
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 1;
            mock.allRules = JSON.serialize(new Map<String, Object>{ '9QaAu0000000001AAA' => compiled });
            Test.setMock(HttpCalloutMock.class, mock);
            Test.startTest();
            String same = WD_LightningRuleMinter.syncScenarioRules(MY, 'TOKEN', SCENARIO, threeConds.replace('#', '(1 OR 2) AND 3'));
            String changed = WD_LightningRuleMinter.syncScenarioRules(MY, 'TOKEN', SCENARIO, threeConds.replace('#', '1 AND 2 AND 3'));
            Test.stopTest();
            System.assertEquals('already-matches', same);
            System.assertEquals('rebuilt-rule 1 edited, 0 added', changed);
            System.assertEquals(
                WD_LightningRuleMinter.logicKey(1, '1 AND (2 AND 3)', 3),
                WD_LightningRuleMinter.logicKey(1, '1 AND 2 AND 3', 3)
            );
        }
    }

    /** @description Matching rules are left alone; a rule the target lacks is appended. */
    @IsTest
    static void syncKeepsMatchingRulesAndAppendsMissing() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 1;
            mock.allRules = WD_LightningMock.compiledRule('true');
            Test.setMock(HttpCalloutMock.class, mock);
            Test.startTest();
            String same = WD_LightningRuleMinter.syncScenarioRules(MY, 'TOKEN', SCENARIO, ONE_RULE);
            String grown = WD_LightningRuleMinter.syncScenarioRules(MY, 'TOKEN', SCENARIO, TWO_RULES);
            Test.stopTest();
            System.assertEquals('already-matches', same);
            System.assertEquals('rebuilt-rule 0 edited, 1 added', grown);
            System.assertEquals(0, mock.editedRules.size());
            System.assertEquals(new List<String>{ '2' }, mock.createdRules);
        }
    }


    /** @description Rule reads go READ_BATCH scenarios per Aura request and use the ConditionData key shape. */
    @IsTest
    static void readsRuleKeysInBatches() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 1;
            mock.allRules = WD_LightningMock.compiledRule('true');
            Test.setMock(HttpCalloutMock.class, mock);
            List<String> ids = new List<String>();
            for (Integer i = 0; i < WD_LightningRuleMinter.READ_BATCH + 5; i++) {
                ids.add('1axAu00000000' + String.valueOf(10000 + i).right(5));
            }
            Test.startTest();
            Map<String, List<String>> keys = new WD_RemoteOrgPort('WD_X', 'TOKEN', '68.0', MY).lightningRuleKeys(ids);
            Test.stopTest();
            System.assertEquals(ids.size(), keys.size());
            System.assertEquals(2, mock.auraPosts);
            System.assertEquals(WD_LightningRuleMinter.conditionKeys(ONE_RULE), keys.get(ids[0]));
            System.assertEquals(null, new WD_RemoteOrgPort('WD_X', 'TOKEN', '68.0').lightningRuleKeys(ids));
        }
    }

    /**
     * @description Only an explicit "no ruleset" flags a step as missing its rule: a failed read and a matching
     * compiled rule leave it unflagged.
     */
    @IsTest
    static void flagsOnlyRulesTheTargetSaysDoNotExist() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.failReads = true;
            Test.setMock(HttpCalloutMock.class, mock);
            WD_RemoteOrgPort port = new WD_RemoteOrgPort('WD_X', 'TOKEN', '68.0', MY);
            String stale = WD_BreCompiler.STALE_PREFIX + WD_BreCompiler.EXECUTE_ON;
            String noRule = WD_BreCompiler.NO_RULE_PREFIX + WD_BreCompiler.EXECUTE_ON;
            Map<String, Object> failed = new Map<String, Object>{ 'Id' => '0qDAu0000000003AAA', 'ExecuteOnConditionData' => ONE_RULE, 'ExecuteOnRuleId' => '9QwAu0000000009AAA' };
            Map<String, Object> missing = failed.clone();
            missing.put('Id', '0qDAu0000000001AAA');
            Map<String, Object> matching = failed.clone();
            matching.put('Id', '0qDAu0000000002AAA');
            Test.startTest();
            WD_BreCompiler.markStaleStepLightning(port, new List<Map<String, Object>>{ failed });
            mock.failReads = false;
            WD_BreCompiler.markStaleStepLightning(port, new List<Map<String, Object>>{ missing });
            mock.existingRules = 1;
            mock.allRules = WD_LightningMock.compiledRule('true');
            WD_BreCompiler.markStaleStepLightning(port, new List<Map<String, Object>>{ matching });
            Test.stopTest();
            System.assertEquals(null, failed.get(stale));
            System.assertEquals(false, WD_LightningRuleMinter.hasNoRuleset('0qDAu0000000003AAA', false));
            System.assertEquals(true, missing.get(stale));
            System.assertEquals(true, missing.get(noRule));
            System.assertEquals(false, WD_LightningRuleMinter.hasNoRuleset('0qDAu0000000001AAA', true));
            System.assert(WD_DiffEngine.staleNote(WD_BreCompiler.EXECUTE_ON, missing).contains('no compiled Lightning rule'));
            System.assertEquals(null, matching.get(stale));
            System.assertEquals(null, matching.get(noRule));
        }
    }

    /** @description ConditionData and getRuleset spell the same condition differently; keys must agree. */
    @IsTest
    static void conditionKeysNormalizeBothShapes() {
        System.assertEquals(
            WD_LightningRuleMinter.conditionKey(1, 'STITags_X', 'Equals', null),
            WD_LightningRuleMinter.conditionKey(1, 'STITags.X', 'equals', 'null')
        );
        System.assertNotEquals(
            WD_LightningRuleMinter.conditionKey(1, 'STITags_X', 'Equals', 'Cancel'),
            WD_LightningRuleMinter.conditionKey(1, 'STITags.X', 'equals', 'Cancel_WDTEST')
        );
        System.assertEquals(0, WD_LightningRuleMinter.compiledRules(new Map<String, Object>()).size());
        HttpResponse res = new HttpResponse();
        res.setStatusCode(200);
        res.setBody('{"actions":[{"id":"2;a","state":"SUCCESS","returnValue":{"RulesetExists":"true"}},{"id":"1;a","state":"ERROR"}]}');
        List<Map<String, Object>> values = WD_LightningRuleMinter.actionResults('getRuleset', res, 2);
        System.assertEquals(null, values[0]);
        System.assertEquals('true', values[1].get('RulesetExists'));
    }

    /** @description Compare flags a remote scenario whose Lightning rule no longer matches its ConditionData. */
    @IsTest
    static void compareFlagsStaleLightningRule() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 1;
            mock.allRules = WD_LightningMock.compiledRule('false');
            Test.setMock(HttpCalloutMock.class, mock);
            Map<String, Object> stale = new Map<String, Object>{ 'Id' => SCENARIO, 'ScenarioRuleId' => '9QwAu0000000001AAA', 'ConditionData' => ONE_RULE };
            Map<String, Object> current = new Map<String, Object>{
                'Id' => '1axAu0000000002AAA',
                'ScenarioRuleId' => '9QwAu0000000002AAA',
                'ConditionData' => ONE_RULE.replace('"value":"true"', '"value":"false"')
            };
            Map<String, Object> unbound = new Map<String, Object>{ 'Id' => '1axAu0000000003AAA', 'ConditionData' => ONE_RULE };
            Test.startTest();
            WD_BreCompiler.markStaleLightning(
                new WD_RemoteOrgPort('WD_X', 'TOKEN', '68.0', MY),
                new List<Map<String, Object>>{ stale, current, unbound }
            );
            WD_BreCompiler.markStaleLightning(new WD_TestMock(), new List<Map<String, Object>>{ current });
            Test.stopTest();
            System.assertEquals(true, stale.get('_breMismatch'));
            System.assertEquals(1, stale.get(WD_RuleText.RULES_PREFIX + 'ConditionData'));
            System.assertEquals(false, current.containsKey('_breMismatch'));
            System.assertEquals(false, unbound.containsKey('_breMismatch'));
            System.assertEquals(1, mock.auraPosts);
        }
    }

    /** @description Deploying onto a bound scenario keeps the target apiName and re-saves the stale rule. */
    @IsTest
    static void bindRemoteResavesBoundRule() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 1;
            mock.allRules = WD_LightningMock.compiledRule('false');
            mock.rest.byObject.put(
                'scenario',
                new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => SCENARIO, 'ScenarioRuleId' => '9QwAu0000000001AAA' } }
            );
            mock.rest.byObject.put(
                'ruleset',
                new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => '9QwAu0000000001AAA', 'Name' => 'DFO_TGT_RS' } }
            );
            Test.setMock(HttpCalloutMock.class, mock);
            WD_TestMock source = new WD_TestMock();
            source.byObject.put(
                'scenario',
                new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => '1axAw0000000009AAA', 'ConditionData' => ONE_RULE } }
            );
            WD_Diff_Item__c item = new WD_Diff_Item__c(Kind__c = 'ScenarioRule', Source_Id__c = '1axAw0000000009AAA', Target_Id__c = SCENARIO);
            Test.startTest();
            String err = WD_BindCache.bindRemote(source, new WD_RemoteOrgPort('WD_X', 'TOKEN', '68.0', MY), new List<WD_Diff_Item__c>{ item });
            Test.stopTest();
            System.assertEquals(null, err);
            System.assertEquals('Updated', item.Deploy_Status__c);
            System.assertEquals('Lightning rule rebuilt-rule 1 edited, 0 added', item.Deploy_Message__c);
            System.assertEquals(new List<String>{ 'DFO_TGT_RS_Rule_1' }, mock.editedRules);
            System.assert(mock.savedBody != null && mock.savedBody.contains('DFO_TGT_RS_Rule_1'), mock.savedBody);
            System.assertEquals(false, mock.savedBody.contains('DFO_1axSRC_RS'), 'source apiName must not reach the target');
        }
    }

    /** @description Deploying onto an unbound scenario still mints through createRules. */
    @IsTest
    static void bindRemoteMintsUnboundRule() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.rest.byObject.put('scenario', new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => SCENARIO } });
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
            System.assertEquals('Lightning rule created-rule 9QwAu0000000001AAA', item.Deploy_Message__c);
            System.assertEquals(new List<String>{ '1' }, mock.createdRules);
        }
    }

    /** @description The single-row path re-saves a reused Ruleset on a remote target too. */
    @IsTest
    static void singleRowReuseResavesRule() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 1;
            mock.allRules = WD_LightningMock.compiledRule('false');
            mock.rest.byObject.put(
                'scenario',
                new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => SCENARIO, 'ScenarioRuleId' => '9QwAu0000000001AAA' } }
            );
            mock.rest.byObject.put(
                'ruleset',
                new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => '9QwAu0000000001AAA', 'Name' => 'DFO_TGT_RS' } }
            );
            mock.rest.byObject.get('scenario')[0].put('ConditionData', ONE_RULE);
            Test.setMock(HttpCalloutMock.class, mock);
            Test.startTest();
            String token = WD_BreCompiler.syncScenario(new WD_RemoteOrgPort('WD_X', 'TOKEN', '68.0', MY), SCENARIO, ONE_RULE);
            mock.allRules = WD_LightningMock.compiledRule('true');
            String unchanged = WD_BreCompiler.syncScenario(new WD_RemoteOrgPort('WD_X', 'TOKEN', '68.0', MY), SCENARIO, ONE_RULE);
            Test.stopTest();
            System.assertEquals('rebuilt-rule 1 edited, 0 added', token);
            System.assertEquals('already-bound', unchanged);
        }
    }

    static final String STEP = '0qDAu0000000001AAA';

    /** @description Step rules go to the step record; Resume On passes isResumeOnRule true. */
    @IsTest
    static void stepSyncTargetsStepAndResumeFlag() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 1;
            mock.allRules = WD_LightningMock.compiledRule('false');
            Test.setMock(HttpCalloutMock.class, mock);
            WD_RemoteOrgPort port = new WD_RemoteOrgPort('WD_X', 'TOKEN', '68.0', MY);
            Test.startTest();
            String resumed = WD_BreCompiler.syncStep(port, STEP, WD_BreCompiler.RESUME_ON, ONE_RULE);
            String resumeRequest = mock.lastAuraRequest;
            String executed = WD_BreCompiler.syncStep(port, STEP, WD_BreCompiler.EXECUTE_ON, ONE_RULE);
            String executeRequest = mock.lastAuraRequest;
            Test.stopTest();
            System.assertEquals('rebuilt-rule 1 edited, 0 added', resumed);
            System.assertEquals('rebuilt-rule 1 edited, 0 added', executed);
            System.assert(resumeRequest.contains('"isResumeOnRule":true') && resumeRequest.contains(STEP), resumeRequest);
            System.assert(executeRequest.contains('"isResumeOnRule":false'), executeRequest);
            System.assertEquals('', WD_BreCompiler.syncStep(new WD_TestMock(), STEP, WD_BreCompiler.EXECUTE_ON, ONE_RULE));
            System.assertEquals('', WD_BreCompiler.syncStep(port, STEP, WD_BreCompiler.EXECUTE_ON, '{"Rules":[]}'));
        }
    }

    /** @description Compare flags a remote step whose Execution rule is stale and whose Resume On rule was never minted. */
    @IsTest
    static void compareFlagsStaleStepRules() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 1;
            mock.allRules = WD_LightningMock.compiledRule('false');
            Test.setMock(HttpCalloutMock.class, mock);
            Map<String, Object> step = new Map<String, Object>{
                'Id' => STEP,
                'ExecuteOnRuleId' => '9QwAu0000000001AAA',
                'ExecuteOnConditionData' => ONE_RULE,
                'ResumeOnConditionData' => ONE_RULE
            };
            Map<String, Object> current = new Map<String, Object>{
                'Id' => '0qDAu0000000002AAA',
                'ExecuteOnRuleId' => '9QwAu0000000002AAA',
                'ExecuteOnConditionData' => ONE_RULE.replace('"value":"true"', '"value":"false"')
            };
            Test.startTest();
            WD_BreCompiler.markStaleStepLightning(
                new WD_RemoteOrgPort('WD_X', 'TOKEN', '68.0', MY),
                new List<Map<String, Object>>{ step, current }
            );
            Test.stopTest();
            System.assertEquals(true, step.get('_stale_ExecuteOnConditionData'));
            System.assertEquals(true, step.get('_stale_ResumeOnConditionData'));
            System.assertEquals(false, current.containsKey('_stale_ExecuteOnConditionData'));
            System.assertEquals(1, mock.auraPosts);
        }
    }

    /** @description An Execution rule UPDATE patches the JSON, then re-saves the step's Lightning rule. */
    @IsTest
    static void executionRuleUpdateResavesStepRule() {
        System.runAs(admin()) {
            WD_LightningMock mock = new WD_LightningMock();
            mock.existingRules = 1;
            mock.allRules = WD_LightningMock.compiledRule('false');
            Test.setMock(HttpCalloutMock.class, mock);
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.steps.add(new Map<String, Object>{ 'Id' => '0qDAw0000000009AAA', 'ExecuteOnConditionData' => ONE_RULE });
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), new WD_RemoteOrgPort('WD_X', 'TOKEN', '68.0', MY), src);
            WD_Diff_Item__c item = new WD_Diff_Item__c(
                Kind__c = 'ExecutionRule',
                Change_Type__c = WD_Constants.CHANGE_UPDATE,
                Object_Api_Name__c = 'FulfillmentStepDefinition',
                Source_Id__c = '0qDAw0000000009AAA',
                Target_Id__c = STEP,
                Differing_Fields__c = 'ExecuteOnConditionData'
            );
            WD_Diff_Item__c resume = item.clone();
            resume.Kind__c = 'ResumeRule';
            resume.Differing_Fields__c = 'ResumeOnConditionData';
            Test.startTest();
            job.updateOne(item);
            job.updateOne(resume);
            Test.stopTest();
            System.assertEquals('Updated', item.Deploy_Status__c);
            System.assertEquals('ExecuteOnConditionData; Lightning rule rebuilt-rule Execution: 1 edited, 0 added', item.Deploy_Message__c);
            System.assertEquals(new List<String>{ 'DFO_TGT_RS_Rule_1' }, mock.editedRules);
            System.assertEquals('ResumeOnConditionData', resume.Deploy_Message__c, 'no source Resume On rule: clear only, no Lightning call');
        }
    }

    /** @description Stamping names the target Ruleset and each Rule_N; blank or bad input passes through. */
    @IsTest
    static void stampsTargetApiNames() {
        Map<String, Object> cond = (Map<String, Object>) JSON.deserializeUntyped(
            WD_BindCache.withApiNames(WD_RecordUtil.stripDfoApiNames(TWO_RULES), 'DFO_TGT_RS')
        );
        System.assertEquals('DFO_TGT_RS', cond.get('apiName'));
        Set<String> ruleApis = new Set<String>();
        for (Object rule : (List<Object>) cond.get('Rules')) {
            ruleApis.add((String) ((Map<String, Object>) rule).get('apiName'));
        }
        System.assertEquals(new Set<String>{ 'DFO_TGT_RS_Rule_1', 'DFO_TGT_RS_Rule_2' }, ruleApis);
        System.assertEquals(ONE_RULE, WD_BindCache.withApiNames(ONE_RULE, ''));
        System.assertEquals('not json', WD_BindCache.withApiNames('not json', 'DFO_TGT_RS'));
    }
}
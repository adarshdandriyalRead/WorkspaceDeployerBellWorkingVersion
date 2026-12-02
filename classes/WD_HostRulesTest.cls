/**
 * Lightning rules on the app's own org: deferral to the next batch, the rule-only pass, the host session and the
 * deploy progress counts.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-07
 * @group P2O Team
 */
@IsTest
private class WD_HostRulesTest {
    static final String RULE =
        '{"SequenceNumber":"1","Filter":"All",' +
        '"Criteria":[{"criteriaName":"Criteria_1","Conditions":[{"variableName":"STITags_X","operator":"Equals",' +
        '"valueDataType":"boolean","value":"true","valueType":"Literal","sequenceNumber":"1"}],"ConditionLogic":"1",' +
        '"SequenceNumber":"1"}],"Variables":[{"collection":true,"name":"STITags_X","dataType":"boolean","type":"Tag",' +
        '"fieldType":"INPUT,OUTPUT","contextTag":"X","category":"STITags"}]}';
    static final String CONDITION = '{"apiName":"DFO_1axSRC_RS","Rules":[' + RULE + ']}';
    static final String SCENARIO_ROW = 'FROM ProductFulfillmentScenario WHERE Id';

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

    /** @description Host-org port double: answers SOQL by fragment, records writes and Lightning rule calls. */
    class RulePort implements WD_OrgPort, WD_LightningRules {
        Boolean host = true;
        List<String> calls = new List<String>();
        Boolean fail = false;
        Map<String, List<String>> keys = new Map<String, List<String>>();
        List<Map<String, Object>> updated = new List<Map<String, Object>>();
        List<String> soqls = new List<String>();
        String failUpdate;
        final List<String> fragments = new List<String>();
        final Map<String, List<Map<String, Object>>> results = new Map<String, List<Map<String, Object>>>();

        RulePort answer(String fragment, List<Map<String, Object>> rows) {
            fragments.add(fragment);
            results.put(fragment, rows);
            return this;
        }

        public List<Map<String, Object>> query(String soql) {
            soqls.add(soql);
            for (String fragment : fragments) {
                if (soql.contains(fragment)) {
                    return results.get(fragment);
                }
            }
            return new List<Map<String, Object>>();
        }

        public String createRecord(String objectApi, Map<String, Object> fields) {
            return 'a0Z000000000001';
        }

        public void updateRecord(String objectApi, String recordId, Map<String, Object> fields) {
            if (String.isNotBlank(failUpdate)) {
                throw new WD_Types.AppException(failUpdate);
            }
            updated.add(fields);
        }

        public void deleteRecord(String objectApi, String recordId) {
            calls.add('delete ' + recordId);
        }

        public Boolean isHost() {
            return host;
        }

        public Set<String> fieldNames(String objectApi) {
            return new Set<String>();
        }

        public Set<String> writableFields(String objectApi, Boolean forCreate) {
            return new Set<String>();
        }

        public String mintScenarioRule(String scenarioId, String conditionJson) {
            check();
            calls.add('mint ' + scenarioId);
            return 'RS1';
        }

        public String syncScenarioRule(String scenarioId, String conditionJson) {
            check();
            calls.add('sync ' + scenarioId);
            return 'already-matches';
        }

        public Map<String, List<String>> lightningRuleKeys(List<String> recordIds, Boolean resumeOn) {
            calls.add('keys ' + resumeOn);
            return keys;
        }

        public String syncStepRule(String stepId, String conditionJson, Boolean resumeOn) {
            check();
            calls.add((resumeOn ? 'resume ' : 'execute ') + stepId);
            return 'rebuilt-rule 1 edited, 0 added';
        }

        void check() {
            if (fail) {
                throw new WD_Types.AppException('Lightning createRules HTTP 500');
            }
        }
    }

    /** @description Routes the Lightning session hand-off and the Aura rule actions of the host org. */
    class HostLightningMock implements HttpCalloutMock {
        Boolean handOff = true;
        Boolean rulesetExists = false;
        List<String> actions = new List<String>();

        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            String url = req.getEndpoint();
            res.setStatusCode(200);
            if (url.contains('/visualforce/session')) {
                if (handOff) {
                    res.setStatusCode(302);
                    res.setHeader('Location', '/visualforce/recsession?sid=abc');
                }
            } else if (url.contains('/visualforce/recsession')) {
                res.setStatusCode(302);
                res.setHeader('Set-Cookie', 'sid=LXSID; Path=/; Secure');
            } else if (url.endsWith('/one/one.app')) {
                res.setHeader('Set-Cookie', '__Host-ERIC_PROD-1=CSRF%3D1; Path=/; Secure');
                res.setBody(
                    'x%22fwuid%22%3A%22FW123%22%2C%22loaded%22%3A%7B' +
                    '%22APPLICATION%40markup%3A%2F%2Fone%3Aone%22%3A%22APP456%22%7D'
                );
            } else if (url.contains('/aura')) {
                res.setBody(auraReply(EncodingUtil.urlDecode(req.getBody(), 'UTF-8')));
            }
            return res;
        }

        String auraReply(String body) {
            Map<String, Object> message = (Map<String, Object>) JSON.deserializeUntyped(
                body.substringBetween('message=', '&aura.context=')
            );
            List<Object> replies = new List<Object>();
            for (Object raw : (List<Object>) message.get('actions')) {
                Map<String, Object> action = (Map<String, Object>) raw;
                String descriptor = (String) action.get('descriptor');
                actions.add(descriptor.substringAfter('ACTION$'));
                Map<String, Object> value = new Map<String, Object>{ 'RulesetId' => '9QwAu0000000001AAA' };
                if (descriptor.endsWith('getRuleset')) {
                    value.put('RulesetExists', rulesetExists ? 'true' : 'false');
                    value.put('RuleCount', rulesetExists ? '1' : '0');
                    value.put('AllRulesData', rulesetExists ? compiledRule() : null);
                }
                replies.add(new Map<String, Object>{ 'id' => action.get('id'), 'state' => 'SUCCESS', 'returnValue' => value });
            }
            return JSON.serialize(new Map<String, Object>{ 'actions' => replies });
        }

        String compiledRule() {
            return JSON.serialize(
                new Map<String, Object>{
                    '9QaAu0000000001AAA' => new Map<String, Object>{
                        'ruleSequenceNumber' => 1,
                        'ruleAPIName' => 'DFO_TGT_RS_Rule_1',
                        'expression' => '1',
                        'conditions' => new List<Object>{
                            new Map<String, Object>{ 'sequence' => '1', 'resource' => 'STITags.X', 'operator' => 'equals', 'value' => 'true' }
                        }
                    }
                }
            );
        }
    }

    static Map<String, Object> scenarioRow(String recId, String ruleId, String condition) {
        return new Map<String, Object>{ 'Id' => recId, 'ScenarioRuleId' => ruleId, 'ConditionData' => condition };
    }

    static WD_Diff_Item__c item(String kind, String change, String targetId) {
        return new WD_Diff_Item__c(
            Kind__c = kind,
            Change_Type__c = change,
            Record_Name__c = kind + ' ' + targetId,
            Object_Api_Name__c = kind == 'ExecutionRule' || kind == 'Step' ? 'FulfillmentStepDefinition' : 'ProductFulfillmentScenario',
            Source_Id__c = 'src-' + targetId,
            Target_Id__c = targetId
        );
    }

    static WD_Diff_Item__c pendingItem(String kind, String targetId, String base) {
        WD_Diff_Item__c row = item(kind, WD_Constants.CHANGE_UPDATE, targetId);
        row.Deploy_Status__c = WD_WorkspaceApply.STATUS_PENDING;
        row.Deploy_Message__c = (String.isBlank(base) ? '' : base + '; ') + WD_WorkspaceApply.PENDING_NOTE;
        return row;
    }

    /**
     * @description On a host without RulesetVersion a new scenario's rule waits for the next batch instead of
     * failing skip-no-shell, and a host step rule waits too.
     */
    @IsTest
    static void hostScenarioAndStepRulesAreDeferred() {
        System.runAs(admin()) {
            WD_BreCompiler.mockHostBre = false;
            RulePort port = new RulePort();
            port.answer(SCENARIO_ROW, new List<Map<String, Object>>{ scenarioRow('sc1', null, CONDITION) });
            Test.startTest();
            String scenario = WD_BreCompiler.syncScenario(port, 'sc1', CONDITION, null);
            String step = WD_BreCompiler.syncStep(port, 'st1', WD_BreCompiler.EXECUTE_ON, CONDITION);
            String noStep = WD_BreCompiler.syncStep(port, '', WD_BreCompiler.EXECUTE_ON, CONDITION);
            Test.stopTest();
            System.assertEquals(WD_BindCache.LIGHTNING_PENDING, scenario);
            System.assertEquals(WD_BindCache.LIGHTNING_PENDING, step);
            System.assertEquals('', noStep);
            System.assert(port.calls.isEmpty(), 'no Lightning call may follow the ConditionData write: ' + port.calls);
            System.assertEquals(1, port.updated.size(), 'ConditionData is written first');
        }
    }

    /** @description A connected org still mints in the same job, and a test double with no host stays unchanged. */
    @IsTest
    static void onlyHostRulePortsDefer() {
        WD_RoutePort plain = new WD_RoutePort();
        plain.host = true;
        RulePort notHost = new RulePort();
        notHost.host = false;
        System.assertEquals(false, WD_BindCache.deferredRules(plain));
        System.assertEquals(false, WD_BindCache.deferredRules(notHost));
        System.assertEquals(false, WD_BindCache.deferredRules(null));
        System.assertEquals(true, WD_BindCache.deferredRules(new WD_LocalOrgPort()));
        System.assertEquals(true, WD_BindCache.deferredRules(new RulePort()));
    }

    /** @description Rule-only, field and ConditionData updates on the host leave the row Pending with its fields. */
    @IsTest
    static void hostUpdatesLeaveRowsPending() {
        System.runAs(admin()) {
            WD_BreCompiler.mockHostBre = false;
            RulePort port = new RulePort();
            port.answer(SCENARIO_ROW, new List<Map<String, Object>>{ scenarioRow('scT', 'rs1', CONDITION) });
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.scenarios.add(new Map<String, Object>{ 'Id' => 'src-scT', 'ConditionData' => CONDITION, 'Description' => 'New' });
            src.steps.add(new Map<String, Object>{ 'Id' => 'src-stT', 'ExecuteOnConditionData' => CONDITION });
            WD_WorkspaceApply job = new WD_WorkspaceApply(port, port, src);
            WD_Diff_Item__c ruleOnly = item('ScenarioRule', WD_Constants.CHANGE_UPDATE, 'scT');
            ruleOnly.Differing_Fields__c = 'ScenarioRuleId';
            WD_Diff_Item__c fields = item('Scenario', WD_Constants.CHANGE_UPDATE, 'scT');
            fields.Differing_Fields__c = 'Description,ConditionData';
            WD_Diff_Item__c nameOnly = item('Scenario', WD_Constants.CHANGE_UPDATE, 'scT');
            nameOnly.Differing_Fields__c = 'Description';
            WD_Diff_Item__c created = item('ExecutionRule', WD_Constants.CHANGE_CREATE, 'stT');
            created.Deploy_Status__c = 'Created';
            created.Deploy_Message__c = 'Inserted with Global_Key__c';
            Test.startTest();
            job.updateOne(ruleOnly);
            job.updateOne(fields);
            job.updateOne(nameOnly);
            job.appendCompile(created, src.steps[0]);
            Test.stopTest();
            System.assertEquals(WD_WorkspaceApply.STATUS_PENDING, ruleOnly.Deploy_Status__c, ruleOnly.Deploy_Message__c);
            System.assertEquals(WD_WorkspaceApply.PENDING_NOTE, ruleOnly.Deploy_Message__c);
            System.assertEquals(WD_WorkspaceApply.STATUS_PENDING, fields.Deploy_Status__c, fields.Deploy_Message__c);
            System.assert(fields.Deploy_Message__c.endsWith('; ' + WD_WorkspaceApply.PENDING_NOTE), fields.Deploy_Message__c);
            System.assertEquals('Updated', nameOnly.Deploy_Status__c, 'no ConditionData change, no Lightning pass');
            System.assertEquals(WD_WorkspaceApply.STATUS_PENDING, created.Deploy_Status__c, created.Deploy_Message__c);
            System.assert(WD_WorkspaceApply.rulePending(created), created.Deploy_Message__c);
            System.assert(port.calls.isEmpty(), '' + port.calls);
        }
    }

    /** @description Bind-only rows on the host read the source once, before any write, and are left Pending. */
    @IsTest
    static void hostBindRowsReadSourceOnce() {
        System.runAs(admin()) {
            WD_BreCompiler.mockHostBre = false;
            RulePort port = new RulePort();
            port.answer(
                SCENARIO_ROW,
                new List<Map<String, Object>>{ scenarioRow('src-scT', null, CONDITION), scenarioRow('src-scU', null, CONDITION) }
            );
            WD_OrgGateway.mockPort = port;
            WD_Diff_Item__c first = item('ScenarioRule', WD_Constants.CHANGE_UPDATE, 'scT');
            WD_Diff_Item__c second = item('ScenarioRule', WD_Constants.CHANGE_UPDATE, 'scU');
            WD_Deploy_Session__c session = new WD_Deploy_Session__c(Workspace_Name__c = 'WML');
            Test.startTest();
            WD_WorkspaceApply.apply(session, new List<WD_Diff_Item__c>{ first, second });
            Test.stopTest();
            System.assert(WD_WorkspaceApply.rulePending(first), first.Deploy_Status__c + ' ' + first.Deploy_Message__c);
            System.assert(WD_WorkspaceApply.rulePending(second), second.Deploy_Status__c + ' ' + second.Deploy_Message__c);
            System.assertEquals(0, session.Error_Count__c);
            Integer sourceReads = 0;
            for (String soql : port.soqls) {
                if (soql.startsWith('SELECT Id, ConditionData FROM ProductFulfillmentScenario WHERE Id IN')) {
                    sourceReads++;
                }
            }
            System.assertEquals(1, sourceReads, '' + port.soqls);
        }
    }

    /**
     * @description A callout after an earlier row's write leaves the row untouched for the next batch; the same error
     * on the first row of a job is a real failure, so nothing loops.
     */
    @IsTest
    static void callAfterWriteStopsTheBatch() {
        System.runAs(admin()) {
            RulePort port = new RulePort();
            port.failUpdate = 'You have uncommitted work pending. Please commit or rollback before calling out';
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.scenarios.add(new Map<String, Object>{ 'Id' => 'src-sc1', 'Description' => 'New' });
            src.scenarios.add(new Map<String, Object>{ 'Id' => 'src-sc2', 'Description' => 'New' });
            WD_WorkspaceApply job = new WD_WorkspaceApply(port, port, src);
            WD_Diff_Item__c first = item('Scenario', WD_Constants.CHANGE_UPDATE, 'sc1');
            first.Differing_Fields__c = 'Description';
            WD_Diff_Item__c second = item('Scenario', WD_Constants.CHANGE_UPDATE, 'sc2');
            second.Differing_Fields__c = 'Description';
            Test.startTest();
            job.applyOne(first);
            Boolean afterFirst = job.callAfterWrite;
            insert new WD_Org_Connection__c(Name = 'W', Alias__c = 'Write' + String.valueOf(Crypto.getRandomInteger()));
            job.applyOne(second);
            Test.stopTest();
            System.assertEquals(false, afterFirst);
            System.assertEquals('Error', first.Deploy_Status__c, 'first row of a job fails for real');
            System.assertEquals(true, job.callAfterWrite);
            System.assertEquals(null, second.Deploy_Status__c, 'left for the next batch');
            System.assertEquals(false, WD_WorkspaceApply.isCallAfterWrite(null));
        }
    }

    /** @description The rule-only pass mints, re-saves, reports errors and keeps each row's Created / Updated outcome. */
    @IsTest
    static void finishRulesSavesEachPendingRule() {
        System.runAs(admin()) {
            RulePort port = new RulePort();
            port.answer('\'scNew\'', new List<Map<String, Object>>{ scenarioRow('scNew', null, CONDITION) });
            port.answer('\'scOld\'', new List<Map<String, Object>>{ scenarioRow('scOld', 'rs1', CONDITION) });
            port.answer('\'scEmpty\'', new List<Map<String, Object>>{ scenarioRow('scEmpty', null, '') });
            port.answer(
                '\'stA\'',
                new List<Map<String, Object>>{
                    new Map<String, Object>{ 'ExecuteOnConditionData' => CONDITION, 'ResumeOnConditionData' => CONDITION }
                }
            );
            WD_OrgGateway.mockPort = port;
            WD_Diff_Item__c fresh = pendingItem('Scenario', 'scNew', 'Inserted with Global_Key__c');
            WD_Diff_Item__c bound = pendingItem('ScenarioRule', 'scOld', '');
            WD_Diff_Item__c empty = pendingItem('Scenario', 'scEmpty', 'Description');
            WD_Diff_Item__c gone = pendingItem('Scenario', 'scGone', '');
            WD_Diff_Item__c stepRule = pendingItem('ExecutionRule', 'stA', '');
            WD_Diff_Item__c reused = pendingItem('Step', 'stA', 'Reused existing Global_Key__c stA');
            reused.Change_Type__c = WD_Constants.CHANGE_CREATE;
            WD_Diff_Item__c lostStep = pendingItem('ResumeRule', 'stGone', '');
            WD_Deploy_Session__c session = new WD_Deploy_Session__c(Workspace_Name__c = 'WML');
            Test.startTest();
            WD_WorkspaceApply.finishRules(
                session,
                new List<WD_Diff_Item__c>{ fresh, bound, empty, gone, stepRule, reused, lostStep }
            );
            Test.stopTest();
            System.assertEquals('Created', fresh.Deploy_Status__c, fresh.Deploy_Message__c);
            System.assertEquals('Inserted with Global_Key__c; Lightning rule created-rule RS1', fresh.Deploy_Message__c);
            System.assertEquals('Updated', bound.Deploy_Status__c);
            System.assertEquals('Lightning rule already-matches', bound.Deploy_Message__c);
            System.assertEquals('Updated', empty.Deploy_Status__c);
            System.assertEquals('Description; Lightning rule skip-empty', empty.Deploy_Message__c);
            System.assertEquals('Error', gone.Deploy_Status__c, gone.Deploy_Message__c);
            System.assertEquals('Updated', stepRule.Deploy_Status__c, stepRule.Deploy_Message__c);
            System.assertEquals('Lightning rule rebuilt-rule Execution: 1 edited, 0 added', stepRule.Deploy_Message__c);
            System.assertEquals('Updated', reused.Deploy_Status__c, reused.Deploy_Message__c);
            System.assert(reused.Deploy_Message__c.contains('Resume On: 1 edited'), reused.Deploy_Message__c);
            System.assertEquals('Error', lostStep.Deploy_Status__c, lostStep.Deploy_Message__c);
            System.assert(session.Error_Message__c.contains('is not on the target'), session.Error_Message__c);
            System.assert(port.calls.contains('mint scNew'), '' + port.calls);
            System.assert(port.calls.contains('sync scOld'), '' + port.calls);
            System.assert(port.calls.contains('resume stA'), '' + port.calls);
        }
    }

    /** @description A Lightning failure ends the row in Error, and a port that cannot save rules is refused. */
    @IsTest
    static void finishRulesReportsFailures() {
        System.runAs(admin()) {
            RulePort port = new RulePort();
            port.fail = true;
            port.answer(SCENARIO_ROW, new List<Map<String, Object>>{ scenarioRow('scNew', null, CONDITION) });
            WD_OrgGateway.mockPort = port;
            WD_Diff_Item__c failing = pendingItem('Scenario', 'scNew', 'Inserted with Global_Key__c');
            WD_Deploy_Session__c session = new WD_Deploy_Session__c(Workspace_Name__c = 'WML');
            Test.startTest();
            WD_WorkspaceApply.finishRules(session, new List<WD_Diff_Item__c>{ failing });
            WD_OrgGateway.mockPort = new WD_RoutePort();
            WD_Diff_Item__c refused = pendingItem('Scenario', 'scNew', '');
            WD_WorkspaceApply.finishRules(session, new List<WD_Diff_Item__c>{ refused });
            Test.stopTest();
            System.assertEquals('Error', failing.Deploy_Status__c);
            System.assert(failing.Deploy_Message__c.contains('compile-error: Lightning createRules HTTP 500'), failing.Deploy_Message__c);
            System.assertEquals('Error', refused.Deploy_Status__c);
            System.assert(refused.Deploy_Message__c.contains('cannot save Lightning rules'), refused.Deploy_Message__c);
        }
    }

    /** @description Rows past the callout reserve stay Pending for the next job; the first row always runs. */
    @IsTest
    static void finishRulesStopsAtCalloutReserve() {
        System.runAs(admin()) {
            RulePort port = new RulePort();
            port.answer(SCENARIO_ROW, new List<Map<String, Object>>{ scenarioRow('scNew', 'rs1', CONDITION) });
            WD_OrgGateway.mockPort = port;
            WD_WorkspaceApply.ruleCalloutReserve = 1000;
            WD_Diff_Item__c first = pendingItem('ScenarioRule', 'scNew', '');
            WD_Diff_Item__c second = pendingItem('ScenarioRule', 'scNew', '');
            Test.startTest();
            WD_WorkspaceApply.finishRules(new WD_Deploy_Session__c(), new List<WD_Diff_Item__c>{ first, second });
            Test.stopTest();
            System.assertEquals('Updated', first.Deploy_Status__c);
            System.assert(WD_WorkspaceApply.rulePending(second), second.Deploy_Message__c);
        }
    }

    /** @description A deploy batch runs pending rules alone, then the run ends Done with honest counts. */
    @IsTest
    static void deployBatchRunsPendingRulesFirst() {
        System.runAs(admin()) {
            WD_Org_Connection__c conn = new WD_Org_Connection__c(
                Name = 'T',
                Alias__c = 'Tgt' + String.valueOf(Crypto.getRandomInteger()),
                Auth_Type__c = WD_Constants.AUTH_HOST,
                Status__c = WD_Constants.STATUS_CONNECTED
            );
            insert conn;
            WD_Deploy_Session__c session = new WD_Deploy_Session__c(
                Source_Connection__c = conn.Id,
                Target_Connection__c = conn.Id,
                Workspace_Name__c = 'WML',
                Status__c = WD_Constants.SESSION_DEPLOYING
            );
            insert session;
            RulePort port = new RulePort();
            port.answer(SCENARIO_ROW, new List<Map<String, Object>>{ scenarioRow('scNew', null, CONDITION) });
            WD_OrgGateway.mockPort = port;
            WD_Diff_Item__c row = pendingItem('Scenario', 'scNew', 'Inserted with Global_Key__c');
            row.Session__c = session.Id;
            row.Change_Type__c = WD_Constants.CHANGE_CREATE;
            row.Selected__c = true;
            row.Sort_Order__c = 0;
            insert row;
            Test.startTest();
            new WD_JobQueueable(session.Id, true).execute(null);
            Test.stopTest();
            WD_Diff_Item__c after = [SELECT Deploy_Status__c, Deploy_Message__c FROM WD_Diff_Item__c WHERE Id = :row.Id];
            System.assertEquals('Created', after.Deploy_Status__c, after.Deploy_Message__c);
            WD_Deploy_Session__c done = [SELECT Status__c, Result_Summary__c, Selected_Count__c FROM WD_Deploy_Session__c WHERE Id = :session.Id];
            System.assertEquals(WD_Constants.SESSION_DONE, done.Status__c, done.Result_Summary__c);
            System.assert(done.Result_Summary__c.contains('1 of 1 applied'), done.Result_Summary__c);
            System.assertEquals(new List<String>{ 'mint scNew' }, port.calls);
        }
    }

    /** @description Progress counts this run only and names rows still waiting for their rule. */
    @IsTest
    static void progressCountsThisRun() {
        WD_Diff_Item__c done = new WD_Diff_Item__c(Deploy_Status__c = 'Created');
        WD_Diff_Item__c waiting = pendingItem('Scenario', 'sc1', '');
        WD_Diff_Item__c fresh = new WD_Diff_Item__c();
        WD_Deploy_Session__c session = new WD_Deploy_Session__c();
        WD_JobQueueable.stampCounts(session, new List<WD_Diff_Item__c>{ done, waiting, fresh }, 3);
        System.assertEquals(1, session.Create_Count__c);
        System.assertEquals(3, session.Selected_Count__c);
        System.assert(session.Result_Summary__c.contains('1 of 3 applied'), session.Result_Summary__c);
        System.assert(session.Result_Summary__c.contains('1 waiting for Lightning rules'), session.Result_Summary__c);
    }

    /** @description An unlink run is the ticked EXTRA rows only. */
    @IsTest
    static void unlinkRunIsTickedExtras() {
        WD_Diff_Item__c extra = item('Scenario', WD_Constants.CHANGE_EXTRA, 'scX');
        extra.Selected__c = true;
        WD_Diff_Item__c changed = item('Scenario', WD_Constants.CHANGE_UPDATE, 'scU');
        changed.Selected__c = true;
        List<WD_Diff_Item__c> run = WD_JobQueueable.runRows(new List<WD_Diff_Item__c>{ extra, changed }, true, null);
        System.assertEquals(1, run.size());
        System.assertEquals('scX', run[0].Target_Id__c);
    }

    /** @description Compare reads the host's compiled rules through Lightning when the host has no RulesetVersion. */
    @IsTest
    static void compareReadsHostRulesWithoutBre() {
        System.runAs(admin()) {
            WD_BreCompiler.mockHostBre = false;
            RulePort port = new RulePort();
            port.keys.put('sc1', new List<String>{ '1|stitags_x|equals|false' });
            List<Map<String, Object>> scenarios = new List<Map<String, Object>>{ scenarioRow('sc1', 'rs1', CONDITION) };
            Test.startTest();
            WD_BreCompiler.markStaleLightning(port, scenarios);
            WD_BreCompiler.mockHostBre = true;
            List<Map<String, Object>> breHost = new List<Map<String, Object>>{ scenarioRow('sc2', 'rs2', CONDITION) };
            WD_BreCompiler.markStaleLightning(port, breHost);
            Test.stopTest();
            System.assertEquals(true, scenarios[0].get('_breMismatch'));
            System.assertEquals(null, breHost[0].get('_breMismatch'), 'a RulesetVersion host is checked by markStaleRules');
            System.assertEquals(new List<String>{ 'keys false' }, port.calls);
        }
    }

    /** @description The host port opens its own Lightning session and mints, re-saves, reads and syncs rules. */
    @IsTest
    static void hostPortCallsItsOwnLightning() {
        System.runAs(admin()) {
            HostLightningMock mock = new HostLightningMock();
            Test.setMock(HttpCalloutMock.class, mock);
            WD_OrgGateway.mockHostSession = 'HOSTSID';
            WD_LocalOrgPort port = new WD_LocalOrgPort();
            Test.startTest();
            String minted = port.mintScenarioRule('1axAu0000000001AAA', CONDITION);
            mock.rulesetExists = true;
            String synced = port.syncScenarioRule('1axAu0000000001AAA', CONDITION);
            Map<String, List<String>> keys = port.lightningRuleKeys(new List<String>{ '1axAu0000000001AAA' }, false);
            String step = port.syncStepRule('0jNAu0000000001AAA', CONDITION, true);
            Test.stopTest();
            System.assertEquals('9QwAu0000000001AAA', minted);
            System.assertEquals('already-matches', synced);
            System.assert(keys.containsKey('1axAu0000000001AAA'), '' + keys);
            System.assertEquals('already-matches', step);
            System.assert(mock.actions.contains('createRules'), '' + mock.actions);
        }
    }

    /** @description A failed hand-off tells the user how to give this org a session; a write before the call is refused. */
    @IsTest
    static void hostPortExplainsSessionProblems() {
        System.runAs(admin()) {
            HostLightningMock mock = new HostLightningMock();
            mock.handOff = false;
            Test.setMock(HttpCalloutMock.class, mock);
            WD_OrgGateway.mockHostSession = 'HOSTSID';
            String handOff;
            String afterWrite;
            Test.startTest();
            try {
                new WD_LocalOrgPort().mintScenarioRule('1axAu0000000001AAA', CONDITION);
            } catch (WD_Types.AppException ex) {
                handOff = ex.getMessage();
            }
            insert new WD_Org_Connection__c(Name = 'W', Alias__c = 'Write' + String.valueOf(Crypto.getRandomInteger()));
            try {
                new WD_LocalOrgPort().syncStepRule('0jNAu0000000001AAA', CONDITION, false);
            } catch (WD_Types.AppException ex) {
                afterWrite = ex.getMessage();
            }
            Test.stopTest();
            System.assert(handOff != null && handOff.contains(WD_OrgGateway.HOST_LIGHTNING_HINT), handOff);
            System.assert(afterWrite != null && afterWrite.contains('before any write'), afterWrite);
        }
    }

    /** @description A saved, unexpired token for this org wins over the running session; expired ones are skipped. */
    @IsTest
    static void hostTokenPrefersSavedConnection() {
        System.runAs(admin()) {
            WD_OrgGateway.mockHostSession = 'HOSTSID';
            insert new WD_Org_Connection__c(
                Name = 'Old',
                Alias__c = 'Old' + String.valueOf(Crypto.getRandomInteger()),
                Auth_Type__c = WD_Constants.AUTH_SESSION,
                Status__c = WD_Constants.STATUS_CONNECTED,
                Org_Id__c = UserInfo.getOrganizationId(),
                Token_Cipher__c = WD_OrgGateway.encrypt('EXPIRED'),
                Token_Expires_At__c = Datetime.now().addMinutes(-5)
            );
            String fallback = WD_OrgGateway.hostLightningToken();
            insert new WD_Org_Connection__c(
                Name = 'Self',
                Alias__c = 'Self' + String.valueOf(Crypto.getRandomInteger()),
                Auth_Type__c = WD_Constants.AUTH_SESSION,
                Status__c = WD_Constants.STATUS_CONNECTED,
                Org_Id__c = UserInfo.getOrganizationId(),
                Token_Cipher__c = WD_OrgGateway.encrypt('SAVED'),
                Token_Expires_At__c = Datetime.now().addMinutes(60)
            );
            System.assertEquals('HOSTSID', fallback);
            System.assertEquals('SAVED', WD_OrgGateway.hostLightningToken());
        }
    }

    /** @description With no saved token and no session the error names the fix. */
    @IsTest
    static void hostTokenNeedsASession() {
        System.runAs(admin()) {
            String message;
            String token;
            try {
                token = WD_OrgGateway.hostLightningToken();
            } catch (WD_Types.AppException ex) {
                message = ex.getMessage();
            }
            System.assert(
                String.isNotBlank(token) || (message != null && message.contains(WD_OrgGateway.HOST_LIGHTNING_HINT)),
                message
            );
        }
    }
}
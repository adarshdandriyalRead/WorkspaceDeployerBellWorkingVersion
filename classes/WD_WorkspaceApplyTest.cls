/**
 * Apply, unlink, remap, and duplicate-key paths of WD_WorkspaceApply through test ports.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-29
 * @group P2O Team
 */
@IsTest
private class WD_WorkspaceApplyTest {
    static final String DUP_ID = '0qDTT0000000001AAA';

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
     * @description Unlink moves an EXTRA step to a holding group, deletes other EXTRA kinds, and skips or errors the rest.
     */
    @IsTest
    static void unlinkHandlesEachKind() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            WD_TestMock target = new WD_TestMock();
            target.byObject.put('step', new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => 'stT', 'Scope' => 'OrderItem' } });
            WD_OrgGateway.mockPorts.put(session.Target_Connection__c, target);
            List<WD_Diff_Item__c> rows = new List<WD_Diff_Item__c>{
                extra('Step', 'FulfillmentStepDefinition', 'stT'),
                extra('Dependency', 'FulfillmentStepDependencyDef', 'depT'),
                extra('Scenario', 'ProductFulfillmentScenario', 'scT'),
                extra('Swimlane', 'FulfillmentWorkspaceItem', 'itT'),
                extra('Step', 'FulfillmentStepDefinition', null),
                new WD_Diff_Item__c(Kind__c = 'Step', Change_Type__c = WD_Constants.CHANGE_UPDATE, Target_Id__c = 'x')
            };
            Test.startTest();
            String summary = WD_WorkspaceApply.unlink(session, rows);
            Test.stopTest();
            System.assert(summary.startsWith('UNLINK UPDATE 1, DELETE 3, SKIP 1, ERROR 1'), summary);
            System.assertEquals('Error', rows[4].Deploy_Status__c, 'EXTRA row without a target Id');
            System.assertEquals('Skipped', rows[5].Deploy_Status__c, 'only EXTRA rows unlink');
            Boolean movedStep = false;
            Integer deletes = 0;
            for (Map<String, Object> call : target.updated) {
                if (call.containsKey('_delete')) {
                    deletes++;
                } else if (call.get('Id') == 'stT' && call.containsKey('StepDefinitionGroupId')) {
                    movedStep = true;
                }
            }
            System.assert(movedStep, target.updated);
            System.assertEquals(3, deletes, target.updated);
            System.assertEquals('RMA Workspace leftover OrderItem', target.created[0].get('Name'));
        }
    }

    /**
     * @description UPDATE remaps catalog and integration lookups by code or DeveloperName, and copies plain fields.
     */
    @IsTest
    static void updateRemapsLookups() {
        System.runAs(admin()) {
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            Map<String, Object> sc = row('sc1', 'Internet', 'gk-sc');
            sc.put('ProductClassificationId', 'pcS');
            sc.put('ProductClassification.Code', 'PC_INTERNET');
            sc.put('ProductId', 'pS');
            sc.put('Product.ProductCode', 'O_FIBE_500');
            sc.put('Action', 'Add');
            src.scenarios.add(sc);
            Map<String, Object> step = row('st1', 'Send Order', 'gk-st');
            step.put('IntegrationDefinitionNameId', 'intS');
            step.put('Scope', 'OrderItem');
            step.put('AssignedToId', 'queueS');
            src.steps.add(step);
            WD_TestMock source = new WD_TestMock();
            source.byObject.put('integration', new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => 'intS', 'DeveloperName' => 'SOLM' } });
            WD_TestMock target = new WD_TestMock();
            target.byObject.put('classification', new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => 'pcT' } });
            target.byObject.put('product', new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => 'pT' } });
            target.byObject.put('integration', new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => 'intT' } });
            WD_WorkspaceApply job = new WD_WorkspaceApply(source, target, src);
            WD_Diff_Item__c scUpd = upd('Scenario', 'ProductFulfillmentScenario', 'sc1', 'scT', 'ProductClassificationId, ProductId, Action, ScenarioRuleId');
            WD_Diff_Item__c stUpd = upd('Step', 'FulfillmentStepDefinition', 'st1', 'stT', 'IntegrationDefinitionNameId, Scope, AssignedToId');
            Test.startTest();
            job.updateOne(scUpd);
            job.updateOne(stUpd);
            Test.stopTest();
            Map<String, Object> scCall = callFor(target.updated, 'scT');
            System.assertEquals('pcT', scCall.get('ProductClassificationId'));
            System.assertEquals('pT', scCall.get('ProductId'));
            System.assertEquals('Add', scCall.get('Action'));
            System.assert(!scCall.containsKey('ScenarioRuleId'), 'rule Ids are never copied');
            Map<String, Object> stCall = callFor(target.updated, 'stT');
            System.assertEquals('intT', stCall.get('IntegrationDefinitionNameId'));
            System.assertEquals('queueS', stCall.get('AssignedToId'), 'unmapped Id keeps the source value');
            System.assertEquals('Updated', stUpd.Deploy_Status__c, stUpd.Deploy_Message__c);
        }
    }

    /**
     * @description Missing catalog rows are copied to the target; blank names fail with a clear message.
     */
    @IsTest
    static void updateCopiesMissingCatalog() {
        System.runAs(admin()) {
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            Map<String, Object> sc = row('sc1', 'Internet', 'gk-sc');
            sc.put('ProductClassificationId', 'pcS');
            sc.put('ProductId', 'pS');
            src.scenarios.add(sc);
            Map<String, Object> bare = row('sc2', 'Bare', 'gk-sc2');
            bare.put('ProductId', 'pBare');
            src.scenarios.add(bare);
            WD_TestMock source = new WD_TestMock();
            source.byObject.put('classification', new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => 'pcS', 'Name' => 'Internet', 'Code' => 'PC_INTERNET' } });
            source.byObject.put('product', new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => 'pS', 'Name' => 'Fibe 500', 'ProductCode' => 'O_FIBE_500' } });
            WD_TestMock target = new WD_TestMock();
            WD_WorkspaceApply job = new WD_WorkspaceApply(source, target, src);
            WD_TestMock emptySource = new WD_TestMock();
            WD_WorkspaceApply noName = new WD_WorkspaceApply(emptySource, new WD_TestMock(), src);
            String failure;
            Test.startTest();
            job.updateOne(upd('Scenario', 'ProductFulfillmentScenario', 'sc1', 'scT', 'ProductClassificationId, ProductId'));
            try {
                noName.updateOne(upd('Scenario', 'ProductFulfillmentScenario', 'sc2', 'scT2', 'ProductId'));
            } catch (Exception ex) {
                failure = ex.getMessage();
            }
            Test.stopTest();
            System.assert(target.created.size() >= 2, target.created);
            System.assertEquals('PC_INTERNET', target.created[0].get('Code'));
            System.assertEquals('O_FIBE_500', target.created[1].get('ProductCode'));
            System.assert(failure != null && failure.contains('Name is missing'), failure);
        }
    }

    /**
     * @description A rule-only UPDATE with no field payload still reports a status, and a blank target Id fails.
     */
    @IsTest
    static void updateWithoutFieldsAndWithoutTarget() {
        System.runAs(admin()) {
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            Map<String, Object> step = row('st1', 'Send Order', 'gk-st');
            src.steps.add(step);
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), new WD_TestMock(), src);
            WD_Diff_Item__c ruleOnly = upd('ExecutionRule', 'FulfillmentStepDefinition', 'st1', 'stT', 'ExecuteOnRuleId');
            String failure;
            Test.startTest();
            job.updateOne(ruleOnly);
            try {
                job.updateOne(upd('Step', 'FulfillmentStepDefinition', 'st1', null, 'Scope'));
            } catch (Exception ex) {
                failure = ex.getMessage();
            }
            Test.stopTest();
            System.assertNotEquals(null, ruleOnly.Deploy_Status__c, 'status is always set');
            System.assert(failure != null && failure.startsWith('Cannot update'), failure);
        }
    }

    /**
     * @description CREATE of a swimlane, scenario, and dependency builds payloads with target Ids.
     */
    @IsTest
    static void createBuildsTargetPayloads() {
        System.runAs(admin()) {
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = row('ws1', 'RMA Workspace', 'gk-ws');
            src.groups.put('g1', new Map<String, Object>{ 'Id' => 'g1', 'Name' => 'Shipping', 'UsageType' => 'Standard', 'Global_Key__c' => 'gk-g' });
            Map<String, Object> item = row('it1', 'FWI-1', 'gk-it');
            item.put('_group', 'Shipping');
            item.put('ShowOrder', 2);
            item.put('FulfillmentStepDefinitionGroupId', 'g1');
            src.items.add(item);
            Map<String, Object> sc = row('sc1', 'Internet', 'gk-sc');
            sc.put('_group', 'Shipping');
            sc.put('FulfillmentStepDefnGroupId', 'g1');
            sc.put('ProductClassificationId', 'pcS');
            sc.put('ProductClassification.Code', 'PC_INTERNET');
            src.scenarios.add(sc);
            src.steps.add(row('stA', 'Reserve', 'gk-a'));
            src.steps.add(row('stB', 'Ship', 'gk-b'));
            Map<String, Object> dep = row('d1', 'Ship after Reserve', 'gk-d');
            dep.put('FulfillmentStepDefinitionId', 'stB');
            dep.put('FulfillmentStepDefinition.Global_Key__c', 'gk-b');
            dep.put('DependsOnStepDefinitionId', 'stA');
            dep.put('DependsOnStepDefinition.Global_Key__c', 'gk-a');
            dep.put('DependencyScope', 'Custom');
            dep.put('CustomScope', 'Reservation_CustomScope');
            dep.put('Owner_Team__c', '001Au00000ABCDE');
            src.dependencies.add(dep);
            src.extraFields.put('FulfillmentStepDependencyDef', new Set<String>{ 'customscope', 'owner_team__c' });
            Map<String, Object> orphan = row('d2', 'Orphan', 'gk-d2');
            orphan.put('FulfillmentStepDefinitionId', 'stX');
            orphan.put('DependsOnStepDefinitionId', 'stA');
            orphan.put('_dependent_step', 'Gone');
            orphan.put('_depends_on_step', 'Reserve');
            src.dependencies.add(orphan);
            WD_TestMock target = new WD_TestMock();
            target.byObject.put('group', new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => 'gT', 'Global_Key__c' => 'gk-g' } });
            target.byObject.put('classification', new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => 'pcT' } });
            target.byObject.put(
                'step',
                new List<Map<String, Object>>{
                    new Map<String, Object>{ 'Id' => 'tA', 'Global_Key__c' => 'gk-a' },
                    new Map<String, Object>{ 'Id' => 'tB', 'Global_Key__c' => 'gk-b' }
                }
            );
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), target, src);
            WD_Diff_Item__c lane = ins('Swimlane', 'FulfillmentWorkspaceItem', 'it1');
            WD_Diff_Item__c scIns = ins('Scenario', 'ProductFulfillmentScenario', 'sc1');
            WD_Diff_Item__c depIns = ins('Dependency', 'FulfillmentStepDependencyDef', 'd1');
            String failure;
            Test.startTest();
            job.createOne(lane);
            job.createOne(scIns);
            job.createOne(depIns);
            try {
                job.createOne(ins('Dependency', 'FulfillmentStepDependencyDef', 'd2'));
            } catch (Exception ex) {
                failure = ex.getMessage();
            }
            Test.stopTest();
            System.assertEquals('gT', target.created[0].get('FulfillmentStepDefinitionGroupId'), target.created);
            System.assertEquals('gT', target.created[1].get('FulfillmentStepDefnGroupId'));
            System.assertEquals('pcT', target.created[1].get('ProductClassificationId'));
            System.assertEquals('tB', target.created[2].get('FulfillmentStepDefinitionId'));
            System.assertEquals('tA', target.created[2].get('DependsOnStepDefinitionId'));
            System.assertEquals('Reservation_CustomScope', target.created[2].get('CustomScope'), 'a field the app has no rule for is copied');
            System.assert(!target.created[2].containsKey('Owner_Team__c'), 'a lookup with no matched target record is left out');
            System.assertNotEquals(null, failure, 'dependency with a missing end fails');
        }
    }

    /**
     * @description A DUPLICATE_VALUE insert reuses the Id from the error; a Callout step without its provider fails.
     */
    @IsTest
    static void createReusesDuplicateAndChecksCallout() {
        System.runAs(admin()) {
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = row('ws1', 'RMA Workspace', 'gk-ws');
            src.groups.put('g1', new Map<String, Object>{ 'Id' => 'g1', 'Name' => 'Shipping', 'Global_Key__c' => 'gk-g' });
            Map<String, Object> item = row('it1', 'FWI-1', 'gk-it');
            item.put('_group', 'Shipping');
            item.put('FulfillmentStepDefinitionGroupId', 'g1');
            src.items.add(item);
            Map<String, Object> step = row('st1', 'Reserve', 'gk-st');
            step.put('_group', 'Shipping');
            step.put('StepDefinitionGroupId', 'g1');
            src.steps.add(step);
            Map<String, Object> callout = row('st2', 'Send To OMS', 'gk-co');
            callout.put('StepType', 'Callout');
            callout.put('IntegrationDefinitionNameId', 'intS');
            callout.put('IntegrationDefinitionName.DeveloperName', 'OMS');
            src.steps.add(callout);
            DupPort target = new DupPort();
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), target, src);
            WD_Diff_Item__c stepIns = ins('Step', 'FulfillmentStepDefinition', 'st1');
            WD_Diff_Item__c laneIns = ins('Swimlane', 'FulfillmentWorkspaceItem', 'it1');
            String failure;
            Test.startTest();
            job.createOne(laneIns);
            job.createOne(stepIns);
            try {
                job.createOne(ins('Step', 'FulfillmentStepDefinition', 'st2'));
            } catch (Exception ex) {
                failure = ex.getMessage();
            }
            Test.stopTest();
            System.assertEquals(DUP_ID, stepIns.Target_Id__c);
            System.assert(stepIns.Deploy_Message__c.startsWith('Reused duplicate Global_Key'), stepIns.Deploy_Message__c);
            System.assertEquals(DUP_ID, laneIns.Target_Id__c);
            System.assert(target.patched.contains(DUP_ID), 'group key stamped on the duplicate');
            System.assert(failure != null && failure.contains('needs IntegrationProviderDef OMS'), failure);
            System.assertEquals(null, WD_WorkspaceApply.duplicateId('no id here'));
        }
    }

    /**
     * @description A scenario-rule-only selection binds rules; a mixed selection extracts and applies, skipping ORDER.
     */
    @IsTest
    static void applyBindOnlyAndMixed() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            WD_TestMock source = new WD_TestMock();
            source.byObject.put('workspace', new List<Map<String, Object>>{ row('ws1', 'RMA Workspace', 'gk-ws') });
            source.byObject.put('scenario', new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => 'sc1', 'ConditionData' => null } });
            WD_TestMock target = new WD_TestMock();
            WD_OrgGateway.mockPorts.put(session.Source_Connection__c, source);
            WD_OrgGateway.mockPorts.put(session.Target_Connection__c, target);
            WD_Diff_Item__c bind = upd('ScenarioRule', 'ProductFulfillmentScenario', 'sc1', 'scT', 'ConditionData');
            WD_Diff_Item__c order = new WD_Diff_Item__c(
                Kind__c = 'Swimlane',
                Change_Type__c = WD_Constants.CHANGE_ORDER,
                Object_Api_Name__c = 'FulfillmentStepDefinition',
                Record_Name__c = 'Shipping (step order)'
            );
            WD_Diff_Item__c header = upd('Workspace', 'FulfillmentWorkspace', 'ws1', 'wsT', 'Description');
            Test.startTest();
            String bindSummary = WD_WorkspaceApply.apply(session, new List<WD_Diff_Item__c>{ bind });
            String mixedSummary = WD_WorkspaceApply.apply(session, new List<WD_Diff_Item__c>{ order, header });
            Test.stopTest();
            System.assertNotEquals(null, bind.Deploy_Status__c, bindSummary);
            System.assertEquals('Skipped', order.Deploy_Status__c);
            System.assertEquals('ORDER is never deployed', order.Deploy_Message__c);
            System.assertEquals('Updated', header.Deploy_Status__c, mixedSummary);
        }
    }

    static WD_Deploy_Session__c newSession() {
        WD_Org_Connection__c srcConn = new WD_Org_Connection__c(
            Name = 'S',
            Alias__c = 'Src' + String.valueOf(Crypto.getRandomInteger()),
            Auth_Type__c = WD_Constants.AUTH_HOST,
            Status__c = WD_Constants.STATUS_CONNECTED
        );
        WD_Org_Connection__c tgtConn = new WD_Org_Connection__c(
            Name = 'T',
            Alias__c = 'Tgt' + String.valueOf(Crypto.getRandomInteger()),
            Auth_Type__c = WD_Constants.AUTH_HOST,
            Status__c = WD_Constants.STATUS_CONNECTED
        );
        insert new List<WD_Org_Connection__c>{ srcConn, tgtConn };
        WD_Deploy_Session__c session = new WD_Deploy_Session__c(
            Source_Connection__c = srcConn.Id,
            Target_Connection__c = tgtConn.Id,
            Workspace_Name__c = 'RMA Workspace',
            Status__c = WD_Constants.SESSION_READY
        );
        insert session;
        return session;
    }

    static WD_Diff_Item__c extra(String kind, String objectApi, String targetId) {
        return new WD_Diff_Item__c(
            Kind__c = kind,
            Change_Type__c = WD_Constants.CHANGE_EXTRA,
            Object_Api_Name__c = objectApi,
            Target_Id__c = targetId,
            Record_Name__c = kind + ' extra'
        );
    }

    static WD_Diff_Item__c upd(String kind, String objectApi, String sourceId, String targetId, String fields) {
        return new WD_Diff_Item__c(
            Kind__c = kind,
            Change_Type__c = WD_Constants.CHANGE_UPDATE,
            Object_Api_Name__c = objectApi,
            Source_Id__c = sourceId,
            Target_Id__c = targetId,
            Differing_Fields__c = fields,
            Record_Name__c = sourceId
        );
    }

    /**
     * @description Dependency ends resolve against the target graph by Global_Key, then by unique name and swimlane.
     */
    @IsTest
    static void dependencyEndsMatchTargetGraph() {
        System.runAs(admin()) {
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.steps.add(row('stK', 'Reserve', 'gk-k'));
            Map<String, Object> byName = row('stN', 'Ship', 'gk-n');
            byName.put('_group', 'Shipping');
            src.steps.add(byName);
            src.steps.add(row('stZ', 'Gone', 'gk-z'));
            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.steps.add(row('tK', 'Reserve Renamed', 'gk-k'));
            Map<String, Object> tShip = row('tN', 'Ship', null);
            tShip.put('_group', 'Shipping');
            tgt.steps.add(tShip);
            tgt.steps.add(row('tX', 'Gone', null));
            tgt.steps.add(row('tY', 'Gone', null));
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), new WD_TestMock(), src);
            job.tgtGraph = tgt;
            WD_Diff_Item__c dep = ins('Dependency', 'FulfillmentStepDependencyDef', 'd1');
            Map<String, Object> payload = job.createPayload(
                dep,
                new Map<String, Object>{ 'Name' => 'Ship after Reserve', 'FulfillmentStepDefinitionId' => 'stN', 'DependsOnStepDefinitionId' => 'stK' }
            );
            System.assertEquals('tN', payload.get('FulfillmentStepDefinitionId'));
            System.assertEquals('tK', payload.get('DependsOnStepDefinitionId'));
            String failure;
            try {
                job.createPayload(
                    dep,
                    new Map<String, Object>{ 'Name' => 'Gone after Reserve', 'FulfillmentStepDefinitionId' => 'stZ', 'DependsOnStepDefinitionId' => 'stK' }
                );
            } catch (WD_Types.AppException ex) {
                failure = ex.getMessage();
            }
            System.assertNotEquals(null, failure, 'two target steps share the name, so nothing is picked');
        }
    }

    /**
     * @description A picked step pulls in its lane's scenarios; ordered() ranks every kind.
     */
    @IsTest
    static void expandAddsLaneScenariosAndOrdersKinds() {
        String prefix = WD_Diff_Item__c.SObjectType.getDescribe().getKeyPrefix();
        List<WD_Diff_Item__c> rows = new List<WD_Diff_Item__c>();
        List<String> kinds = new List<String>{ 'Step', 'Scenario', 'ScenarioRule', 'ExecutionRule', 'Dependency', 'Other' };
        for (Integer i = 0; i < kinds.size(); i++) {
            rows.add(
                new WD_Diff_Item__c(
                    Id = Id.valueOf(prefix + String.valueOf(i + 1).leftPad(12, '0')),
                    Kind__c = kinds[i],
                    Change_Type__c = WD_Constants.CHANGE_UPDATE,
                    Swimlane__c = 'Shipping',
                    Record_Name__c = kinds[i] == 'Dependency' ? 'Nope → Missing' : kinds[i]
                )
            );
        }
        List<WD_Diff_Item__c> out = WD_WorkspaceApply.expand(rows, new Set<Id>{ rows[0].Id, rows[4].Id });
        System.assertEquals(4, out.size(), 'step, both scenario rows, dependency: ' + out);
        List<WD_Diff_Item__c> sorted = WD_WorkspaceApply.ordered(rows);
        System.assertEquals('Scenario', sorted[0].Kind__c);
        System.assertEquals('ScenarioRule', sorted[1].Kind__c);
        System.assertEquals('Step', sorted[2].Kind__c);
        System.assertEquals('ExecutionRule', sorted[3].Kind__c);
        System.assertEquals('Other', sorted[5].Kind__c);
    }

    static WD_Diff_Item__c ins(String kind, String objectApi, String sourceId) {
        return new WD_Diff_Item__c(
            Kind__c = kind,
            Change_Type__c = WD_Constants.CHANGE_CREATE,
            Object_Api_Name__c = objectApi,
            Source_Id__c = sourceId,
            Record_Name__c = sourceId
        );
    }

    static Map<String, Object> row(String recId, String name, String gkey) {
        return new Map<String, Object>{ 'Id' => recId, 'Name' => name, 'Global_Key__c' => gkey };
    }

    static Map<String, Object> callFor(List<Map<String, Object>> calls, String recId) {
        for (Map<String, Object> call : calls) {
            if (call.get('Id') == recId) {
                return call;
            }
        }
        return new Map<String, Object>();
    }

    /**
     * @description Port that answers a query with the rows of the first registered fragment it contains.
     */
    class AssigneePort implements WD_OrgPort {
        Map<String, List<Map<String, Object>>> answers = new Map<String, List<Map<String, Object>>>();
        List<String> asked = new List<String>();
        Map<String, Map<String, Object>> written = new Map<String, Map<String, Object>>();

        AssigneePort answer(String fragment, List<Map<String, Object>> rows) {
            answers.put(fragment, rows);
            return this;
        }

        /**
         * @description Rows of the first registered fragment the SOQL contains.
         * @param soql Query text
         * @return Rows, or none
         */
        public List<Map<String, Object>> query(String soql) {
            asked.add(soql);
            for (String fragment : answers.keySet()) {
                if (soql.contains(fragment)) {
                    return answers.get(fragment);
                }
            }
            return new List<Map<String, Object>>();
        }

        /**
         * @description Accepts every insert.
         * @param objectApi sObject
         * @param fields Values
         * @return Fixed new Id
         */
        public String createRecord(String objectApi, Map<String, Object> fields) {
            return 'newId';
        }

        /**
         * @description Keeps the last values written per record.
         * @param objectApi sObject
         * @param recordId Record
         * @param fields Values
         */
        public void updateRecord(String objectApi, String recordId, Map<String, Object> fields) {
            written.put(recordId, fields);
        }

        /**
         * @description Records the delete.
         * @param objectApi sObject
         * @param recordId Record
         */
        public void deleteRecord(String objectApi, String recordId) {
            written.put(recordId, null);
        }

        /**
         * @description Always a remote org.
         * @return false
         */
        public Boolean isHost() {
            return false;
        }

        /**
         * @description No describe, so every field is allowed.
         * @param objectApi sObject
         * @return Empty set
         */
        public Set<String> fieldNames(String objectApi) {
            return new Set<String>();
        }

        /**
         * @description No describe, so every field is allowed.
         * @param objectApi sObject
         * @param forCreate Insert or update
         * @return Empty set
         */
        public Set<String> writableFields(String objectApi, Boolean forCreate) {
            return new Set<String>();
        }
    }

    static List<Map<String, Object>> one(String field, String value) {
        return new List<Map<String, Object>>{ new Map<String, Object>{ field => value } };
    }

    static Map<String, Object> manualStep(String assignee) {
        Map<String, Object> step = row('st1', 'CreateLSR_PortIn', 'gk-st');
        step.put('StepType', 'ManualTask');
        step.put('AssignedToId', assignee);
        return step;
    }

    static WD_Diff_Item__c stepCreate() {
        return new WD_Diff_Item__c(
            Kind__c = 'Step',
            Change_Type__c = WD_Constants.CHANGE_CREATE,
            Object_Api_Name__c = 'FulfillmentStepDefinition',
            Source_Id__c = 'st1'
        );
    }

    /**
     * @description A new Manual Task step is assigned to the target queue with the same DeveloperName.
     */
    @IsTest
    static void createStepMapsQueueByDeveloperName() {
        System.runAs(admin()) {
            AssigneePort source = new AssigneePort().answer('FROM Group', one('DeveloperName', 'Port_In_Queue'));
            AssigneePort target = new AssigneePort().answer('DeveloperName = \'Port_In_Queue\'', one('Id', '00Gtgt'));
            WD_WorkspaceApply job = new WD_WorkspaceApply(source, target, new WD_GraphExtractor.Graph());
            Test.startTest();
            Map<String, Object> payload = job.createPayload(stepCreate(), manualStep('00Gsrc'));
            Map<String, Object> again = job.createPayload(stepCreate(), manualStep('00Gsrc'));
            Test.stopTest();
            Assert.areEqual('00Gtgt', payload.get('AssignedToId'), 'target queue Id');
            Assert.areEqual('00Gtgt', again.get('AssignedToId'), 'second step reuses the mapping');
            Assert.areEqual(1, source.asked.size(), 'the source queue is read once: ' + source.asked);
            Assert.isTrue(target.asked[0].contains('Type = \'Queue\''), target.asked[0]);
        }
    }

    /**
     * @description A queue missing on the target stops the step with a message naming the queue.
     */
    @IsTest
    static void missingQueueFailsClearly() {
        System.runAs(admin()) {
            AssigneePort source = new AssigneePort().answer('FROM Group', one('DeveloperName', 'Port_In_Queue'));
            WD_WorkspaceApply job = new WD_WorkspaceApply(source, new AssigneePort(), new WD_GraphExtractor.Graph());
            String failure;
            Test.startTest();
            try {
                job.createPayload(stepCreate(), manualStep('00Gsrc'));
            } catch (WD_Types.AppException ex) {
                failure = ex.getMessage();
            }
            Test.stopTest();
            Assert.isNotNull(failure, 'a step without its queue must not be created');
            Assert.isTrue(failure.contains('Queue Port_In_Queue is not on the target'), failure);
        }
    }

    /**
     * @description An assigned user is matched by email, with or without the sandbox .invalid suffix.
     */
    @IsTest
    static void updateMapsUserByEmail() {
        System.runAs(admin()) {
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.steps.add(manualStep('005src'));
            AssigneePort source = new AssigneePort().answer('FROM User', new List<Map<String, Object>>{
                new Map<String, Object>{ 'Name' => 'Port Agent', 'Email' => 'agent@bell.ca.invalid' }
            });
            AssigneePort target = new AssigneePort().answer('\'agent@bell.ca\', \'agent@bell.ca.invalid\'', one('Id', '005tgt'));
            WD_WorkspaceApply job = new WD_WorkspaceApply(source, target, src);
            WD_Diff_Item__c item = upd('Step', 'FulfillmentStepDefinition', 'st1', 'stT', 'AssignedToId');
            Test.startTest();
            job.updateOne(item);
            Test.stopTest();
            Assert.areEqual('Updated', item.Deploy_Status__c, item.Deploy_Message__c);
            Assert.areEqual('005tgt', target.written.get('stT').get('AssignedToId'), 'target user Id');
        }
    }

    /**
     * @description No user, or more than one, with that email on the target is an error, never a guess.
     */
    @IsTest
    static void unmatchedUserFailsClearly() {
        System.runAs(admin()) {
            List<Map<String, Object>> agent = new List<Map<String, Object>>{
                new Map<String, Object>{ 'Name' => 'Port Agent', 'Email' => 'agent@bell.ca' }
            };
            List<Map<String, Object>> twoUsers = new List<Map<String, Object>>{
                new Map<String, Object>{ 'Id' => '005a' },
                new Map<String, Object>{ 'Id' => '005b' }
            };
            WD_WorkspaceApply none = new WD_WorkspaceApply(new AssigneePort().answer('FROM User', agent), new AssigneePort(), new WD_GraphExtractor.Graph());
            WD_WorkspaceApply many = new WD_WorkspaceApply(
                new AssigneePort().answer('FROM User', agent),
                new AssigneePort().answer('FROM User', twoUsers),
                new WD_GraphExtractor.Graph()
            );
            List<String> failures = new List<String>();
            Test.startTest();
            for (WD_WorkspaceApply job : new List<WD_WorkspaceApply>{ none, many }) {
                try {
                    job.createPayload(stepCreate(), manualStep('005src'));
                } catch (WD_Types.AppException ex) {
                    failures.add(ex.getMessage());
                }
            }
            Test.stopTest();
            Assert.areEqual(2, failures.size(), String.valueOf(failures));
            Assert.isTrue(failures[0].contains('is not an active user'), failures[0]);
            Assert.isTrue(failures[1].contains('matches more than one active user'), failures[1]);
        }
    }

    /**
     * @description An assignee the source cannot identify keeps its Id; a blank one stays blank.
     */
    @IsTest
    static void unknownAssigneeKeepsSourceId() {
        System.runAs(admin()) {
            WD_WorkspaceApply job = new WD_WorkspaceApply(new AssigneePort(), new AssigneePort(), new WD_GraphExtractor.Graph());
            Test.startTest();
            Map<String, Object> queue = job.createPayload(stepCreate(), manualStep('00Gsrc'));
            Map<String, Object> user = job.createPayload(stepCreate(), manualStep('005src'));
            Map<String, Object> blank = job.createPayload(stepCreate(), manualStep(null));
            Test.stopTest();
            Assert.areEqual('00Gsrc', queue.get('AssignedToId'), 'unreadable source queue');
            Assert.areEqual('005src', user.get('AssignedToId'), 'unreadable source user');
            Assert.isFalse(blank.containsKey('AssignedToId'), 'no assignee on the source, none on the target');
        }
    }

    /**
     * @description Target port whose inserts fail with DUPLICATE_VALUE naming an existing row.
     */
    class DupPort implements WD_OrgPort {
        Set<String> patched = new Set<String>();

        public List<Map<String, Object>> query(String soql) {
            return new List<Map<String, Object>>();
        }

        public String createRecord(String objectApi, Map<String, Object> fields) {
            throw new WD_Types.AppException('DUPLICATE_VALUE: duplicates value on record with id: ' + DUP_ID);
        }

        public void updateRecord(String objectApi, String recordId, Map<String, Object> fields) {
            patched.add(recordId);
        }

        public void deleteRecord(String objectApi, String recordId) {
            patched.add(recordId);
        }

        public Boolean isHost() {
            return false;
        }

        public Set<String> fieldNames(String objectApi) {
            return new Set<String>();
        }

        public Set<String> writableFields(String objectApi, Boolean forCreate) {
            return new Set<String>();
        }
    }

    /**
     * @description Target catalog that finds Product2 only by Name, with the given code on that row.
     */
    class CatalogPort implements WD_OrgPort {
        String codeOnTarget;
        List<Map<String, Object>> created = new List<Map<String, Object>>();

        CatalogPort(String codeOnTarget) {
            this.codeOnTarget = codeOnTarget;
        }

        public List<Map<String, Object>> query(String soql) {
            if (soql.contains('FROM Product2 WHERE Name =')) {
                return new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => 'pName', 'ProductCode' => codeOnTarget } };
            }
            return new List<Map<String, Object>>();
        }

        public String createRecord(String objectApi, Map<String, Object> fields) {
            created.add(fields);
            return 'pNew';
        }

        public void updateRecord(String objectApi, String recordId, Map<String, Object> fields) {
            created.add(fields);
        }

        public void deleteRecord(String objectApi, String recordId) {
            created.add(new Map<String, Object>{ 'Id' => recordId });
        }

        public Boolean isHost() {
            return false;
        }

        public Set<String> fieldNames(String objectApi) {
            return new Set<String>();
        }

        public Set<String> writableFields(String objectApi, Boolean forCreate) {
            return new Set<String>();
        }
    }

    static WD_GraphExtractor.Graph fibeGraph() {
        WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
        Map<String, Object> sc = row('sc1', 'Fibe', 'gk-sc');
        sc.put('ProductId', 'pS');
        sc.put('Product.ProductCode', 'O_FIBE_500_BUNDLE');
        sc.put('Product.Name', 'Fibe 500');
        src.scenarios.add(sc);
        return src;
    }

    /**
     * @description A same-named target product with another code is a different product: deploy fails instead of re-pointing.
     */
    @IsTest
    static void sameNameOtherCodeFails() {
        System.runAs(admin()) {
            CatalogPort target = new CatalogPort('O_FIBE_500');
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), target, fibeGraph());
            String failure;
            Test.startTest();
            try {
                job.updateOne(upd('Scenario', 'ProductFulfillmentScenario', 'sc1', 'scT', 'ProductId'));
            } catch (Exception ex) {
                failure = ex.getMessage();
            }
            Test.stopTest();
            Assert.isNotNull(failure, 'deploy must not report a fake update');
            Assert.isTrue(failure.contains('O_FIBE_500_BUNDLE') && failure.contains('(O_FIBE_500)'), failure);
            Assert.isTrue(target.created.isEmpty(), 'nothing written to the target');
        }
    }

    /**
     * @description A same-named target product with no code is still reused.
     */
    @IsTest
    static void sameNameBlankCodeIsReused() {
        System.runAs(admin()) {
            CatalogPort target = new CatalogPort(null);
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), target, fibeGraph());
            Test.startTest();
            job.updateOne(upd('Scenario', 'ProductFulfillmentScenario', 'sc1', 'scT', 'ProductId'));
            Test.stopTest();
            Assert.areEqual('pName', target.created[0].get('ProductId'), 'the code-less product is reused');
        }
    }

    /**
     * @description Target with a retired and an active product under one code; rows come back in the order the SOQL asks for.
     */
    class RetiredCopyPort implements WD_OrgPort {
        List<Map<String, Object>> written = new List<Map<String, Object>>();

        public List<Map<String, Object>> query(String soql) {
            if (!soql.contains('FROM Product2 WHERE ProductCode =')) {
                return new List<Map<String, Object>>();
            }
            Map<String, Object> retired = new Map<String, Object>{ 'Id' => 'pRetired' };
            Map<String, Object> active = new Map<String, Object>{ 'Id' => 'pActive' };
            return soql.contains('ORDER BY IsActive DESC')
                ? new List<Map<String, Object>>{ active, retired }
                : new List<Map<String, Object>>{ retired, active };
        }

        public String createRecord(String objectApi, Map<String, Object> fields) {
            written.add(fields);
            return 'pNew';
        }

        public void updateRecord(String objectApi, String recordId, Map<String, Object> fields) {
            written.add(fields);
        }

        public void deleteRecord(String objectApi, String recordId) {
            written.add(new Map<String, Object>{ 'Id' => recordId });
        }

        public Boolean isHost() {
            return false;
        }

        public Set<String> fieldNames(String objectApi) {
            return new Set<String>();
        }

        public Set<String> writableFields(String objectApi, Boolean forCreate) {
            return new Set<String>();
        }
    }

    /**
     * @description A scenario is pointed at the active product when a retired copy shares its ProductCode.
     */
    @IsTest
    static void activeProductWinsOverRetiredCopy() {
        System.runAs(admin()) {
            RetiredCopyPort target = new RetiredCopyPort();
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), target, fibeGraph());
            Test.startTest();
            job.updateOne(upd('Scenario', 'ProductFulfillmentScenario', 'sc1', 'scT', 'ProductId'));
            Test.stopTest();
            Assert.areEqual('pActive', target.written[0].get('ProductId'), 'the active product is used');
        }
    }

    static final String UAT_KEY = 'b35a3892-uat';
    static final String OLD_KEY = '0a531809-old';

    /**
     * @description A unique same-Name group with a stray key is reused and stamped with the source key.
     */
    @IsTest
    static void uniqueNameIsReKeyed() {
        System.runAs(admin()) {
            GroupPort source = new GroupPort();
            GroupPort target = new GroupPort();
            target.addGroup('13oT00000000001', 'Update Billing', OLD_KEY);
            WD_WorkspaceApply job = new WD_WorkspaceApply(source, target, graphWith('13oS00000000001', 'Update Billing', UAT_KEY));

            String hit = job.stepGroup(new Map<String, Object>{ 'StepDefinitionGroupId' => '13oS00000000001' });
            WD_Diff_Item__c row = new WD_Diff_Item__c();
            WD_WorkspaceApply.mark(row, 'Created', 'Inserted');

            Assert.areEqual('13oT00000000001', hit, 'the existing group is reused');
            Assert.areEqual(UAT_KEY, target.keyOf('13oT00000000001'), 'source key stamped on the target group');
            Assert.isTrue(row.Deploy_Message__c.contains('re-keyed group "Update Billing" ' + OLD_KEY), 'row names the re-key');
        }
    }

    /**
     * @description Same Name on several target groups: the one in the source group's workspace is picked; a blank key is filled.
     */
    @IsTest
    static void sharedNamePicksSameWorkspace() {
        System.runAs(admin()) {
            GroupPort source = new GroupPort();
            source.addItem('13oS00000000002', 'In Flight');
            GroupPort target = new GroupPort();
            target.addGroup('13oT00000000002', 'Order Cancellation', 'disconnect-key');
            target.addGroup('13oT00000000003', 'Order Cancellation', null);
            target.addItem('13oT00000000002', 'Disconnect');
            target.addItem('13oT00000000003', 'In Flight');
            WD_WorkspaceApply job = new WD_WorkspaceApply(source, target, new WD_GraphExtractor.Graph());

            String hit = job.adoptGroup('13oS00000000002', 'Order Cancellation', 'db020197-uat');

            Assert.areEqual('13oT00000000003', hit, 'In Flight group chosen');
            Assert.areEqual('db020197-uat', target.keyOf('13oT00000000003'), 'blank key filled');
            Assert.areEqual('disconnect-key', target.keyOf('13oT00000000002'), 'other group untouched');
        }
    }

    /**
     * @description A target group carrying another source group's key is never taken over.
     */
    @IsTest
    static void keyOfAnotherSourceGroupIsHeld() {
        System.runAs(admin()) {
            GroupPort source = new GroupPort();
            source.addGroup('13oS00000000009', 'Other', OLD_KEY);
            GroupPort target = new GroupPort();
            target.addGroup('13oT00000000001', 'Update Billing', OLD_KEY);
            WD_WorkspaceApply job = new WD_WorkspaceApply(source, target, graphWith('13oS00000000001', 'Update Billing', UAT_KEY));

            String message;
            try {
                job.stepGroup(new Map<String, Object>{ 'StepDefinitionGroupId' => '13oS00000000001' });
            } catch (WD_Types.AppException ex) {
                message = ex.getMessage();
            }

            Assert.isTrue(message.contains('Swimlane group "Update Billing"'), 'error names the group: ' + message);
            Assert.isTrue(message.contains('different source group'), 'error says why: ' + message);
            Assert.areEqual(OLD_KEY, target.keyOf('13oT00000000001'), 'key not changed');
        }
    }

    /**
     * @description Several same-Name groups and none alone in the source workspace: nothing is picked or stamped.
     */
    @IsTest
    static void ambiguousNameIsHeld() {
        System.runAs(admin()) {
            GroupPort source = new GroupPort();
            GroupPort target = new GroupPort();
            target.addGroup('13oT00000000002', 'Order Cancellation', 'a');
            target.addGroup('13oT00000000003', 'Order Cancellation', 'b');
            WD_WorkspaceApply job = new WD_WorkspaceApply(source, target, new WD_GraphExtractor.Graph());

            Assert.isNull(job.adoptGroup('13oS00000000002', 'Order Cancellation', 'c'), 'ambiguous');
            Assert.isTrue(job.noGroupReason.contains('several groups'), job.noGroupReason);
            Assert.isNull(job.adoptGroup('13oS00000000004', 'Missing', 'd'), 'absent');
            Assert.isTrue(job.noGroupReason.contains('no group'), job.noGroupReason);
            Assert.areEqual(0, target.patches, 'nothing stamped');
        }
    }

    /**
     * @description A scenario whose lane key differs on the target lands in the same-Name lane, which takes the source key.
     */
    @IsTest
    static void scenarioLaneFoundByName() {
        System.runAs(admin()) {
            GroupPort target = new GroupPort();
            target.addGroup('13oT00000000001', 'MACD New LOB Notification', OLD_KEY);
            WD_WorkspaceApply job = new WD_WorkspaceApply(new GroupPort(), target, graphWith('13oS00000000001', 'MACD New LOB Notification', UAT_KEY));

            String hit = job.scenarioGroup(new Map<String, Object>{ 'FulfillmentStepDefnGroupId' => '13oS00000000001' });

            Assert.areEqual('13oT00000000001', hit, 'same-Name lane reused');
            Assert.areEqual(UAT_KEY, target.keyOf('13oT00000000001'), 'source key stamped on the target lane');
        }
    }

    /**
     * @description A scenario with no lane, or a lane missing on the target, fails instead of being created outside every workspace.
     */
    @IsTest
    static void scenarioWithoutLaneFails() {
        System.runAs(admin()) {
            WD_WorkspaceApply job = new WD_WorkspaceApply(new GroupPort(), new GroupPort(), graphWith('13oS00000000001', 'Gone Lane', UAT_KEY));
            String blank;
            String missing;
            try {
                job.scenarioGroup(new Map<String, Object>());
            } catch (WD_Types.AppException ex) {
                blank = ex.getMessage();
            }
            try {
                job.scenarioGroup(new Map<String, Object>{ 'FulfillmentStepDefnGroupId' => '13oS00000000001' });
            } catch (WD_Types.AppException ex) {
                missing = ex.getMessage();
            }

            Assert.areEqual('Source scenario has no swimlane', blank);
            Assert.isTrue(missing.contains('Swimlane group "Gone Lane" is not on the target org'), missing);
        }
    }

    static WD_GraphExtractor.Graph graphWith(String groupId, String name, String gkey) {
        WD_GraphExtractor.Graph graph = new WD_GraphExtractor.Graph();
        graph.groups.put(groupId, new Map<String, Object>{ 'Id' => groupId, 'Name' => name, 'Global_Key__c' => gkey });
        return graph;
    }

    /**
     * @description Org double answering group and swimlane-item queries by the quoted values in the SOQL.
     */
    class GroupPort implements WD_OrgPort {
        List<Map<String, Object>> groups = new List<Map<String, Object>>();
        List<Map<String, Object>> items = new List<Map<String, Object>>();
        Integer patches = 0;

        void addGroup(String groupId, String name, String gkey) {
            groups.add(new Map<String, Object>{ 'Id' => groupId, 'Name' => name, 'Global_Key__c' => gkey });
        }
        void addItem(String groupId, String workspace) {
            items.add(new Map<String, Object>{ 'FulfillmentStepDefinitionGroupId' => groupId, 'FulfillmentWorkspace.Name' => workspace });
        }
        String keyOf(String groupId) {
            for (Map<String, Object> row : groups) {
                if (row.get('Id') == groupId) {
                    return (String) row.get('Global_Key__c');
                }
            }
            return null;
        }
        Set<String> quoted(String soql) {
            Set<String> out = new Set<String>();
            Matcher m = Pattern.compile('\'([^\']*)\'').matcher(soql);
            while (m.find()) {
                out.add(m.group(1));
            }
            return out;
        }
        public List<Map<String, Object>> query(String soql) {
            Set<String> values = quoted(soql);
            String field = soql.contains('WHERE Global_Key__c') ? 'Global_Key__c' : 'Name';
            List<Map<String, Object>> out = new List<Map<String, Object>>();
            if (soql.contains('FROM FulfillmentStepDefinitionGroup')) {
                for (Map<String, Object> row : groups) {
                    if (values.contains((String) row.get(field))) {
                        out.add(row);
                    }
                }
                return out;
            }
            for (Map<String, Object> row : items) {
                Boolean inGroup = values.contains((String) row.get('FulfillmentStepDefinitionGroupId'));
                Boolean inWorkspace = !soql.contains('FulfillmentWorkspace.Name IN') ||
                    values.contains((String) row.get('FulfillmentWorkspace.Name'));
                if (inGroup && inWorkspace) {
                    out.add(row);
                }
            }
            return out;
        }
        public String createRecord(String objectApi, Map<String, Object> fields) {
            return null;
        }
        public void updateRecord(String objectApi, String recordId, Map<String, Object> fields) {
            patches++;
            for (Map<String, Object> row : groups) {
                if (row.get('Id') == recordId) {
                    row.putAll(fields);
                }
            }
        }
        public void deleteRecord(String objectApi, String recordId) {
            return;
        }
        public Boolean isHost() {
            return false;
        }
        public Set<String> fieldNames(String objectApi) {
            return new Set<String>();
        }
        public Set<String> writableFields(String objectApi, Boolean forCreate) {
            return new Set<String>();
        }
    }
}
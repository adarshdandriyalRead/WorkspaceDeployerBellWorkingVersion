/**
 * Diff engine CREATE/UPDATE/EXTRA coverage without callouts.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 */
@IsTest
private class WD_DiffEngineTest {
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
     * @description Missing step and condition mismatch produce selectable rows; extras do not deploy.
     */
    @IsTest
    static void diffsCreateUpdateExtra() {
        System.runAs(admin()) {
            WD_Org_Connection__c srcConn = new WD_Org_Connection__c(
                Name = 'S',
                Alias__c = 'Src',
                Auth_Type__c = WD_Constants.AUTH_HOST,
                Status__c = WD_Constants.STATUS_CONNECTED
            );
            WD_Org_Connection__c tgtConn = new WD_Org_Connection__c(
                Name = 'T',
                Alias__c = 'Tgt',
                Auth_Type__c = WD_Constants.AUTH_HOST,
                Status__c = WD_Constants.STATUS_CONNECTED
            );
            insert new List<WD_Org_Connection__c>{ srcConn, tgtConn };
            WD_Deploy_Session__c session = new WD_Deploy_Session__c(
                Source_Connection__c = srcConn.Id,
                Target_Connection__c = tgtConn.Id,
                Workspace_Name__c = 'RMA Workspace',
                Status__c = 'New'
            );
            insert session;

            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'RMA Workspace', 'gk-ws', 'A');
            src.workspace.put('Description', 'from source');
            Map<String, Object> item = rec('it1', 'Shipping', 'gk-item', null);
            item.put('_group', 'Shipping');
            item.put('ShowOrder', 1);
            item.put('FulfillmentStepDefinitionGroupId', 'g1');
            src.items.add(item);
            src.groups.put('g1', rec('g1', 'Shipping', 'gk-g', null));
            Map<String, Object> step = rec('st1', 'Send Notification', 'gk-step', null);
            step.put('_group', 'Shipping');
            step.put('Scope', 'OrderItem');
            step.put('ExecuteOnConditionData', '{"x":1}');
            src.steps.add(step);
            Map<String, Object> sc = rec('sc1', 'Internet', 'gk-sc', null);
            sc.put('_group', 'Shipping');
            sc.put('ConditionData', '{"s":1}');
            src.scenarios.add(sc);

            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'RMA Workspace', 'gk-ws', 'B');
            tgt.workspace.put('Description', 'from target');
            Map<String, Object> tStep = rec('st2', 'Send Notification', 'gk-step', null);
            tStep.put('_group', 'Shipping');
            tStep.put('Scope', 'OrderItem');
            tStep.put('ExecuteOnConditionData', '{"x":2}');
            tgt.steps.add(tStep);
            Map<String, Object> extra = rec('st3', 'Leftover', 'gk-extra', null);
            extra.put('_group', 'Shipping');
            extra.put('Name', 'Leftover');
            tgt.steps.add(extra);

            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            Test.stopTest();

            Set<String> kinds = new Set<String>();
            Set<String> changes = new Set<String>();
            for (WD_Diff_Item__c row : rows) {
                kinds.add(row.Kind__c);
                changes.add(row.Change_Type__c);
            }
            System.assert(changes.contains(WD_Constants.CHANGE_CREATE), 'missing swimlane/scenario');
            System.assert(changes.contains(WD_Constants.CHANGE_UPDATE), 'description or rule');
            System.assert(changes.contains(WD_Constants.CHANGE_EXTRA), 'leftover step');
            System.assert(kinds.contains('ExecutionRule') || kinds.contains('Workspace'), kinds);
        }
    }

    /**
     * @description Each row keeps who created and last changed the record on the source and on the target.
     */
    @IsTest
    static void auditColumnsCoverBothOrgs() {
        System.runAs(admin()) {
            WD_Org_Connection__c srcConn = new WD_Org_Connection__c(Name = 'S', Alias__c = 'Src', Auth_Type__c = WD_Constants.AUTH_HOST, Status__c = WD_Constants.STATUS_CONNECTED);
            WD_Org_Connection__c tgtConn = new WD_Org_Connection__c(Name = 'T', Alias__c = 'Tgt', Auth_Type__c = WD_Constants.AUTH_HOST, Status__c = WD_Constants.STATUS_CONNECTED);
            insert new List<WD_Org_Connection__c>{ srcConn, tgtConn };
            WD_Deploy_Session__c session = new WD_Deploy_Session__c(Source_Connection__c = srcConn.Id, Target_Connection__c = tgtConn.Id, Workspace_Name__c = 'RMA Workspace', Status__c = 'New');
            insert session;

            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = audited(rec('ws1', 'RMA Workspace', 'gk-ws', 'from source'), 'Ann', Datetime.newInstanceGmt(2026, 10, 1, 9, 30, 0));
            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = audited(rec('ws2', 'RMA Workspace', 'gk-ws', 'from target'), 'Ben', Datetime.newInstanceGmt(2026, 10, 2, 9, 30, 0));
            Map<String, Object> extra = audited(rec('st3', 'Leftover', 'gk-extra', null), 'Cal', '2026-10-03T08:15:00.000+0000');
            extra.put('_group', 'Shipping');
            tgt.steps.add(extra);

            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            Test.stopTest();

            WD_Diff_Item__c changed;
            WD_Diff_Item__c leftover;
            for (WD_Diff_Item__c row : rows) {
                if (row.Change_Type__c == WD_Constants.CHANGE_UPDATE && row.Record_Name__c == 'RMA Workspace') {
                    changed = row;
                } else if (row.Change_Type__c == WD_Constants.CHANGE_EXTRA) {
                    leftover = row;
                }
            }
            System.assertNotEquals(null, changed, 'description differs');
            System.assertEquals('Ann', changed.Created_By_Name__c);
            System.assertEquals('Ann', changed.Last_Modified_By_Name__c);
            System.assertEquals('Ben', changed.Target_Created_By_Name__c);
            System.assertEquals('Ben', changed.Target_Last_Modified_By_Name__c);
            System.assert(String.isNotBlank(changed.Last_Modified_At__c) && String.isNotBlank(changed.Target_Last_Modified_At__c), 'both dates');
            System.assertNotEquals(null, leftover, 'target-only step');
            System.assert(String.isBlank(leftover.Created_By_Name__c), 'no source record');
            System.assertEquals('Cal', leftover.Target_Created_By_Name__c);
            System.assertEquals('2026-10-03 08:15', leftover.Target_Last_Modified_At__c);

            WD_Types.DiffView view = WD_WorkspaceDeployerCtrl.toDiff(changed);
            System.assertEquals('Ann', view.createdByName);
            System.assertEquals('Ben', view.targetCreatedByName);
            WD_Diff_Item__c oldExtra = new WD_Diff_Item__c(Change_Type__c = WD_Constants.CHANGE_EXTRA, Created_By_Name__c = 'Cal', Last_Modified_By_Name__c = 'Cal', Last_Modified_At__c = '2026-10-03 08:15');
            WD_Types.DiffView oldView = WD_WorkspaceDeployerCtrl.toDiff(oldExtra);
            System.assertEquals(null, oldView.createdByName, 'old EXTRA has no source record');
            System.assertEquals('Cal', oldView.targetCreatedByName);
            System.assertEquals('2026-10-03 08:15', oldView.targetLastModifiedAt);
        }
    }

    static Map<String, Object> audited(Map<String, Object> row, String who, Object changedAt) {
        row.put('CreatedBy.Name', who);
        row.put('LastModifiedBy.Name', who);
        row.put('LastModifiedDate', changedAt);
        return row;
    }

    /**
     * @description Matching JSON still lists ScenarioRule when Lightning pointer is stale.
     */
    @IsTest
    static void matchingJsonListsScenarioRuleWhenLightningStale() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'Plan', 'gk-ws', null);
            Map<String, Object> sSc = rec('sc1', 'Gigabit 3.0 Bundle', 'gk-sc', null);
            sSc.put('_group', 'Assetization');
            sSc.put('ConditionData', '{"Rules":[{"apiName":"A","Variables":[{"name":"STITags_X","dataType":"boolean","contextTag":"X"}],"Criteria":[{"ConditionLogic":"1","Conditions":[{"variableName":"STITags_X","operator":"Equals","value":"true","sequenceNumber":"1","valueDataType":"boolean"}]}]}]}');
            src.scenarios.add(sSc);

            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'Plan', 'gk-ws', null);
            Map<String, Object> tSc = rec('sc2', 'Gigabit 3.0 Bundle', 'gk-sc', null);
            tSc.put('_group', 'Assetization');
            tSc.put('ConditionData', '{"Rules":[{"apiName":"A","Variables":[{"name":"STITags_X","dataType":"boolean","contextTag":"X"}],"Criteria":[{"ConditionLogic":"1","Conditions":[{"variableName":"STITags_X","operator":"Equals","value":"true","sequenceNumber":"1","valueDataType":"boolean"}]}]}]}');
            tSc.put('_breMismatch', true);
            tgt.scenarios.add(tSc);

            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            Test.stopTest();

            Boolean found = false;
            for (WD_Diff_Item__c row : rows) {
                if (row.Kind__c == 'ScenarioRule') {
                    found = true;
                }
            }
            System.assertEquals(true, found, 'stale Lightning pointer must be a ScenarioRule delta');
        }
    }

    /**
     * @description Matching step JSON still lists ExecutionRule, not ResumeRule, when only the Execution rule is stale.
     */
    @IsTest
    static void matchingJsonListsExecutionRuleWhenLightningStale() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            String rule = '{"Rules":[{"Criteria":[{"ConditionLogic":"1","Conditions":[{"variableName":"STTags_X","operator":"Equals","value":"true","sequenceNumber":"1"}]}]}]}';
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'Plan', 'gk-ws', null);
            Map<String, Object> sStep = rec('st1', 'Wait RMA', 'gk-step', null);
            sStep.put('_group', 'RMA');
            sStep.put('ExecuteOnConditionData', rule);
            sStep.put('ResumeOnConditionData', rule);
            src.steps.add(sStep);
            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'Plan', 'gk-ws', null);
            Map<String, Object> tStep = sStep.clone();
            tStep.put('Id', 'st2');
            tStep.put(WD_BreCompiler.STALE_PREFIX + WD_BreCompiler.EXECUTE_ON, true);
            tgt.steps.add(tStep);

            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            Test.stopTest();

            Set<String> kinds = new Set<String>();
            for (WD_Diff_Item__c row : rows) {
                kinds.add(row.Kind__c);
            }
            System.assert(kinds.contains('ExecutionRule'), kinds);
            System.assert(!kinds.contains('ResumeRule'), kinds);
        }
    }

    /**
     * @description Same conditions with different logic or a different variable category still list a rule row.
     */
    @IsTest
    static void logicOrCategoryOnlyChangeListsRuleRow() {
        System.runAs(admin()) {
            String base =
                '{"Rules":[{"Variables":[{"name":"STITags_A","category":"STITags"},{"name":"STITags_B","category":"STITags"},' +
                '{"name":"STITags_C","category":"STITags"}],"Criteria":[{"ConditionLogic":"#","Conditions":[' +
                '{"variableName":"STITags_A","operator":"Equals","value":"1","sequenceNumber":"1"},' +
                '{"variableName":"STITags_B","operator":"Equals","value":"2","sequenceNumber":"2"},' +
                '{"variableName":"STITags_C","operator":"Equals","value":"3","sequenceNumber":"3"}]}]}]}';
            WD_Deploy_Session__c session = newSession();
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'Plan', 'gk-ws', null);
            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'Plan', 'gk-ws', null);
            List<List<String>> cases = new List<List<String>>{
                new List<String>{ 'gk-logic', base.replace('#', '(1 OR 2) AND 3'), base.replace('#', '1 AND 2 AND 3') },
                new List<String>{
                    'gk-cat',
                    base.replace('#', '1 AND 2 AND 3').replaceFirst('"category":"STITags"', '"category":"STTags"'),
                    base.replace('#', '1 AND 2 AND 3')
                },
                new List<String>{ 'gk-same', base.replace('#', '1 AND 2 AND (3)'), base.replace('#', '1 AND 2 AND 3') }
            };
            for (List<String> c : cases) {
                Map<String, Object> sSc = rec('s-' + c[0], c[0], c[0], null);
                sSc.put('_group', 'Lane');
                sSc.put('ConditionData', c[1]);
                src.scenarios.add(sSc);
                Map<String, Object> tSc = rec('t-' + c[0], c[0], c[0], null);
                tSc.put('_group', 'Lane');
                tSc.put('ConditionData', c[2]);
                tgt.scenarios.add(tSc);
            }
            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            Test.stopTest();
            Map<String, String> noteByName = new Map<String, String>();
            for (WD_Diff_Item__c row : rows) {
                if (row.Kind__c == 'ScenarioRule') {
                    noteByName.put(row.Record_Name__c, row.Notes__c);
                }
            }
            System.assert(noteByName.containsKey('gk-logic'), noteByName);
            System.assert(noteByName.get('gk-logic').contains('Condition logic'), noteByName.get('gk-logic'));
            System.assert(noteByName.containsKey('gk-cat'), noteByName);
            System.assert(noteByName.get('gk-cat').contains('category'), noteByName.get('gk-cat'));
            System.assert(!noteByName.containsKey('gk-same'), noteByName);
        }
    }

    /**
     * @description Compiled wrapper JSON is not a delta when BRE condition keys match.
     */
    @IsTest
    static void matchingRuleKeysSkipWrapperJson() {
        System.runAs(admin()) {
            String srcJson =
                '{"apiName":"DFO_x_RS","Rules":[{"apiName":"DFO_x_RS_Rule_1","Variables":[' +
                '{"name":"STITags_OIIsMacdOrder__c","dataType":"boolean","contextTag":"OIIsMacdOrder__c"}' +
                '],"Criteria":[{"ConditionLogic":"1","Conditions":[' +
                '{"variableName":"STITags_OIIsMacdOrder__c","operator":"Equals","value":"true","sequenceNumber":"1","valueDataType":"boolean"}' +
                ']}]}]}';
            String tgtJson =
                '{"Rules":[{"Variables":[' +
                '{"name":"STITags_OIIsMacdOrder__c","dataType":"boolean","contextTag":"OIIsMacdOrder__c"}' +
                '],"Criteria":[{"ConditionLogic":"1","Conditions":[' +
                '{"variableName":"STITags_OIIsMacdOrder__c","operator":"Equals","value":"true","sequenceNumber":"1","valueDataType":"boolean"}' +
                ']}],"apiName":"DFO_other_RS_Rule_1"}]}';
            WD_Deploy_Session__c session = newSession();
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'Plan', 'gk-ws', null);
            Map<String, Object> sSc = rec('sc1', 'Assetization Scenario', 'gk-sc', null);
            sSc.put('_group', 'Disconnect Assetization');
            sSc.put('ConditionData', srcJson);
            src.scenarios.add(sSc);
            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'Plan', 'gk-ws', null);
            Map<String, Object> tSc = rec('sc2', 'Assetization Scenario', 'gk-sc', null);
            tSc.put('_group', 'Disconnect Assetization');
            tSc.put('ConditionData', tgtJson);
            tgt.scenarios.add(tSc);
            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            Test.stopTest();
            for (WD_Diff_Item__c row : rows) {
                System.assertNotEquals('ScenarioRule', row.Kind__c, row.Notes__c);
            }
        }
    }

    /**
     * @description Difference map JSON includes source swimlanes.
     */
    @IsTest
    static void workspaceMapDrawsLane() {
        System.runAs(admin()) {
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'Plan', 'gk-ws', null);
            Map<String, Object> item = rec('it1', 'Shipping', 'gk-item', null);
            item.put('_group', 'Shipping');
            item.put('ShowOrder', 1);
            src.items.add(item);
            Map<String, Object> step = rec('st1', 'Send Notification', 'gk-step', null);
            step.put('_group', 'Shipping');
            src.steps.add(step);
            Test.startTest();
            String json = WD_JobQueueable.jsonFor(src, new WD_GraphExtractor.Graph(), new List<WD_Diff_Item__c>());
            Test.stopTest();
            System.assert(json.contains('Shipping'), json);
            System.assert(json.contains('Send Notification'), json);
        }
    }

    /**
     * @description Two source dependencies with the same identity do not create a second row.
     */
    @IsTest
    static void duplicateSourceDepsDoNotPingPong() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'Plan', 'gk-ws', null);
            src.dependencies.add(dep('d1', '07031b31-aaaa-4b76-be05-de4cf2919dc4'));
            src.dependencies.add(dep('d2', '0238050f-bbbb-4b76-be05-de4cf2919dc4'));

            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'Plan', 'gk-ws', null);
            tgt.dependencies.add(dep('t1', 'dev-one-key'));

            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            Test.stopTest();

            Integer depRows = 0;
            for (WD_Diff_Item__c row : rows) {
                if (row.Kind__c == 'Dependency') {
                    depRows++;
                    System.assertNotEquals(true, (row.Differing_Fields__c + '').contains('Global_Key__c'));
                }
            }
            System.assertEquals(0, depRows, 'Identity-matched dependency without field diffs is skipped');
        }
    }

    /**
     * @description Same Name on one swimlane with different classification is a CREATE, not a name reuse.
     */
    @IsTest
    static void sameNameDifferentClassificationIsCreate() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'Plan', 'gk-ws', null);
            Map<String, Object> sWifi = rec('sc1', 'WML - SOLM For Managed Wifi', 'gk-cfs', null);
            sWifi.put('_group', 'SOLM');
            sWifi.put('ProductClassification.Code', 'PC_CFS_MANAGEDWIFI_TECHNICAL_PRODUCT_CLASSIFICATION');
            src.scenarios.add(sWifi);
            Map<String, Object> sMgd = rec('sc2', 'WML - SOLM For Managed Wifi', 'gk-mgd', null);
            sMgd.put('_group', 'SOLM');
            sMgd.put('ProductClassification.Code', 'PC_MANAGED_WIFI_TECHNICAL_PRODUCT_CLASSIFICATION');
            src.scenarios.add(sMgd);

            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'Plan', 'gk-ws', null);
            Map<String, Object> tMgd = rec('sc3', 'WML - SOLM For Managed Wifi', 'gk-mgd', null);
            tMgd.put('_group', 'SOLM');
            tMgd.put('ProductClassification.Code', 'PC_MANAGED_WIFI_TECHNICAL_PRODUCT_CLASSIFICATION');
            tgt.scenarios.add(tMgd);

            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            Test.stopTest();

            String clause = WD_RecordUtil.scenarioMatchClause(
                'WML - SOLM For Managed Wifi',
                'SOLM',
                sWifi
            );
            System.assert(clause.contains('ProductClassification.Code'), clause);
            System.assert(clause.contains('ProductId = null'), clause);

            Integer creates = 0;
            Integer keyUpdates = 0;
            for (WD_Diff_Item__c row : rows) {
                if (row.Kind__c != 'Scenario') {
                    continue;
                }
                if (row.Change_Type__c == WD_Constants.CHANGE_CREATE && row.Global_Key__c == 'gk-cfs') {
                    creates++;
                }
                if (row.Change_Type__c == WD_Constants.CHANGE_UPDATE && (row.Differing_Fields__c + '').contains('Global_Key__c')) {
                    keyUpdates++;
                }
            }
            System.assertEquals(1, creates, 'missing CFS classification must CREATE');
            System.assertEquals(0, keyUpdates, 'must not stamp CFS Global_Key onto the Managed Wifi sibling');
        }
    }

    /**
     * @description Dependency remap errors name the dependent and depends-on steps.
     */
    @IsTest
    static void missingDepEndsNamesBothSteps() {
        Map<String, Object> dep = new Map<String, Object>{
            'FulfillmentStepDefinition.Name' => 'Create Contract',
            'FulfillmentStepDefinition.StepDefinitionGroup.Name' => 'Inbox',
            'DependsOnStepDefinition.Name' => 'Cancel Order SOLM',
            'DependsOnStepDefinition.StepDefinitionGroup.Name' => 'SOLM Cancellation'
        };
        String msg = WD_RecordUtil.missingDepEnds(dep, null, null);
        System.assert(msg.contains('dependent step "Create Contract (Inbox)"'), msg);
        System.assert(msg.contains('depends-on step "Cancel Order SOLM (SOLM Cancellation)"'), msg);
    }

    /**
     * @description A reused Global_Key must link the same two steps; 15- and 18-char Ids compare equal.
     */
    @IsTest
    static void depEndsConflictNamesWrongLane() {
        Map<String, Object> existing = new Map<String, Object>{
            'Id' => '9ZrAu0000000E7pKAE',
            'FulfillmentStepDefinitionId' => '0qDAu00000004hxMAA',
            'FulfillmentStepDefinition.Name' => 'Verify Update Subscriber Needed',
            'FulfillmentStepDefinition.StepDefinitionGroup.Name' => 'Change Billing Subscription',
            'DependsOnStepDefinitionId' => '0qDAu000000026fMAA',
            'DependsOnStepDefinition.Name' => 'Submit Order to BPP',
            'DependsOnStepDefinition.StepDefinitionGroup.Name' => 'BPP'
        };
        Map<String, Object> same = new Map<String, Object>{
            'FulfillmentStepDefinitionId' => '0qDAu00000004hx',
            'DependsOnStepDefinitionId' => '0qDAu000000026fMAA'
        };
        System.assertEquals(null, WD_RecordUtil.depEndsConflict(existing, same));
        Map<String, Object> other = new Map<String, Object>{
            'FulfillmentStepDefinitionId' => '0qDAu00000004ejMAA',
            'DependsOnStepDefinitionId' => '0qDAu000000026fMAA'
        };
        String msg = WD_RecordUtil.depEndsConflict(existing, other);
        System.assert(msg.contains('9ZrAu0000000E7pKAE'), msg);
        System.assert(msg.contains('Verify Update Subscriber Needed (Change Billing Subscription)'), msg);
    }

    /**
     * @description Same Name with different ProductCode is a CREATE.
     */
    @IsTest
    static void sameNameDifferentProductIsCreate() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'Plan', 'gk-ws', null);
            Map<String, Object> sGw = rec('sc1', 'WML - Shipping Scenario For Managed Wifi', 'gk-gw', null);
            sGw.put('_group', 'Shipping');
            sGw.put('Product.ProductCode', 'T_REMOTEGATEWAYCPE_LD');
            src.scenarios.add(sGw);
            Map<String, Object> sPod = rec('sc2', 'WML - Shipping Scenario For Managed Wifi', 'gk-pod', null);
            sPod.put('_group', 'Shipping');
            sPod.put('Product.ProductCode', 'T_WifiPodCpe_LD');
            src.scenarios.add(sPod);

            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'Plan', 'gk-ws', null);
            Map<String, Object> tGw = rec('sc3', 'WML - Shipping Scenario For Managed Wifi', 'gk-gw', null);
            tGw.put('_group', 'Shipping');
            tGw.put('Product.ProductCode', 'T_REMOTEGATEWAYCPE_LD');
            tgt.scenarios.add(tGw);

            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            Test.stopTest();

            Integer creates = 0;
            for (WD_Diff_Item__c row : rows) {
                if (row.Kind__c == 'Scenario' && row.Change_Type__c == WD_Constants.CHANGE_CREATE) {
                    creates++;
                    System.assertEquals('gk-pod', row.Global_Key__c);
                }
            }
            System.assertEquals(1, creates);
        }
    }

    static List<WD_Diff_Item__c> fibeRows(Set<String> productCodesOnTarget) {
        WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
        src.workspace = rec('ws1', 'Plan', 'gk-ws', null);
        Map<String, Object> sSc = rec('sc1', 'WML - Assetization For Fibe', 'gk-fibe', null);
        sSc.put('_group', 'Assetization');
        sSc.put('Product.ProductCode', 'O_FIBE_500_BUNDLE');
        sSc.put('Product.Name', 'Fibe 500');
        src.scenarios.add(sSc);
        WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
        tgt.workspace = rec('ws2', 'Plan', 'gk-ws', null);
        Map<String, Object> tSc = rec('sc2', 'WML - Assetization For Fibe', 'gk-fibe', null);
        tSc.put('_group', 'Assetization');
        tSc.put('Product.ProductCode', 'O_FIBE_500');
        tSc.put('Product.Name', 'Fibe 500');
        tgt.scenarios.add(tSc);
        tgt.productCodes = productCodesOnTarget;
        return WD_DiffEngine.diff(newSession().Id, src, tgt);
    }

    /**
     * @description Source product code missing on the target is an info-only catalog row, not a deployable UPDATE.
     */
    @IsTest
    static void missingProductCodeIsInfoOnly() {
        System.runAs(admin()) {
            Test.startTest();
            List<WD_Diff_Item__c> rows = fibeRows(new Set<String>());
            Test.stopTest();
            WD_Diff_Item__c info;
            for (WD_Diff_Item__c row : rows) {
                Assert.isFalse(
                    row.Kind__c == 'Scenario' && String.valueOf(row.Differing_Fields__c).contains('ProductId'),
                    'no ProductId update: ' + row
                );
                if (row.Change_Type__c == WD_Constants.CHANGE_CONTEXT) {
                    info = row;
                }
            }
            Assert.isNotNull(info, 'catalog row expected: ' + rows);
            Assert.isTrue(info.Notes__c.startsWith(WD_DiffEngine.CATALOG_NOTE), info.Notes__c);
            Assert.isTrue(info.Notes__c.contains('Fibe 500 (O_FIBE_500_BUNDLE) is not on the target'), info.Notes__c);
            Assert.isTrue(info.Notes__c.contains('uses Fibe 500 (O_FIBE_500)'), info.Notes__c);
            Assert.isFalse(WD_RecordUtil.isDeployable(info), 'info only');
        }
    }

    /**
     * @description When the source code exists on the target, or was not checked, the ProductId UPDATE stays.
     */
    @IsTest
    static void productCodeOnTargetStaysUpdate() {
        System.runAs(admin()) {
            Test.startTest();
            List<WD_Diff_Item__c> present = fibeRows(new Set<String>{ 'o_fibe_500_bundle' });
            List<WD_Diff_Item__c> unchecked = fibeRows(null);
            Test.stopTest();
            for (List<WD_Diff_Item__c> rows : new List<List<WD_Diff_Item__c>>{ present, unchecked }) {
                Boolean hasUpdate = false;
                for (WD_Diff_Item__c row : rows) {
                    Assert.areNotEqual(WD_Constants.CHANGE_CONTEXT, row.Change_Type__c, 'no catalog row: ' + row);
                    hasUpdate |= row.Kind__c == 'Scenario' && String.valueOf(row.Differing_Fields__c).contains('ProductId');
                }
                Assert.isTrue(hasUpdate, 'ProductId update expected: ' + rows);
            }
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
            Status__c = 'New'
        );
        insert session;
        return session;
    }

    /**
     * @description Duplicate source WorkspaceItems for the same group are one swimlane, not CREATE.
     */
    @IsTest
    static void duplicateSourceSwimlanesDoNotCreate() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'Order Fulfillment Workspace', 'gk-ws', null);
            src.items.add(lane('itA1', 'Assetization', 'gk-asset-grp', 1, null));
            src.items.add(lane('itA2', 'Assetization', 'gk-asset-grp', 3, null));
            src.items.add(lane('itA3', 'Assetization', 'gk-asset-grp', 3, null));
            src.items.add(lane('itN1', 'Notification', 'gk-note-grp', 2, null));
            src.items.add(lane('itN2', 'Notification', 'gk-note-grp', 2, null));
            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'Order Fulfillment Workspace', 'gk-ws', null);
            tgt.items.add(lane('itAt', 'Assetization', 'gk-asset-grp', 3, null));
            tgt.items.add(lane('itNt', 'Notification', 'gk-note-grp', 2, null));
            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            Test.stopTest();
            Integer swimCreate = 0;
            Integer swimUpdate = 0;
            for (WD_Diff_Item__c row : rows) {
                if (row.Kind__c != 'Swimlane') {
                    continue;
                }
                if (row.Change_Type__c == WD_Constants.CHANGE_CREATE) {
                    swimCreate++;
                }
                if (row.Change_Type__c == WD_Constants.CHANGE_UPDATE) {
                    swimUpdate++;
                }
            }
            System.assertEquals(0, swimCreate, 'duplicate FWI rows must not CREATE');
            System.assertEquals(0, swimUpdate, 'matching ShowOrder must not UPDATE');
        }
    }

    /** @description Fields the target org lacks are named in the note instead of looking like normal value drift. */
    @IsTest
    static void stepNoteNamesFieldsMissingOnTarget() {
        System.runAs(admin()) {
            Set<String> missing = new Set<String>{ 'ForcePlanFreezeDuringExecution', 'PointOfNoReturn' };
            Test.startTest();
            String onlyMissing = WD_DiffEngine.stepNote(new List<String>{ 'ForcePlanFreezeDuringExecution' }, missing);
            String mixed = WD_DiffEngine.stepNote(new List<String>{ 'Scope', 'PointOfNoReturn' }, missing);
            String plain = WD_DiffEngine.stepNote(new List<String>{ 'Scope' }, missing);
            Test.stopTest();
            System.assert(onlyMissing.startsWith('Field not in target org: ForcePlanFreezeDuringExecution.'), onlyMissing);
            System.assert(mixed.startsWith('Step fields differ: Scope. Field not in target org: PointOfNoReturn.'), mixed);
            System.assertEquals('Step fields differ; execution JSON is a separate row', plain);
        }
    }

    /** @description Amend/Cancel links compare by group key, else Name; a link only on one side is a delta. */
    @IsTest
    static void stepGroupLinksCompareByKeyThenName() {
        System.runAs(admin()) {
            Map<String, Object> srcStep = rec('st1', 'Create LSR', 'gk-step', null);
            srcStep.put('_group', 'Port In');
            srcStep.put('AmendGroupId', 'gA1');
            srcStep.put('AmendGroup.Name', 'Create LSR');
            srcStep.put('AmendGroup.Global_Key__c', 'gk-amend');
            srcStep.put('CancelledGroupId', 'gC1');
            srcStep.put('CancelledGroup.Name', 'Order Cancellation');
            Map<String, Object> tgtStep = rec('st2', 'Create LSR', 'gk-step', null);
            tgtStep.put('_group', 'Port In');
            tgtStep.put('CancelledGroupId', 'gC2');
            tgtStep.put('CancelledGroup.Name', 'order cancellation');
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'WML', 'gk-ws', null);
            src.steps.add(srcStep);
            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'WML', 'gk-ws', null);
            tgt.steps.add(tgtStep);
            Map<String, Object> sameKey = new Map<String, Object>{
                'AmendGroupId' => 'x',
                'AmendGroup.Global_Key__c' => 'gk-amend',
                'AmendGroup.Name' => 'Renamed'
            };
            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(null, src, tgt);
            Test.stopTest();
            System.assertEquals(1, rows.size(), rows);
            System.assertEquals('AmendGroupId', rows[0].Differing_Fields__c);
            System.assertEquals(false, WD_DiffEngine.groupRefDiffers(srcStep, sameKey, 'AmendGroup'));
            System.assertEquals(true, WD_DiffEngine.groupRefDiffers(new Map<String, Object>(), sameKey, 'AmendGroup'));
            System.assertEquals(false, WD_DiffEngine.groupRefDiffers(new Map<String, Object>(), new Map<String, Object>(), 'AmendGroup'));
        }
    }

    /** @description Source*Identifier compares against the target's own lookup, never the source org's raw Id. */
    @IsTest
    static void scenarioIdentifiersCompareToOwnLookup() {
        System.runAs(admin()) {
            Map<String, Object> srcSc = new Map<String, Object>{ 'SourceClassIdentifier' => '11BUAT000000001', 'ProductClassificationId' => '11BUAT000000001' };
            Map<String, Object> blankTgt = new Map<String, Object>{ 'ProductClassificationId' => '11BQAA000000001', 'ProductClassification.Code' => 'PC_X' };
            Map<String, Object> ownTgt = new Map<String, Object>{ 'SourceClassIdentifier' => '11BQAA000000001AAA', 'ProductClassificationId' => '11BQAA000000001' };
            Map<String, Object> wrongTgt = new Map<String, Object>{ 'SourceIdentifier' => '01tUAT000000001', 'ProductId' => '01tQAA000000001' };
            Test.startTest();
            String blank = WD_DiffEngine.identifierNote(srcSc, blankTgt, 'SourceClassIdentifier');
            String own = WD_DiffEngine.identifierNote(srcSc, ownTgt, 'SourceClassIdentifier');
            String wrong = WD_DiffEngine.identifierNote(new Map<String, Object>(), wrongTgt, 'SourceIdentifier');
            String bothBlank = WD_DiffEngine.identifierNote(new Map<String, Object>(), blankTgt, 'SourceClassIdentifier');
            Test.stopTest();
            System.assert(blank.contains('is blank on the target') && blank.contains('(PC_X)'), blank);
            System.assertEquals(null, own, 'target already holds its own classification Id');
            System.assert(wrong.contains('01tUAT000000001, not its own product Id'), wrong);
            System.assertEquals(null, bothBlank, 'blank on both sides is fine');
        }
    }

    /** @description Deploy writes the target org's own classification / product Id into Source*Identifier on update and create. */
    @IsTest
    static void applySetsTargetOwnIdentifiers() {
        System.runAs(admin()) {
            Map<String, Object> srcSc = rec('sc1', 'WML - SOLM', 'gk-sc', null);
            srcSc.put('ProductClassificationId', '11BUAT000000001');
            srcSc.put('ProductClassification.Code', 'PC_X');
            srcSc.put('ProductClassification.Name', 'X Classification');
            srcSc.put('SourceClassIdentifier', '11BUAT000000001');
            srcSc.put('ProductId', '01tUAT000000001');
            srcSc.put('Product.ProductCode', 'T_X');
            srcSc.put('Product.Name', 'X');
            srcSc.put('SourceIdentifier', '01tUAT000000001');
            srcSc.put('FulfillmentStepDefnGroupId', 'g1');
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.scenarios.add(srcSc);
            src.groups.put('g1', new Map<String, Object>{ 'Id' => 'g1', 'Name' => 'Notification', 'Global_Key__c' => 'gk-g' });
            WD_TestMock target = new WD_TestMock();
            target.byObject.put('group', new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => 'gT', 'Name' => 'Notification', 'Global_Key__c' => 'gk-g' } });
            target.byObject.put('classification', new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => '11BQAA000000001' } });
            target.byObject.put('product', new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => '01tQAA000000001' } });
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), target, src);
            WD_Diff_Item__c upd = new WD_Diff_Item__c(
                Kind__c = 'Scenario',
                Change_Type__c = WD_Constants.CHANGE_UPDATE,
                Object_Api_Name__c = 'ProductFulfillmentScenario',
                Source_Id__c = 'sc1',
                Target_Id__c = 'sc2',
                Differing_Fields__c = 'SourceClassIdentifier, SourceIdentifier'
            );
            WD_Diff_Item__c ins = new WD_Diff_Item__c(Kind__c = 'Scenario', Object_Api_Name__c = 'ProductFulfillmentScenario', Source_Id__c = 'sc1');
            Test.startTest();
            job.updateOne(upd);
            Map<String, Object> created = job.createPayload(ins, srcSc);
            Test.stopTest();
            System.assertEquals('11BQAA000000001', target.updated[0].get('SourceClassIdentifier'));
            System.assertEquals('01tQAA000000001', target.updated[0].get('SourceIdentifier'));
            System.assertEquals('11BQAA000000001', created.get('SourceClassIdentifier'));
            System.assertEquals('01tQAA000000001', created.get('SourceIdentifier'));
        }
    }

    /** @description Deploy links the target's Amend/Cancel group by key on create and update; a missing group fails the update. */
    @IsTest
    static void applyRemapsStepGroupLinks() {
        System.runAs(admin()) {
            Map<String, Object> srcStep = rec('st1', 'Create LSR', 'gk-step', null);
            srcStep.put('_group', 'Port In');
            srcStep.put('StepType', 'AutoTask');
            srcStep.put('AmendGroupId', 'gA1');
            srcStep.put('AmendGroup.Name', 'Create LSR');
            srcStep.put('AmendGroup.Global_Key__c', 'gk-amend');
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.steps.add(srcStep);
            WD_TestMock target = new WD_TestMock();
            target.byObject.put('group', new List<Map<String, Object>>{ rec('0jTTGT', 'Create LSR', 'gk-amend', null) });
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), target, src);
            WD_Diff_Item__c upd = new WD_Diff_Item__c(
                Kind__c = 'Step',
                Change_Type__c = WD_Constants.CHANGE_UPDATE,
                Object_Api_Name__c = 'FulfillmentStepDefinition',
                Source_Id__c = 'st1',
                Target_Id__c = 'st2',
                Differing_Fields__c = 'AmendGroupId'
            );
            WD_Diff_Item__c ins = new WD_Diff_Item__c(
                Kind__c = 'Step',
                Change_Type__c = WD_Constants.CHANGE_CREATE,
                Object_Api_Name__c = 'FulfillmentStepDefinition',
                Source_Id__c = 'st1'
            );
            WD_TestMock empty = new WD_TestMock();
            WD_WorkspaceApply noGroup = new WD_WorkspaceApply(new WD_TestMock(), empty, src);
            String failure;
            Test.startTest();
            job.updateOne(upd);
            job.createOne(ins);
            try {
                noGroup.updateOne(upd.clone());
            } catch (Exception ex) {
                failure = ex.getMessage();
            }
            Test.stopTest();
            System.assertEquals('0jTTGT', target.updated[0].get('AmendGroupId'));
            System.assertEquals('0jTTGT', target.created[0].get('AmendGroupId'));
            System.assert(failure != null && failure.startsWith('Amend group "Create LSR"'), failure);
        }
    }

    /**
     * @description Same steps created in a different order give one ORDER row that select, expand and apply ignore.
     */
    @IsTest
    static void stepOrderDiffersIsInfoOnlyOrderRow() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'Disconnect', 'gk-ws', null);
            src.steps.add(laneStep('s1', 'Update Subscriber', 'gk-u'));
            src.steps.add(laneStep('s2', 'Change Subscriber', null));
            src.steps.add(laneStep('s3', 'Verify Change Subscriber', 'gk-v'));
            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'Disconnect', 'gk-ws', null);
            tgt.steps.add(laneStep('t2', 'Change Subscriber', 'gk-c'));
            tgt.steps.add(laneStep('t1', 'Update Subscriber', 'gk-u'));
            tgt.steps.add(laneStep('t3', 'Verify Change Subscriber', 'gk-v'));

            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            Test.stopTest();

            List<WD_Diff_Item__c> orders = new List<WD_Diff_Item__c>();
            for (WD_Diff_Item__c row : rows) {
                if (row.Change_Type__c == WD_Constants.CHANGE_ORDER) {
                    orders.add(row);
                }
            }
            System.assertEquals(1, orders.size(), rows);
            System.assertEquals('Subscription Disconnect (step order)', orders[0].Record_Name__c);
            System.assert(
                orders[0].Notes__c.endsWith(': Change Subscriber, Update Subscriber, Verify Change Subscriber.'),
                orders[0].Notes__c
            );
            System.assert(!WD_RecordUtil.isDeployable(orders[0]), 'ORDER must never deploy');
            insert orders;
            List<WD_Diff_Item__c> moving = WD_WorkspaceApply.expand(orders, new Set<Id>{ orders[0].Id });
            System.assert(moving.isEmpty(), moving);
        }
    }

    /**
     * @description Creation order only matters inside a designer column: a different creation order across columns
     * gives no note, a swap inside a column does, and a twin in another swimlane is named.
     */
    @IsTest
    static void laneOrderNoteFollowsDesignerColumns() {
        List<Map<String, Object>> sLane = new List<Map<String, Object>>{
            laneStep('s1', 'A', null),
            laneStep('s2', 'B', null),
            laneStep('s3', 'C', null)
        };
        List<Map<String, Object>> sDeps = new List<Map<String, Object>>{ edge('s1', 's2') };
        List<Map<String, Object>> tLane = new List<Map<String, Object>>{
            laneStep('t2', 'B', null),
            laneStep('t1', 'A', null),
            laneStep('t3', 'C', null)
        };
        List<Map<String, Object>> tDeps = new List<Map<String, Object>>{ edge('t1', 't2') };
        List<Map<String, Object>> tLaneSwap = new List<Map<String, Object>>{
            laneStep('t1', 'A', null),
            laneStep('t3', 'C', null),
            laneStep('t2', 'B', null)
        };
        Map<String, String> twins = new Map<String, String>{ 's1' => 't1', 's2' => 't2', 's3' => 't3' };
        Map<String, String> laneOf = new Map<String, String>{ 't9' => 'SOLM' };
        WD_DiffEngine.LaneView source = new WD_DiffEngine.LaneView(sLane, sDeps);
        Test.startTest();
        String acrossColumns = WD_DiffEngine.laneOrderNote(source, new WD_DiffEngine.LaneView(tLane, tDeps), twins, laneOf);
        String inColumn = WD_DiffEngine.laneOrderNote(
            source,
            new WD_DiffEngine.LaneView(tLaneSwap, tDeps),
            twins,
            laneOf
        );
        twins.put('s3', 't9');
        String moved = WD_DiffEngine.laneOrderNote(source, new WD_DiffEngine.LaneView(tLane, tDeps), twins, laneOf);
        twins.remove('s3');
        String missing = WD_DiffEngine.laneOrderNote(source, new WD_DiffEngine.LaneView(tLane, tDeps), twins, laneOf);
        Test.stopTest();
        System.assertEquals(null, acrossColumns, 'A waits for B, so B is drawn first on both orgs');
        System.assert(inColumn != null && inColumn.contains('column 1: source B, C, target C, B'), inColumn);
        System.assert(inColumn.endsWith(': C, B.'), inColumn);
        System.assert(moved != null && moved.contains('C (in SOLM)') && !moved.contains('column'), moved);
        System.assertEquals(null, missing, 'a missing step is a Step CREATE row, not a layout note');
    }

    /**
     * @description Steps in one column sit level with the step they wait for, so creation order does not move them
     * when they wait for different steps.
     */
    @IsTest
    static void laneOrderNoteKeepsStepsLevelWithTheirParent() {
        List<Map<String, Object>> sLane = new List<Map<String, Object>>{
            laneStep('s1', 'Verify', null),
            laneStep('s2', 'Wait', null),
            laneStep('s3', 'Modification Notif', null),
            laneStep('s4', 'Confirmation', null)
        };
        List<Map<String, Object>> sDeps = new List<Map<String, Object>>{ edge('s3', 's1'), edge('s4', 's2') };
        List<Map<String, Object>> tLane = new List<Map<String, Object>>{
            laneStep('t4', 'Confirmation', null),
            laneStep('t1', 'Verify', null),
            laneStep('t2', 'Wait', null),
            laneStep('t3', 'Modification Notif', null)
        };
        List<Map<String, Object>> tDeps = new List<Map<String, Object>>{ edge('t3', 't1'), edge('t4', 't2') };
        Map<String, String> twins = new Map<String, String>{ 's1' => 't1', 's2' => 't2', 's3' => 't3', 's4' => 't4' };
        Test.startTest();
        WD_DiffEngine.LaneView target = new WD_DiffEngine.LaneView(tLane, tDeps);
        String note = WD_DiffEngine.laneOrderNote(
            new WD_DiffEngine.LaneView(sLane, sDeps),
            target,
            twins,
            new Map<String, String>()
        );
        Test.stopTest();
        System.assertEquals(null, note, 'Confirmation stays level with Wait even though it was created first');
        System.assertEquals(new List<String>{ 't1', 't2', 't3', 't4' }, target.drawn);
    }

    /**
     * @description A step whose Global_Key twin sits in another swimlane is a StepDefinitionGroupId UPDATE, and deploy
     * moves that same target step into the source swimlane.
     */
    @IsTest
    static void stepInAnotherLaneIsMovedByUpdate() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            Map<String, Object> srcStep = rec('st1', 'Confirm Service Appointment', 'gk-step', null);
            srcStep.put('_group', 'SOLM Appointment For Internet');
            srcStep.put('StepDefinitionGroupId', 'gS');
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'WML', 'gk-ws', null);
            src.steps.add(srcStep);
            src.groups.put('gS', rec('gS', 'SOLM Appointment For Internet', 'gk-lane', null));
            Map<String, Object> tgtStep = rec('st2', 'Confirm Service Appointment', 'gk-step', null);
            tgtStep.put('_group', 'SOLM');
            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'WML', 'gk-ws', null);
            tgt.steps.add(tgtStep);
            WD_TestMock target = new WD_TestMock();
            target.byObject.put('group', new List<Map<String, Object>>{ rec('0jTLANE', 'SOLM Appointment For Internet', 'gk-lane', null) });
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), target, src);

            Test.startTest();
            WD_Diff_Item__c move;
            for (WD_Diff_Item__c row : WD_DiffEngine.diff(session.Id, src, tgt)) {
                if (row.Kind__c == 'Step') {
                    move = row;
                }
            }
            job.updateOne(move);
            Test.stopTest();

            System.assertEquals(WD_Constants.CHANGE_UPDATE, move.Change_Type__c);
            System.assert(move.Differing_Fields__c.contains('StepDefinitionGroupId'), move.Differing_Fields__c);
            System.assert(move.Notes__c.startsWith('Step sits in swimlane "SOLM" on the target'), move.Notes__c);
            System.assertEquals('0jTLANE', target.updated[0].get('StepDefinitionGroupId'));
        }
    }

    /**
     * @description A dependency between the same two steps with another scope and key is one UPDATE (no CREATE/EXTRA
     * pair), and deploy edits that target record in place.
     */
    @IsTest
    static void sameStepsOtherScopeIsOneUpdate() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            Map<String, Object> srcDep = dep('d1', 'gk-uat');
            srcDep.put('DependencyScope', 'Bundle');
            Map<String, Object> tgtDep = dep('9ZrTGT', 'gk-qa');
            tgtDep.put('DependencyScope', 'Plan');
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'WML', 'gk-ws', null);
            src.dependencies.add(srcDep);
            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'WML', 'gk-ws', null);
            tgt.dependencies.add(tgtDep);
            WD_TestMock target = new WD_TestMock();
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), target, src);

            Test.startTest();
            List<WD_Diff_Item__c> depRows = new List<WD_Diff_Item__c>();
            for (WD_Diff_Item__c row : WD_DiffEngine.diff(session.Id, src, tgt)) {
                if (row.Kind__c == 'Dependency') {
                    depRows.add(row);
                }
            }
            job.updateOne(depRows[0]);
            Test.stopTest();

            System.assertEquals(1, depRows.size(), 'one row, not CREATE + EXTRA');
            WD_Diff_Item__c row = depRows[0];
            System.assertEquals(WD_Constants.CHANGE_UPDATE, row.Change_Type__c);
            System.assertEquals('9ZrTGT', row.Target_Id__c);
            System.assert(row.Differing_Fields__c.contains('DependencyScope'), row.Differing_Fields__c);
            System.assert(row.Differing_Fields__c.contains('Global_Key__c'), row.Differing_Fields__c);
            System.assert(row.Notes__c.startsWith('Same two steps; scope is Plan on the target and Bundle'), row.Notes__c);
            System.assert(WD_RecordUtil.isOptIn(row), 'Select all deltas skips scope changes');
            System.assertEquals('Bundle', target.updated[0].get('DependencyScope'));
            System.assertEquals('gk-uat', target.updated[0].get('Global_Key__c'));
        }
    }

    /**
     * @description Two Custom-scope dependencies that name a different custom scope differ, and deploy copies CustomScope.
     */
    @IsTest
    static void customScopeNameIsCompared() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            Map<String, Object> srcDep = dep('d1', 'gk-uat');
            srcDep.put('DependencyScope', 'Custom');
            srcDep.put('CustomScope', 'Reservation_CustomScope');
            Map<String, Object> tgtDep = dep('9ZrTGT', 'gk-uat');
            tgtDep.put('DependencyScope', 'Custom');
            tgtDep.put('CustomScope', 'Old_CustomScope');
            srcDep.put('Owner_Team__c', '001Au00000ABCDE');
            tgtDep.put('Owner_Team__c', '001Au00000FGHIJ');
            srcDep.put('Source_Only__c', 'x');
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'WML', 'gk-ws', null);
            src.dependencies.add(srcDep);
            src.extraFields.put('FulfillmentStepDependencyDef', new Set<String>{ 'customscope', 'owner_team__c', 'source_only__c' });
            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'WML', 'gk-ws', null);
            tgt.dependencies.add(tgtDep);
            tgt.extraFields.put('FulfillmentStepDependencyDef', new Set<String>{ 'customscope', 'owner_team__c' });
            WD_TestMock target = new WD_TestMock();
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), target, src);

            Test.startTest();
            WD_Diff_Item__c row;
            for (WD_Diff_Item__c item : WD_DiffEngine.diff(session.Id, src, tgt)) {
                if (item.Kind__c == 'Dependency') {
                    row = item;
                }
            }
            job.updateOne(row);
            Test.stopTest();

            System.assertEquals(WD_Constants.CHANGE_UPDATE, row.Change_Type__c);
            System.assert(row.Differing_Fields__c.contains('CustomScope'), row.Differing_Fields__c);
            System.assert(!row.Differing_Fields__c.contains('Owner_Team__c'), 'record Ids always differ between orgs');
            System.assert(!row.Differing_Fields__c.contains('Source_Only__c'), 'a field missing on the target is not compared');
            System.assert(WD_RecordUtil.isOptIn(row), 'Select all deltas skips scope changes');
            System.assertEquals('Reservation_CustomScope', target.updated[0].get('CustomScope'));
        }
    }

    /**
     * @description A writable field the app has no rule for is picked up from describe; system fields are not.
     */
    @IsTest
    static void newFieldsArePickedUpFromDescribe() {
        System.runAs(admin()) {
            Test.startTest();
            Set<String> extras = WD_GraphExtractor.extraFields(
                'FulfillmentStepDependencyDef',
                new Set<String>{ 'Name', 'CustomScope', 'dependencyscope', 'CreatedById' }
            );
            Set<String> unknown = WD_GraphExtractor.extraFields('Account', new Set<String>{ 'customscope' });
            Test.stopTest();

            System.assertEquals(new Set<String>{ 'customscope' }, extras);
            System.assert(unknown.isEmpty(), 'only DRO definition objects get extra fields');
            System.assert(WD_RecordUtil.looksLikeId('001Au00000ABCDE'), '15-char Id');
            System.assert(!WD_RecordUtil.looksLikeId('Reservation_CustomScope'), 'plain text');
            System.assert(!WD_RecordUtil.looksLikeId('ReservationScope'), 'no digits');
            System.assert(!WD_RecordUtil.looksLikeId(5), 'number');
            System.assert(WD_RecordUtil.looksLikeId(UserInfo.getUserId()), 'Id value');
            System.assert(!WD_RecordUtil.looksLikeId('a0B_00000000001'), 'bad shape');
            System.assertEquals('x', WD_RecordUtil.valueOf(new Map<String, Object>{ 'CustomScope' => 'x' }, 'customscope'));
            System.assertEquals('x', WD_RecordUtil.valueOf(new Map<String, Object>{ 'CustomScope' => 'x' }, 'CustomScope'));
            System.assertEquals(null, WD_RecordUtil.valueOf(new Map<String, Object>{ 'Name' => 'x' }, 'CustomScope'));
            System.assertEquals(null, WD_RecordUtil.keyIn(null, 'CustomScope'));
        }
    }

    /**
     * @description A depends-on step moved to another swimlane on one org keeps its Global Key, so the dependency
     * pairs by step keys and shows no row (no CREATE + EXTRA loop).
     */
    @IsTest
    static void movedStepDependencyPairsByStepKeys() {
        System.runAs(admin()) {
            Map<String, Object> sDep = keyedDep('d1', null, 'Assetization', 'Disconnect Assetization', 'gk-a', 'Stamp Device IDs', 'Shipping', 'gk-s');
            Map<String, Object> tDep = keyedDep('9ZrNEW', 'gk-new', 'Assetization', 'Disconnect Assetization', 'gk-a', 'Stamp Device IDs', 'RRLM', 'gk-s');
            System.assertEquals('gk-a|gk-s', WD_DiffEngine.stepKeyEnds(sDep));
            System.assertEquals(0, depRows(sDep, tDep).size(), 'same step keys and scope: nothing to deploy or unlink');
        }
    }

    /**
     * @description A renamed step with another scope pairs by step keys into one scope UPDATE.
     */
    @IsTest
    static void renamedStepOtherScopeIsOneUpdate() {
        System.runAs(admin()) {
            Map<String, Object> sDep = keyedDep('d1', 'gk-uat', 'Bundle Products', 'Disconnect Inbox', 'gk-b', 'Change Subscriber Status For Internet', 'Disconnect Subscriber For Internet', 'gk-c');
            sDep.put('DependencyScope', 'Bundle');
            Map<String, Object> tDep = keyedDep('9ZrTGT', 'gk-qa', 'Bundle Products', 'Disconnect Inbox', 'gk-b', 'Change Subscriber Status', 'Disconnect Subscriber For Internet', 'gk-c');
            tDep.put('Name', sDep.get('Name'));
            List<WD_Diff_Item__c> rows = depRows(sDep, tDep);
            System.assertEquals(1, rows.size(), 'one row, not CREATE + EXTRA');
            System.assertEquals(WD_Constants.CHANGE_UPDATE, rows[0].Change_Type__c);
            System.assertEquals('9ZrTGT', rows[0].Target_Id__c);
            System.assert(rows[0].Differing_Fields__c.contains('DependencyScope'), rows[0].Differing_Fields__c);
            System.assert(rows[0].Notes__c.startsWith('Same two steps'), rows[0].Notes__c);
        }
    }

    /**
     * @description Without step keys the swimlane and step names still decide: a renamed step stays CREATE + EXTRA.
     */
    @IsTest
    static void blankStepKeysFallBackToNames() {
        System.runAs(admin()) {
            Map<String, Object> sDep = keyedDep('d1', null, 'Assetization', 'Disconnect Assetization', null, 'Stamp Device IDs', 'Shipping', null);
            Map<String, Object> same = keyedDep('9ZrA', 'gk-t', 'Assetization', 'Disconnect Assetization', null, 'Stamp Device IDs', 'Shipping', null);
            System.assertEquals(null, WD_DiffEngine.stepKeyEnds(sDep));
            System.assertEquals(0, depRows(sDep, same).size(), 'names match');
            Map<String, Object> renamed = keyedDep('9ZrB', 'gk-t', 'Assetization', 'Disconnect Assetization', null, 'Stamp Device ID', 'Shipping', null);
            Set<String> types = new Set<String>();
            for (WD_Diff_Item__c row : depRows(sDep, renamed)) {
                types.add(row.Change_Type__c);
            }
            System.assertEquals(new Set<String>{ WD_Constants.CHANGE_CREATE, WD_Constants.CHANGE_EXTRA }, types);
        }
    }

    /**
     * @description Step keys win over a target dependency that only shares the names; that one stays EXTRA.
     */
    @IsTest
    static void stepKeysWinOverNameTwin() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'Disconnect', 'gk-ws', null);
            src.dependencies.add(keyedDep('d1', null, 'Update OLIs', 'Disconnect Inbox', 'gk-u', 'Change Subscriber', 'Subscription Disconnect', 'gk-c'));
            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'Disconnect', 'gk-ws', null);
            tgt.dependencies.add(keyedDep('9ZrNAME', 'gk-1', 'Update OLIs', 'Disconnect Inbox', 'gk-u', 'Change Subscriber', 'Subscription Disconnect', 'gk-other'));
            Map<String, Object> keyTwin = keyedDep('9ZrKEY', 'gk-2', 'Update OLIs', 'Disconnect Inbox', 'gk-u', 'Change Subscriber Status', 'Disconnect Subscriber', 'gk-c');
            keyTwin.put('Name', 'Depends On Change Subscriber');
            tgt.dependencies.add(keyTwin);

            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            Test.stopTest();

            List<String> extras = new List<String>();
            for (WD_Diff_Item__c row : rows) {
                if (row.Kind__c == 'Dependency') {
                    System.assertEquals(WD_Constants.CHANGE_EXTRA, row.Change_Type__c, 'only the name twin is left over');
                    extras.add(row.Target_Id__c);
                }
            }
            System.assertEquals(new List<String>{ '9ZrNAME' }, extras);
        }
    }

    /**
     * @description Two RRLM swimlanes (WML and Change) share a name; each Stamp Device IDs link pairs by key, so no EXTRA.
     */
    @IsTest
    static void sameNameLanesKeepBothDependencies() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'Change', 'gk-ws', null);
            src.dependencies.add(keyedDep('d1', 'gk-wml', 'Update OLIs To Terminal Status', 'Inbox Change', 'gk-u', 'Stamp Device IDs', 'RRLM', 'gk-s1'));
            src.dependencies.add(keyedDep('d2', 'gk-chg', 'Update OLIs To Terminal Status', 'Inbox Change', 'gk-u', 'Stamp Device IDs', 'RRLM', 'gk-s2'));
            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'Change', 'gk-ws', null);
            tgt.dependencies.add(keyedDep('t1', 'gk-wml', 'Update OLIs To Terminal Status', 'Inbox Change', 'gk-u', 'Stamp Device IDs', 'RRLM', 'gk-s1'));
            tgt.dependencies.add(keyedDep('t2', 'gk-chg', 'Update OLIs To Terminal Status', 'Inbox Change', 'gk-u', 'Stamp Device IDs', 'RRLM', 'gk-s2'));

            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            Test.stopTest();

            for (WD_Diff_Item__c row : rows) {
                System.assertNotEquals('Dependency', row.Kind__c, row.Change_Type__c + ' ' + row.Target_Id__c);
            }
        }
    }

    /**
     * @description The same two keyed steps stored twice on the source still give one pairing, not a key ping-pong.
     */
    @IsTest
    static void duplicateKeyedSourceDepsDoNotPingPong() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.workspace = rec('ws1', 'Change', 'gk-ws', null);
            src.dependencies.add(keyedDep('d1', 'gk-one', 'Update OLIs To Terminal Status', 'Inbox Change', 'gk-u', 'Stamp Device IDs', 'RRLM', 'gk-s1'));
            src.dependencies.add(keyedDep('d2', 'gk-two', 'Update OLIs To Terminal Status', 'Inbox Change', 'gk-u', 'Stamp Device IDs', 'RRLM', 'gk-s1'));
            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.workspace = rec('ws2', 'Change', 'gk-ws', null);
            tgt.dependencies.add(keyedDep('t1', 'gk-one', 'Update OLIs To Terminal Status', 'Inbox Change', 'gk-u', 'Stamp Device IDs', 'RRLM', 'gk-s1'));

            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            Test.stopTest();

            for (WD_Diff_Item__c row : rows) {
                System.assertNotEquals('Dependency', row.Kind__c, row.Change_Type__c + ' ' + row.Target_Id__c);
            }
        }
    }

    static List<WD_Diff_Item__c> depRows(Map<String, Object> sDep, Map<String, Object> tDep) {
        WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
        src.workspace = rec('ws1', 'Disconnect', 'gk-ws', null);
        src.dependencies.add(sDep);
        WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
        tgt.workspace = rec('ws2', 'Disconnect', 'gk-ws', null);
        tgt.dependencies.add(tDep);
        List<WD_Diff_Item__c> out = new List<WD_Diff_Item__c>();
        for (WD_Diff_Item__c row : WD_DiffEngine.diff(newSession().Id, src, tgt)) {
            if (row.Kind__c == 'Dependency') {
                out.add(row);
            }
        }
        return out;
    }

    static Map<String, Object> keyedDep(
        String recId,
        String gkey,
        String step,
        String lane,
        String stepKey,
        String onStep,
        String onLane,
        String onKey
    ) {
        Map<String, Object> row = rec(recId, 'Depends On ' + onStep, gkey, null);
        row.put('_dependent_group', lane);
        row.put('_dependent_step', step);
        row.put('_depends_on_group', onLane);
        row.put('_depends_on_step', onStep);
        row.put('FulfillmentStepDefinition.Global_Key__c', stepKey);
        row.put('DependsOnStepDefinition.Global_Key__c', onKey);
        row.put('DependencyScope', 'Plan');
        return row;
    }

    static Map<String, Object> edge(String child, String parent) {
        return new Map<String, Object>{ 'FulfillmentStepDefinitionId' => child, 'DependsOnStepDefinitionId' => parent };
    }

    static Map<String, Object> laneStep(String recId, String name, String gkey) {
        Map<String, Object> row = rec(recId, name, gkey, null);
        row.put('_group', 'Subscription Disconnect');
        return row;
    }

    static Map<String, Object> lane(String recId, String groupName, String groupKey, Integer showOrder, String itemKey) {
        Map<String, Object> row = rec(recId, 'FWI-' + recId, itemKey, null);
        row.put('_group', groupName);
        row.put('ShowOrder', showOrder);
        row.put('FulfillmentStepDefinitionGroupId', 'g-' + groupName);
        row.put('FulfillmentStepDefinitionGroup.Name', groupName);
        row.put('FulfillmentStepDefinitionGroup.Global_Key__c', groupKey);
        return row;
    }

    static Map<String, Object> dep(String recId, String gkey) {
        Map<String, Object> row = rec(recId, 'Depends on Update Subscriber Change', gkey, null);
        row.put('_dependent_group', 'Disconnect Subscriber');
        row.put('_dependent_step', 'Update OLIs To Terminal Status');
        row.put('_depends_on_group', 'Disconnect Subscriber');
        row.put('_depends_on_step', 'Update Subscriber Change');
        row.put('DependencyScope', 'WithinGroup');
        return row;
    }

    static Map<String, Object> rec(String recId, String name, String gkey, String extra) {
        return new Map<String, Object>{
            'Id' => recId,
            'Name' => name,
            'Global_Key__c' => gkey,
            'Description' => extra
        };
    }
}
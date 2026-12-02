/**
 * Name changes on swimlanes (step groups), steps and scenarios that keep their Global_Key.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-27
 * @group P2O Team
 */
@IsTest
private class WD_DiffEngineRenameTest {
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
     * @description A swimlane renamed on the source (same group Global_Key) is one group Name UPDATE: no step move,
     * step order, CREATE or EXTRA rows. Deploy renames that same target group.
     */
    @IsTest
    static void renamedSwimlaneIsOneGroupUpdate() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            WD_GraphExtractor.Graph src = laneGraph('ws1', 'RRLM1', 's');
            WD_GraphExtractor.Graph tgt = laneGraph('ws2', 'RRLM', 't');
            WD_TestMock target = new WD_TestMock();
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), target, src);

            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            job.updateOne(rows[0]);
            Test.stopTest();

            System.assertEquals(1, rows.size(), rows);
            WD_Diff_Item__c row = rows[0];
            System.assertEquals('Swimlane', row.Kind__c);
            System.assertEquals('FulfillmentStepDefinitionGroup', row.Object_Api_Name__c);
            System.assertEquals(WD_Constants.CHANGE_UPDATE, row.Change_Type__c);
            System.assertEquals('Name', row.Differing_Fields__c);
            System.assertEquals('g-RRLM1', row.Source_Id__c);
            System.assertEquals('g-RRLM', row.Target_Id__c);
            System.assert(row.Notes__c.contains(WD_DiffEngine.SWIMLANE_RENAME_NOTE), row.Notes__c);
            System.assertEquals(1, target.updated.size(), target.updated);
            System.assertEquals('g-RRLM', target.updated[0].get('Id'));
            System.assertEquals('RRLM1', target.updated[0].get('Name'));
            System.assertEquals(2, target.updated[0].size(), 'only Name is written');
        }
    }

    /**
     * @description Case-only swimlane names and groups without a shared key give no rename row.
     */
    @IsTest
    static void swimlaneRenameNeedsSharedKeyAndRealChange() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            WD_GraphExtractor.Graph src = laneGraph('ws1', 'rrlm', 's');
            WD_GraphExtractor.Graph tgt = laneGraph('ws2', 'RRLM', 't');
            WD_GraphExtractor.Graph noKey = laneGraph('ws1', 'RRLM1', 's');
            noKey.groups.get('g-RRLM1').put('Global_Key__c', null);
            noKey.items[0].put('FulfillmentStepDefinitionGroup.Global_Key__c', null);

            Test.startTest();
            List<WD_Diff_Item__c> caseOnly = WD_DiffEngine.diff(session.Id, src, tgt);
            List<WD_Diff_Item__c> keyless = WD_DiffEngine.diff(session.Id, noKey, tgt);
            Test.stopTest();

            System.assert(caseOnly.isEmpty(), caseOnly);
            for (WD_Diff_Item__c row : keyless) {
                System.assertNotEquals('FulfillmentStepDefinitionGroup', row.Object_Api_Name__c, row.Notes__c);
            }
        }
    }

    /**
     * @description Same swimlane name but another group record (different group Global_Key) is still a step move.
     */
    @IsTest
    static void stepInOtherGroupSameNameIsMoved() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            WD_GraphExtractor.Graph src = laneGraph('ws1', 'RRLM', 's');
            WD_GraphExtractor.Graph tgt = laneGraph('ws2', 'RRLM', 't');
            tgt.steps[0].put('StepDefinitionGroupId', 'g-other');
            tgt.groups.put('g-other', rec('g-other', 'RRLM', 'gk-other'));

            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            Test.stopTest();

            WD_Diff_Item__c move;
            for (WD_Diff_Item__c row : rows) {
                if (row.Kind__c == 'Step') {
                    move = row;
                }
            }
            System.assert(move != null && move.Differing_Fields__c.contains('StepDefinitionGroupId'), rows);
        }
    }

    /**
     * @description A step renamed on the source (same Global_Key) is one Step UPDATE on Name with a warning; a
     * case-only rename gives no row.
     */
    @IsTest
    static void renamedStepIsNameUpdate() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            WD_GraphExtractor.Graph src = laneGraph('ws1', 'RRLM', 's');
            WD_GraphExtractor.Graph tgt = laneGraph('ws2', 'RRLM', 't');
            src.steps[0].put('Name', 'Stamp Device IDs v2');
            WD_GraphExtractor.Graph caseSrc = laneGraph('ws1', 'RRLM', 's');
            caseSrc.steps[0].put('Name', 'STAMP DEVICE IDS');
            WD_TestMock target = new WD_TestMock();
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), target, src);

            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            List<WD_Diff_Item__c> caseOnly = WD_DiffEngine.diff(session.Id, caseSrc, tgt);
            job.updateOne(rows[0]);
            Test.stopTest();

            System.assertEquals(1, rows.size(), rows);
            System.assertEquals('Step', rows[0].Kind__c);
            System.assertEquals(WD_Constants.CHANGE_UPDATE, rows[0].Change_Type__c);
            System.assertEquals('Name', rows[0].Differing_Fields__c);
            System.assert(rows[0].Notes__c.startsWith('Step is "Stamp Device IDs" on the target. '), rows[0].Notes__c);
            System.assert(rows[0].Notes__c.contains(WD_DiffEngine.STEP_RENAME_NOTE), rows[0].Notes__c);
            System.assertEquals('Stamp Device IDs v2', target.updated[0].get('Name'));
            System.assert(caseOnly.isEmpty(), caseOnly);
        }
    }

    /**
     * @description A scenario renamed on the source (same Global_Key) is a Scenario UPDATE on Name that deploys.
     */
    @IsTest
    static void renamedScenarioIsNameUpdate() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession();
            WD_GraphExtractor.Graph src = laneGraph('ws1', 'RRLM', 's');
            WD_GraphExtractor.Graph tgt = laneGraph('ws2', 'RRLM', 't');
            Map<String, Object> sSc = rec('sc1', 'Change Shipping', 'gk-sc');
            sSc.put('_group', 'RRLM');
            src.scenarios.add(sSc);
            Map<String, Object> tSc = rec('sc2', 'Change Shipping Old', 'gk-sc');
            tSc.put('_group', 'RRLM');
            tgt.scenarios.add(tSc);
            WD_TestMock target = new WD_TestMock();
            WD_WorkspaceApply job = new WD_WorkspaceApply(new WD_TestMock(), target, src);

            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt);
            job.updateOne(rows[0]);
            Test.stopTest();

            System.assertEquals(1, rows.size(), rows);
            System.assertEquals('Scenario', rows[0].Kind__c);
            System.assertEquals('Name', rows[0].Differing_Fields__c);
            System.assertEquals('sc2', target.updated[0].get('Id'));
            System.assertEquals('Change Shipping', target.updated[0].get('Name'));
        }
    }

    /**
     * @description Workspace with one swimlane (group key gk-grp) holding two keyed steps.
     * @param wsId Workspace Id
     * @param laneName Swimlane (group) name
     * @param prefix Record Id prefix for this org
     * @return Graph
     */
    static WD_GraphExtractor.Graph laneGraph(String wsId, String laneName, String prefix) {
        String groupId = 'g-' + laneName;
        WD_GraphExtractor.Graph graph = new WD_GraphExtractor.Graph();
        graph.workspace = rec(wsId, 'WML', 'gk-ws');
        Map<String, Object> item = rec(prefix + 'it', 'FWI-' + prefix, 'gk-item');
        item.put('_group', laneName);
        item.put('ShowOrder', 1);
        item.put('FulfillmentStepDefinitionGroupId', groupId);
        item.put('FulfillmentStepDefinitionGroup.Name', laneName);
        item.put('FulfillmentStepDefinitionGroup.Global_Key__c', 'gk-grp');
        graph.items.add(item);
        graph.groups.put(groupId, rec(groupId, laneName, 'gk-grp'));
        for (String name : new List<String>{ 'Stamp Device IDs', 'Update OLIs' }) {
            Map<String, Object> step = rec(prefix + graph.steps.size(), name, 'gk-' + name);
            step.put('_group', laneName);
            step.put('StepDefinitionGroupId', groupId);
            graph.steps.add(step);
        }
        return graph;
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
            Workspace_Name__c = 'WML',
            Status__c = 'New'
        );
        insert session;
        return session;
    }

    static Map<String, Object> rec(String recId, String name, String gkey) {
        return new Map<String, Object>{ 'Id' => recId, 'Name' => name, 'Global_Key__c' => gkey };
    }
}
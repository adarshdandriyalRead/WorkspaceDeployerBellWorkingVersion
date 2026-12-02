/**
 * Compare, batched deploy/unlink, and difference-map paths of WD_JobQueueable through test ports.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-29
 * @group P2O Team
 */
@IsTest
private class WD_JobQueueableTest {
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
     * @description Compare of a lane whose steps were created in another order ends Ready with one ORDER row.
     */
    @IsTest
    static void compareReportsStepOrder() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession(WD_Constants.SESSION_COMPARING, false);
            WD_TestMock source = laneMock(new List<String>{ 'Update Subscriber', 'Change Subscriber' });
            WD_TestMock target = laneMock(new List<String>{ 'Change Subscriber', 'Update Subscriber' });
            WD_OrgGateway.mockPorts.put(session.Source_Connection__c, source);
            WD_OrgGateway.mockPorts.put(session.Target_Connection__c, target);
            Test.startTest();
            new WD_JobQueueable(session.Id).execute(null);
            Test.stopTest();
            WD_Deploy_Session__c after = reload(session.Id);
            System.assertEquals(WD_Constants.SESSION_READY, after.Status__c, '' + after.Error_Message__c);
            System.assert(after.Result_Summary__c.contains('1 swimlane(s) in a different step order'), after.Result_Summary__c);
            System.assert(after.Result_Summary__c.contains('. Took '), after.Result_Summary__c);
            List<WD_Diff_Item__c> orders = [
                SELECT Record_Name__c, Notes__c
                FROM WD_Diff_Item__c
                WHERE Session__c = :session.Id AND Change_Type__c = :WD_Constants.CHANGE_ORDER
            ];
            System.assertEquals(1, orders.size());
            System.assertEquals('Subscription Disconnect (step order)', orders[0].Record_Name__c);
        }
    }

    /**
     * @description A workspace missing on the source ends the compare in Error with the reason.
     */
    @IsTest
    static void compareFailureMarksError() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession(WD_Constants.SESSION_COMPARING, false);
            WD_OrgGateway.mockPort = new WD_TestMock();
            Test.startTest();
            new WD_JobQueueable(session.Id).execute(null);
            Test.stopTest();
            WD_Deploy_Session__c after = reload(session.Id);
            System.assertEquals(WD_Constants.SESSION_ERROR, after.Status__c);
            System.assert(after.Error_Message__c.contains('was not found'), after.Error_Message__c);
        }
    }

    /**
     * @description Unlink runs in batches, queues the next batch, finishes Done, and a rerun with nothing left stays Done.
     */
    @IsTest
    static void unlinkBatchesThenFinishes() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession(WD_Constants.SESSION_DEPLOYING, true);
            WD_OrgGateway.mockPorts.put(session.Target_Connection__c, new WD_TestMock());
            insert new List<WD_Diff_Item__c>{
                extraRow(session.Id, 'Dependency', 'FulfillmentStepDependencyDef', 'depT', 0),
                extraRow(session.Id, 'Scenario', 'ProductFulfillmentScenario', 'scT', 1)
            };
            WD_JobQueueable.batchSize = 1;
            new WD_JobQueueable(session.Id, true).execute(null);
            WD_Deploy_Session__c first = reload(session.Id);
            WD_JobQueueable.batchSize = 6;
            Test.startTest();
            new WD_JobQueueable(session.Id, true).execute(null);
            WD_Deploy_Session__c second = reload(session.Id);
            String secondStatus = second.Status__c;
            second.Status__c = WD_Constants.SESSION_DEPLOYING;
            update second;
            new WD_JobQueueable(session.Id, true).execute(null);
            Test.stopTest();
            System.assertEquals(WD_Constants.SESSION_DEPLOYING, first.Status__c, '' + first.Error_Message__c);
            System.assert(first.Result_Summary__c.endsWith('next batch queued'), '' + first.Result_Summary__c);
            System.assertEquals(WD_Constants.SESSION_DONE, secondStatus, '' + second.Error_Message__c);
            System.assertEquals(WD_Constants.SESSION_DONE, reload(session.Id).Status__c);
        }
    }

    /**
     * @description Deploy skips an ORDER row, updates the header, and ends Error when a row fails.
     */
    @IsTest
    static void deployEndsErrorWhenARowFails() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession(WD_Constants.SESSION_DEPLOYING, false);
            WD_TestMock source = new WD_TestMock();
            source.byObject.put('workspace', new List<Map<String, Object>>{ rec('ws1', 'RMA Workspace', 'gk-ws') });
            WD_OrgGateway.mockPorts.put(session.Source_Connection__c, source);
            WD_OrgGateway.mockPorts.put(session.Target_Connection__c, new WD_TestMock());
            WD_Diff_Item__c header = row(session.Id, 'Workspace', 'FulfillmentWorkspace', WD_Constants.CHANGE_UPDATE, 0);
            header.Source_Id__c = 'ws1';
            header.Target_Id__c = 'wsT';
            header.Differing_Fields__c = 'Description';
            WD_Diff_Item__c broken = row(session.Id, 'Step', 'FulfillmentStepDefinition', WD_Constants.CHANGE_UPDATE, 1);
            broken.Source_Id__c = 'missing';
            broken.Target_Id__c = 'stT';
            broken.Differing_Fields__c = 'Scope';
            WD_Diff_Item__c order = row(session.Id, 'Swimlane', 'FulfillmentStepDefinition', WD_Constants.CHANGE_ORDER, 2);
            insert new List<WD_Diff_Item__c>{ header, broken, order };
            Test.startTest();
            new WD_JobQueueable(session.Id, true).execute(null);
            Test.stopTest();
            WD_Deploy_Session__c after = reload(session.Id);
            System.assertEquals(WD_Constants.SESSION_ERROR, after.Status__c, after.Result_Summary__c);
            Map<Id, WD_Diff_Item__c> rows = new Map<Id, WD_Diff_Item__c>(
                [SELECT Id, Deploy_Status__c FROM WD_Diff_Item__c WHERE Session__c = :session.Id]
            );
            System.assertEquals('Updated', rows.get(header.Id).Deploy_Status__c);
            System.assertEquals('Error', rows.get(broken.Id).Deploy_Status__c);
            System.assertEquals(null, rows.get(order.Id).Deploy_Status__c, 'ORDER is never picked up');
        }
    }

    /**
     * @description A swimlane an earlier deploy created is not previewed or counted again when a step in it is picked next.
     */
    @IsTest
    static void laterDeployLeavesEarlierSwimlaneOut() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession(WD_Constants.SESSION_DEPLOYING, false);
            WD_TestMock source = new WD_TestMock();
            source.byObject.put('workspace', new List<Map<String, Object>>{ rec('ws1', 'RMA Workspace', 'gk-ws') });
            WD_OrgGateway.mockPorts.put(session.Source_Connection__c, source);
            WD_OrgGateway.mockPorts.put(session.Target_Connection__c, new WD_TestMock());
            WD_Diff_Item__c lane = row(session.Id, 'Swimlane', 'FulfillmentStepDefinitionGroup', WD_Constants.CHANGE_CREATE, 0);
            lane.Selected__c = false;
            lane.Deploy_Status__c = 'Created';
            WD_Diff_Item__c step = row(session.Id, 'Step', 'FulfillmentStepDefinition', WD_Constants.CHANGE_UPDATE, 1);
            step.Source_Id__c = 'missing';
            step.Target_Id__c = 'stT';
            step.Differing_Fields__c = 'Scope';
            insert new List<WD_Diff_Item__c>{ lane, step };
            WD_Types.Preview preview = WD_WorkspaceDeployerCtrl.previewDeploy(session.Id);
            Test.startTest();
            new WD_JobQueueable(session.Id, true).execute(null);
            Test.stopTest();
            System.assertEquals(1, preview.moving.size(), 'only the picked step is previewed');
            System.assertEquals(0, preview.impliedParents.size(), 'the created swimlane is not offered again');
            System.assertEquals('Created', [SELECT Deploy_Status__c FROM WD_Diff_Item__c WHERE Id = :lane.Id].Deploy_Status__c);
            WD_Deploy_Session__c after = reload(session.Id);
            System.assert(('' + after.Result_Summary__c).endsWith('1 of 1 applied'), after.Result_Summary__c + ' | ' + after.Error_Message__c);
        }
    }

    /** @description Parents that were not applied earlier stay in the run. */
    @IsTest
    static void newParentsStayInTheRun() {
        WD_Diff_Item__c lane = new WD_Diff_Item__c(Id = WD_Diff_Item__c.SObjectType.getDescribe().getKeyPrefix() + '000000000001');
        WD_Diff_Item__c done = new WD_Diff_Item__c(Id = WD_Diff_Item__c.SObjectType.getDescribe().getKeyPrefix() + '000000000002');
        WD_Diff_Item__c picked = new WD_Diff_Item__c(Id = WD_Diff_Item__c.SObjectType.getDescribe().getKeyPrefix() + '000000000003');
        List<WD_Diff_Item__c> kept = WD_JobQueueable.withoutEarlierParents(
            new List<WD_Diff_Item__c>{ lane, done, picked },
            new Set<Id>{ picked.Id },
            new Set<Id>{ done.Id, picked.Id }
        );
        System.assertEquals(2, kept.size());
        System.assertEquals(lane.Id, kept[0].Id);
        System.assertEquals(picked.Id, kept[1].Id, 'a ticked row stays even when it has an outcome');
    }

    /**
     * @description The map orders lane steps by dependency, keeps cycles, and draws target-only lanes, steps, and scenarios.
     */
    @IsTest
    static void mapDrawsStepsScenariosAndExtras() {
        System.runAs(admin()) {
            WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
            src.items.add(lane('it1', 'Shipping', 1));
            src.items.add(lane('it2', 'Loop', 2));
            src.steps.add(step('s1', 'Ship', 'Shipping'));
            src.steps.add(step('s2', 'Reserve', 'Shipping'));
            src.steps.add(step('s3', 'Ping', 'Loop'));
            src.steps.add(step('s4', 'Pong', 'Loop'));
            src.dependencies.add(dep('Shipping', 'Ship', 'Shipping', 'Reserve'));
            src.dependencies.add(dep('Loop', 'Ping', 'Loop', 'Pong'));
            src.dependencies.add(dep('Loop', 'Pong', 'Loop', 'Ping'));
            src.dependencies.add(dep('Loop', 'Ping', 'Shipping', 'Ship'));
            Map<String, Object> sc = rec('sc1', 'Internet', 'gk-sc');
            sc.put('_group', 'Shipping');
            src.scenarios.add(sc);
            WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
            tgt.items.add(lane('it9', 'Leftover', 3));
            tgt.steps.add(step('t1', 'Ship', 'Shipping'));
            tgt.steps.add(step('t9', 'Old Step', 'Shipping'));
            Map<String, Object> legacy = rec('sc9', 'Legacy', 'gk-legacy');
            legacy.put('_group', 'Shipping');
            tgt.scenarios.add(legacy);
            List<WD_Diff_Item__c> diffs = new List<WD_Diff_Item__c>{
                diffRow('Step', 'Shipping', 'Reserve', WD_Constants.CHANGE_CREATE, null),
                diffRow('ExecutionRule', 'Shipping', 'Ship', WD_Constants.CHANGE_UPDATE, 't1'),
                diffRow('Scenario', 'Shipping', 'Internet', WD_Constants.CHANGE_CREATE, null),
                diffRow('ScenarioRule', 'Shipping', 'Internet', WD_Constants.CHANGE_UPDATE, null)
            };
            Test.startTest();
            String mapJson = WD_JobQueueable.jsonFor(src, tgt, diffs);
            Test.stopTest();
            List<Object> lanes = (List<Object>) ((Map<String, Object>) JSON.deserializeUntyped(mapJson)).get('lanes');
            System.assertEquals(3, lanes.size(), mapJson);
            List<Object> shipping = (List<Object>) ((Map<String, Object>) lanes[0]).get('nodes');
            System.assertEquals('Reserve', ((Map<String, Object>) shipping[0]).get('name'), 'dependency order');
            System.assertEquals('Ship', ((Map<String, Object>) shipping[1]).get('name'));
            System.assertEquals('UPDATE', ((Map<String, Object>) shipping[1]).get('change'));
            System.assertEquals('t1', ((Map<String, Object>) shipping[1]).get('targetId'));
            System.assertEquals('EXTRA', ((Map<String, Object>) shipping[2]).get('change'), 'Old Step');
            System.assertEquals('CREATE', ((Map<String, Object>) shipping[3]).get('change'), 'Internet');
            System.assertEquals('Legacy', ((Map<String, Object>) shipping[4]).get('name'));
            List<Object> cycle = (List<Object>) ((Map<String, Object>) lanes[1]).get('nodes');
            System.assertEquals(2, cycle.size(), 'cycle keeps both steps');
            System.assertEquals('EXTRA', ((Map<String, Object>) lanes[2]).get('change'));
        }
    }

    static WD_TestMock laneMock(List<String> stepNames) {
        WD_TestMock mock = new WD_TestMock();
        mock.byObject.put('workspace', new List<Map<String, Object>>{ rec('ws1', 'RMA Workspace', 'gk-ws') });
        Map<String, Object> item = rec('it1', 'FWI-1', 'gk-item');
        item.put('ShowOrder', 1);
        item.put('FulfillmentWorkspaceId', 'ws1');
        item.put('FulfillmentStepDefinitionGroupId', 'g1');
        item.put('FulfillmentStepDefinitionGroup.Name', 'Subscription Disconnect');
        item.put('FulfillmentStepDefinitionGroup.Global_Key__c', 'gk-g');
        mock.byObject.put('item', new List<Map<String, Object>>{ item });
        mock.byObject.put('group', new List<Map<String, Object>>{ rec('g1', 'Subscription Disconnect', 'gk-g') });
        List<Map<String, Object>> steps = new List<Map<String, Object>>();
        for (String name : stepNames) {
            String code = name.left(3);
            Map<String, Object> s = rec('st' + code, name, 'gk-' + code);
            s.put('StepDefinitionGroupId', 'g1');
            s.put('StepDefinitionGroup.Name', 'Subscription Disconnect');
            steps.add(s);
        }
        mock.byObject.put('step', steps);
        mock.byObject.put('dep', new List<Map<String, Object>>());
        mock.byObject.put('scenario', new List<Map<String, Object>>());
        return mock;
    }

    static WD_Deploy_Session__c newSession(String status, Boolean unlink) {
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
            Status__c = status,
            Unlink_Run__c = unlink
        );
        insert session;
        return session;
    }

    static WD_Deploy_Session__c reload(Id sessionId) {
        return [
            SELECT Id, Status__c, Error_Message__c, Result_Summary__c
            FROM WD_Deploy_Session__c
            WHERE Id = :sessionId
        ];
    }

    static WD_Diff_Item__c row(Id sessionId, String kind, String objectApi, String change, Integer sortOrder) {
        return new WD_Diff_Item__c(
            Session__c = sessionId,
            Kind__c = kind,
            Object_Api_Name__c = objectApi,
            Change_Type__c = change,
            Record_Name__c = kind + ' ' + sortOrder,
            Swimlane__c = 'Shipping',
            Sort_Order__c = sortOrder,
            Selected__c = true
        );
    }

    static WD_Diff_Item__c extraRow(Id sessionId, String kind, String objectApi, String targetId, Integer sortOrder) {
        WD_Diff_Item__c extra = row(sessionId, kind, objectApi, WD_Constants.CHANGE_EXTRA, sortOrder);
        extra.Target_Id__c = targetId;
        return extra;
    }

    static WD_Diff_Item__c diffRow(String kind, String laneName, String name, String change, String targetId) {
        return new WD_Diff_Item__c(
            Kind__c = kind,
            Swimlane__c = laneName,
            Record_Name__c = name,
            Change_Type__c = change,
            Target_Id__c = targetId
        );
    }

    static Map<String, Object> lane(String recId, String groupName, Integer showOrder) {
        Map<String, Object> item = rec(recId, 'FWI-' + recId, null);
        item.put('_group', groupName);
        item.put('ShowOrder', showOrder);
        return item;
    }

    static Map<String, Object> step(String recId, String name, String groupName) {
        Map<String, Object> s = rec(recId, name, null);
        s.put('_group', groupName);
        return s;
    }

    static Map<String, Object> dep(String childLane, String child, String parentLane, String parent) {
        return new Map<String, Object>{
            '_dependent_group' => childLane,
            '_dependent_step' => child,
            '_depends_on_group' => parentLane,
            '_depends_on_step' => parent
        };
    }

    static Map<String, Object> rec(String recId, String name, String gkey) {
        return new Map<String, Object>{ 'Id' => recId, 'Name' => name, 'Global_Key__c' => gkey };
    }
}
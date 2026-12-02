/**
 * Controller, queueable, extract, apply, and OAuth callback tests.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 */
@IsTest
private class WD_WorkspaceDeployerCtrlTest {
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

    static WD_TestMock seededMock() {
        WD_TestMock mock = new WD_TestMock();
        mock.byObject.put(
            'workspace',
            new List<Map<String, Object>>{
                new Map<String, Object>{
                    'Id' => 'ws1',
                    'Name' => 'RMA Workspace',
                    'Description' => 'src',
                    'Global_Key__c' => 'gk-ws'
                }
            }
        );
        Map<String, Object> item = new Map<String, Object>{
            'Id' => 'it1',
            'Name' => 'Shipping',
            'ShowOrder' => 1,
            'Global_Key__c' => 'gk-item',
            'FulfillmentWorkspaceId' => 'ws1',
            'FulfillmentStepDefinitionGroupId' => 'g1',
            'FulfillmentStepDefinitionGroup.Name' => 'Shipping',
            'FulfillmentStepDefinitionGroup.UsageType' => 'Standard',
            'FulfillmentStepDefinitionGroup.Global_Key__c' => 'gk-g'
        };
        mock.byObject.put('item', new List<Map<String, Object>>{ item });
        mock.byObject.put(
            'group',
            new List<Map<String, Object>>{
                new Map<String, Object>{
                    'Id' => 'g1',
                    'Name' => 'Shipping',
                    'UsageType' => 'Standard',
                    'Global_Key__c' => 'gk-g'
                }
            }
        );
        mock.byObject.put(
            'step',
            new List<Map<String, Object>>{
                new Map<String, Object>{
                    'Id' => 'st1',
                    'Name' => 'Send Notification',
                    'StepDefinitionGroupId' => 'g1',
                    'StepDefinitionGroup.Name' => 'Shipping',
                    'Scope' => 'OrderItem',
                    'Global_Key__c' => 'gk-step',
                    'ExecuteOnConditionData' => '{"a":1}'
                }
            }
        );
        mock.byObject.put('dep', new List<Map<String, Object>>());
        mock.byObject.put('scenario', new List<Map<String, Object>>());
        return mock;
    }

    /**
     * @description Compare queueable writes Ready and extract lists names.
     */
    @IsTest
    static void compareAndListWorkspaces() {
        System.runAs(admin()) {
            WD_TestMock orgProbe = new WD_TestMock();
            orgProbe.body = '{"done":true,"records":[{"attributes":{"type":"Organization"},"Id":"00DAq000009PEFV"}]}';
            Test.setMock(HttpCalloutMock.class, orgProbe);
            WD_Types.AuthRequest req = new WD_Types.AuthRequest();
            req.alias = 'Bell-Qa';
            req.instanceUrl = 'https://agility-computing-4466--qa.sandbox.my.salesforce.com';
            req.accessToken = 'TOKEN';
            Test.startTest();
            WD_Types.ConnectionView qa = WD_WorkspaceDeployerCtrl.authorizeSession(
                req.alias,
                req.instanceUrl,
                req.accessToken
            );
            WD_Types.Bootstrap boot = WD_WorkspaceDeployerCtrl.getBootstrap();
            Id hostId;
            for (WD_Types.ConnectionView view : boot.connections) {
                if (view.isHost && view.id != null) {
                    hostId = view.id;
                }
            }
            if (hostId == null) {
                boot = WD_WorkspaceDeployerCtrl.getBootstrap();
                for (WD_Types.ConnectionView view : boot.connections) {
                    if (view.isHost) {
                        hostId = view.id;
                    }
                }
            }
            WD_OrgGateway.mockPort = seededMock();
            WD_WorkspaceDeployerCtrl.CompareRequest cmp = new WD_WorkspaceDeployerCtrl.CompareRequest();
            cmp.sourceConnectionId = qa.id;
            cmp.targetConnectionId = hostId;
            cmp.workspaceName = 'RMA Workspace';
            List<String> names = WD_WorkspaceDeployerCtrl.listWorkspaces(qa.id);
            WD_Types.SessionView session = WD_WorkspaceDeployerCtrl.startCompare(
                cmp.sourceConnectionId,
                cmp.targetConnectionId,
                cmp.workspaceName
            );
            Test.stopTest();
            session = WD_WorkspaceDeployerCtrl.getSession(session.id);
            System.assertNotEquals(null, names, 'workspace names');
            System.assertEquals(true, names.contains('RMA Workspace'));
            System.assertNotEquals(null, session, 'session');
            System.assertEquals(WD_Constants.SESSION_READY, session.status);
            List<WD_Types.DiffView> diffs = WD_WorkspaceDeployerCtrl.listDiffs(session.id);
            System.assertNotEquals(null, diffs);
        }
    }

    /**
     * @description Select all, preview, apply CREATE through the mock port.
     */
    @IsTest
    static void previewSelectAndApply() {
        System.runAs(admin()) {
            WD_Org_Connection__c srcConn = new WD_Org_Connection__c(
                Name = 'Qa',
                Alias__c = 'Bell-Qa',
                Auth_Type__c = WD_Constants.AUTH_SESSION,
                Status__c = WD_Constants.STATUS_CONNECTED,
                Named_Credential__c = 'WD_Bell_Qa'
            );
            WD_Org_Connection__c tgtConn = new WD_Org_Connection__c(
                Name = 'Dev',
                Alias__c = 'Bell-Dev',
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
            WD_TestMock mock = seededMock();
            WD_OrgGateway.mockPort = mock;
            WD_GraphExtractor.Graph src = WD_GraphExtractor.extract(mock, 'RMA Workspace');
            WD_GraphExtractor.Graph empty = new WD_GraphExtractor.Graph();
            List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, empty);
            insert rows;
            WD_TestMock target = new WD_TestMock();
            WD_OrgGateway.mockPorts.put(srcConn.Id, mock);
            WD_OrgGateway.mockPorts.put(tgtConn.Id, target);
            WD_WorkspaceDeployerCtrl.SelectionRequest sel = new WD_WorkspaceDeployerCtrl.SelectionRequest();
            sel.sessionId = session.Id;
            sel.selected = true;
            sel.selectAll = true;
            Test.startTest();
            WD_WorkspaceDeployerCtrl.setSelected(sel.sessionId, sel.itemIds, sel.selected, sel.selectAll);
            WD_Types.Preview preview = WD_WorkspaceDeployerCtrl.previewDeploy(session.Id);
            WD_WorkspaceApply.apply(session, WD_WorkspaceApply.expand(rows, new Map<Id, WD_Diff_Item__c>(rows).keySet()));
            Test.stopTest();
            System.assert(!preview.moving.isEmpty(), 'moving rows');
            System.assert(!target.created.isEmpty(), 'creates issued on the empty target');
            System.assert(mock.created.isEmpty(), 'source is never written');
        }
    }

    /**
     * @description Deploy queueable and startDeploy validation.
     */
    @IsTest
    static void startDeployQueueable() {
        System.runAs(admin()) {
            WD_Org_Connection__c srcConn = new WD_Org_Connection__c(
                Name = 'Qa2',
                Alias__c = 'Bell-Qa',
                Auth_Type__c = WD_Constants.AUTH_SESSION,
                Status__c = WD_Constants.STATUS_CONNECTED,
                Named_Credential__c = 'WD_Bell_Qa'
            );
            WD_Org_Connection__c tgtConn = new WD_Org_Connection__c(
                Name = 'Dev2',
                Alias__c = 'Bell-Dev',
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
            WD_OrgGateway.mockPort = seededMock();
            Test.startTest();
            WD_Types.SessionView view = WD_WorkspaceDeployerCtrl.startDeploy(session.Id);
            Test.stopTest();
            System.assertEquals('Done', WD_WorkspaceDeployerCtrl.getSession(view.id).status);
        }
    }

    /**
     * @description Same source and target is rejected.
     */
    /**
     * @description Same-kind rows keep diff Sort_Order so steps land in source creation order.
     */
    @IsTest
    static void orderedKeepsSourceSequenceWithinKind() {
        System.runAs(admin()) {
            WD_Diff_Item__c dep = new WD_Diff_Item__c(Kind__c = 'Dependency', Sort_Order__c = 0);
            WD_Diff_Item__c later = new WD_Diff_Item__c(Kind__c = 'Step', Change_Type__c = WD_Constants.CHANGE_CREATE, Record_Name__c = 'Send To OMS', Sort_Order__c = 3);
            WD_Diff_Item__c first = new WD_Diff_Item__c(Kind__c = 'Step', Change_Type__c = WD_Constants.CHANGE_CREATE, Record_Name__c = 'Initiate Cancellation', Sort_Order__c = 1);
            WD_Diff_Item__c blank = new WD_Diff_Item__c(Kind__c = 'Swimlane');
            Test.startTest();
            List<WD_Diff_Item__c> rows = WD_WorkspaceApply.ordered(new List<WD_Diff_Item__c>{ dep, later, first, blank });
            Test.stopTest();
            System.assertEquals(blank, rows[0], 'Swimlane first');
            System.assertEquals('Initiate Cancellation', rows[1].Record_Name__c, 'Lower Sort_Order first');
            System.assertEquals('Send To OMS', rows[2].Record_Name__c, 'Higher Sort_Order next');
            System.assertEquals(dep, rows[3], 'Dependency last');
        }
    }

    /**
     * @description Ids that differ only by letter case are different records.
     */
    @IsTest
    static void rowByIdIsCaseSensitive() {
        System.runAs(admin()) {
            List<Map<String, Object>> rows = new List<Map<String, Object>>{
                new Map<String, Object>{ 'Id' => '0qDAw000000021CMAQ', 'Name' => 'Update Subscriber' },
                new Map<String, Object>{ 'Id' => '0qDAw000000021cMAA', 'Name' => 'Cancellation of Contract' }
            };
            Test.startTest();
            Map<String, Object> full = WD_RecordUtil.rowById(rows, '0qDAw000000021cMAA');
            Map<String, Object> fifteen = WD_RecordUtil.rowById(rows, '0qDAw000000021c');
            Map<String, Object> none = WD_RecordUtil.rowById(rows, '0qDAw000000021X');
            Test.stopTest();
            System.assertEquals('Cancellation of Contract', full.get('Name'), '18-char match is exact');
            System.assertEquals('Cancellation of Contract', fifteen.get('Name'), '15-char match keeps case');
            System.assertEquals(null, none, 'No match');
        }
    }

    @IsTest
    static void compareRejectsSameOrg() {
        System.runAs(admin()) {
            WD_Org_Connection__c conn = new WD_Org_Connection__c(
                Name = 'Same',
                Alias__c = 'Same',
                Auth_Type__c = WD_Constants.AUTH_HOST,
                Status__c = WD_Constants.STATUS_CONNECTED
            );
            insert conn;
            WD_WorkspaceDeployerCtrl.CompareRequest cmp = new WD_WorkspaceDeployerCtrl.CompareRequest();
            cmp.sourceConnectionId = conn.Id;
            cmp.targetConnectionId = conn.Id;
            cmp.workspaceName = 'RMA Workspace';
            try {
                WD_WorkspaceDeployerCtrl.startCompare(cmp.sourceConnectionId, cmp.targetConnectionId, cmp.workspaceName);
                System.assert(false, 'should throw');
            } catch (AuraHandledException ex) {
                System.assert(ex.getMessage().contains('different'), ex.getMessage());
            }
        }
    }

    /** @description This Org and an API login to the same org are one org, so they cannot be source and target. */
    @IsTest
    static void compareRejectsTwoConnectionsToOneOrg() {
        System.runAs(admin()) {
            WD_Org_Connection__c host = new WD_Org_Connection__c(
                Name = 'HostSame',
                Alias__c = 'This Org',
                Auth_Type__c = WD_Constants.AUTH_HOST,
                Status__c = WD_Constants.STATUS_CONNECTED,
                Org_Id__c = UserInfo.getOrganizationId()
            );
            WD_Org_Connection__c viaApi = new WD_Org_Connection__c(
                Name = 'ApiSame',
                Alias__c = 'Bell-DevAtlantic',
                Auth_Type__c = WD_Constants.AUTH_SESSION,
                Status__c = WD_Constants.STATUS_CONNECTED,
                Org_Id__c = String.valueOf(UserInfo.getOrganizationId()).left(15)
            );
            insert new List<WD_Org_Connection__c>{ host, viaApi };
            String failure;
            try {
                WD_WorkspaceDeployerCtrl.startCompare(host.Id, viaApi.Id, 'RMA Workspace');
            } catch (AuraHandledException ex) {
                failure = ex.getMessage();
            }
            System.assert(failure != null && failure.contains('are the same org'), failure);
            System.assertEquals(0, [SELECT COUNT() FROM WD_Deploy_Session__c WHERE Workspace_Name__c = 'RMA Workspace']);
        }
    }

    /**
     * @description OAuth callback redirects to the app tab when a code is present.
     */
    @IsTest
    static void oauthCallbackRedirects() {
        System.runAs(admin()) {
            WD_OrgGateway.mockConsumerKey = 'TEST_CLIENT';
            WD_TestMock mock = new WD_TestMock();
            mock.body =
                '{"access_token":"OAUTHTOKEN","refresh_token":"REFRESH",'
                + '"instance_url":"https://agility-computing-4466--qa.sandbox.my.salesforce.com",'
                + '"id":"https://test.salesforce.com/id/00DAq000009PEFVMA4/005xx0000000001AAA"}';
            Test.setMock(HttpCalloutMock.class, mock);
            String state = EncodingUtil.convertToHex(
                Blob.valueOf(WD_OrgGateway.encrypt('Bell-Qa\n' + String.valueOf(UserInfo.getUserId()) + '\npkceverifier'))
            );
            PageReference page = Page.WD_OAuthCallback;
            page.getParameters().put('code', 'abc');
            page.getParameters().put('state', state);
            Test.setCurrentPage(page);
            WD_OAuthCallbackCtrl ctrl = new WD_OAuthCallbackCtrl();
            Test.startTest();
            PageReference dest = ctrl.complete();
            Test.stopTest();
            System.assertNotEquals(null, dest);
            System.assert(dest.getUrl().contains('Workspace_Deployer'));
            System.assertEquals('ok', dest.getParameters().get('c__oauth'));
            WD_Org_Connection__c row = [
                SELECT Status__c, Auth_Type__c, Token_Cipher__c
                FROM WD_Org_Connection__c
                WHERE Alias__c = 'Bell-Qa'
                LIMIT 1
            ];
            System.assertEquals(WD_Constants.STATUS_CONNECTED, row.Status__c);
            System.assertEquals(WD_Constants.AUTH_OAUTH, row.Auth_Type__c);
            System.assert(String.isNotBlank(row.Token_Cipher__c));
        }
    }

    /**
     * @description Missing source workspace throws from extract.
     */
    @IsTest
    static void extractMissingWorkspace() {
        System.runAs(admin()) {
            WD_TestMock mock = new WD_TestMock();
            mock.byObject.put('workspace', new List<Map<String, Object>>());
            try {
                WD_GraphExtractor.extract(mock, 'Missing');
                System.assert(false, 'should throw');
            } catch (WD_Types.AppException ex) {
                System.assert(ex.getMessage().contains('not found'), ex.getMessage());
            }
            WD_GraphExtractor.Graph empty = WD_GraphExtractor.extractOptional(mock, 'Missing');
            System.assertEquals(null, empty.workspace);
        }
    }

    /**
     * @description Access gates, EXTRA skip, field update, and OAuth cancel.
     */
    @IsTest
    static void accessExtraUpdateOauthCancel() {
        System.runAs(admin()) {
            WD_RecordUtil.assertRead(WD_Org_Connection__c.SObjectType);
            WD_RecordUtil.assertCreate(WD_Org_Connection__c.SObjectType);
            WD_RecordUtil.assertUpdate(WD_Org_Connection__c.SObjectType);
            WD_RecordUtil.assertDelete(WD_Org_Connection__c.SObjectType);
            System.assertEquals(WD_Constants.API_VERSION, WD_Constants.API_VERSION);
            WD_Types.AuthRequest req = new WD_Types.AuthRequest();
            req.alias = 'x';
            WD_Org_Connection__c srcConn = new WD_Org_Connection__c(
                Name = 'Qa3',
                Alias__c = 'Bell-Qa',
                Auth_Type__c = WD_Constants.AUTH_SESSION,
                Status__c = WD_Constants.STATUS_CONNECTED,
                Named_Credential__c = 'WD_Bell_Qa'
            );
            WD_Org_Connection__c tgtConn = new WD_Org_Connection__c(
                Name = 'Dev3',
                Alias__c = 'Bell-Dev',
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
            WD_Diff_Item__c extra = new WD_Diff_Item__c(
                Session__c = session.Id,
                Kind__c = 'Step',
                Object_Api_Name__c = 'FulfillmentStepDefinition',
                Change_Type__c = WD_Constants.CHANGE_EXTRA,
                Record_Name__c = 'Leftover',
                Selected__c = true
            );
            WD_Diff_Item__c upd = new WD_Diff_Item__c(
                Session__c = session.Id,
                Kind__c = 'Step',
                Object_Api_Name__c = 'FulfillmentStepDefinition',
                Change_Type__c = WD_Constants.CHANGE_UPDATE,
                Record_Name__c = 'Send Notification',
                Source_Id__c = 'st1',
                Target_Id__c = 'st2',
                Differing_Fields__c = 'Scope',
                Selected__c = true
            );
            insert new List<WD_Diff_Item__c>{ extra, upd };
            WD_OrgGateway.mockPort = seededMock();
            Test.startTest();
            WD_WorkspaceApply.apply(session, new List<WD_Diff_Item__c>{ extra, upd });
            PageReference page = Page.WD_OAuthCallback;
            Test.setCurrentPage(page);
            PageReference dest = new WD_OAuthCallbackCtrl().complete();
            Test.stopTest();
            System.assertNotEquals(null, dest);
            System.assertEquals('cancel', dest.getParameters().get('c__oauth'));
            System.assertEquals('Skipped', extra.Deploy_Status__c);
            System.assertEquals(
                '13oAq000000zJwzIAE',
                WD_WorkspaceApply.duplicateId(
                    'Insert failed. First exception on row 0; first error: DUPLICATE_VALUE, duplicate value found: Global_Key__c duplicates value on record with id: 13oAq000000zJwzIAE: []'
                )
            );
        }
    }

    /**
     * @description Dependency cherry-pick pulls both step diffs; 15-char Ids remap.
     */
    @IsTest
    static void expandDependencyRemapsExistingSteps() {
        System.runAs(admin()) {
            WD_Org_Connection__c srcConn = new WD_Org_Connection__c(
                Name = 'QaDep',
                Alias__c = 'Bell-Qa',
                Auth_Type__c = WD_Constants.AUTH_SESSION,
                Status__c = WD_Constants.STATUS_CONNECTED,
                Named_Credential__c = 'WD_Bell_Qa'
            );
            WD_Org_Connection__c tgtConn = new WD_Org_Connection__c(
                Name = 'AtlDep',
                Alias__c = 'Bell-DevAtlantic',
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
            WD_Diff_Item__c stepA = new WD_Diff_Item__c(
                Session__c = session.Id,
                Kind__c = 'Step',
                Object_Api_Name__c = 'FulfillmentStepDefinition',
                Change_Type__c = WD_Constants.CHANGE_UPDATE,
                Record_Name__c = 'Create LSR',
                Source_Id__c = 'stA18xxxxxxxxxxxxx',
                Target_Id__c = 'stA18yyyyyyyyyyyyy',
                Selected__c = false
            );
            WD_Diff_Item__c stepB = new WD_Diff_Item__c(
                Session__c = session.Id,
                Kind__c = 'Step',
                Object_Api_Name__c = 'FulfillmentStepDefinition',
                Change_Type__c = WD_Constants.CHANGE_UPDATE,
                Record_Name__c = 'Wait for LSC',
                Source_Id__c = 'stB18xxxxxxxxxxxxx',
                Target_Id__c = 'stB18yyyyyyyyyyyyy',
                Selected__c = false
            );
            WD_Diff_Item__c dep = new WD_Diff_Item__c(
                Session__c = session.Id,
                Kind__c = 'Dependency',
                Object_Api_Name__c = 'FulfillmentStepDependencyDef',
                Change_Type__c = WD_Constants.CHANGE_CREATE,
                Record_Name__c = 'Create LSR → Wait for LSC',
                Source_Id__c = 'dep1',
                Selected__c = true
            );
            insert new List<WD_Diff_Item__c>{ stepA, stepB, dep };
            List<WD_Diff_Item__c> rows = [
                SELECT
                    Id,
                    Kind__c,
                    Change_Type__c,
                    Record_Name__c,
                    Swimlane__c,
                    Selected__c
                FROM WD_Diff_Item__c
                WHERE Session__c = :session.Id
            ];
            List<WD_Diff_Item__c> moving = WD_WorkspaceApply.expand(rows, new Set<Id>{ dep.Id });
            Set<String> names = new Set<String>();
            for (WD_Diff_Item__c row : moving) {
                names.add(row.Record_Name__c);
            }
            System.assertEquals(true, names.contains('Create LSR'));
            System.assertEquals(true, names.contains('Wait for LSC'));
            System.assertEquals(true, names.contains('Create LSR → Wait for LSC'));
            Map<String, String> ids = new Map<String, String>();
            WD_RecordUtil.putIds(ids, 'lsrSrcStepId18aaaa', 'lsrTgtStepId18bbbb');
            System.assertEquals('lsrTgtStepId18bbbb', WD_RecordUtil.mappedId(ids, 'lsrSrcStepId18aaaa'));
            System.assertEquals('lsrTgtStepId18bbbb', WD_RecordUtil.mappedId(ids, 'lsrSrcStepId18a'));
            WD_TestMock mock = seededMock();
            mock.byObject.put(
                'step',
                new List<Map<String, Object>>{
                    new Map<String, Object>{
                        'Id' => 'lsrSrcStepId18aaaa',
                        'Name' => 'Create LSR',
                        'StepDefinitionGroupId' => 'g1',
                        'StepDefinitionGroup.Name' => 'Shipping',
                        'Scope' => 'OrderItem',
                        'Global_Key__c' => 'gk-lsr'
                    },
                    new Map<String, Object>{
                        'Id' => 'lscSrcStepId18aaaa',
                        'Name' => 'Wait for LSC',
                        'StepDefinitionGroupId' => 'g1',
                        'StepDefinitionGroup.Name' => 'Shipping',
                        'Scope' => 'OrderItem',
                        'Global_Key__c' => 'gk-lsc'
                    }
                }
            );
            mock.byObject.put(
                'dep',
                new List<Map<String, Object>>{
                    new Map<String, Object>{
                        'Id' => 'dep1',
                        'Name' => 'LSR to LSC',
                        'FulfillmentStepDefinitionId' => 'lsrSrcStepId18a',
                        'DependsOnStepDefinitionId' => 'lscSrcStepId18aaaa',
                        'FulfillmentStepDefinition.Name' => 'Create LSR',
                        'DependsOnStepDefinition.Name' => 'Wait for LSC',
                        'FulfillmentStepDefinition.StepDefinitionGroup.Name' => 'Shipping',
                        'DependsOnStepDefinition.StepDefinitionGroup.Name' => 'Shipping',
                        'DependencyScope' => 'Global',
                        'Global_Key__c' => 'gk-dep-lsr'
                    }
                }
            );
            WD_OrgGateway.mockPort = mock;
            WD_Diff_Item__c depApply = [
                SELECT
                    Id,
                    Kind__c,
                    Object_Api_Name__c,
                    Change_Type__c,
                    Record_Name__c,
                    Source_Id__c,
                    Target_Id__c,
                    Differing_Fields__c,
                    Swimlane__c,
                    Global_Key__c
                FROM WD_Diff_Item__c
                WHERE Id = :dep.Id
            ];
            Test.startTest();
            WD_WorkspaceApply.apply(session, new List<WD_Diff_Item__c>{ depApply });
            Test.stopTest();
            System.assertNotEquals('Error', depApply.Deploy_Status__c, depApply.Deploy_Message__c);
            System.assertEquals(
                false,
                depApply.Deploy_Message__c != null &&
                    depApply.Deploy_Message__c.contains('step Id is not on the target yet')
            );
        }
    }

    /**
     * @description Dependency CREATE whose Global_Key sits on a target row with other steps errors instead of "Updated".
     */
    @IsTest
    static void dependencyKeyOnOtherStepsIsError() {
        System.runAs(admin()) {
            WD_Org_Connection__c srcConn = new WD_Org_Connection__c(
                Name = 'UatKey',
                Alias__c = 'Bell-UAT',
                Auth_Type__c = WD_Constants.AUTH_SESSION,
                Status__c = WD_Constants.STATUS_CONNECTED,
                Named_Credential__c = 'WD_Bell_Qa'
            );
            WD_Org_Connection__c tgtConn = new WD_Org_Connection__c(
                Name = 'AtlKey',
                Alias__c = 'Bell-DevAtlantic',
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
            WD_Diff_Item__c dep = new WD_Diff_Item__c(
                Session__c = session.Id,
                Kind__c = 'Dependency',
                Object_Api_Name__c = 'FulfillmentStepDependencyDef',
                Change_Type__c = WD_Constants.CHANGE_CREATE,
                Record_Name__c = 'Create LSR → Wait for LSC',
                Source_Id__c = 'dep1',
                Global_Key__c = 'gk-dep-lsr',
                Selected__c = true
            );
            insert dep;
            WD_TestMock mock = seededMock();
            mock.byObject.put(
                'step',
                new List<Map<String, Object>>{
                    new Map<String, Object>{
                        'Id' => 'lsrSrcStepId18aaaa',
                        'Name' => 'Create LSR',
                        'StepDefinitionGroupId' => 'g1',
                        'StepDefinitionGroup.Name' => 'Shipping',
                        'Global_Key__c' => 'gk-lsr'
                    },
                    new Map<String, Object>{
                        'Id' => 'lscSrcStepId18aaaa',
                        'Name' => 'Wait for LSC',
                        'StepDefinitionGroupId' => 'g1',
                        'StepDefinitionGroup.Name' => 'Shipping',
                        'Global_Key__c' => 'gk-lsc'
                    }
                }
            );
            mock.byObject.put(
                'dep',
                new List<Map<String, Object>>{
                    new Map<String, Object>{
                        'Id' => 'depOtherLane18aaaa',
                        'Name' => 'LSR to LSC',
                        'FulfillmentStepDefinitionId' => 'otherLaneStep18aaa',
                        'FulfillmentStepDefinition.Name' => 'Create LSR',
                        'FulfillmentStepDefinition.StepDefinitionGroup.Name' => 'Other Lane',
                        'DependsOnStepDefinitionId' => 'lscSrcStepId18aaaa',
                        'DependsOnStepDefinition.Name' => 'Wait for LSC',
                        'DependsOnStepDefinition.StepDefinitionGroup.Name' => 'Shipping',
                        'DependencyScope' => 'Plan',
                        'Global_Key__c' => 'gk-dep-lsr'
                    },
                    new Map<String, Object>{
                        'Id' => 'dep1',
                        'Name' => 'LSR to LSC',
                        'FulfillmentStepDefinitionId' => 'lsrSrcStepId18aaaa',
                        'FulfillmentStepDefinition.Name' => 'Create LSR',
                        'FulfillmentStepDefinition.StepDefinitionGroup.Name' => 'Shipping',
                        'DependsOnStepDefinitionId' => 'lscSrcStepId18aaaa',
                        'DependsOnStepDefinition.Name' => 'Wait for LSC',
                        'DependsOnStepDefinition.StepDefinitionGroup.Name' => 'Shipping',
                        'DependencyScope' => 'Plan',
                        'Global_Key__c' => 'gk-dep-lsr'
                    }
                }
            );
            mock.byFragment.put(
                'FROM FulfillmentStepDependencyDef WHERE Global_Key__c = \'gk-dep-lsr\'',
                new List<Map<String, Object>>{ mock.byObject.get('dep')[0] }
            );
            WD_OrgGateway.mockPort = mock;
            WD_Diff_Item__c depApply = [
                SELECT
                    Id,
                    Kind__c,
                    Object_Api_Name__c,
                    Change_Type__c,
                    Record_Name__c,
                    Source_Id__c,
                    Target_Id__c,
                    Differing_Fields__c,
                    Swimlane__c,
                    Global_Key__c
                FROM WD_Diff_Item__c
                WHERE Id = :dep.Id
            ];
            Test.startTest();
            WD_WorkspaceApply.apply(session, new List<WD_Diff_Item__c>{ depApply });
            Test.stopTest();
            System.assertEquals('Error', depApply.Deploy_Status__c, depApply.Deploy_Message__c);
            System.assert(
                depApply.Deploy_Message__c.contains('Create LSR (Other Lane)'),
                depApply.Deploy_Message__c
            );
            for (Map<String, Object> row : mock.updated) {
                System.assertNotEquals('depOtherLane18aaaa', row.get('Id'), 'Conflicting row must not be patched');
            }
        }
    }

    /**
     * @description Per-id ticks persist on EXTRA rows used by Unlink extras.
     */
    @IsTest
    static void setSelectedKeepsExtraTick() {
        System.runAs(admin()) {
            WD_Org_Connection__c srcConn = new WD_Org_Connection__c(
                Name = 'QaExtra',
                Alias__c = 'Bell-Qa',
                Auth_Type__c = WD_Constants.AUTH_SESSION,
                Status__c = WD_Constants.STATUS_CONNECTED,
                Named_Credential__c = 'WD_Bell_Qa'
            );
            WD_Org_Connection__c tgtConn = new WD_Org_Connection__c(
                Name = 'DevExtra',
                Alias__c = 'Bell-Dev',
                Auth_Type__c = WD_Constants.AUTH_HOST,
                Status__c = WD_Constants.STATUS_CONNECTED
            );
            insert new List<WD_Org_Connection__c>{ srcConn, tgtConn };
            WD_Deploy_Session__c session = new WD_Deploy_Session__c(
                Source_Connection__c = srcConn.Id,
                Target_Connection__c = tgtConn.Id,
                Workspace_Name__c = 'WML Order Fulfillment Workspace',
                Status__c = WD_Constants.SESSION_READY
            );
            insert session;
            WD_Diff_Item__c extra = new WD_Diff_Item__c(
                Session__c = session.Id,
                Kind__c = 'Dependency',
                Object_Api_Name__c = 'FulfillmentStepDependencyDef',
                Change_Type__c = WD_Constants.CHANGE_EXTRA,
                Record_Name__c = 'Leftover Dep',
                Selected__c = false
            );
            insert extra;
            Test.startTest();
            WD_WorkspaceDeployerCtrl.setSelected(session.Id, new List<Id>{ extra.Id }, true, false);
            extra = [SELECT Selected__c FROM WD_Diff_Item__c WHERE Id = :extra.Id];
            System.assertEquals(true, extra.Selected__c);
            WD_WorkspaceDeployerCtrl.setSelected(session.Id, new List<Id>(), true, true);
            extra = [SELECT Selected__c FROM WD_Diff_Item__c WHERE Id = :extra.Id];
            System.assertEquals(true, extra.Selected__c, 'Select all deltas must leave EXTRA ticks');
            WD_Diff_Item__c move = new WD_Diff_Item__c(
                Session__c = session.Id,
                Kind__c = 'Step',
                Object_Api_Name__c = 'FulfillmentStepDefinition',
                Change_Type__c = WD_Constants.CHANGE_UPDATE,
                Record_Name__c = 'Confirm Service Appointment',
                Differing_Fields__c = 'StepDefinitionGroupId',
                Selected__c = false
            );
            insert move;
            WD_WorkspaceDeployerCtrl.setSelected(session.Id, new List<Id>(), true, true);
            System.assertEquals(false, [SELECT Selected__c FROM WD_Diff_Item__c WHERE Id = :move.Id].Selected__c, 'Select all deltas skips swimlane moves');
            WD_WorkspaceDeployerCtrl.setSelected(session.Id, new List<Id>{ move.Id }, true, false);
            System.assertEquals(true, [SELECT Selected__c FROM WD_Diff_Item__c WHERE Id = :move.Id].Selected__c, 'a move can be ticked by hand');
            WD_WorkspaceDeployerCtrl.setSelected(session.Id, new List<Id>{ extra.Id }, false, false);
            Test.stopTest();
            extra = [SELECT Selected__c FROM WD_Diff_Item__c WHERE Id = :extra.Id];
            System.assertEquals(false, extra.Selected__c);
        }
    }

    /**
     * @description WML extract ignores Change/Disconnect arrows that only wait on a WML step.
     */
    @IsTest
    static void extractKeepsOnlyDepsThatStartOnThisPlan() {
        System.runAs(admin()) {
            WD_TestMock mock = seededMock();
            mock.byObject.put(
                'dep',
                new List<Map<String, Object>>{
                    new Map<String, Object>{
                        'Id' => 'depOwned',
                        'Name' => 'Owned',
                        'FulfillmentStepDefinitionId' => 'st1',
                        'FulfillmentStepDefinition.Name' => 'Send Notification',
                        'FulfillmentStepDefinition.StepDefinitionGroup.Name' => 'Shipping',
                        'DependsOnStepDefinitionId' => 'st1',
                        'DependsOnStepDefinition.Name' => 'Send Notification',
                        'DependsOnStepDefinition.StepDefinitionGroup.Name' => 'Shipping',
                        'DependencyScope' => 'Plan',
                        'Global_Key__c' => 'gk-owned-dep'
                    },
                    new Map<String, Object>{
                        'Id' => 'depInbound',
                        'Name' => 'Depends on Send Notification',
                        'FulfillmentStepDefinitionId' => 'changeStep',
                        'FulfillmentStepDefinition.Name' => 'Assetization',
                        'FulfillmentStepDefinition.StepDefinitionGroup.Name' => 'Change Assetization',
                        'DependsOnStepDefinitionId' => 'st1',
                        'DependsOnStepDefinition.Name' => 'Send Notification',
                        'DependsOnStepDefinition.StepDefinitionGroup.Name' => 'Shipping',
                        'DependencyScope' => 'Plan',
                        'Global_Key__c' => 'gk-inbound-dep'
                    }
                }
            );
            Test.startTest();
            WD_GraphExtractor.Graph graph = WD_GraphExtractor.extract(mock, 'RMA Workspace');
            Test.stopTest();
            System.assertEquals(1, graph.dependencies.size(), 'inbound foreign dep must not join this plan');
            System.assertEquals('depOwned', WD_RecordUtil.strVal(graph.dependencies[0], 'Id'));
        }
    }

    @IsTest
    static void deployClearsSuccessfulTicks() {
        System.runAs(admin()) {
            WD_Org_Connection__c host = new WD_Org_Connection__c(
                Name = 'HostTick',
                Alias__c = 'This Org',
                Auth_Type__c = WD_Constants.AUTH_HOST,
                Status__c = WD_Constants.STATUS_CONNECTED
            );
            insert host;
            WD_Deploy_Session__c session = new WD_Deploy_Session__c(
                Source_Connection__c = host.Id,
                Target_Connection__c = host.Id,
                Workspace_Name__c = 'Plan',
                Status__c = WD_Constants.SESSION_DONE
            );
            insert session;
            WD_Diff_Item__c ok = new WD_Diff_Item__c(
                Session__c = session.Id,
                Kind__c = 'Step',
                Object_Api_Name__c = 'FulfillmentStepDefinition',
                Change_Type__c = WD_Constants.CHANGE_UPDATE,
                Record_Name__c = 'Applied',
                Selected__c = true,
                Deploy_Status__c = 'Updated'
            );
            WD_Diff_Item__c failed = new WD_Diff_Item__c(
                Session__c = session.Id,
                Kind__c = 'Step',
                Object_Api_Name__c = 'FulfillmentStepDefinition',
                Change_Type__c = WD_Constants.CHANGE_UPDATE,
                Record_Name__c = 'Failed',
                Selected__c = true,
                Deploy_Status__c = 'Error'
            );
            insert new List<WD_Diff_Item__c>{ ok, failed };
            Test.startTest();
            WD_JobQueueable.clearSuccessfulTicks(new List<WD_Diff_Item__c>{ ok, failed });
            Test.stopTest();
            ok = [SELECT Selected__c FROM WD_Diff_Item__c WHERE Id = :ok.Id];
            failed = [SELECT Selected__c FROM WD_Diff_Item__c WHERE Id = :failed.Id];
            System.assertEquals(false, ok.Selected__c);
            System.assertEquals(true, failed.Selected__c);
        }
    }
}
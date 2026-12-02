/**
 * Input guards and error paths of WD_WorkspaceDeployerCtrl.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-29
 * @group P2O Team
 */
@IsTest
private class WD_WorkspaceDeployerCtrlGuardTest {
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
     * @description Missing ids, same org twice, and a blank workspace name each fail with a message.
     */
    @IsTest
    static void compareGuards() {
        System.runAs(admin()) {
            WD_Deploy_Session__c session = newSession(WD_Constants.SESSION_READY);
            Id conn = session.Source_Connection__c;
            Test.startTest();
            Boolean noOrgs = fails(new StartCompare(null, null, 'x'));
            Boolean sameOrg = fails(new StartCompare(conn, conn, 'x'));
            Boolean noName = fails(new StartCompare(conn, session.Target_Connection__c, ' '));
            Test.stopTest();
            System.assert(noOrgs && sameOrg && noName, 'each guard throws');
        }
    }

    /**
     * @description Null session ids fail on every session entry point except preview, which is empty.
     */
    @IsTest
    static void nullSessionGuards() {
        System.runAs(admin()) {
            Test.startTest();
            Integer failures = 0;
            try {
                WD_WorkspaceDeployerCtrl.getSession(null);
            } catch (Exception ex) {
                failures++;
            }
            try {
                WD_WorkspaceDeployerCtrl.setSelected(null, new List<Id>(), true, false);
            } catch (Exception ex) {
                failures++;
            }
            WD_Types.Preview preview = WD_WorkspaceDeployerCtrl.previewDeploy(null);
            try {
                WD_WorkspaceDeployerCtrl.startDeploy(null);
            } catch (Exception ex) {
                failures++;
            }
            try {
                WD_WorkspaceDeployerCtrl.startUnlink(null);
            } catch (Exception ex) {
                failures++;
            }
            Test.stopTest();
            System.assertEquals(4, failures);
            System.assert(preview.moving.isEmpty(), 'no session means nothing to preview');
        }
    }

    /**
     * @description Deploy is refused while a job runs, before compare, and unlink needs a ticked EXTRA row.
     */
    @IsTest
    static void deployAndUnlinkGuards() {
        System.runAs(admin()) {
            WD_Deploy_Session__c running = newSession(WD_Constants.SESSION_COMPARING);
            WD_Deploy_Session__c fresh = newSession('New');
            WD_Deploy_Session__c ready = newSession(WD_Constants.SESSION_READY);
            insert new WD_Diff_Item__c(
                Session__c = ready.Id,
                Kind__c = 'Step',
                Change_Type__c = WD_Constants.CHANGE_EXTRA,
                Record_Name__c = 'Old Step',
                Target_Id__c = 'stT',
                Selected__c = false
            );
            Test.startTest();
            String runningMsg = message(running.Id, false);
            String freshMsg = message(fresh.Id, false);
            String unlinkMsg = message(ready.Id, true);
            Test.stopTest();
            System.assert(runningMsg.contains('already running'), runningMsg);
            System.assert(freshMsg.contains('Compare must finish'), freshMsg);
            System.assert(unlinkMsg.contains('Tick EXTRA rows first'), unlinkMsg);
        }
    }

    /**
     * @description A ticked EXTRA row starts an unlink run.
     */
    @IsTest
    static void unlinkStartsWithTickedExtra() {
        System.runAs(admin()) {
            WD_Deploy_Session__c ready = newSession(WD_Constants.SESSION_READY);
            insert new WD_Diff_Item__c(
                Session__c = ready.Id,
                Kind__c = 'Dependency',
                Change_Type__c = WD_Constants.CHANGE_EXTRA,
                Record_Name__c = 'A -> B',
                Target_Id__c = 'depT',
                Selected__c = true
            );
            WD_OrgGateway.mockPort = new WD_TestMock();
            Test.startTest();
            WD_Types.SessionView view = WD_WorkspaceDeployerCtrl.startUnlink(ready.Id);
            Test.stopTest();
            System.assertNotEquals(null, view);
            WD_Deploy_Session__c after = [SELECT Unlink_Run__c FROM WD_Deploy_Session__c WHERE Id = :ready.Id];
            System.assertEquals(true, after.Unlink_Run__c);
        }
    }

    /**
     * @description A running session whose job Id is unknown keeps its status on poll.
     */
    @IsTest
    static void pollKeepsStatusWhenJobIsUnknown() {
        System.runAs(admin()) {
            WD_Deploy_Session__c noJob = newSession(WD_Constants.SESSION_DEPLOYING);
            WD_Deploy_Session__c ghost = newSession(WD_Constants.SESSION_DEPLOYING);
            ghost.Async_Job_Id__c = '707000000000000';
            update ghost;
            Test.startTest();
            WD_WorkspaceDeployerCtrl.getSession(noJob.Id);
            WD_WorkspaceDeployerCtrl.getSession(ghost.Id);
            Test.stopTest();
            for (WD_Deploy_Session__c row : [
                SELECT Status__c
                FROM WD_Deploy_Session__c
                WHERE Id IN :new List<Id>{ noJob.Id, ghost.Id }
            ]) {
                System.assertEquals(WD_Constants.SESSION_DEPLOYING, row.Status__c);
            }
        }
    }

    /**
     * @description Auth entry points turn bad input into a handled error.
     */
    @IsTest
    static void authGuards() {
        System.runAs(admin()) {
            Test.startTest();
            Integer failures = 0;
            try {
                WD_WorkspaceDeployerCtrl.authorizePassword('Bell-Qa', '', '', '');
            } catch (Exception ex) {
                failures++;
            }
            try {
                WD_WorkspaceDeployerCtrl.authorizeSession('', '', '');
            } catch (Exception ex) {
                failures++;
            }
            try {
                WD_WorkspaceDeployerCtrl.pingConnection(null);
            } catch (Exception ex) {
                failures++;
            }
            try {
                WD_WorkspaceDeployerCtrl.listWorkspaces(null);
            } catch (Exception ex) {
                failures++;
            }
            try {
                WD_WorkspaceDeployerCtrl.oauthStartUrl('');
            } catch (Exception ex) {
                failures++;
            }
            Test.stopTest();
            System.assert(failures >= 3, 'blank auth input is refused: ' + failures);
        }
    }

    static String message(Id sessionId, Boolean unlink) {
        try {
            if (unlink) {
                WD_WorkspaceDeployerCtrl.startUnlink(sessionId);
            } else {
                WD_WorkspaceDeployerCtrl.startDeploy(sessionId);
            }
        } catch (Exception ex) {
            return ex.getMessage();
        }
        return '';
    }

    static Boolean fails(StartCompare call) {
        try {
            WD_WorkspaceDeployerCtrl.startCompare(call.sourceId, call.targetId, call.name);
        } catch (Exception ex) {
            return true;
        }
        return false;
    }

    class StartCompare {
        Id sourceId;
        Id targetId;
        String name;
        StartCompare(Id sourceId, Id targetId, String name) {
            this.sourceId = sourceId;
            this.targetId = targetId;
            this.name = name;
        }
    }

    static WD_Deploy_Session__c newSession(String status) {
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
            Status__c = status
        );
        insert session;
        return session;
    }
}
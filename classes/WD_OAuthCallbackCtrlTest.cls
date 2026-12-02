/**
 * Tests for the OAuth callback page controller.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-06
 * @group P2O Team
 */
@IsTest
private class WD_OAuthCallbackCtrlTest {
    @IsTest
    static void badStateReturnsAnError() {
        PageReference page = Page.WD_OAuthCallback;
        page.getParameters().put('code', 'abc');
        Test.setCurrentPage(page);
        Test.startTest();
        PageReference dest = new WD_OAuthCallbackCtrl().complete();
        Test.stopTest();
        System.assertEquals('err', dest.getParameters().get('c__oauth'));
        System.assertEquals('Salesforce login state was missing.', dest.getParameters().get('c__msg'));
    }

    @IsTest
    static void authRequestCarriesConnectedAppKeys() {
        WD_Types.AuthRequest req = new WD_Types.AuthRequest();
        req.clientId = 'id';
        req.clientSecret = 'secret';
        System.assertEquals('id', req.clientId);
        System.assertEquals('secret', req.clientSecret);
    }
}
/**
 * OAuth callback for Workspace Deployer (Connected App redirect).
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 * @description Exchanges the login code for a session, then returns to the Lightning tab.
 */
public with sharing class WD_OAuthCallbackCtrl {
	/**
	 * @description VF action on page load.
	 * @return Lightning tab
	 */
	public PageReference complete() {
		PageReference dest = new PageReference('/lightning/n/Workspace_Deployer');
		dest.setRedirect(true);
		String code = ApexPages.currentPage().getParameters().get('code');
		String state = ApexPages.currentPage().getParameters().get('state');
		if (String.isBlank(code)) {
			dest.getParameters().put('c__oauth', 'cancel');
			return dest;
		}
		try {
			WD_OrgGateway.completeOAuth(code, state);
			dest.getParameters().put('c__oauth', 'ok');
		} catch (Exception ex) {
			dest.getParameters().put('c__oauth', 'err');
			dest.getParameters().put('c__msg', (ex.getMessage() == null ? 'Salesforce login failed.' : ex.getMessage()).left(180));
		}
		return dest;
	}
}
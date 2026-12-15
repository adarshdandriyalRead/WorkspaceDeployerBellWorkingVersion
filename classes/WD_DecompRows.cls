/**
 * Diff rows of the Decomposition Rule Deployer: one per rule, and its deploy result.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-05
 * @group P2O Team
 * @description Item_Key__c holds the source rule Id (the target rule Id in delete mode), so deploy re-plans exactly
 * the ticked rules. Parts_Json__c holds the row's parts and which ones the user ticked.
 */
public with sharing class WD_DecompRows {
	/**
	 * @description True for a CREATE, UPDATE or DELETE row that has not been applied yet.
	 * @param row Diff row
	 * @return Deployable flag
	 */
	public static Boolean isDeployable(WD_Diff_Item__c row) {
		Boolean deployType =
			row.Change_Type__c == WD_Constants.CHANGE_CREATE ||
			row.Change_Type__c == WD_Constants.CHANGE_UPDATE ||
			row.Change_Type__c == WD_Constants.CHANGE_DELETE;
		Boolean applied = row.Deploy_Status__c == 'Created' || row.Deploy_Status__c == 'Updated' || row.Deploy_Status__c == 'Deleted';
		return deployType && !applied;
	}

	/**
	 * @description Writes the deploy result of one row. True when every write saved and its condition compiled.
	 * @param row Diff row
	 * @param plan Re-planned rule, or null when the target already matches
	 * @return Applied flag
	 */
	public static Boolean applyResult(WD_Diff_Item__c row, WD_DecompPlanner.Plan plan) {
		String skipped = skipReason(plan);
		if (skipped != null) {
			row.Deploy_Status__c = 'Skipped';
			row.Deploy_Message__c = skipped;
			return false;
		}
		List<String> errors = errorsOf(plan);
		if (plan.isNew() && plan.ruleOp.ok()) {
			row.Target_Id__c = plan.ruleOp.resultId;
		}
		if (!errors.isEmpty()) {
			row.Deploy_Status__c = 'Error';
			row.Deploy_Message__c = String.join(errors, '\n').left(32000);
			return false;
		}
		row.Deploy_Status__c = plan.isNew() ? 'Created' : (plan.change == WD_Constants.CHANGE_DELETE ? 'Deleted' : 'Updated');
		row.Deploy_Message__c = WD_DecompParts.message(plan.actions, plan.skippedText);
		return true;
	}

	static String skipReason(WD_DecompPlanner.Plan plan) {
		if (plan == null) {
			return 'Nothing to change any more: the target already matches.';
		}
		if (plan.change == WD_Constants.CHANGE_HOLD) {
			return 'Now on hold: ' + String.join(plan.blockers, ' ');
		}
		if (plan.allOps().isEmpty() && plan.condition == null) {
			return 'Nothing written: every change left on this rule is one you unticked.';
		}
		return null;
	}

	static List<String> errorsOf(WD_DecompPlanner.Plan plan) {
		List<String> errors = new List<String>();
		if (plan.compileError != null && !plan.isNew()) {
			errors.add(plan.compileError);
		}
		for (WD_ContextApply.Op op : plan.allOps()) {
			if (!op.ok()) {
				errors.add(op.label + ': ' + op.error);
			}
		}
		return errors;
	}

	/**
	 * @description Diff row for one plan.
	 * @param sessionId Session Id
	 * @param plan Plan
	 * @param order Sort order
	 * @return Unsaved row
	 */
	public static WD_Diff_Item__c toRow(Id sessionId, WD_DecompPlanner.Plan plan, Integer order) {
		List<String> notes = new List<String>();
		notes.addAll(plan.blockers);
		notes.addAll(plan.notes);
		return new WD_Diff_Item__c(
			Session__c = sessionId,
			Kind__c = WD_DecompJob.KIND,
			Object_Api_Name__c = WD_DecompGraph.RULE_OBJECT,
			Item_Key__c = plan.key,
			Swimlane__c = plan.label.left(255),
			Record_Name__c = plan.name.left(255),
			Change_Type__c = plan.change,
			Global_Key__c = String.isBlank(plan.globalKey) ? null : plan.globalKey.left(255),
			Source_Id__c = plan.sourceId,
			Target_Id__c = plan.targetId,
			Differing_Fields__c = String.join(plan.actions, '\n').left(32000),
			Notes__c = String.join(notes, '\n').left(32000),
			Selected__c = false,
			Sort_Order__c = order,
			Deploy_Status__c = 'Pending',
			Parts_Json__c = plan.change == WD_Constants.CHANGE_HOLD ? null : WD_DecompParts.toJson(plan.parts)
		);
	}

	/**
	 * @description Session summary after a check.
	 * @param mode create, modify or delete
	 * @param changing Rows that would change the target
	 * @param held Rows on hold
	 * @return Summary text
	 */
	public static String checkSummary(String mode, Integer changing, Integer held) {
		String what = 'different on the target';
		if (mode == WD_Constants.CONTEXT_MODE_CREATE) {
			what = 'missing on the target';
		} else if (mode == WD_Constants.CONTEXT_MODE_DELETE) {
			what = 'on the target';
		}
		return 'Decomposition rules: ' + changing + ' ' + what + ', ' + held + ' on hold.';
	}

	/**
	 * @description Session summary after a deploy.
	 * @param done Rows applied
	 * @param total Rows ticked
	 * @param failed Rows that failed
	 * @return Summary text
	 */
	public static String deploySummary(Integer done, Integer total, Integer failed) {
		return 'Decomposition rules: ' + done + ' of ' + total + ' row(s) applied' + (failed > 0 ? ', ' + failed + ' failed' : '') + '.';
	}

	/**
	 * @description Inserts a deployer session.
	 * @param session New session
	 */
	public static void insertSession(WD_Deploy_Session__c session) {
		if (!Schema.sObjectType.WD_Deploy_Session__c.isCreateable()) {
			throw new WD_Types.AppException(WD_DecompDeployerCtrl.NO_ACCESS);
		}
		insert session;
	}

	/**
	 * @description Updates a deployer session.
	 * @param session Session
	 */
	public static void updateSession(WD_Deploy_Session__c session) {
		if (!Schema.sObjectType.WD_Deploy_Session__c.isUpdateable()) {
			throw new WD_Types.AppException(WD_DecompDeployerCtrl.NO_ACCESS);
		}
		update session;
	}

	/**
	 * @description Selection state of every row of a session.
	 * @param sessionId Session Id
	 * @return Rows
	 */
	public static List<WD_Diff_Item__c> itemsOf(Id sessionId) {
		if (!Schema.sObjectType.WD_Diff_Item__c.isAccessible()) {
			throw new WD_Types.AppException(WD_DecompDeployerCtrl.NO_ACCESS);
		}
		return [
			SELECT Id, Selected__c, Change_Type__c, Record_Name__c, Parts_Json__c
			FROM WD_Diff_Item__c
			WHERE Session__c = :sessionId
			ORDER BY Sort_Order__c
		];
	}

	/**
	 * @description Updates rows; nothing when the list is empty.
	 * @param rows Rows
	 */
	public static void updateItems(List<WD_Diff_Item__c> rows) {
		if (!Schema.sObjectType.WD_Diff_Item__c.isUpdateable()) {
			throw new WD_Types.AppException(WD_DecompDeployerCtrl.NO_ACCESS);
		}
		if (!rows.isEmpty()) {
			update rows;
		}
	}
}
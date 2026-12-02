/**
 * Runs the Decomposition Rule Deployer's writes on the target org.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-05
 * @group P2O Team
 * @description Rules (and enrichment deletes) are written first. Each condition is then compiled through Lightning
 * Save Rule, since a ConditionData write alone leaves the rule without a compiled condition, and the rule is read
 * back to confirm it has one. A new rule whose condition does not compile is deleted again so it never runs without
 * its condition; a modified rule gets its old condition back. Enrichment creates and updates run last, so they are
 * skipped when their rule is gone.
 */
public with sharing class WD_DecompApply {
	/** @description Conditions compiled per deploy; each one costs several Lightning callouts. */
	public static final Integer MAX_COMPILES = 20;

	/**
	 * @description Applies every write of the plans on the target port.
	 * @param port Target org port
	 * @param plans Plans to apply
	 */
	public static void run(WD_OrgPort port, List<WD_DecompPlanner.Plan> plans) {
		List<WD_ContextApply.Op> rules = new List<WD_ContextApply.Op>();
		List<WD_ContextApply.Op> children = new List<WD_ContextApply.Op>();
		for (WD_DecompPlanner.Plan plan : plans) {
			rules.addAll(plan.ops);
			children.addAll(plan.childOps);
		}
		WD_ContextApply.run(port, rules);
		compile(port, plans);
		WD_ContextApply.run(port, children);
	}

	/**
	 * @description Plans that compile a condition.
	 * @param plans Plans
	 * @return Count
	 */
	public static Integer compileCount(List<WD_DecompPlanner.Plan> plans) {
		Integer count = 0;
		for (WD_DecompPlanner.Plan plan : plans) {
			if (plan.condition != null) {
				count++;
			}
		}
		return count;
	}

	static void compile(WD_OrgPort port, List<WD_DecompPlanner.Plan> plans) {
		List<WD_DecompPlanner.Plan> pending = new List<WD_DecompPlanner.Plan>();
		for (WD_DecompPlanner.Plan plan : plans) {
			if (plan.condition != null && (plan.ruleOp == null || plan.ruleOp.ok())) {
				pending.add(plan);
				compileOne(port, plan);
			}
		}
		confirm(port, pending);
		for (WD_DecompPlanner.Plan plan : pending) {
			if (plan.compileError != null) {
				undo(port, plan);
			}
		}
	}

	static void compileOne(WD_OrgPort port, WD_DecompPlanner.Plan plan) {
		try {
			rulesOf(port).syncStepRule(ruleId(plan), plan.condition, false);
		} catch (Exception ex) {
			plan.compileError = WD_RecordUtil.redactTokens(ex.getMessage());
		}
	}

	static WD_LightningRules rulesOf(WD_OrgPort port) {
		if (!(port instanceof WD_LightningRules)) {
			throw new WD_Types.AppException('This connection cannot save Lightning rules');
		}
		return (WD_LightningRules) port;
	}

	static String ruleId(WD_DecompPlanner.Plan plan) {
		return plan.isNew() ? plan.ruleOp.resultId : plan.targetId;
	}

	// A compile that returns without error but leaves no compiled condition counts as failed.
	static void confirm(WD_OrgPort port, List<WD_DecompPlanner.Plan> pending) {
		Map<String, WD_DecompPlanner.Plan> byId = new Map<String, WD_DecompPlanner.Plan>();
		for (WD_DecompPlanner.Plan plan : pending) {
			if (plan.compileError == null) {
				byId.put(WD_RecordUtil.id15(ruleId(plan)), plan);
			}
		}
		if (byId.isEmpty()) {
			return;
		}
		Set<String> compiled;
		try {
			compiled = compiledIds(port, byId.values());
		} catch (Exception ex) {
			compiled = new Set<String>();
			String msg = 'Could not read the rule back: ' + WD_RecordUtil.redactTokens(ex.getMessage());
			for (WD_DecompPlanner.Plan plan : byId.values()) {
				plan.compileError = msg;
			}
		}
		for (String recId : byId.keySet()) {
			if (!compiled.contains(recId) && byId.get(recId).compileError == null) {
				byId.get(recId).compileError = 'Salesforce saved no compiled condition for the rule';
			}
		}
	}

	static Set<String> compiledIds(WD_OrgPort port, List<WD_DecompPlanner.Plan> plans) {
		List<String> ids = new List<String>();
		for (WD_DecompPlanner.Plan plan : plans) {
			ids.add(ruleId(plan));
		}
		Set<String> compiled = new Set<String>();
		for (Map<String, Object> row : port.query(
			'SELECT Id, ExecuteOnRuleId FROM ' + WD_DecompGraph.RULE_OBJECT + ' WHERE Id IN ' + WD_RecordUtil.inClause(ids)
		)) {
			if (String.isNotBlank(WD_RecordUtil.strVal(row, 'ExecuteOnRuleId'))) {
				compiled.add(WD_RecordUtil.id15(WD_RecordUtil.strVal(row, 'Id')));
			}
		}
		return compiled;
	}

	static void undo(WD_OrgPort port, WD_DecompPlanner.Plan plan) {
		String reason = 'Condition not compiled: ' + plan.compileError + '.';
		if (plan.isNew()) {
			removeNewRule(port, plan, reason);
			return;
		}
		if (plan.ruleOp == null || !plan.ruleOp.fields.containsKey('ConditionData')) {
			plan.compileError = reason + ' The target rule was not changed.';
			return;
		}
		try {
			port.updateRecord(
				WD_DecompGraph.RULE_OBJECT,
				plan.targetId,
				new Map<String, Object>{ 'ConditionData' => plan.oldCondition }
			);
			plan.compileError = reason + ' The old condition was put back; open the rule on the target and check its condition.';
		} catch (Exception ex) {
			plan.compileError =
				reason + ' Putting the old condition back failed too: ' + WD_RecordUtil.redactTokens(ex.getMessage()) +
				'. Open rule ' + plan.targetId + ' on the target and fix its condition.';
		}
	}

	static void removeNewRule(WD_OrgPort port, WD_DecompPlanner.Plan plan, String reason) {
		String newId = plan.ruleOp.resultId;
		try {
			port.deleteRecord(WD_DecompGraph.RULE_OBJECT, newId);
			plan.compileError = reason + ' The new rule was removed again so it never runs without its condition.';
		} catch (Exception ex) {
			plan.compileError =
				reason + ' Removing the new rule failed too: ' + WD_RecordUtil.redactTokens(ex.getMessage()) +
				'. Delete rule ' + newId + ' on the target, because it runs without its condition.';
		}
		plan.ruleOp.error = plan.compileError;
	}
}
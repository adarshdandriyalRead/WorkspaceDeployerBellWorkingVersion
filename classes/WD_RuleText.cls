/**
 * Wording for Lightning rule counts: what a deploy deletes, what it cannot remove, and what was deleted.
 *
 * @author Adarsh Dandriyal
 * @date 2026-12-16
 * @group P2O Team
 */
public with sharing class WD_RuleText {
	/** @description Row marker set by the compare: how many compiled rules the target has for that field. */
	public static final String RULES_PREFIX = '_rules_';
	static final Map<String, String> RULE_FIELD = new Map<String, String>{
		'ExecuteOnConditionData' => 'ExecuteOnRuleId',
		'ResumeOnConditionData' => 'ResumeOnRuleId',
		'ConditionData' => 'ScenarioRuleId'
	};

	/**
	 * @description Number of rules behind a list of condition keys.
	 * @param keys Keys shaped position|...
	 * @return Distinct rule positions
	 */
	public static Integer ruleCount(List<String> keys) {
		Set<String> positions = new Set<String>();
		for (String key : keys == null ? new List<String>() : keys) {
			positions.add(key.substringBefore('|'));
		}
		return positions.size();
	}

	/**
	 * @description Compare note for a target with more compiled rules than the source, else blank.
	 * @param field ConditionData, ExecuteOnConditionData or ResumeOnConditionData
	 * @param sourceJson Source condition JSON
	 * @param targetRow Target row carrying the compiled rule count
	 * @return Sentence starting with a space, or blank
	 */
	public static String extraRules(String field, String sourceJson, Map<String, Object> targetRow) {
		Object counted = targetRow == null ? null : targetRow.get(RULES_PREFIX + field);
		Integer want = sourceRules(sourceJson);
		if (!(counted instanceof Integer) || want == 0 || (Integer) counted <= want) {
			return '';
		}
		Integer have = (Integer) counted;
		String which = range(want + 1, have);
		String head = ' Target has ' + have + ' compiled rules, source has ' + want + ': ';
		if (field == 'ConditionData' || WD_LightningRuleMinter.stepDeletesOn()) {
			return head + 'deploy deletes ' + which + ' on the target.';
		}
		return head + 'deleting extra step rules is switched off, so delete ' + which + ' in the target rule editor before you deploy.';
	}

	/**
	 * @description Compare note for a source with no conditions where the target still has a compiled rule.
	 * @param field ConditionData, ExecuteOnConditionData or ResumeOnConditionData
	 * @param targetRow Target row
	 * @return Note text
	 */
	public static String noSourceRule(String field, Map<String, Object> targetRow) {
		String text = field + ' JSON differs';
		String ruleField = RULE_FIELD.get(field);
		String pointer = ruleField == null ? '' : WD_RecordUtil.strVal(targetRow, ruleField);
		if (String.isBlank(pointer)) {
			return text;
		}
		return text + '. The source has no conditions, but the target has a compiled Lightning rule (' + ruleField + ' ' + pointer +
			'). Deploy does not delete it; clear it in the target rule editor if it should go.';
	}

	/**
	 * @description Error when a step or decomposition sync would have to delete rules and that is switched off.
	 * @param have Target rule count
	 * @param keep Source rule count
	 * @param resumeOn True for the step Resume On rules
	 * @return Message
	 */
	public static String deleteOff(Integer have, Integer keep, Boolean resumeOn) {
		return 'Lightning rules: target has ' + have + ' rules, source has ' + keep + '. Deleting extra step rules is switched off ' +
			'(Delete Extra Step Rules on the Default WD Rule Api record), so no rule was changed. Delete ' + range(keep + 1, have) +
			' on the target ' + (resumeOn == true ? 'Resume On' : 'Execution') + ' Rules tab, then deploy again';
	}

	/**
	 * @description One deleted rule, readable enough to recreate it by hand.
	 * @param rule Compiled rule from getRuleset
	 * @param position Rule position, from 1
	 * @return Rule number, logic and conditions
	 */
	public static String describe(Map<String, Object> rule, Integer position) {
		List<String> conds = new List<String>();
		Object raw = rule.get('conditions');
		for (Object one : raw instanceof List<Object> ? (List<Object>) raw : new List<Object>()) {
			if (one instanceof Map<String, Object>) {
				Map<String, Object> c = (Map<String, Object>) one;
				conds.add(c.get('resource') + ' ' + c.get('operator') + ' ' + c.get('value'));
			}
		}
		Object expression = rule.get('expression');
		String logic = expression == null ? '' : ' [' + expression + ']';
		return ('Rule ' + position + logic + ': ' + (conds.isEmpty() ? 'no conditions' : String.join(conds, ', '))).left(500);
	}

	static Integer sourceRules(String sourceJson) {
		try {
			return WD_LightningRuleMinter.rulesOf(sourceJson).size();
		} catch (Exception ex) {
			return 0;
		}
	}

	static String range(Integer fromRule, Integer toRule) {
		return fromRule == toRule ? 'rule ' + fromRule : 'rules ' + fromRule + ' to ' + toRule;
	}
}

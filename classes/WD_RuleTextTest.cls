/**
 * Tests for the Lightning rule count wording in WD_RuleText.
 *
 * @author Adarsh Dandriyal
 * @date 2026-12-16
 * @group P2O Team
 */
@IsTest
private class WD_RuleTextTest {
	static final String ONE_RULE =
		'{"Rules":[{"SequenceNumber":"1","Criteria":[{"ConditionLogic":"1","Conditions":[' +
		'{"variableName":"STITags_X","operator":"Equals","value":"true","sequenceNumber":"1"}]}]}]}';

	static Map<String, Object> counted(String field, Integer rules) {
		return new Map<String, Object>{ WD_RuleText.RULES_PREFIX + field => rules };
	}

	@IsTest
	static void countsRulesFromKeys() {
		System.runAs(new User(Id = UserInfo.getUserId())) {
			System.assertEquals(2, WD_RuleText.ruleCount(new List<String>{ '1|a|equals|x', '1|logic|1', '2|b|equals|y' }));
			System.assertEquals(0, WD_RuleText.ruleCount(null));
		}
	}

	@IsTest
	static void extraRulesNamesWhatDeployDeletes() {
		System.runAs(new User(Id = UserInfo.getUserId())) {
			WD_LightningRuleMinter.settings = new WD_Rule_Api__mdt();
			String scenario = WD_RuleText.extraRules('ConditionData', ONE_RULE, counted('ConditionData', 2));
			String scenarioThree = WD_RuleText.extraRules('ConditionData', ONE_RULE, counted('ConditionData', 3));
			String stepOff = WD_RuleText.extraRules('ExecuteOnConditionData', ONE_RULE, counted('ExecuteOnConditionData', 2));
			WD_LightningRuleMinter.settings = new WD_Rule_Api__mdt(Delete_Extra_Step_Rules__c = true);
			String stepOn = WD_RuleText.extraRules('ResumeOnConditionData', ONE_RULE, counted('ResumeOnConditionData', 2));

			System.assertEquals(' Target has 2 compiled rules, source has 1: deploy deletes rule 2 on the target.', scenario);
			System.assert(scenarioThree.contains('deploy deletes rules 2 to 3'), scenarioThree);
			System.assert(stepOff.contains('switched off, so delete rule 2 in the target rule editor'), stepOff);
			System.assert(stepOn.contains('deploy deletes rule 2'), stepOn);
			System.assertEquals('', WD_RuleText.extraRules('ConditionData', ONE_RULE, counted('ConditionData', 1)));
			System.assertEquals('', WD_RuleText.extraRules('ConditionData', ONE_RULE, null));
			System.assertEquals('', WD_RuleText.extraRules('ConditionData', 'not json', counted('ConditionData', 2)));
		}
	}

	@IsTest
	static void noSourceRuleWarnsOnlyWhenTheTargetHasARule() {
		System.runAs(new User(Id = UserInfo.getUserId())) {
			String bound = WD_RuleText.noSourceRule('ExecuteOnConditionData', new Map<String, Object>{ 'ExecuteOnRuleId' => '9QwAu0000000001AAA' });
			System.assert(bound.startsWith('ExecuteOnConditionData JSON differs. The source has no conditions'), bound);
			System.assert(bound.contains('ExecuteOnRuleId 9QwAu0000000001AAA'), bound);
			System.assertEquals('ConditionData JSON differs', WD_RuleText.noSourceRule('ConditionData', new Map<String, Object>()));
			System.assertEquals('Other JSON differs', WD_RuleText.noSourceRule('Other', null));
		}
	}

	@IsTest
	static void deleteOffAndDescribeAreReadable() {
		System.runAs(new User(Id = UserInfo.getUserId())) {
			System.assert(WD_RuleText.deleteOff(3, 1, false).contains('Delete rules 2 to 3 on the target Execution Rules tab'));
			System.assert(WD_RuleText.deleteOff(2, 1, true).contains('Delete rule 2 on the target Resume On Rules tab'));
			Map<String, Object> rule = new Map<String, Object>{
				'expression' => '1 AND 2',
				'conditions' => new List<Object>{
					new Map<String, Object>{ 'resource' => 'STITags.A', 'operator' => 'equals', 'value' => 'x' },
					'not a condition'
				}
			};
			System.assertEquals('Rule 2 [1 AND 2]: STITags.A equals x', WD_RuleText.describe(rule, 2));
			System.assertEquals('Rule 3: no conditions', WD_RuleText.describe(new Map<String, Object>(), 3));
		}
	}
}

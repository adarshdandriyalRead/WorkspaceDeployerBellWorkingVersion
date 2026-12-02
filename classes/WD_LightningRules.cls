/**
 * Ports that can save Execution / Resume On / scenario rules the way the Lightning Execution Rules tab does.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-07
 * @group P2O Team
 */
public interface WD_LightningRules {
	/**
	 * @description Mints the scenario Ruleset from ConditionData.
	 * @param scenarioId Target ProductFulfillmentScenario Id
	 * @param conditionJson ConditionData to compile
	 * @return New Ruleset Id
	 */
	String mintScenarioRule(String scenarioId, String conditionJson);

	/**
	 * @description Re-saves the scenario's existing rules so they match ConditionData.
	 * @param scenarioId Target ProductFulfillmentScenario Id
	 * @param conditionJson ConditionData the rules must match
	 * @return already-matches, created-rule Id, or rebuilt-rule counts
	 */
	String syncScenarioRule(String scenarioId, String conditionJson);

	/**
	 * @description Compiled rule keys per scenario or step, or null when rules cannot be read.
	 * @param recordIds Target ProductFulfillmentScenario or FulfillmentStepDefinition Ids
	 * @param resumeOn True for the step Resume On rules
	 * @return Record Id to condition keys
	 */
	Map<String, List<String>> lightningRuleKeys(List<String> recordIds, Boolean resumeOn);

	/**
	 * @description Makes the step's Execution or Resume On rules match its condition JSON.
	 * @param stepId Target FulfillmentStepDefinition Id
	 * @param conditionJson ExecuteOnConditionData or ResumeOnConditionData
	 * @param resumeOn True for Resume On
	 * @return already-matches, created-rule Id, or rebuilt-rule counts
	 */
	String syncStepRule(String stepId, String conditionJson, Boolean resumeOn);
}
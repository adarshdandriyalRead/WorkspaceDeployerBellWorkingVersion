/**
 * Makes the compiled Lightning rules of one scenario, step or decomposition rule match its condition JSON.
 *
 * @author Adarsh Dandriyal
 * @date 2026-12-16
 * @group P2O Team
 * @description Rules the target has beyond the source's count are deleted first, highest number first, through the
 * condition editor's deleteRule. The first rule is never deleted, so the Ruleset and every pointer to it stay. The
 * Ruleset is read back before anything else changes: a different Ruleset Id or rule count stops the sync. Differing
 * rules are then re-saved with editRule and missing ones appended with createRules into the same Ruleset.
 */
public with sharing class WD_RuleSync {
	static Set<String> written = new Set<String>();

	/** @description The record whose rules are synced and the org it lives on. */
	public class Target {
		/** @description Target My Domain URL. */
		public String instanceUrl;
		/** @description Target access token. */
		public String accessToken;
		/** @description Scenario, step or decomposition rule Id. */
		public String recordId;
		/** @description True for the step Resume On rules. */
		public Boolean resumeOn = false;
		/** @description True when rules beyond the source's count may be deleted. */
		public Boolean allowDelete = false;
	}

	final Target target;
	String rulesetId;
	Integer edited = 0;
	Integer added = 0;
	final List<String> deleted = new List<String>();

	/**
	 * @description Sync for one record.
	 * @param target Record and org
	 */
	public WD_RuleSync(Target target) {
		this.target = target;
	}

	/**
	 * @description Records that a rule write for the record is about to be sent.
	 * @param recordId Scenario, step or decomposition rule Id
	 * @return True when it is the record's first rule write in this transaction
	 */
	public static Boolean begin(String recordId) {
		Boolean first = !written.contains(recordId);
		written.add(recordId);
		return first;
	}

	/**
	 * @description Forgets the write begin recorded when the editor refused it and it was the record's first.
	 * @param recordId Scenario, step or decomposition rule Id
	 * @param first What begin returned
	 */
	public static void refused(String recordId, Boolean first) {
		if (first) {
			written.remove(recordId);
		}
	}

	/**
	 * @description True when a rule write for the record was sent in this transaction, even one whose reply was lost.
	 * @param recordId Scenario, step or decomposition rule Id
	 * @return Whether the compiled rules may have changed
	 */
	public static Boolean wrote(String recordId) {
		return String.isNotBlank(recordId) && written.contains(recordId);
	}

	/**
	 * @description Makes the record's compiled rules match the condition JSON.
	 * @param conditionJson ConditionData, ExecuteOnConditionData or ResumeOnConditionData
	 * @return already-matches, created-rule Id, or rebuilt-rule with the edited / added / deleted counts
	 */
	public String run(String conditionJson) {
		List<Map<String, Object>> want = WD_LightningRuleMinter.rulesOf(conditionJson);
		if (want.isEmpty()) {
			throw new WD_Types.AppException('Lightning editRule: ConditionData has no Rules');
		}
		Map<String, Object> existing = read();
		if (existing.get('RulesetExists') != 'true') {
			return 'created-rule ' +
				WD_LightningRuleMinter.createRules(target.instanceUrl, target.accessToken, target.recordId, conditionJson, target.resumeOn);
		}
		rulesetId = (String) existing.get('RulesetId');
		List<Map<String, Object>> have = WD_LightningRuleMinter.compiledRules(existing);
		if (have.size() > want.size()) {
			have = deleteExtras(have, want.size());
		}
		for (Integer i = 0; i < want.size(); i++) {
			saveRule(want, have, i);
		}
		return outcome();
	}

	String outcome() {
		if (edited + added + deleted.size() == 0) {
			return 'already-matches';
		}
		String text = 'rebuilt-rule ' + edited + ' edited, ' + added + ' added';
		return deleted.isEmpty() ? text : text + ', ' + deleted.size() + ' deleted (' + String.join(deleted, '; ') + ')';
	}

	List<Map<String, Object>> deleteExtras(List<Map<String, Object>> have, Integer keep) {
		if (!target.allowDelete) {
			throw new WD_Types.AppException(WD_RuleText.deleteOff(have.size(), keep, target.resumeOn));
		}
		for (Integer i = have.size() - 1; i >= Math.max(keep, 1); i--) {
			write(
				'deleteRule',
				new Map<String, Object>{
					'ruleApiName' => have[i].get('ruleAPIName'),
					'recordId' => target.recordId,
					'isResumeOnRule' => target.resumeOn
				},
				'rule ' + (i + 1) + ' of ' + have.size()
			);
			deleted.add(WD_RuleText.describe(have[i], i + 1));
		}
		Map<String, Object> after = read();
		assertSameRuleset(after, 'deleteRule');
		List<Map<String, Object>> left = WD_LightningRuleMinter.compiledRules(after);
		if (left.size() != keep) {
			throw new WD_Types.AppException(
				'Lightning deleteRule: the target still has ' + left.size() + ' rules, expected ' + keep +
				'. Stopped before editing; open the record on the target and check its rules'
			);
		}
		return left;
	}

	void saveRule(List<Map<String, Object>> want, List<Map<String, Object>> have, Integer i) {
		String ruleJson = JSON.serialize(want[i]);
		String label = 'rule ' + (i + 1) + ' of ' + want.size();
		if (i >= have.size()) {
			Map<String, Object> result = write(
				'createRules',
				new Map<String, Object>{ 'ruleJsonString' => ruleJson, 'recordId' => target.recordId, 'isResumeOnRule' => target.resumeOn },
				label
			);
			String minted = (String) result.get('RulesetId');
			if (String.isNotBlank(minted) && WD_RecordUtil.id15(minted) != WD_RecordUtil.id15(rulesetId)) {
				throw new WD_Types.AppException('Lightning createRules ' + label + ' went to Ruleset ' + minted + ', expected ' + rulesetId);
			}
			added++;
			return;
		}
		if (WD_LightningRuleMinter.desiredRuleKeys(want[i], i + 1) == WD_LightningRuleMinter.compiledRuleKeys(have[i], i + 1)) {
			return;
		}
		write(
			'editRule',
			new Map<String, Object>{
				'ruleApiName' => have[i].get('ruleAPIName'),
				'recordId' => target.recordId,
				'updatedRuleJsonString' => ruleJson,
				'isResumeOnRule' => target.resumeOn
			},
			label
		);
		edited++;
	}

	Map<String, Object> read() {
		return WD_LightningRuleMinter.call(
			target,
			'getRuleset',
			new Map<String, Object>{ 'recordId' => target.recordId, 'isResumeOnRule' => target.resumeOn }
		);
	}

	Map<String, Object> write(String action, Map<String, Object> params, String label) {
		Boolean first = begin(target.recordId);
		Map<String, Object> result = WD_LightningRuleMinter.call(target, action, params);
		if (result.containsKey('Exception')) {
			refused(target.recordId, first);
			throw new WD_Types.AppException('Lightning ' + action + ' ' + label + ': ' + String.valueOf(result.get('Exception')));
		}
		return result;
	}

	void assertSameRuleset(Map<String, Object> after, String stage) {
		String now = after.get('RulesetExists') == 'true' ? (String) after.get('RulesetId') : null;
		if (WD_RecordUtil.id15(now) != WD_RecordUtil.id15(rulesetId)) {
			throw new WD_Types.AppException(
				'Lightning ' + stage + ': the record now points at Ruleset ' + (now == null ? 'none' : now) + ' instead of ' + rulesetId +
				'. Stopped before any further rule change. Live fulfillment steps that pointed at ' + rulesetId + ' need checking'
			);
		}
	}
}

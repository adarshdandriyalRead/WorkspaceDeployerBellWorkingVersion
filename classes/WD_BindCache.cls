/**
 * Unused DFO_*_RS inventory and ConditionData bind for remote orgs.
 * Bind-only writes JSON onto the existing ProductFulfillmentScenario.
 * Never inserts extra scenarios, never parks Global_Key, never copies source ScenarioRuleId.
 * @author Adarsh Dandriyal
 * @date 2026-09-24
 */
public with sharing class WD_BindCache {
	static List<String> unusedIds;
	static Map<String, String> nameById;
	static Set<String> stepOwned;
	public static String remintedScenarioId;
	/** @description True when the last mintCondition used Lightning createRules (it already stamps apiName). */
	public static Boolean lightningMinted = false;
	/** @description The host org's Lightning rule has to be saved by the next deploy batch, before any write. */
	public static final String LIGHTNING_PENDING = 'lightning-pending';

	/**
	 * @description True when the port saves Lightning rules on the app's own org. Those calls cannot follow a write
	 * in the same job, so the deploy leaves them for the next batch.
	 * @param port Target port
	 * @return Whether its rules are deferred
	 */
	public static Boolean deferredRules(WD_OrgPort port) {
		return port != null && port.isHost() && port instanceof WD_LightningRules;
	}
	/**
	 * @description Session hand-off (up to 4) + getRuleset + two createRules or editRule, a deleteRule and the read-back
	 * after it, and putting the old ConditionData back when the rule step fails.
	 */
	@TestVisible
	static Integer mintCalloutReserve = 11;

	/**
	 * @description Updates ConditionData on existing target rows only, then syncs each row's Lightning rule.
	 * @param source Source org (ConditionData)
	 * @param target Remote target
	 * @param items Bind-only diff rows
	 * @return Update error or null
	 */
	public static String bindRemote(WD_OrgPort source, WD_RemoteOrgPort target, List<WD_Diff_Item__c> items) {
		if (items == null || items.isEmpty()) {
			return null;
		}
		List<String> sourceIds = new List<String>();
		List<String> targetIds = new List<String>();
		for (WD_Diff_Item__c item : items) {
			if (String.isNotBlank(item.Source_Id__c)) {
				sourceIds.add(item.Source_Id__c);
			}
			if (String.isNotBlank(item.Target_Id__c)) {
				targetIds.add(item.Target_Id__c);
			}
		}
		Map<String, Map<String, Object>> bySource = sourceIds.isEmpty()
			? new Map<String, Map<String, Object>>()
			: rowsById(
				  source,
				  'SELECT Id, ConditionData FROM ProductFulfillmentScenario WHERE Id IN ' +
				  WD_RecordUtil.inClause(sourceIds)
			  );
		Map<String, Map<String, Object>> byTarget = targetIds.isEmpty()
			? new Map<String, Map<String, Object>>()
			: rowsById(
				  target,
				  'SELECT Id, ScenarioRuleId, ConditionData FROM ProductFulfillmentScenario WHERE Id IN ' +
				  WD_RecordUtil.inClause(targetIds)
			  );
		List<Map<String, Object>> updates = new List<Map<String, Object>>();
		Map<Id, String> writeByItem = new Map<Id, String>();
		Map<Id, String> jsonByItem = new Map<Id, String>();
		Map<String, String> apiByRuleset = rulesetNames(target, byTarget.values());
		for (WD_Diff_Item__c item : items) {
			String json = WD_RecordUtil.strVal(bySource.get(item.Source_Id__c), 'ConditionData');
			String stripped = WD_RecordUtil.stripDfoApiNames(json);
			String rulesetId = WD_RecordUtil.strVal(byTarget.get(item.Target_Id__c), 'ScenarioRuleId');
			if (WD_BreCompiler.desiredKeys(stripped).isEmpty()) {
				item.Deploy_Status__c = 'Skipped';
				item.Deploy_Message__c = 'Lightning rule skip-empty';
				continue;
			}
			if (byTarget.get(item.Target_Id__c) == null) {
				item.Deploy_Status__c = 'Error';
				item.Deploy_Message__c = 'Lightning rule need-scenario';
				continue;
			}
			writeByItem.put(item.Id, item.Target_Id__c);
			jsonByItem.put(item.Id, stripped);
			String body = withApiNames(stripped, apiByRuleset.get(WD_RecordUtil.id15(rulesetId)));
			updates.add(new Map<String, Object>{ 'Id' => item.Target_Id__c, 'ConditionData' => body });
		}
		// Synchronous on purpose: a Bulk job can outlast the poll and still land, leaving new JSON on old rules.
		List<Map<String, Object>> saved;
		try {
			saved = target.saveMany('ProductFulfillmentScenario', updates, false);
		} catch (Exception ex) {
			failOpen(items, writeByItem, 'compile-error: ' + ex.getMessage());
			return ex.getMessage();
		}
		failRefused(items, writeByItem, refusedById(updates, saved));
		Map<String, String> pointers = pointersOf(target, writeByItem.values());
		Integer minted = 0;
		for (WD_Diff_Item__c item : items) {
			if (String.isNotBlank(item.Deploy_Status__c)) {
				continue;
			}
			String writeId = writeByItem.get(item.Id);
			Boolean bound = String.isNotBlank(pointers.get(writeId));
			// LimitException cannot be caught, so leave the row blank for the next Queueable batch.
			if (Limits.getLimitCallouts() - Limits.getCallouts() < mintCalloutReserve) {
				if (minted > 0) {
					item.Deploy_Message__c = 'Lightning rule queued for next batch';
				} else {
					item.Deploy_Status__c = 'Error';
					item.Deploy_Message__c = 'Lightning rule compile-error: callout limit reached before ' +
						(bound ? 'editRule' : 'createRules');
				}
				continue;
			}
			minted++;
			try {
				// A ConditionData write never recompiles an existing Ruleset, so bound rows are re-saved too.
				String outcome = bound
					? target.syncScenarioRule(writeId, jsonByItem.get(item.Id))
					: 'created-rule ' + target.mintScenarioRule(writeId, jsonByItem.get(item.Id));
				item.Deploy_Status__c = 'Updated';
				item.Deploy_Message__c = 'Lightning rule ' + outcome;
			} catch (Exception ex) {
				Map<String, Object> old = new Map<String, Object>{
					'ConditionData' => byTarget.get(item.Target_Id__c).get('ConditionData')
				};
				item.Deploy_Status__c = 'Error';
				item.Deploy_Message__c = 'Lightning rule compile-error: ' + ex.getMessage() +
					WD_RuleRestore.afterFailure(target, WD_RuleRestore.kept('ProductFulfillmentScenario', writeId, old));
			}
		}
		return null;
	}

	static Map<String, Map<String, Object>> rowsById(WD_OrgPort port, String soql) {
		Map<String, Map<String, Object>> out = new Map<String, Map<String, Object>>();
		if (port == null || String.isBlank(soql) || soql.contains(' IN ()')) {
			return out;
		}
		for (Map<String, Object> row : port.query(soql)) {
			String recId = WD_RecordUtil.strVal(row, 'Id');
			if (String.isNotBlank(recId)) {
				out.put(recId, row);
			}
		}
		return out;
	}

	static Map<String, String> rulesetNames(WD_OrgPort port, List<Map<String, Object>> scenarios) {
		Map<String, String> out = new Map<String, String>();
		List<String> ids = new List<String>();
		for (Map<String, Object> row : scenarios) {
			String rid = WD_RecordUtil.strVal(row, 'ScenarioRuleId');
			if (String.isNotBlank(rid)) {
				ids.add(rid);
			}
		}
		for (List<String> part : WD_RecordUtil.chunkIds(ids)) {
			for (Map<String, Object> row : port.query('SELECT Id, Name FROM Ruleset WHERE Id IN ' + WD_RecordUtil.inClause(part))) {
				out.put(WD_RecordUtil.id15(WD_RecordUtil.strVal(row, 'Id')), WD_RecordUtil.strVal(row, 'Name'));
			}
		}
		return out;
	}

	/**
	 * @description Stamps the target Ruleset apiName and its Rule_N names onto stripped ConditionData.
	 * @param stripped ConditionData without source apiNames
	 * @param rulesetApi Target Ruleset Name, or blank to leave the JSON as is
	 * @return ConditionData naming the target Ruleset
	 */
	@TestVisible
	static String withApiNames(String stripped, String rulesetApi) {
		if (String.isBlank(rulesetApi) || String.isBlank(stripped)) {
			return stripped;
		}
		Object parsed;
		try {
			parsed = JSON.deserializeUntyped(stripped);
		} catch (Exception ex) {
			return stripped;
		}
		if (!(parsed instanceof Map<String, Object>)) {
			return stripped;
		}
		Map<String, Object> cond = (Map<String, Object>) parsed;
		cond.put('apiName', rulesetApi);
		Object rules = cond.get('Rules');
		if (rules instanceof List<Object>) {
			for (Object rule : (List<Object>) rules) {
				if (rule instanceof Map<String, Object>) {
					Map<String, Object> row = (Map<String, Object>) rule;
					row.put('apiName', rulesetApi + '_Rule_' + String.valueOf(row.get('SequenceNumber')));
				}
			}
		}
		return JSON.serialize(cond);
	}

	static Map<String, String> pointersOf(WD_OrgPort port, List<String> ids) {
		Map<String, String> out = new Map<String, String>();
		List<String> clean = new List<String>();
		if (ids != null) {
			for (String recId : ids) {
				if (String.isNotBlank(recId)) {
					clean.add(recId);
				}
			}
		}
		if (clean.isEmpty()) {
			return out;
		}
		for (List<String> part : WD_RecordUtil.chunkIds(clean)) {
			for (Map<String, Object> row : port.query(
				'SELECT Id, ScenarioRuleId FROM ProductFulfillmentScenario WHERE Id IN ' +
				WD_RecordUtil.inClause(part)
			)) {
				out.put(WD_RecordUtil.strVal(row, 'Id'), WD_RecordUtil.strVal(row, 'ScenarioRuleId'));
			}
		}
		return out;
	}

	static Map<String, String> refusedById(List<Map<String, Object>> updates, List<Map<String, Object>> saved) {
		Map<String, String> refused = new Map<String, String>();
		for (Integer i = 0; i < updates.size(); i++) {
			Map<String, Object> result = i < saved.size() ? saved[i] : null;
			if (result == null || result.get('success') != true) {
				String why = result == null ? 'no result returned' : String.valueOf(result.get('message'));
				refused.put(String.valueOf(updates[i].get('Id')), why);
			}
		}
		return refused;
	}

	static void failRefused(List<WD_Diff_Item__c> items, Map<Id, String> pending, Map<String, String> refused) {
		for (WD_Diff_Item__c item : items) {
			String why = refused.get(pending.get(item.Id));
			if (why != null && String.isBlank(item.Deploy_Status__c)) {
				item.Deploy_Status__c = 'Error';
				item.Deploy_Message__c = 'Lightning rule compile-error: update ProductFulfillmentScenario: ' + why;
			}
		}
	}

	static void failOpen(List<WD_Diff_Item__c> items, Map<Id, String> pending, String message) {
		for (WD_Diff_Item__c item : items) {
			if (pending.containsKey(item.Id) && String.isBlank(item.Deploy_Status__c)) {
				item.Deploy_Status__c = 'Error';
				item.Deploy_Message__c = 'Lightning rule ' + message;
			}
		}
	}

	public static String mintCondition(WD_OrgPort port, String scenarioId, String conditionJson) {
		return mintCondition(port, scenarioId, conditionJson, null);
	}

	public static String mintCondition(WD_OrgPort port, String scenarioId, String conditionJson, String identityKey) {
		remintedScenarioId = null;
		lightningMinted = false;
		// identityKey is the target Global_Key only; never a source ScenarioRuleId.
		String stripped = WD_RecordUtil.stripDfoApiNames(conditionJson);
		String rid = pointerOf(port, scenarioId);
		if (String.isNotBlank(rid)) {
			return rid;
		}
		try {
			port.updateRecord(
				'ProductFulfillmentScenario',
				scenarioId,
				new Map<String, Object>{ 'ConditionData' => stripped }
			);
		} catch (Exception ex) {
			return 'compile-error: ' + ex.getMessage();
		}
		rid = pointerOf(port, scenarioId);
		if (String.isBlank(rid) && deferredRules(port)) {
			return LIGHTNING_PENDING;
		}
		if (String.isNotBlank(rid) || !(port instanceof WD_RemoteOrgPort)) {
			return rid;
		}
		try {
			rid = ((WD_RemoteOrgPort) port).mintScenarioRule(scenarioId, stripped);
			lightningMinted = true;
			return rid;
		} catch (Exception ex) {
			return 'compile-error: ' + ex.getMessage();
		}
	}

	static String pointerOf(WD_OrgPort port, String recId) {
		List<Map<String, Object>> rows = port.query(
			'SELECT ScenarioRuleId FROM ProductFulfillmentScenario WHERE Id = ' +
			WD_RecordUtil.soqlQuote(recId) +
			' LIMIT 1'
		);
		if (rows.isEmpty()) {
			return null;
		}
		String rid = WD_RecordUtil.strVal(rows[0], 'ScenarioRuleId');
		return String.isBlank(rid) ? null : rid;
	}

	public static String takeUnused(WD_OrgPort port) {
		load(port);
		if (unusedIds == null || unusedIds.isEmpty()) {
			return null;
		}
		return unusedIds.remove(0);
	}

	public static Boolean stepOwns(WD_OrgPort port, String rid) {
		load(port);
		return String.isNotBlank(rid) &&
			stepOwned != null &&
			(stepOwned.contains(rid) || stepOwned.contains(WD_RecordUtil.id15(rid)));
	}

	public static String apiName(WD_OrgPort port, String rid) {
		load(port);
		if (nameById != null && nameById.containsKey(rid)) {
			return nameById.get(rid);
		}
		if (String.isBlank(rid) || port == null) {
			return '';
		}
		List<Map<String, Object>> named = port.query(
			'SELECT Name FROM Ruleset WHERE Id = ' + WD_RecordUtil.soqlQuote(rid) + ' LIMIT 1'
		);
		return named.isEmpty() ? '' : WD_RecordUtil.strVal(named[0], 'Name');
	}

	static void load(WD_OrgPort port) {
		if (unusedIds != null || port == null) {
			return;
		}
		unusedIds = new List<String>();
		nameById = new Map<String, String>();
		stepOwned = new Set<String>();
		List<Map<String, Object>> shells;
		try {
			shells = port.query('SELECT Id, Name FROM Ruleset WHERE Name LIKE \'DFO_%_RS\' ORDER BY Name LIMIT 200');
		} catch (Exception ex) {
			return;
		}
		List<String> ids = new List<String>();
		for (Map<String, Object> row : shells) {
			String recId = WD_RecordUtil.strVal(row, 'Id');
			String api = WD_RecordUtil.strVal(row, 'Name');
			if (String.isBlank(recId) || skip(api)) {
				continue;
			}
			nameById.put(recId, api);
			ids.add(recId);
		}
		Set<String> used = new Set<String>();
		for (List<String> part : WD_RecordUtil.chunkIds(ids)) {
			markUsed(port, part, used);
		}
		for (String recId : ids) {
			if (!used.contains(recId) && !used.contains(WD_RecordUtil.id15(recId))) {
				unusedIds.add(recId);
			}
		}
	}

	static Boolean skip(String api) {
		return String.isNotBlank(api) && (api.contains('DFO_0qD') || api.endsWith('_ROR'));
	}

	static void markUsed(WD_OrgPort port, List<String> part, Set<String> used) {
		String inn = WD_RecordUtil.inClause(part);
		for (Map<String, Object> row : port.query(
			'SELECT ScenarioRuleId FROM ProductFulfillmentScenario WHERE ScenarioRuleId IN ' + inn
		)) {
			used.add(WD_RecordUtil.strVal(row, 'ScenarioRuleId'));
		}
		for (Map<String, Object> step : port.query(
			'SELECT ExecuteOnRuleId, ResumeOnRuleId FROM FulfillmentStepDefinition WHERE ExecuteOnRuleId IN ' +
			inn +
			' OR ResumeOnRuleId IN ' +
			inn
		)) {
			rememberStep(used, WD_RecordUtil.strVal(step, 'ExecuteOnRuleId'));
			rememberStep(used, WD_RecordUtil.strVal(step, 'ResumeOnRuleId'));
		}
	}

	static void rememberStep(Set<String> used, String recId) {
		if (String.isBlank(recId)) {
			return;
		}
		used.add(recId);
		stepOwned.add(recId);
		stepOwned.add(WD_RecordUtil.id15(recId));
	}
}
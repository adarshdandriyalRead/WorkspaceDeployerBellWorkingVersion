/**
 * Compiles ProductFulfillmentScenario.ConditionData into Lightning Ruleset records.
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 */
public without sharing class WD_BreCompiler {
	static final Set<String> ENGINE_VARS = new Set<String>{
		'isExecuteStep', 'contextNodeId', 'varMatchedId2Output', 'matchingRecordIdList', 'varCriterian_1Output'
	};
	/** @description The rule library wins over the stored VersionDetail, so a library repoint reaches the next compile. */
	static final List<String> LIBRARY_CONTEXT_FIELDS = new List<String>{
		'RuleLibraryVersionSnapshot.RuleLibraryVersion.RuleLibrary.ContextDefinitionName',
		'RuleLibraryVersionSnapshot.RuleLibraryVersion.ContextDefinitionName',
		'RuleLibraryVersionSnapshot.ContextDefinitionName'
	};
	/** @description Worst-case Lightning session hand-off before the first getRuleset. */
	static final Integer LIGHTNING_SESSION_CALLOUTS = 8;
	static Map<String, Id> logicByRuleset = new Map<String, Id>();
	static Set<Id> claimedShells = new Set<Id>();
	static Set<Id> usedRulesets;
	static List<Id> unusedQueue;
	static Boolean logicIndexed = false;
	@TestVisible
	static BreStore store = new DbStore();
	@TestVisible
	static Boolean mockHostBre;

	/**
	 * @description Reads and writes of this org's Lightning rule records for the host compile path.
	 */
	public interface BreStore {
		/**
		 * @description Runs SOQL on this org.
		 * @param soql Query text
		 * @return Flattened rows
		 */
		List<Map<String, Object>> query(String soql);
		/**
		 * @description Inserts one record.
		 * @param objectApi sObject API name
		 * @param fields Field values
		 * @return New Id
		 */
		Id insertRow(String objectApi, Map<String, Object> fields);
		/**
		 * @description Updates one record.
		 * @param objectApi sObject API name
		 * @param recordId Record Id
		 * @param fields Field values
		 */
		void updateRow(String objectApi, Id recordId, Map<String, Object> fields);
		/**
		 * @description Deletes one record.
		 * @param recordId Record Id
		 */
		void deleteRow(Id recordId);
	}

	@TestVisible
	class DbStore implements BreStore {
		public List<Map<String, Object>> query(String soql) {
			List<Map<String, Object>> rows = new List<Map<String, Object>>();
			for (SObject sob : Database.query(soql)) {
				rows.add(WD_RecordUtil.flattenSObject(sob));
			}
			return rows;
		}

		public Id insertRow(String objectApi, Map<String, Object> fields) {
			SObject sob = newSObject(objectApi);
			for (String field : fields.keySet()) {
				sob.put(field, fields.get(field));
			}
			insert sob;
			return sob.Id;
		}

		public void updateRow(String objectApi, Id recordId, Map<String, Object> fields) {
			SObject sob = newSObject(objectApi);
			sob.put('Id', recordId);
			for (String field : fields.keySet()) {
				sob.put(field, fields.get(field));
			}
			update sob;
		}

		public void deleteRow(Id recordId) {
			Database.delete(recordId);
		}
	}

	public static Boolean hostHasBre() {
		if (mockHostBre != null) {
			return mockHostBre;
		}
		return Schema.getGlobalDescribe().containsKey('RulesetVersion');
	}
	public static void markStaleRules(WD_OrgPort port, List<Map<String, Object>> scenarios) {
		if (port == null || scenarios == null || scenarios.isEmpty()) {
			return;
		}
		Boolean hostBre = port.isHost() && hostHasBre();
		Set<Id> ruleIds = new Set<Id>();
		for (Map<String, Object> row : scenarios) {
			if (desiredKeys(WD_RecordUtil.strVal(row, 'ConditionData')).isEmpty()) {
				continue;
			}
			String rid = WD_RecordUtil.strVal(row, 'ScenarioRuleId');
			if (String.isBlank(rid)) {
				row.put('_breMismatch', true);
				continue;
			}
			if (hostBre) {
				ruleIds.add((Id) rid);
			}
		}
		if (!hostBre || ruleIds.isEmpty()) {
			return;
		}
		Map<Id, String> detailByRuleset = versionDetailByRuleset(ruleIds);
		for (Map<String, Object> row : scenarios) {
			String rid = WD_RecordUtil.strVal(row, 'ScenarioRuleId');
			if (String.isBlank(rid)) {
				continue;
			}
			List<String> want = desiredSignature(WD_RecordUtil.strVal(row, 'ConditionData'));
			List<String> have = compiledSignature(detailByRuleset.get((Id) rid));
			if (!want.isEmpty() && want != have) {
				row.put('_breMismatch', true);
			}
		}
	}

	public static String syncScenario(WD_OrgPort targetPort, String scenarioId, String conditionJson) {
		return syncScenario(targetPort, scenarioId, conditionJson, null);
	}

	public static String syncScenario(WD_OrgPort targetPort, String scenarioId, String conditionJson, String identityKey) {
		if (targetPort == null) {
			return 'skip-compile';
		}
		if (String.isBlank(scenarioId)) {
			return 'need-scenario';
		}
		List<Desired> want = parseDesired(conditionJson);
		if (want.isEmpty()) {
			return 'skip-empty';
		}
		if (!targetPort.isHost() || !hostHasBre()) {
			return bindLocalRuleset(targetPort, scenarioId, conditionJson, identityKey);
		}
		List<Map<String, Object>> rows = store.query(
			'SELECT Id, ScenarioRuleId FROM ProductFulfillmentScenario WHERE Id = \'' +
			String.escapeSingleQuotes(scenarioId) +
			'\' LIMIT 1'
		);
		if (rows.isEmpty()) {
			return 'need-scenario';
		}
		Id rulesetId = idVal(rows[0], 'ScenarioRuleId');
		List<String> wantKeys = desiredSignature(conditionJson);
		String logicKey = String.join(wantKeys, ';;');
		seedLogicIndex();
		if (logicByRuleset.containsKey(logicKey)) {
			Id reuse = logicByRuleset.get(logicKey);
			if (reuse != rulesetId && !isStepOwned(reuse)) {
				assignRuleset((Id) scenarioId, reuse);
				Graph reused = loadGraph(reuse);
				if (reused != null) {
					stampApi(scenarioId, conditionJson, reused.rulesetApi, reused.ruleApi);
				}
				return 'reused';
			}
		}
		Boolean split =
			rulesetId == null ||
			isStepOwned(rulesetId) ||
			sharesDifferentLogic(rulesetId, (Id) scenarioId, wantKeys);
		if (split) {
			Id shell = takeUnusedShell();
			if (shell == null) {
				if (rulesetId != null && !isStepOwned(rulesetId)) {
					Graph shared = loadGraph(rulesetId);
					if (shared != null && wantKeys == compiledSignature(shared.versionDetail)) {
						logicByRuleset.put(logicKey, rulesetId);
						return 'already-matches';
					}
				}
				// With no spare shell, a scenario that owns no Ruleset yet can still get one from Lightning createRules.
				return rulesetId == null && WD_BindCache.deferredRules(targetPort) ? WD_BindCache.LIGHTNING_PENDING : 'skip-no-shell';
			}
			assignRuleset((Id) scenarioId, shell);
			rulesetId = shell;
		}
		Graph graph = loadGraph(rulesetId);
		if (graph == null || String.isBlank(graph.snapshotId)) {
			return 'missing-graph';
		}
		String multiRule = multiRuleGuard(graph, conditionJson);
		if (multiRule != null) {
			return multiRule;
		}
		if (wantKeys == compiledSignature(graph.versionDetail)) {
			logicByRuleset.put(logicKey, rulesetId);
			return 'already-matches';
		}
		requireContext(graph);
		rebuild(graph, want);
		stampApi(scenarioId, conditionJson, graph.rulesetApi, graph.ruleApi);
		logicByRuleset.put(logicKey, rulesetId);
		return split ? 'split-synced' : 'synced';
	}

	static String bindLocalRuleset(WD_OrgPort port, String scenarioId, String conditionJson, String identityKey) {
		List<Map<String, Object>> rows;
		try {
			rows = port.query(
				'SELECT Id, ScenarioRuleId FROM ProductFulfillmentScenario WHERE Id = ' +
				WD_RecordUtil.soqlQuote(scenarioId) +
				' LIMIT 1'
			);
		} catch (Exception ex) {
			return 'skip-no-engine';
		}
		if (rows.isEmpty()) {
			return 'need-scenario';
		}
		String current = WD_RecordUtil.strVal(rows[0], 'ScenarioRuleId');
		List<String> wantKeys = desiredSignature(conditionJson);
		String shell = current;
		Boolean reuse =
			String.isNotBlank(current) &&
			!WD_BindCache.stepOwns(port, current) &&
			!sharesLogic(port, current, scenarioId, wantKeys);
		if (!reuse) {
			String minted = WD_BindCache.mintCondition(port, scenarioId, conditionJson, identityKey);
			if (minted != null && (minted.startsWith('compile-error') || minted == WD_BindCache.LIGHTNING_PENDING)) {
				return minted;
			}
			if (String.isBlank(minted)) {
				return 'skip-no-shell';
			}
			if (WD_BindCache.lightningMinted) {
				return 'created-rule';
			}
			stampApiPort(port, scenarioId, conditionJson, minted);
			return 'bound-ruleset';
		}
		stampApiPort(port, scenarioId, conditionJson, shell);
		if (port instanceof WD_RemoteOrgPort) {
			String synced = ((WD_RemoteOrgPort) port).syncScenarioRule(scenarioId, conditionJson);
			return synced == 'already-matches' ? 'already-bound' : synced;
		}
		return 'already-bound';
	}

	/**
	 * @description Flags remote target scenarios whose compiled Lightning rules differ from their ConditionData.
	 * Remote orgs expose no RulesetVersion to SOQL, so the rules are read through getRuleset. Best effort: when
	 * the read cannot run, the compare still reports ConditionData diffs.
	 * @param port Target port
	 * @param scenarios Target scenario rows (ConditionData, ScenarioRuleId)
	 */
	public static void markStaleLightning(WD_OrgPort port, List<Map<String, Object>> scenarios) {
		markStale(port, scenarios, new RuleSlot('ConditionData', 'ScenarioRuleId', false, '_breMismatch', false));
	}

	/**
	 * @description Flags remote target steps whose Execution or Resume On Lightning rules are missing or differ
	 * from ExecuteOnConditionData / ResumeOnConditionData. Sets _stale_<field> on the step row.
	 * @param port Target port
	 * @param steps Target step rows
	 */
	public static void markStaleStepLightning(WD_OrgPort port, List<Map<String, Object>> steps) {
		markStale(port, steps, new RuleSlot(EXECUTE_ON, 'ExecuteOnRuleId', false, STALE_PREFIX + EXECUTE_ON, true));
		markStale(port, steps, new RuleSlot(RESUME_ON, 'ResumeOnRuleId', true, STALE_PREFIX + RESUME_ON, true));
	}

	/**
	 * @description Re-saves a remote step's Execution or Resume On Lightning rules so they match the JSON just written.
	 * A PATCH of ExecuteOnConditionData / ResumeOnConditionData does not recompile an existing Ruleset.
	 * @param port Target port
	 * @param stepId Target FulfillmentStepDefinition Id
	 * @param field ExecuteOnConditionData or ResumeOnConditionData
	 * @param conditionJson Source JSON for that field
	 * @return Blank when there is nothing to sync, else the minter outcome
	 */
	public static String syncStep(WD_OrgPort port, String stepId, String field, String conditionJson) {
		if (String.isBlank(stepId) || desiredKeys(conditionJson).isEmpty()) {
			return '';
		}
		if (WD_BindCache.deferredRules(port)) {
			return WD_BindCache.LIGHTNING_PENDING;
		}
		if (!(port instanceof WD_RemoteOrgPort)) {
			return '';
		}
		return ((WD_RemoteOrgPort) port).syncStepRule(stepId, conditionJson, field == RESUME_ON);
	}

	public static final String EXECUTE_ON = 'ExecuteOnConditionData';
	public static final String RESUME_ON = 'ResumeOnConditionData';
	public static final String STALE_PREFIX = '_stale_';
	/** @description Row marker: the target answered that this field's Lightning rule does not exist. */
	public static final String NO_RULE_PREFIX = '_norule_';
	/** @description Why a compare could not read the target's Lightning rules; shown in the session summary. */
	public static List<String> ruleChecksSkipped = new List<String>();

	class RuleSlot {
		String dataField;
		String ruleField;
		Boolean resumeOn;
		String flag;
		Boolean flagBlankPointer;
		RuleSlot(String dataField, String ruleField, Boolean resumeOn, String flag, Boolean flagBlankPointer) {
			this.dataField = dataField;
			this.ruleField = ruleField;
			this.resumeOn = resumeOn;
			this.flag = flag;
			this.flagBlankPointer = flagBlankPointer;
		}
	}

	// Remote orgs expose no RulesetVersion to SOQL, so the rules are read through getRuleset. Best effort: when
	// the read cannot run, the compare still reports JSON diffs.
	static void markStale(WD_OrgPort port, List<Map<String, Object>> rows, RuleSlot slot) {
		WD_LightningRules rules = ruleReader(port);
		if (rules == null || rows == null || rows.isEmpty()) {
			return;
		}
		Map<String, Map<String, Object>> byId = new Map<String, Map<String, Object>>();
		for (Map<String, Object> row : rows) {
			if (desiredKeys(WD_RecordUtil.strVal(row, slot.dataField)).isEmpty()) {
				continue;
			}
			if (String.isNotBlank(WD_RecordUtil.strVal(row, slot.ruleField))) {
				byId.put(WD_RecordUtil.strVal(row, 'Id'), row);
			} else if (slot.flagBlankPointer) {
				row.put(slot.flag, true);
			}
		}
		if (byId.isEmpty()) {
			return;
		}
		Integer needed = byId.size() / WD_LightningRuleMinter.READ_BATCH + 1 + LIGHTNING_SESSION_CALLOUTS;
		if (Limits.getLimitCallouts() - Limits.getCallouts() < needed) {
			ruleChecksSkipped.add(slot.ruleField + ' rule check skipped: not enough callouts left in this compare');
			return;
		}
		Map<String, List<String>> compiled;
		try {
			compiled = rules.lightningRuleKeys(new List<String>(byId.keySet()), slot.resumeOn);
		} catch (Exception ex) {
			ruleChecksSkipped.add(slot.ruleField + ' rule check skipped: ' + ex.getMessage());
			BellLogger.warn('WD_BreCompiler', 'Lightning rule read skipped: ' + ex.getMessage(), null, ex);
			return;
		}
		if (compiled == null) {
			ruleChecksSkipped.add(slot.ruleField + ' rule check skipped: the target returned no rules');
			return;
		}
		for (String recId : compiled.keySet()) {
			Map<String, Object> row = byId.get(recId);
			if (row == null) {
				continue;
			}
			row.put(WD_RuleText.RULES_PREFIX + slot.dataField, WD_RuleText.ruleCount(compiled.get(recId)));
			if (compiled.get(recId) != WD_LightningRuleMinter.conditionKeys(WD_RecordUtil.strVal(row, slot.dataField))) {
				row.put(slot.flag, true);
			}
		}
		flagMissingRules(byId, compiled, slot);
	}

	// Only an explicit RulesetExists=false counts; a failed read leaves the record unflagged.
	static void flagMissingRules(Map<String, Map<String, Object>> byId, Map<String, List<String>> compiled, RuleSlot slot) {
		for (String recId : byId.keySet()) {
			if (!compiled.containsKey(recId) && WD_LightningRuleMinter.hasNoRuleset(recId, slot.resumeOn)) {
				Map<String, Object> row = byId.get(recId);
				row.put(slot.flag, true);
				row.put(NO_RULE_PREFIX + slot.dataField, true);
			}
		}
	}
	// A host with RulesetVersion is already checked by markStaleRules.
	static WD_LightningRules ruleReader(WD_OrgPort port) {
		if (port instanceof WD_RemoteOrgPort || (WD_BindCache.deferredRules(port) && !hostHasBre())) {
			return (WD_LightningRules) port;
		}
		return null;
	}
	static Boolean sharesLogic(WD_OrgPort port, String rid, String scenarioId, List<String> wantKeys) {
		for (Map<String, Object> other : port.query(
			'SELECT ConditionData FROM ProductFulfillmentScenario WHERE ScenarioRuleId = ' +
			WD_RecordUtil.soqlQuote(rid) +
			' AND Id != ' +
			WD_RecordUtil.soqlQuote(scenarioId)
		)) {
			if (desiredSignature(WD_RecordUtil.strVal(other, 'ConditionData')) != wantKeys) {
				return true;
			}
		}
		return false;
	}
	// The direct rule edit rewrites the first RuleVersion only and folds every source rule into it.
	static String multiRuleGuard(Graph graph, String conditionJson) {
		Integer sourceRules = WD_LightningRuleMinter.rulesOf(conditionJson).size();
		if (graph.ruleCount <= 1 && sourceRules <= 1) {
			return null;
		}
		return 'compile-error: this org saves scenario rules by direct edit, which handles one rule; source has ' + sourceRules +
			', target has ' + graph.ruleCount + '. Save the rules in the scenario rule editor instead';
	}
	static void stampApiPort(WD_OrgPort port, String scenarioId, String conditionJson, String rulesetId) {
		String api = WD_BindCache.apiName(port, rulesetId);
		Map<String, Object> cond = parseJson(conditionJson);
		if (String.isBlank(api) || cond.isEmpty()) {
			return;
		}
		cond.put('apiName', api);
		List<Object> rules = (List<Object>) cond.get('Rules');
		if (rules != null && !rules.isEmpty()) {
			((Map<String, Object>) rules[0]).put('apiName', api + '_Rule_1');
		}
		port.updateRecord('ProductFulfillmentScenario', scenarioId, new Map<String, Object>{ 'ConditionData' => JSON.serialize(cond) });
	}
	@TestVisible
	static List<Desired> parseDesired(String raw) {
		return parseDesiredFrom(parseJson(raw));
	}

	/** @description Comparison keys of one ConditionData, worked out from a single parse. */
	class RuleKeys {
		List<String> desired = new List<String>();
		List<String> logic;
		List<String> categories;
		String signatureLogic;
	}

	// Keyed by the raw JSON. Callers get copies, so a caller that edits its list cannot change the next answer.
	static Map<String, RuleKeys> keysByRaw = new Map<String, RuleKeys>();

	static RuleKeys keysOf(String raw) {
		String cacheKey = raw == null ? '' : raw;
		RuleKeys keys = keysByRaw.get(cacheKey);
		if (keys != null) {
			return keys;
		}
		Map<String, Object> cond = parseJson(raw);
		List<Desired> want = parseDesiredFrom(cond);
		keys = new RuleKeys();
		for (Desired d : want) {
			keys.desired.add(d.variableName + '|' + d.operator + '|' + d.value);
		}
		keys.signatureLogic = want.isEmpty() ? null : normLogic(want[0].logic, want.size());
		keys.logic = logicKeysFrom(cond);
		keys.categories = categoryKeysFrom(cond);
		keysByRaw.put(cacheKey, keys);
		return keys;
	}

	static List<Desired> parseDesiredFrom(Map<String, Object> cond) {
		List<Desired> out = new List<Desired>();
		if (cond.isEmpty()) {
			return out;
		}
		List<Object> rules = (List<Object>) cond.get('Rules');
		if (rules == null) {
			return out;
		}
		Map<String, Map<String, Object>> varsByName = new Map<String, Map<String, Object>>();
		for (Object ruleObj : rules) {
			Map<String, Object> rule = (Map<String, Object>) ruleObj;
			List<Object> variables = (List<Object>) rule.get('Variables');
			if (variables == null) {
				continue;
			}
			for (Object varObj : variables) {
				Map<String, Object> varRow = (Map<String, Object>) varObj;
				String name = String.valueOf(varRow.get('name'));
				varsByName.put(name, varRow);
			}
		}
		String logic = '1';
		for (Map<String, Object> rule : sortedMaps(rules, 'SequenceNumber')) {
			List<Object> criteria = (List<Object>) rule.get('Criteria');
			if (criteria == null) {
				continue;
			}
			for (Object critObj : criteria) {
				Map<String, Object> crit = (Map<String, Object>) critObj;
				if (crit.get('ConditionLogic') != null) {
					logic = String.valueOf(crit.get('ConditionLogic'));
				}
				for (Map<String, Object> c : sortedMaps((List<Object>) crit.get('Conditions'), 'sequenceNumber')) {
					Desired d = new Desired();
					d.variableName = String.valueOf(c.get('variableName'));
					d.operator = mapOperator(String.valueOf(c.get('operator')));
					d.value = c.get('value') == null ? '' : String.valueOf(c.get('value'));
					d.sequence = intVal(c.get('sequenceNumber'), out.size() + 1);
					Map<String, Object> meta = varsByName.get(d.variableName);
					String dtype = String.valueOf(c.get('valueDataType'));
					if (String.isBlank(dtype) && meta != null) {
						dtype = String.valueOf(meta.get('dataType'));
					}
					d.dataType = String.isBlank(dtype) || dtype == 'null' ? 'string' : dtype.toLowerCase();
					d.contextTag = meta == null ? '' : String.valueOf(meta.get('contextTag'));
					if (String.isBlank(d.contextTag) && String.isNotBlank(d.variableName) && d.variableName.contains('_')) {
						d.contextTag = d.variableName.substringAfter('_');
					}
					out.add(d);
				}
			}
		}
		for (Desired d : out) {
			d.logic = logic;
		}
		return out;
	}

	public static List<String> desiredKeys(String raw) {
		return keysOf(raw).desired.clone();
	}

	/**
	 * @description Condition logic in one comparable shape: upper case, no spaces, blank means every condition ANDed,
	 * and brackets dropped when the logic is all AND or all OR.
	 * @param raw ConditionLogic or a compiled expression
	 * @param conditionCount Conditions in that criteria
	 * @return Normalised logic
	 */
	public static String normLogic(String raw, Integer conditionCount) {
		String logic = raw == null ? '' : raw.toUpperCase().replaceAll('\\s+', '');
		if (String.isBlank(logic) || logic == 'NULL') {
			return joinedLogic(conditionCount, 'AND');
		}
		if (!logic.contains('OR') || !logic.contains('AND')) {
			logic = logic.replace('(', '').replace(')', '');
		}
		return logic;
	}

	static String joinedLogic(Integer conditionCount, String op) {
		List<String> parts = new List<String>();
		for (Integer i = 1; i <= Math.max(conditionCount, 1); i++) {
			parts.add(String.valueOf(i));
		}
		return String.join(parts, op);
	}

	/**
	 * @description Normalised logic of every criteria, rule by rule.
	 * @param raw ConditionData JSON
	 * @return One entry per criteria
	 */
	public static List<String> logicKeys(String raw) {
		return keysOf(raw).logic.clone();
	}

	static List<String> logicKeysFrom(Map<String, Object> cond) {
		List<String> out = new List<String>();
		List<Object> rules = (List<Object>) cond.get('Rules');
		if (rules == null) {
			return out;
		}
		for (Map<String, Object> rule : sortedMaps(rules, 'SequenceNumber')) {
			List<Object> criteria = (List<Object>) rule.get('Criteria');
			if (criteria == null) {
				continue;
			}
			for (Object critObj : criteria) {
				Map<String, Object> crit = (Map<String, Object>) critObj;
				List<Object> conds = (List<Object>) crit.get('Conditions');
				Object logic = crit.get('ConditionLogic');
				out.add(normLogic(logic == null ? null : String.valueOf(logic), conds == null ? 0 : conds.size()));
			}
		}
		return out;
	}

	/**
	 * @description Variable name and category pairs, sorted, so a category-only edit is visible.
	 * @param raw ConditionData JSON
	 * @return name|category per variable
	 */
	public static List<String> categoryKeys(String raw) {
		return keysOf(raw).categories.clone();
	}

	static List<String> categoryKeysFrom(Map<String, Object> cond) {
		Set<String> seen = new Set<String>();
		List<Object> rules = (List<Object>) cond.get('Rules');
		if (rules == null) {
			return new List<String>();
		}
		for (Object ruleObj : rules) {
			List<Object> variables = (List<Object>) ((Map<String, Object>) ruleObj).get('Variables');
			if (variables == null) {
				continue;
			}
			for (Object varObj : variables) {
				Map<String, Object> varRow = (Map<String, Object>) varObj;
				seen.add(varRow.get('name') + '|' + varRow.get('category'));
			}
		}
		List<String> out = new List<String>(seen);
		out.sort();
		return out;
	}

	// Local rule identity: the condition keys plus the logic, so a logic-only edit is not "already-matches".
	@TestVisible
	static List<String> desiredSignature(String raw) {
		RuleKeys cached = keysOf(raw);
		List<String> keys = cached.desired.clone();
		if (!keys.isEmpty()) {
			keys.add('LOGIC|' + cached.signatureLogic);
		}
		return keys;
	}

	@TestVisible
	static List<String> compiledSignature(String versionDetail) {
		List<String> keys = compiledKeys(versionDetail);
		if (!keys.isEmpty()) {
			keys.add('LOGIC|' + compiledLogic(versionDetail));
		}
		return keys;
	}

	// conditionLogicType: 0 every condition ANDed, 1 every condition ORed, 2 the custom conditionLogic text.
	@TestVisible
	static String compiledLogic(String versionDetail) {
		List<Object> criteria = (List<Object>) parseJson(versionDetail).get('criteria');
		if (criteria == null || criteria.isEmpty()) {
			return '';
		}
		Map<String, Object> crit = (Map<String, Object>) criteria[0];
		List<Object> conds = (List<Object>) crit.get('conditions');
		Integer n = conds == null ? 0 : conds.size();
		Integer type = intVal(crit.get('conditionLogicType'), 0);
		if (type == 1) {
			return joinedLogic(n, 'OR');
		}
		if (type == 2) {
			Object logic = crit.get('conditionLogic');
			return normLogic(logic == null ? null : String.valueOf(logic), n);
		}
		return joinedLogic(n, 'AND');
	}

	@TestVisible
	static List<String> compiledKeys(String versionDetail) {
		List<String> keys = new List<String>();
		Map<String, Object> vd = parseJson(versionDetail);
		if (vd.isEmpty()) {
			return keys;
		}
		Map<Integer, String> names = new Map<Integer, String>();
		List<Object> variables = (List<Object>) vd.get('variables');
		if (variables != null) {
			for (Object varObj : variables) {
				Map<String, Object> varRow = (Map<String, Object>) varObj;
				names.put(intVal(varRow.get('id'), 0), String.valueOf(varRow.get('name')));
			}
		}
		List<Object> criteria = (List<Object>) vd.get('criteria');
		if (criteria == null) {
			return keys;
		}
		for (Object critObj : criteria) {
			Map<String, Object> crit = (Map<String, Object>) critObj;
			for (Map<String, Object> c : sortedMaps((List<Object>) crit.get('conditions'), 'sequenceNumber')) {
				String name = names.get(intVal(c.get('ruleVariable'), 0));
				keys.add(name + '|' + operatorFromCode(intVal(c.get('operator'), 0)) + '|' + String.valueOf(c.get('value')));
			}
		}
		return keys;
	}

	static void rebuild(Graph graph, List<Desired> want) {
		Id snap = graph.snapshotId;
		List<Map<String, Object>> vars = store.query(
			'SELECT Id, Name, Type, ContextTagName FROM RuleReferenceVariable WHERE RuleVersionSnapshotId = \'' +
			snap +
			'\''
		);
		List<Map<String, Object>> filters = store.query(
			'SELECT Id FROM RuleFilterCriteria WHERE RuleVersionSnapshotId = \'' + snap + '\''
		);
		List<Map<String, Object>> conds = new List<Map<String, Object>>();
		if (!filters.isEmpty()) {
			conds = store.query(
				'SELECT Id, Name, SequenceNumber, RuleReferenceVariableId FROM RuleCondition WHERE RuleFilterCriteriaId = \'' +
				idVal(filters[0], 'Id') +
				'\' ORDER BY SequenceNumber, Id'
			);
		}
		List<Map<String, Object>> values = store.query(
			'SELECT Id, UsageReferenceId FROM RuleValue WHERE RuleVersionSnapshotId = \'' +
			snap +
			'\' AND VariableValueType = \'Literal\''
		);
		List<Id> tagVars = new List<Id>();
		for (Map<String, Object> varRow : vars) {
			String varName = (String) varRow.get('Name');
			String tag = (String) varRow.get('ContextTagName');
			if (!ENGINE_VARS.contains(varName) && tag != 'LineItem') {
				tagVars.add(idVal(varRow, 'Id'));
			}
		}
		Set<Id> keepVars = new Set<Id>();
		Integer shared = Math.min(want.size(), tagVars.size());
		for (Integer i = 0; i < shared; i++) {
			Desired d = want[i];
			store.updateRow(
				'RuleReferenceVariable',
				tagVars[i],
				new Map<String, Object>{
					'Name' => d.variableName.left(80),
					'DataType' => sfType(d.dataType),
					'ContextTagName' => d.contextTag,
					'Type' => 'Tag'
				}
			);
			d.varId = tagVars[i];
			keepVars.add(tagVars[i]);
		}
		for (Integer i = shared; i < want.size(); i++) {
			Desired d = want[i];
			d.varId = store.insertRow(
				'RuleReferenceVariable',
				new Map<String, Object>{
					'Name' => d.variableName.left(80),
					'RuleVersionSnapshotId' => snap,
					'Type' => 'Tag',
					'DataType' => sfType(d.dataType),
					'ContextTagName' => d.contextTag,
					'IsInput' => true,
					'IsOutput' => true,
					'IsCollection' => true
				}
			);
			keepVars.add(d.varId);
		}
		Id filterId;
		if (filters.isEmpty()) {
			filterId = store.insertRow(
				'RuleFilterCriteria',
				new Map<String, Object>{
					'Name' => 'Criteria_1',
					'RuleVersionSnapshotId' => snap,
					'CriteriaType' => 'Exists',
					'ConditionLogic' => want[0].logic,
					'SequenceNumber' => 1
				}
			);
		} else {
			filterId = idVal(filters[0], 'Id');
			store.updateRow('RuleFilterCriteria', filterId, new Map<String, Object>{ 'ConditionLogic' => want[0].logic });
		}
		Map<Id, Id> valueByCond = new Map<Id, Id>();
		for (Map<String, Object> valRow : values) {
			valueByCond.put(idVal(valRow, 'UsageReferenceId'), idVal(valRow, 'Id'));
		}
		Integer sharedCond = Math.min(want.size(), conds.size());
		for (Integer i = 0; i < sharedCond; i++) {
			Desired d = want[i];
			Id condId = idVal(conds[i], 'Id');
			store.updateRow(
				'RuleCondition',
				condId,
				new Map<String, Object>{
					'Operator' => d.operator,
					'SequenceNumber' => d.sequence,
					'RuleReferenceVariableId' => d.varId
				}
			);
			d.condId = condId;
			Id valId = valueByCond.get(condId);
			if (valId != null) {
				store.updateRow('RuleValue', valId, new Map<String, Object>{ 'Value' => d.value });
			} else {
				insertValue(snap, condId, d);
			}
		}
		for (Integer i = sharedCond; i < conds.size(); i++) {
			Id extraId = idVal(conds[i], 'Id');
			if (valueByCond.containsKey(extraId)) {
				store.deleteRow(valueByCond.get(extraId));
			}
			store.deleteRow(extraId);
		}
		for (Integer i = sharedCond; i < want.size(); i++) {
			Desired d = want[i];
			d.condId = store.insertRow(
				'RuleCondition',
				new Map<String, Object>{
					'Name' => 'Condition' + d.sequence,
					'RuleFilterCriteriaId' => filterId,
					'RuleReferenceVariableId' => d.varId,
					'Operator' => d.operator,
					'SequenceNumber' => d.sequence
				}
			);
			insertValue(snap, d.condId, d);
		}
		for (Id extraVar : tagVars) {
			if (!keepVars.contains(extraVar)) {
				store.deleteRow(extraVar);
			}
		}
		Map<String, Integer> varIds = engineVarIds();
		Integer n = 200;
		for (Desired d : want) {
			n++;
			varIds.put(d.variableName, n);
		}
		String detail = JSON.serialize(
			versionDetail(graph.rulesetApi, graph.ruleApi, graph.contextDefinition, want, varIds)
		);
		store.updateRow('RuleVersion', graph.ruleVersionId, new Map<String, Object>{ 'VersionDetail' => detail });
		store.updateRow('RuleVersionSnapshot', snap, new Map<String, Object>{ 'RuleVersionDetail' => detail });
	}

	static void requireContext(Graph graph) {
		if (String.isBlank(graph.contextDefinition)) {
			throw new WD_Types.AppException('no context definition on the rule library of ' + graph.rulesetApi);
		}
	}

	static void insertValue(Id snap, Id condId, Desired d) {
		store.insertRow(
			'RuleValue',
			new Map<String, Object>{
				'Name' => String.valueOf(snap).left(15) + '_' + String.valueOf(condId).right(5) + '_' + d.sequence,
				'RuleVersionSnapshotId' => snap,
				'VariableValueType' => 'Literal',
				'UsageReferenceId' => condId,
				'Value' => d.value
			}
		);
	}

	static void stampApi(Id scenarioId, String conditionJson, String rulesetApi, String ruleApi) {
		Map<String, Object> cond = parseJson(conditionJson);
		if (cond.isEmpty()) {
			return;
		}
		cond.put('apiName', rulesetApi);
		List<Object> rules = (List<Object>) cond.get('Rules');
		if (rules != null && !rules.isEmpty()) {
			Map<String, Object> first = (Map<String, Object>) rules[0];
			first.put('apiName', ruleApi);
		}
		store.updateRow(
			'ProductFulfillmentScenario',
			scenarioId,
			new Map<String, Object>{ 'ConditionData' => JSON.serialize(cond) }
		);
	}

	static Graph loadGraph(Id rulesetId) {
		List<Map<String, Object>> vers = store.query(
			'SELECT Id FROM RulesetVersion WHERE RulesetId = \'' + rulesetId + '\' AND Status = \'Active\' LIMIT 1'
		);
		if (vers.isEmpty()) {
			vers = store.query('SELECT Id FROM RulesetVersion WHERE RulesetId = \'' + rulesetId + '\' LIMIT 1');
		}
		if (vers.isEmpty()) {
			return null;
		}
		List<Map<String, Object>> rvs = store.query(
			'SELECT Id, Name, VersionDetail, LatestRuleVersionSnapshotId, ' +
			String.join(LIBRARY_CONTEXT_FIELDS, ', ') +
			' FROM RuleVersion WHERE RulesetVersionId = \'' +
			idVal(vers[0], 'Id') +
			'\' LIMIT 1'
		);
		if (rvs.isEmpty()) {
			return null;
		}
		Graph graph = new Graph();
		graph.rulesetId = rulesetId;
		graph.ruleCount = store.query(
			'SELECT Id FROM RuleVersion WHERE RulesetVersionId = \'' + idVal(vers[0], 'Id') + '\' LIMIT 2'
		).size();
		graph.ruleVersionId = idVal(rvs[0], 'Id');
		graph.versionDetail = (String) rvs[0].get('VersionDetail');
		graph.contextDefinition = contextDefinitionOf(rvs[0]);
		graph.ruleApi = (String) rvs[0].get('Name');
		graph.snapshotId = idVal(rvs[0], 'LatestRuleVersionSnapshotId');
		if (graph.snapshotId == null) {
			List<Map<String, Object>> snaps = store.query(
				'SELECT Id FROM RuleVersionSnapshot WHERE RuleVersionId = \'' +
				graph.ruleVersionId +
				'\' ORDER BY SnapshotSequenceNumber DESC LIMIT 1'
			);
			if (!snaps.isEmpty()) {
				graph.snapshotId = idVal(snaps[0], 'Id');
			}
		}
		List<Map<String, Object>> rs = store.query(
			'SELECT ApiName, Name FROM Ruleset WHERE Id = \'' + rulesetId + '\' LIMIT 1'
		);
		if (!rs.isEmpty()) {
			graph.rulesetApi = (String) rs[0].get('ApiName');
			if (String.isBlank(graph.rulesetApi)) {
				graph.rulesetApi = (String) rs[0].get('Name');
			}
		}
		if (String.isBlank(graph.ruleApi)) {
			graph.ruleApi = graph.rulesetApi + '_Rule_1';
		}
		if (String.isNotBlank(graph.rulesetApi) && graph.rulesetApi.contains('DFO_0qD')) {
			return null;
		}
		return graph;
	}

	static Boolean isStepOwned(Id rulesetId) {
		if (rulesetId == null) {
			return false;
		}
		List<Map<String, Object>> owned = store.query(
			'SELECT Id FROM FulfillmentStepDefinition WHERE ExecuteOnRuleId = \'' +
			rulesetId +
			'\' OR ResumeOnRuleId = \'' +
			rulesetId +
			'\' LIMIT 1'
		);
		return !owned.isEmpty();
	}

	static Boolean sharesDifferentLogic(Id rulesetId, Id scenarioId, List<String> wantKeys) {
		if (rulesetId == null) {
			return false;
		}
		List<Map<String, Object>> others = store.query(
			'SELECT Id, ConditionData FROM ProductFulfillmentScenario WHERE ScenarioRuleId = \'' +
			String.escapeSingleQuotes(String.valueOf(rulesetId)) +
			'\' AND Id != \'' +
			String.escapeSingleQuotes(String.valueOf(scenarioId)) +
			'\''
		);
		for (Map<String, Object> other : others) {
			if (desiredSignature((String) other.get('ConditionData')) != wantKeys) {
				return true;
			}
		}
		return false;
	}

	static void assignRuleset(Id scenarioId, Id rulesetId) {
		store.updateRow('ProductFulfillmentScenario', scenarioId, new Map<String, Object>{ 'ScenarioRuleId' => rulesetId });
		claimedShells.add(rulesetId);
		if (usedRulesets != null) {
			usedRulesets.add(rulesetId);
		}
	}

	static Id takeUnusedShell() {
		ensureUnusedQueue();
		Integer probed = 0;
		while (!unusedQueue.isEmpty() && probed < 8) {
			Id shell = unusedQueue.remove(0);
			probed++;
			if (claimedShells.contains(shell)) {
				continue;
			}
			Graph graph = loadGraph(shell);
			if (graph == null || String.isBlank(graph.snapshotId)) {
				continue;
			}
			claimedShells.add(shell);
			if (usedRulesets != null) {
				usedRulesets.add(shell);
			}
			return shell;
		}
		return null;
	}

	static void ensureUnusedQueue() {
		if (unusedQueue != null) {
			return;
		}
		unusedQueue = new List<Id>();
		Set<Id> used = loadUsedRulesets();
		Set<Id> withVersion = new Set<Id>();
		for (Map<String, Object> ver : store.query(
			'SELECT RulesetId, Ruleset.ApiName FROM RulesetVersion WHERE Ruleset.ApiName LIKE \'DFO_%_RS\''
		)) {
			Id rid = idVal(ver, 'RulesetId');
			String api = WD_RecordUtil.strVal(ver, 'Ruleset.ApiName');
			if (rid == null || used.contains(rid) || claimedShells.contains(rid)) {
				continue;
			}
			if (String.isNotBlank(api) && (api.contains('DFO_0qD') || api.endsWith('_ROR'))) {
				continue;
			}
			if (withVersion.add(rid)) {
				unusedQueue.add(rid);
			}
		}
	}

	static void seedLogicIndex() {
		if (logicIndexed) {
			return;
		}
		logicIndexed = true;
		for (Map<String, Object> row : store.query(
			'SELECT ScenarioRuleId, ConditionData FROM ProductFulfillmentScenario WHERE ScenarioRuleId != null'
		)) {
			Id rid = idVal(row, 'ScenarioRuleId');
			String key = String.join(desiredSignature((String) row.get('ConditionData')), ';;');
			if (rid != null && String.isNotBlank(key) && !logicByRuleset.containsKey(key)) {
				logicByRuleset.put(key, rid);
			}
		}
	}

	static Set<Id> loadUsedRulesets() {
		if (usedRulesets != null) {
			return usedRulesets;
		}
		usedRulesets = new Set<Id>();
		for (Map<String, Object> row : store.query(
			'SELECT ScenarioRuleId FROM ProductFulfillmentScenario WHERE ScenarioRuleId != null'
		)) {
			usedRulesets.add(idVal(row, 'ScenarioRuleId'));
		}
		for (Map<String, Object> step : store.query(
			'SELECT ExecuteOnRuleId, ResumeOnRuleId FROM FulfillmentStepDefinition ' +
			'WHERE ExecuteOnRuleId != null OR ResumeOnRuleId != null'
		)) {
			Id executeOn = idVal(step, 'ExecuteOnRuleId');
			Id resumeOn = idVal(step, 'ResumeOnRuleId');
			if (executeOn != null) {
				usedRulesets.add(executeOn);
			}
			if (resumeOn != null) {
				usedRulesets.add(resumeOn);
			}
		}
		usedRulesets.addAll(claimedShells);
		return usedRulesets;
	}

	static Map<Id, String> versionDetailByRuleset(Set<Id> rulesetIds) {
		Map<Id, String> out = new Map<Id, String>();
		if (rulesetIds.isEmpty()) {
			return out;
		}
		Map<Id, Id> verByRuleset = new Map<Id, Id>();
		for (Map<String, Object> ver : store.query(
			'SELECT Id, RulesetId FROM RulesetVersion WHERE RulesetId IN ' + idList(rulesetIds)
		)) {
			verByRuleset.put(idVal(ver, 'RulesetId'), idVal(ver, 'Id'));
		}
		if (verByRuleset.isEmpty()) {
			return out;
		}
		Map<Id, String> detailByVer = new Map<Id, String>();
		for (Map<String, Object> rv : store.query(
			'SELECT RulesetVersionId, VersionDetail FROM RuleVersion WHERE RulesetVersionId IN ' +
			idList(new Set<Id>(verByRuleset.values()))
		)) {
			detailByVer.put(idVal(rv, 'RulesetVersionId'), (String) rv.get('VersionDetail'));
		}
		for (Id rulesetId : verByRuleset.keySet()) {
			out.put(rulesetId, detailByVer.get(verByRuleset.get(rulesetId)));
		}
		return out;
	}

	static Id idVal(Map<String, Object> row, String field) {
		String raw = WD_RecordUtil.strVal(row, field);
		return String.isBlank(raw) ? null : Id.valueOf(raw);
	}

	static String idList(Set<Id> ids) {
		List<String> quoted = new List<String>();
		for (Id one : ids) {
			quoted.add('\'' + one + '\'');
		}
		return '(' + String.join(quoted, ',') + ')';
	}

	static Map<String, Object> versionDetail(
		String rulesetApi,
		String ruleApi,
		String contextDefinition,
		List<Desired> want,
		Map<String, Integer> varIds
	) {
		List<Object> variables = new List<Object>();
		addEngine(variables, varIds, 'isExecuteStep', 3, 0, false, true, false, null);
		addEngine(variables, varIds, 'contextNodeId', 2, 0, true, false, true, 'LineItem');
		addEngine(variables, varIds, 'varMatchedId2Output', 3, 0, false, true, false, null);
		addEngine(variables, varIds, 'matchingRecordIdList', 3, 0, false, true, false, null);
		addEngine(variables, varIds, 'varCriterian_1Output', 3, 0, false, true, false, null);
		Set<String> seen = new Set<String>(ENGINE_VARS);
		for (Desired d : want) {
			if (seen.contains(d.variableName)) {
				continue;
			}
			seen.add(d.variableName);
			variables.add(
				new Map<String, Object>{
					'id' => varIds.get(d.variableName),
					'name' => d.variableName,
					'type' => 2,
					'dataType' => vdType(d.dataType),
					'decimalPlaces' => 0,
					'input' => true,
					'output' => true,
					'collection' => true,
					'contextTag' => d.contextTag,
					'objectName' => null,
					'mapping' => null,
					'groupBy' => null,
					'aggregateFunction' => 0,
					'attributeId' => null
				}
			);
		}
		List<Object> conditions = new List<Object>();
		Integer i = 1;
		for (Desired d : want) {
			conditions.add(
				new Map<String, Object>{
					'id' => i,
					'ruleVariable' => varIds.get(d.variableName),
					'operator' => operatorCode(d.operator),
					'sequenceNumber' => d.sequence,
					'value' => d.value,
					'valueType' => 0,
					'dataType' => vdType(d.dataType),
					'matchType' => -1
				}
			);
			i++;
		}
		Integer ctxId = varIds.get('contextNodeId');
		String rawLogic = want.isEmpty() ? '1' : want[0].logic;
		String logic = normLogic(rawLogic, want.size());
		Integer logicType = !logic.contains('OR') ? 0 : (!logic.contains('AND') ? 1 : 2);
		Map<String, Object> criterion = new Map<String, Object>{
			'id' => 1,
			'conditionLogic' => logicType == 2 ? rawLogic : null,
			'type' => 6,
			'conditionLogicType' => logicType,
			'executionSequence' => 1,
			'taggedConditionSequence' => new List<Object>(),
			'conditions' => conditions,
			'actions' => new List<Object>{
				new Map<String, Object>{
					'id' => 1,
					'sequenceNumber' => 1,
					'actionType' => 0,
					'actionParameters' => new List<Object>{
						param(1, 0, 'Passed', 0, 'varCriterian_1Output'),
						param(2, ctxId, 'contextNodeId', 3, 'varMatchedId2Output'),
						param(3, ctxId, 'contextNodeId', 3, 'matchingRecordIdList'),
						param(4, 0, 'true', 0, 'isExecuteStep')
					}
				}
			},
			'parentCriteriaId' => 0,
			'variable' => null
		};
		return new Map<String, Object>{
			'ruleVersionId' => 1,
			'contextDefinitionId' => contextDefinition,
			'startDate' => 0,
			'endDate' => 0,
			'createdDate' => 0,
			'isEligibilityRule' => false,
			'executionSequence' => 1,
			'variables' => variables,
			'criteria' => new List<Object>{ criterion },
			'actions' => new List<Object>(),
			'rulesetAPIName' => rulesetApi,
			'apiName' => ruleApi
		};
	}

	static Map<String, Object> param(Integer pid, Integer ruleVariable, String value, Integer valueType, String name) {
		return new Map<String, Object>{
			'id' => pid,
			'ruleVariable' => ruleVariable,
			'parameterId' => pid,
			'value' => value,
			'valueType' => valueType,
			'dataType' => 0,
			'sequenceNumber' => pid,
			'sourceCriteriaId' => 0,
			'name' => name
		};
	}

	static void addEngine(
		List<Object> variables,
		Map<String, Integer> varIds,
		String name,
		Integer typ,
		Integer dataType,
		Boolean inp,
		Boolean outp,
		Boolean coll,
		String tag
	) {
		variables.add(
			new Map<String, Object>{
				'id' => varIds.get(name),
				'name' => name,
				'type' => typ,
				'dataType' => dataType,
				'decimalPlaces' => 0,
				'input' => inp,
				'output' => outp,
				'collection' => coll,
				'contextTag' => tag,
				'objectName' => null,
				'mapping' => null,
				'groupBy' => null,
				'aggregateFunction' => 0,
				'attributeId' => null
			}
		);
	}

	static Map<String, Integer> engineVarIds() {
		return new Map<String, Integer>{
			'isExecuteStep' => 200,
			'contextNodeId' => 201,
			'varMatchedId2Output' => 202,
			'matchingRecordIdList' => 203,
			'varCriterian_1Output' => 204
		};
	}

	static SObject newSObject(String api) {
		Schema.SObjectType token = Schema.getGlobalDescribe().get(api);
		if (token == null) {
			throw new WD_Types.AppException('Unknown sObject ' + api);
		}
		return token.newSObject();
	}

	@TestVisible
	static String contextDefinitionOf(Map<String, Object> ruleVersion) {
		for (String field : LIBRARY_CONTEXT_FIELDS) {
			String name = WD_RecordUtil.strVal(ruleVersion, field);
			if (String.isNotBlank(name)) {
				return name;
			}
		}
		Object stored = parseJson(WD_RecordUtil.strVal(ruleVersion, 'VersionDetail')).get('contextDefinitionId');
		return stored == null ? '' : String.valueOf(stored);
	}

	static Map<String, Object> parseJson(String raw) {
		if (String.isBlank(raw)) {
			return new Map<String, Object>();
		}
		Object parsed = JSON.deserializeUntyped(raw);
		return parsed instanceof Map<String, Object> ? (Map<String, Object>) parsed : new Map<String, Object>();
	}

	static String mapOperator(String raw) {
		String key = raw == null ? 'Equals' : raw.replace(' ', '');
		if (key == 'NotEquals' || key == 'GreaterThan' || key == 'Contains' || key == 'StartsWith' || key == 'IsNull') {
			return key;
		}
		if (key == 'GreaterOrEqual' || key == 'GreaterThanOrEqual' || key == 'GreaterThanOrEqualTo') {
			return 'GreaterThanOrEqual';
		}
		if (key == 'LessOrEqual' || key == 'LessThanOrEqual' || key == 'LessThanOrEqualTo' || key == 'LessThan') {
			return key == 'LessThan' ? 'LessThan' : 'LessThanOrEqual';
		}
		if (key == 'Like') {
			return 'Contains';
		}
		return 'Equals';
	}

	static Integer operatorCode(String op) {
		if (op == 'NotEquals') {
			return 1;
		}
		if (op == 'Contains') {
			return 2;
		}
		if (op == 'StartsWith') {
			return 3;
		}
		if (op == 'GreaterThan') {
			return 4;
		}
		if (op == 'GreaterThanOrEqual') {
			return 5;
		}
		if (op == 'LessThan') {
			return 6;
		}
		if (op == 'LessThanOrEqual') {
			return 7;
		}
		return op == 'IsNull' ? 8 : 0;
	}

	static String operatorFromCode(Integer code) {
		if (code == 1) {
			return 'NotEquals';
		}
		if (code == 2) {
			return 'Contains';
		}
		if (code == 3) {
			return 'StartsWith';
		}
		if (code == 4) {
			return 'GreaterThan';
		}
		if (code == 5) {
			return 'GreaterThanOrEqual';
		}
		if (code == 6) {
			return 'LessThan';
		}
		if (code == 7) {
			return 'LessThanOrEqual';
		}
		return code == 8 ? 'IsNull' : 'Equals';
	}

	static String sfType(String dataType) {
		if (dataType == 'boolean') {
			return 'Boolean';
		}
		return dataType == 'number' || dataType == 'numeric' || dataType == 'integer' ? 'Numeric' : 'Text';
	}

	static Integer vdType(String dataType) {
		if (dataType == 'boolean') {
			return 5;
		}
		return dataType == 'number' || dataType == 'numeric' || dataType == 'integer' ? 1 : 0;
	}

	static List<Map<String, Object>> sortedMaps(List<Object> raw, String key) {
		List<Map<String, Object>> out = new List<Map<String, Object>>();
		if (raw == null) {
			return out;
		}
		for (Object item : raw) {
			if (item instanceof Map<String, Object>) {
				out.add((Map<String, Object>) item);
			}
		}
		for (Integer i = 0; i < out.size(); i++) {
			for (Integer j = i + 1; j < out.size(); j++) {
				if (intVal(out[j].get(key), 0) < intVal(out[i].get(key), 0)) {
					Map<String, Object> tmp = out[i];
					out[i] = out[j];
					out[j] = tmp;
				}
			}
		}
		return out;
	}

	static Integer intVal(Object raw, Integer fallback) {
		if (raw instanceof Integer) {
			return (Integer) raw;
		}
		if (raw instanceof Decimal) {
			return ((Decimal) raw).intValue();
		}
		try {
			return raw == null ? fallback : Integer.valueOf(String.valueOf(raw));
		} catch (Exception ex) {
			return fallback;
		}
	}

	class Desired {
		String variableName, operator, value, dataType, contextTag, logic;
		Integer sequence;
		Id varId, condId;
	}

	class Graph {
		Id rulesetId, ruleVersionId, snapshotId;
		String versionDetail, rulesetApi, ruleApi, contextDefinition;
		Integer ruleCount = 1;
	}
}
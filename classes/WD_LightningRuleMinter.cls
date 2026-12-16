/**
 * Creates, reads and re-saves scenario and step (Execution / Resume On) Rulesets on a remote org the way
 * Lightning Save Rule does.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-27
 * @group P2O Team
 * @description REST/Bulk writes of ConditionData never mint ScenarioRuleId. The Execution Rules
 * tab calls the Aura action ConditionBuilderWrapperController.createRules, which does. This class
 * opens a Lightning session from the stored access token and calls that action.
 * Needs a Remote Site Setting for the target *.lightning.force.com host.
 */
public with sharing class WD_LightningRuleMinter {
	// Built-in names; the Default WD_Rule_Api__mdt record overrides any of them after a Salesforce rename.
	static final String CONTROLLER =
		'ui.industries.fulfillment.orchestrator.components.controllers.ConditionBuilderWrapperController';
	static final String ONE_APP = '/one/one.app';
	static final String AURA_PATH = '/aura?r=1';
	static final String APP_NAME = 'one:one';
	@TestVisible
	static WD_Rule_Api__mdt settings;
	@TestVisible
	static Map<String, String> renamed;
	// Apex exposes only the first Set-Cookie header. Cookies the server has already seen are not re-set, so each
	// cookie that shadows sid / ERIC is echoed back and the call retried. These are the ones Lightning sets today.
	static final String CONSENT_COOKIES = 'CookieConsentPolicy=0:1; LSKey-c$CookieConsentPolicy=0:1; BrowserId=wd';
	static final Integer COOKIE_TRIES = 4;
	/** @description getRuleset actions sent in one Aura request. */
	public static final Integer READ_BATCH = 25;
	static final Map<String, Session> SESSIONS = new Map<String, Session>();
	@TestVisible
	static Set<String> noRuleset = new Set<String>();
	static Map<String, List<String>> conditionKeysByRaw = new Map<String, List<String>>();

	/** @description Lightning session pieces needed by the Aura endpoint. */
	public class Session {
		public String host;
		public String sid;
		public String token;
		public String fwuid;
		public String appUid;
		public String cookies;
	}

	/**
	 * @description Mints the scenario Ruleset from ConditionData and returns its Id.
	 * @param instanceUrl Target My Domain URL
	 * @param accessToken Target access token
	 * @param scenarioId Target ProductFulfillmentScenario Id
	 * @param conditionJson ConditionData (source apiNames are stripped)
	 * @return New Ruleset Id
	 */
	public static String createScenarioRule(String instanceUrl, String accessToken, String scenarioId, String conditionJson) {
		return createRules(instanceUrl, accessToken, scenarioId, conditionJson, false);
	}

	/**
	 * @description Mints the Ruleset of a scenario or step from ConditionData and returns its Id.
	 * @param instanceUrl Target My Domain URL
	 * @param accessToken Target access token
	 * @param recordId Target ProductFulfillmentScenario or FulfillmentStepDefinition Id
	 * @param conditionJson ConditionData, ExecuteOnConditionData or ResumeOnConditionData
	 * @param resumeOn True for the step Resume On rules
	 * @return New Ruleset Id
	 */
	public static String createRules(
		String instanceUrl,
		String accessToken,
		String recordId,
		String conditionJson,
		Boolean resumeOn
	) {
		List<Map<String, Object>> rules = rulesOf(conditionJson);
		if (rules.isEmpty()) {
			throw new WD_Types.AppException('Lightning createRules: ConditionData has no Rules');
		}
		Session session = sessionFor(instanceUrl, accessToken);
		Map<String, Object> existing = invoke(
			session,
			'getRuleset',
			new Map<String, Object>{ 'recordId' => recordId, 'isResumeOnRule' => resumeOn }
		);
		String rulesetId = existing.get('RulesetExists') == 'false' ? null : (String) existing.get('RulesetId');
		Integer have = String.isBlank(rulesetId) ? 0 : toInt(existing.get('RuleCount'));
		// Lightning keeps every rule of a scenario in one Ruleset; each extra createRules call appends Rule_N.
		for (Integer i = have; i < rules.size(); i++) {
			Boolean first = WD_RuleSync.begin(recordId);
			Map<String, Object> result = invoke(
				session,
				'createRules',
				new Map<String, Object>{
					'ruleJsonString' => JSON.serialize(rules[i]),
					'recordId' => recordId,
					'isResumeOnRule' => resumeOn
				}
			);
			if (result.containsKey('Exception')) {
				WD_RuleSync.refused(recordId, first);
				throw new WD_Types.AppException(
					'Lightning createRules rule ' + (i + 1) + ' of ' + rules.size() + ': ' + String.valueOf(result.get('Exception'))
				);
			}
			String minted = (String) result.get('RulesetId');
			if (String.isBlank(minted)) {
				throw new WD_Types.AppException('Lightning createRules returned no RulesetId: ' + JSON.serialize(result));
			}
			if (String.isNotBlank(rulesetId) && minted != rulesetId) {
				throw new WD_Types.AppException(
					'Lightning createRules rule ' + (i + 1) + ' went to Ruleset ' + minted + ', expected ' + rulesetId
				);
			}
			rulesetId = minted;
		}
		return rulesetId;
	}

	/**
	 * @description Makes an existing scenario Ruleset match ConditionData. A ConditionData write alone never
	 * recompiles a Ruleset that already exists, so each differing rule is re-saved through editRule (what the
	 * Execution Rules tab does), missing rules are appended through createRules, and rules the source does not
	 * have are deleted (see WD_RuleSync).
	 * @param instanceUrl Target My Domain URL
	 * @param accessToken Target access token
	 * @param scenarioId Target ProductFulfillmentScenario Id
	 * @param conditionJson ConditionData the rules must match
	 * @return already-matches, created-rule Id, or rebuilt-rule with the edited / added / deleted counts
	 */
	public static String syncScenarioRules(String instanceUrl, String accessToken, String scenarioId, String conditionJson) {
		WD_RuleSync.Target target = target(instanceUrl, accessToken, scenarioId, false);
		target.allowDelete = true;
		return new WD_RuleSync(target).run(conditionJson);
	}

	/**
	 * @description Makes the existing Ruleset of a step or decomposition rule match its condition JSON, as
	 * syncScenarioRules does. Extra rules are deleted only when the Default WD_Rule_Api__mdt record turns on
	 * Delete Extra Step Rules; otherwise the sync stops before any write.
	 * @param instanceUrl Target My Domain URL
	 * @param accessToken Target access token
	 * @param recordId Target FulfillmentStepDefinition or ProductFulfillmentDecompRule Id
	 * @param conditionJson ConditionData, ExecuteOnConditionData or ResumeOnConditionData
	 * @param resumeOn True for the step Resume On rules
	 * @return already-matches, created-rule Id, or rebuilt-rule with the edited / added / deleted counts
	 */
	public static String syncRules(
		String instanceUrl,
		String accessToken,
		String recordId,
		String conditionJson,
		Boolean resumeOn
	) {
		WD_RuleSync.Target target = target(instanceUrl, accessToken, recordId, resumeOn);
		target.allowDelete = stepDeletesOn();
		return new WD_RuleSync(target).run(conditionJson);
	}

	static WD_RuleSync.Target target(String instanceUrl, String accessToken, String recordId, Boolean resumeOn) {
		WD_RuleSync.Target target = new WD_RuleSync.Target();
		target.instanceUrl = instanceUrl;
		target.accessToken = accessToken;
		target.recordId = recordId;
		target.resumeOn = resumeOn == true;
		return target;
	}

	/**
	 * @description True when the Default WD_Rule_Api__mdt record lets step and decomposition syncs delete extra rules.
	 * @return Whether extra step rules may be deleted
	 */
	public static Boolean stepDeletesOn() {
		return setting(WD_Rule_Api__mdt.Delete_Extra_Step_Rules__c, 'false') == 'true';
	}

	/**
	 * @description Runs one condition editor action on the record's org.
	 * @param target Record and org
	 * @param action getRuleset, editRule, createRules or deleteRule
	 * @param params Action parameters
	 * @return Action return value
	 */
	public static Map<String, Object> call(WD_RuleSync.Target target, String action, Map<String, Object> params) {
		return invoke(sessionFor(target.instanceUrl, target.accessToken), action, params);
	}

	/**
	 * @description Reads the compiled Lightning rules of many scenarios, READ_BATCH getRuleset actions per request.
	 * @param instanceUrl Target My Domain URL
	 * @param accessToken Target access token
	 * @param scenarioIds Target ProductFulfillmentScenario Ids
	 * @return Scenario Id to condition keys; scenarios with no Ruleset or a failed read are left out
	 */
	public static Map<String, List<String>> ruleKeysByScenario(String instanceUrl, String accessToken, List<String> scenarioIds) {
		return ruleKeys(instanceUrl, accessToken, scenarioIds, false);
	}

	/**
	 * @description Reads the compiled Lightning rules of many scenarios or steps, READ_BATCH per request.
	 * @param instanceUrl Target My Domain URL
	 * @param accessToken Target access token
	 * @param recordIds Target ProductFulfillmentScenario or FulfillmentStepDefinition Ids
	 * @param resumeOn True for the step Resume On rules
	 * @return Record Id to condition keys; records with no Ruleset or a failed read are left out
	 */
	public static Map<String, List<String>> ruleKeys(
		String instanceUrl,
		String accessToken,
		List<String> recordIds,
		Boolean resumeOn
	) {
		Map<String, List<String>> out = new Map<String, List<String>>();
		if (recordIds == null || recordIds.isEmpty()) {
			return out;
		}
		Session session = sessionFor(instanceUrl, accessToken);
		for (Integer start = 0; start < recordIds.size(); start += READ_BATCH) {
			List<Map<String, Object>> params = new List<Map<String, Object>>();
			for (Integer j = start; j < Math.min(start + READ_BATCH, recordIds.size()); j++) {
				params.add(new Map<String, Object>{ 'recordId' => recordIds[j], 'isResumeOnRule' => resumeOn });
			}
			collectRuleKeys(params, invokeMany(session, 'getRuleset', params), out);
		}
		return out;
	}

	static void collectRuleKeys(List<Map<String, Object>> params, List<Map<String, Object>> values, Map<String, List<String>> out) {
		for (Integer j = 0; j < params.size(); j++) {
			Map<String, Object> value = values[j];
			String recordId = (String) params[j].get('recordId');
			String exists = value == null ? null : (String) value.get('RulesetExists');
			if (exists == 'true') {
				out.put(recordId, compiledKeys(compiledRules(value)));
			} else if (exists == 'false') {
				noRuleset.add(recordId + '|' + params[j].get('isResumeOnRule'));
			}
		}
	}

	/**
	 * @description True when a rule read in this transaction got an explicit "no ruleset" for the record.
	 * A failed read is not counted.
	 * @param recordId Scenario or step definition Id
	 * @param resumeOn True for the step Resume On rule
	 * @return Whether the target said the rule does not exist
	 */
	public static Boolean hasNoRuleset(String recordId, Boolean resumeOn) {
		return noRuleset.contains(recordId + '|' + resumeOn);
	}

	/**
	 * @description Comparable keys for ConditionData, in the same shape ruleKeysByScenario returns.
	 * @param conditionJson ConditionData
	 * @return One key per condition: rule position, variable, operator, value
	 */
	public static List<String> conditionKeys(String conditionJson) {
		String cacheKey = conditionJson == null ? '' : conditionJson;
		List<String> cached = conditionKeysByRaw.get(cacheKey);
		if (cached == null) {
			cached = new List<String>();
			List<Map<String, Object>> rules = rulesOf(conditionJson);
			for (Integer i = 0; i < rules.size(); i++) {
				cached.addAll(desiredRuleKeys(rules[i], i + 1));
			}
			conditionKeysByRaw.put(cacheKey, cached);
		}
		return cached.clone();
	}

	/**
	 * @description Comparable keys of one ConditionData rule.
	 * @param rule One entry of ConditionData Rules
	 * @param position Rule position, from 1
	 * @return One key per condition plus the logic key
	 */
	public static List<String> desiredRuleKeys(Map<String, Object> rule, Integer position) {
		List<String> keys = new List<String>();
		Object criteria = rule.get('Criteria');
		if (!(criteria instanceof List<Object>)) {
			return keys;
		}
		String logic = null;
		for (Object crit : (List<Object>) criteria) {
			if (!(crit instanceof Map<String, Object>)) {
				continue;
			}
			Object critLogic = ((Map<String, Object>) crit).get('ConditionLogic');
			if (logic == null && critLogic != null) {
				logic = String.valueOf(critLogic);
			}
			for (Map<String, Object> c : sortedBy(((Map<String, Object>) crit).get('Conditions'), 'sequenceNumber')) {
				keys.add(conditionKey(position, c.get('variableName'), c.get('operator'), c.get('value')));
			}
		}
		if (!keys.isEmpty()) {
			keys.add(logicKey(position, logic, keys.size()));
		}
		return keys;
	}

	// getRuleset puts the rule logic in "expression" ("1 AND 2", "(1 OR 2) AND 3").
	@TestVisible
	static String logicKey(Integer position, String logic, Integer conditionCount) {
		return position + '|logic|' + WD_BreCompiler.normLogic(logic, conditionCount);
	}

	/**
	 * @description Compiled rules of a getRuleset answer, in rule order.
	 * @param getRulesetValue getRuleset return value
	 * @return Rules with ruleAPIName, expression and conditions
	 */
	public static List<Map<String, Object>> compiledRules(Map<String, Object> getRulesetValue) {
		Object raw = getRulesetValue.get('AllRulesData');
		if (!(raw instanceof String) || String.isBlank((String) raw)) {
			return new List<Map<String, Object>>();
		}
		Object parsed = JSON.deserializeUntyped((String) raw);
		if (!(parsed instanceof Map<String, Object>)) {
			return new List<Map<String, Object>>();
		}
		List<Map<String, Object>> rules = sortedBy(((Map<String, Object>) parsed).values(), 'ruleSequenceNumber');
		for (Map<String, Object> rule : rules) {
			fromApi(rule);
		}
		return rules;
	}

	static List<String> compiledKeys(List<Map<String, Object>> rules) {
		List<String> keys = new List<String>();
		for (Integer i = 0; i < rules.size(); i++) {
			keys.addAll(compiledRuleKeys(rules[i], i + 1));
		}
		return keys;
	}

	/**
	 * @description Comparable keys of one compiled rule, in the shape desiredRuleKeys returns.
	 * @param rule One rule of compiledRules
	 * @param position Rule position, from 1
	 * @return One key per condition plus the logic key
	 */
	public static List<String> compiledRuleKeys(Map<String, Object> rule, Integer position) {
		List<String> keys = new List<String>();
		for (Map<String, Object> c : sortedBy(rule.get('conditions'), 'sequence')) {
			keys.add(conditionKey(position, c.get('resource'), c.get('operator'), c.get('value')));
		}
		if (!keys.isEmpty()) {
			Object expression = rule.get('expression');
			keys.add(logicKey(position, expression == null ? null : String.valueOf(expression), keys.size()));
		}
		return keys;
	}

	// ConditionData says STITags_X / Equals / null where getRuleset says STITags.X / equals / ''.
	@TestVisible
	static String conditionKey(Integer position, Object variable, Object operator, Object value) {
		String val = value == null ? '' : String.valueOf(value).trim();
		if (val.equalsIgnoreCase('null')) {
			val = '';
		}
		String var = variable == null ? '' : String.valueOf(variable).replace('.', '_').toLowerCase();
		String op = operator == null ? '' : String.valueOf(operator).toLowerCase();
		return position + '|' + var + '|' + op + '|' + val;
	}

	static List<Map<String, Object>> sortedBy(Object rows, String field) {
		List<Map<String, Object>> out = new List<Map<String, Object>>();
		if (!(rows instanceof List<Object>)) {
			return out;
		}
		for (Object row : (List<Object>) rows) {
			if (!(row instanceof Map<String, Object>)) {
				continue;
			}
			Map<String, Object> item = (Map<String, Object>) row;
			Integer at = out.size();
			while (at > 0 && toInt(out[at - 1].get(field)) > toInt(item.get(field))) {
				at--;
			}
			if (at == out.size()) {
				out.add(item);
			} else {
				out.add(at, item);
			}
		}
		return out;
	}

	static Integer toInt(Object raw) {
		String text = raw == null ? '' : String.valueOf(raw);
		return text.isNumeric() ? Integer.valueOf(text) : 0;
	}

	/**
	 * @description ConditionData Rules in SequenceNumber order, source apiNames stripped.
	 * @param conditionJson ConditionData
	 * @return Rules; empty when the JSON has none
	 */
	public static List<Map<String, Object>> rulesOf(String conditionJson) {
		List<Map<String, Object>> out = new List<Map<String, Object>>();
		if (String.isBlank(conditionJson)) {
			return out;
		}
		Object parsed = JSON.deserializeUntyped(WD_RecordUtil.stripDfoApiNames(conditionJson));
		if (!(parsed instanceof Map<String, Object>)) {
			return out;
		}
		Object rules = ((Map<String, Object>) parsed).get('Rules');
		if (!(rules instanceof List<Object>)) {
			return out;
		}
		Map<Integer, List<Map<String, Object>>> bySequence = new Map<Integer, List<Map<String, Object>>>();
		for (Object rule : (List<Object>) rules) {
			if (rule instanceof Map<String, Object>) {
				Map<String, Object> row = (Map<String, Object>) rule;
				Integer seq = toInt(row.get('SequenceNumber'));
				if (!bySequence.containsKey(seq)) {
					bySequence.put(seq, new List<Map<String, Object>>());
				}
				bySequence.get(seq).add(row);
			}
		}
		List<Integer> order = new List<Integer>(bySequence.keySet());
		order.sort();
		for (Integer seq : order) {
			out.addAll(bySequence.get(seq));
		}
		return out;
	}

	static Session sessionFor(String instanceUrl, String accessToken) {
		String myDomain = trimSlash(instanceUrl);
		if (SESSIONS.containsKey(myDomain)) {
			return SESSIONS.get(myDomain);
		}
		String lightning = lightningHost(myDomain);
		String seedSid = accessToken;
		String recsession = recsessionUrl(myDomain, lightning, seedSid);
		if (recsession == null) {
			seedSid = frontdoorSid(myDomain, accessToken);
			recsession = seedSid == null ? null : recsessionUrl(myDomain, lightning, seedSid);
		}
		if (recsession == null) {
			throw new WD_Types.AppException(
				'Lightning session: ' + myDomain + '/visualforce/session did not hand off to Lightning. Re-authorize the connection.'
			);
		}
		String jar = CONSENT_COOKIES;
		String lightningSid;
		HttpResponse handoff;
		for (Integer attempt = 0; attempt < COOKIE_TRIES && String.isBlank(lightningSid); attempt++) {
			if (attempt > 0) {
				recsession = recsessionUrl(myDomain, lightning, seedSid);
			}
			if (recsession == null) {
				break;
			}
			handoff = send('GET', recsession, jar, null);
			lightningSid = cookiesOf(handoff).get('sid');
			String learned = withCookies(jar, cookiesOf(handoff));
			if (String.isBlank(lightningSid) && learned == jar) {
				break;
			}
			jar = learned;
		}
		if (String.isBlank(lightningSid)) {
			throw new WD_Types.AppException(
				'Lightning session: recsession set no sid cookie (status ' +
				(handoff == null ? null : handoff.getStatusCode()) + ', cookies ' +
				(handoff == null ? new Set<String>() : cookiesOf(handoff).keySet()) + ')'
			);
		}
		Session session = new Session();
		session.host = lightning;
		session.sid = lightningSid;
		HttpResponse app;
		for (Integer attempt = 0; attempt < COOKIE_TRIES && String.isBlank(session.token); attempt++) {
			app = send('GET', lightning + appPage(), jar + '; sid=' + lightningSid, null);
			session.token = csrfOf(cookiesOf(app));
			String learned = withCookies(jar, cookiesOf(app));
			if (String.isBlank(session.token) && learned == jar) {
				break;
			}
			jar = learned;
		}
		session.cookies = jar;
		session.fwuid = encodedValue(app.getBody(), 'fwuid');
		session.appUid = encodedValue(app.getBody(), EncodingUtil.urlEncode(appMarkup(), 'UTF-8'));
		if (String.isBlank(session.fwuid) || String.isBlank(session.token)) {
			throw new WD_Types.AppException(
				'Lightning session: one.app status ' + app.getStatusCode() + ' fwuid=' + String.isNotBlank(session.fwuid) +
				' csrf=' + String.isNotBlank(session.token) + ' cookies ' + cookiesOf(app).keySet()
			);
		}
		SESSIONS.put(myDomain, session);
		return session;
	}

	static String csrfOf(Map<String, String> cookies) {
		for (String name : cookies.keySet()) {
			if (name.startsWith('__Host-ERIC_')) {
				return EncodingUtil.urlDecode(cookies.get(name), 'UTF-8');
			}
		}
		return null;
	}

	@TestVisible
	static String withCookies(String jar, Map<String, String> received) {
		String out = jar;
		for (String name : received.keySet()) {
			if (name == 'sid' || name.startsWith('__Host-ERIC_')) {
				continue;
			}
			if (!('; ' + out).contains('; ' + name + '=')) {
				out += '; ' + name + '=' + received.get(name);
			}
		}
		return out;
	}

	static String recsessionUrl(String myDomain, String lightning, String sid) {
		HttpResponse res = send(
			'GET',
			myDomain + '/visualforce/session?url=' + EncodingUtil.urlEncode(lightning + appPage(), 'UTF-8'),
			'sid=' + sid,
			null
		);
		String location = res.getHeader('Location');
		if (res.getStatusCode() >= 300 && res.getStatusCode() < 400 && location != null && location.contains('/visualforce/recsession')) {
			return location.startsWith('http') ? location : lightning + location;
		}
		return null;
	}

	static String frontdoorSid(String myDomain, String accessToken) {
		HttpResponse res = send(
			'GET',
			myDomain + '/secur/frontdoor.jsp?sid=' + EncodingUtil.urlEncode(accessToken, 'UTF-8') + '&retURL=%2Fhome%2Fhome.jsp',
			null,
			null
		);
		String sid = cookiesOf(res).get('sid');
		if (String.isNotBlank(sid)) {
			return sid;
		}
		Matcher m = Pattern.compile('[?&]sid=([^&"\'\\\\]+)').matcher(res.getBody() == null ? '' : res.getBody());
		return m.find() ? m.group(1) : null;
	}

	static Map<String, Object> invoke(Session session, String action, Map<String, Object> params) {
		return actionResult(action, post(session, action, new List<Map<String, Object>>{ params }));
	}

	static List<Map<String, Object>> invokeMany(Session session, String action, List<Map<String, Object>> paramsList) {
		return actionResults(action, post(session, action, paramsList), paramsList.size());
	}

	static HttpResponse post(Session session, String action, List<Map<String, Object>> paramsList) {
		List<Object> actions = new List<Object>();
		String descriptor = 'serviceComponent://' + setting(WD_Rule_Api__mdt.Controller__c, CONTROLLER) + '/ACTION$' + actionName(action);
		for (Integer i = 0; i < paramsList.size(); i++) {
			actions.add(
				new Map<String, Object>{
					'id' => (i + 1) + ';a',
					'descriptor' => descriptor,
					'callingDescriptor' => 'UNKNOWN',
					'params' => toApi(paramsList[i])
				}
			);
		}
		Map<String, Object> message = new Map<String, Object>{ 'actions' => actions };
		Map<String, Object> context = new Map<String, Object>{
			'mode' => 'PROD',
			'fwuid' => session.fwuid,
			'app' => setting(WD_Rule_Api__mdt.App_Name__c, APP_NAME),
			'loaded' => new Map<String, Object>{ appMarkup() => session.appUid },
			'dn' => new List<Object>(),
			'globals' => new Map<String, Object>(),
			'uad' => false
		};
		String body =
			'message=' + EncodingUtil.urlEncode(JSON.serialize(message), 'UTF-8') +
			'&aura.context=' + EncodingUtil.urlEncode(JSON.serialize(context), 'UTF-8') +
			'&aura.pageURI=' + EncodingUtil.urlEncode(appPage(), 'UTF-8') +
			'&aura.token=' + EncodingUtil.urlEncode(session.token, 'UTF-8');
		return send('POST', session.host + setting(WD_Rule_Api__mdt.Aura_Path__c, AURA_PATH), session.cookies + '; sid=' + session.sid, body);
	}

	@TestVisible
	static String setting(Schema.SObjectField field, String fallback) {
		if (settings == null) {
			WD_Rule_Api__mdt row = WD_Rule_Api__mdt.getInstance('Default');
			settings = row == null ? new WD_Rule_Api__mdt() : row;
		}
		Object value = settings.get(field);
		return value == null || String.isBlank(String.valueOf(value)) ? fallback : String.valueOf(value).trim();
	}

	@TestVisible
	static String actionName(String action) {
		if (action == 'createRules') {
			return setting(WD_Rule_Api__mdt.Create_Action__c, action);
		}
		if (action == 'editRule') {
			return setting(WD_Rule_Api__mdt.Edit_Action__c, action);
		}
		if (action == 'getRuleset') {
			return setting(WD_Rule_Api__mdt.Read_Action__c, action);
		}
		return action;
	}

	static String appPage() {
		return setting(WD_Rule_Api__mdt.App_Page__c, ONE_APP);
	}

	static String appMarkup() {
		return 'APPLICATION@markup://' + setting(WD_Rule_Api__mdt.App_Name__c, APP_NAME);
	}

	// Built-in input/output name to the name Salesforce uses now, from Name_Overrides__c.
	@TestVisible
	static Map<String, String> renamedNames() {
		if (renamed != null) {
			return renamed;
		}
		renamed = new Map<String, String>();
		String raw = setting(WD_Rule_Api__mdt.Name_Overrides__c, '');
		if (String.isBlank(raw)) {
			return renamed;
		}
		Object parsed;
		try {
			parsed = JSON.deserializeUntyped(raw);
		} catch (Exception ex) {
			parsed = null;
		}
		if (!(parsed instanceof Map<String, Object>)) {
			renamed = null;
			throw new WD_Types.AppException(
				'Lightning rules: WD_Rule_Api__mdt Default Name Overrides must be a JSON object like {"recordId":"newName"}'
			);
		}
		for (String key : ((Map<String, Object>) parsed).keySet()) {
			Object value = ((Map<String, Object>) parsed).get(key);
			if (value != null && String.isNotBlank(String.valueOf(value))) {
				renamed.put(key, String.valueOf(value).trim());
			}
		}
		return renamed;
	}

	@TestVisible
	static Map<String, Object> toApi(Map<String, Object> params) {
		Map<String, String> names = renamedNames();
		if (names.isEmpty() || params == null) {
			return params;
		}
		Map<String, Object> out = new Map<String, Object>();
		for (String key : params.keySet()) {
			out.put(names.containsKey(key) ? names.get(key) : key, params.get(key));
		}
		return out;
	}

	@TestVisible
	static Map<String, Object> fromApi(Map<String, Object> value) {
		Map<String, String> names = renamedNames();
		if (names.isEmpty() || value == null) {
			return value;
		}
		for (String key : names.keySet()) {
			String now = names.get(key);
			if (!value.containsKey(key) && value.containsKey(now)) {
				value.put(key, value.get(now));
			}
		}
		return value;
	}

	@TestVisible
	static Map<String, Object> actionResult(String action, HttpResponse res) {
		Map<String, Object> first = (Map<String, Object>) actionsOf(action, res)[0];
		if (first.get('state') != 'SUCCESS') {
			throw new WD_Types.AppException(
				'Lightning ' + action + ' ' + first.get('state') + ': ' + JSON.serialize(first.get('error')).left(300)
			);
		}
		Object value = first.get('returnValue');
		return value instanceof Map<String, Object> ? fromApi((Map<String, Object>) value) : new Map<String, Object>();
	}

	@TestVisible
	static List<Map<String, Object>> actionResults(String action, HttpResponse res, Integer expected) {
		List<Map<String, Object>> out = new List<Map<String, Object>>();
		for (Integer i = 0; i < expected; i++) {
			out.add(null);
		}
		for (Object row : actionsOf(action, res)) {
			Map<String, Object> act = (Map<String, Object>) row;
			String id = String.valueOf(act.get('id'));
			Integer at = toInt(id == null ? '' : id.substringBefore(';')) - 1;
			Object value = act.get('returnValue');
			if (at >= 0 && at < expected && act.get('state') == 'SUCCESS' && value instanceof Map<String, Object>) {
				out[at] = fromApi((Map<String, Object>) value);
			}
		}
		return out;
	}

	static List<Object> actionsOf(String action, HttpResponse res) {
		String raw = res.getBody() == null ? '' : res.getBody();
		Integer start = raw.indexOf('{');
		if (res.getStatusCode() != 200 || start < 0) {
			throw new WD_Types.AppException('Lightning ' + action + ' HTTP ' + res.getStatusCode() + ': ' + raw.left(300));
		}
		Map<String, Object> envelope;
		try {
			String trimmed = raw.substring(start);
			Integer tail = trimmed.lastIndexOf('}');
			envelope = (Map<String, Object>) JSON.deserializeUntyped(trimmed.substring(0, tail + 1));
		} catch (Exception ex) {
			throw new WD_Types.AppException('Lightning ' + action + ' unreadable response: ' + raw.left(300));
		}
		List<Object> actions = (List<Object>) envelope.get('actions');
		if (actions == null || actions.isEmpty()) {
			throw new WD_Types.AppException('Lightning ' + action + ' rejected: ' + raw.left(300));
		}
		return actions;
	}

	static HttpResponse send(String method, String url, String cookie, String formBody) {
		HttpRequest req = new HttpRequest();
		req.setMethod(method);
		req.setEndpoint(url);
		req.setTimeout(60000);
		if (String.isNotBlank(cookie)) {
			req.setHeader('Cookie', cookie);
		}
		if (formBody != null) {
			req.setHeader('Content-Type', 'application/x-www-form-urlencoded; charset=UTF-8');
			req.setBody(formBody);
		}
		return new Http().send(req);
	}

	@TestVisible
	static Map<String, String> cookiesOf(HttpResponse res) {
		Map<String, String> out = new Map<String, String>();
		for (String key : res.getHeaderKeys()) {
			if (key == null || !key.equalsIgnoreCase('Set-Cookie')) {
				continue;
			}
			String raw = res.getHeader(key);
			if (String.isBlank(raw)) {
				continue;
			}
			// Several Set-Cookie headers may arrive comma-joined; Expires dates also contain commas.
			for (String part : raw.split(',\\s*(?=[^;=\\s,]+=)')) {
				String pair = part.substringBefore(';');
				String name = pair.substringBefore('=').trim();
				if (String.isNotBlank(name)) {
					out.put(name, pair.substringAfter('='));
				}
			}
		}
		return out;
	}

	@TestVisible
	static String encodedValue(String html, String encodedKey) {
		if (String.isBlank(html)) {
			return null;
		}
		Matcher m = Pattern.compile('%22' + Pattern.quote(encodedKey) + '%22%3A%22([^%]+)%22').matcher(html);
		return m.find() ? m.group(1) : null;
	}

	@TestVisible
	static String lightningHost(String myDomain) {
		if (!myDomain.contains('.my.salesforce.com')) {
			throw new WD_Types.AppException('Lightning session: cannot derive Lightning host from ' + myDomain);
		}
		return myDomain.replace('.my.salesforce.com', '.lightning.force.com');
	}

	static String trimSlash(String url) {
		String out = url == null ? '' : url.trim();
		while (out.endsWith('/')) {
			out = out.removeEnd('/');
		}
		return out;
	}
}
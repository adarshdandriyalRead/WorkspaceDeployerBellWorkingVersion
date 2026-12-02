/**
 * Remote-org port: REST query/insert/update through a Named Credential.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 * @description Bearer token from WD_Org_Connection__c; endpoint is callout:NC.
 */
public with sharing class WD_RemoteOrgPort implements WD_OrgPort, WD_LightningRules {
	final String namedCredential;
	final String accessToken;
	final String apiVersion;
	final String instanceUrl;
	final Map<String, Set<String>> fieldCache = new Map<String, Set<String>>();

	/**
	 * @description Binds this port to one authorized connection.
	 * @param namedCredentialName Named Credential developer name
	 * @param token Bearer access token
	 * @param version REST version like 66.0
	 */
	public WD_RemoteOrgPort(String namedCredentialName, String token, String version) {
		this(namedCredentialName, token, version, null);
	}

	/**
	 * @description Binds this port and keeps the My Domain URL for Lightning-only actions.
	 * @param namedCredentialName Named Credential developer name
	 * @param token Bearer access token
	 * @param version REST version like 66.0
	 * @param myDomainUrl Target My Domain URL
	 */
	public WD_RemoteOrgPort(String namedCredentialName, String token, String version, String myDomainUrl) {
		namedCredential = namedCredentialName;
		accessToken = token;
		apiVersion = floorVersion(version);
		instanceUrl = myDomainUrl;
	}

	/**
	 * @description Mints ScenarioRuleId through Lightning createRules (REST writes never mint it).
	 * @param scenarioId Target ProductFulfillmentScenario Id
	 * @param conditionJson ConditionData to compile
	 * @return New Ruleset Id
	 */
	public String mintScenarioRule(String scenarioId, String conditionJson) {
		if (String.isBlank(instanceUrl)) {
			throw new WD_Types.AppException('Lightning createRules: connection has no Instance URL');
		}
		return WD_LightningRuleMinter.createScenarioRule(instanceUrl, accessToken, scenarioId, conditionJson);
	}

	/**
	 * @description Re-saves the scenario's existing Lightning rules so they match ConditionData.
	 * @param scenarioId Target ProductFulfillmentScenario Id
	 * @param conditionJson ConditionData the rules must match
	 * @return already-matches, created-rule Id, or rebuilt-rule counts
	 */
	public String syncScenarioRule(String scenarioId, String conditionJson) {
		if (String.isBlank(instanceUrl)) {
			throw new WD_Types.AppException('Lightning editRule: connection has no Instance URL');
		}
		return WD_LightningRuleMinter.syncScenarioRules(instanceUrl, accessToken, scenarioId, conditionJson);
	}

	/**
	 * @description Compiled Lightning rule keys per scenario, or null when the connection has no Instance URL.
	 * @param scenarioIds Target ProductFulfillmentScenario Ids
	 * @return Scenario Id to condition keys
	 */
	public Map<String, List<String>> lightningRuleKeys(List<String> scenarioIds) {
		return lightningRuleKeys(scenarioIds, false);
	}

	/**
	 * @description Compiled Lightning rule keys per scenario or step, or null when the connection has no Instance URL.
	 * @param recordIds Target ProductFulfillmentScenario or FulfillmentStepDefinition Ids
	 * @param resumeOn True for the step Resume On rules
	 * @return Record Id to condition keys
	 */
	public Map<String, List<String>> lightningRuleKeys(List<String> recordIds, Boolean resumeOn) {
		if (String.isBlank(instanceUrl)) {
			return null;
		}
		return WD_LightningRuleMinter.ruleKeys(instanceUrl, accessToken, recordIds, resumeOn);
	}

	/**
	 * @description Makes the step's Execution or Resume On Lightning rules match its condition JSON.
	 * @param stepId Target FulfillmentStepDefinition Id
	 * @param conditionJson ExecuteOnConditionData or ResumeOnConditionData
	 * @param resumeOn True for Resume On
	 * @return already-matches, created-rule Id, or rebuilt-rule counts
	 */
	public String syncStepRule(String stepId, String conditionJson, Boolean resumeOn) {
		if (String.isBlank(instanceUrl)) {
			throw new WD_Types.AppException('Lightning editRule: connection has no Instance URL');
		}
		return WD_LightningRuleMinter.syncRules(instanceUrl, accessToken, stepId, conditionJson, resumeOn);
	}

	static String floorVersion(String version) {
		String ver = String.isBlank(version) ? WD_Constants.API_VERSION : version;
		try {
			if (Decimal.valueOf(ver) < 67) {
				return WD_Constants.API_VERSION;
			}
		} catch (Exception ignore) {
			return WD_Constants.API_VERSION;
		}
		return ver;
	}

	String versionFor(String objectApi, Map<String, Object> fields) {
		if (isDroConditionObject(objectApi) || hasConditionField(fields)) {
			return conditionVersion();
		}
		return restVersion();
	}

	// DRO mints RuleSets from ConditionData from 67.0 on, so condition writes never go below it.
	String conditionVersion() {
		return higherVersion(WD_Constants.CONDITION_API_VERSION, restVersion());
	}

	/** @description Newest REST version per Named Credential, so each org is asked once per transaction. */
	static final Map<String, String> NEWEST_VERSION = new Map<String, String>();

	// Salesforce only exposes a field from the API version it shipped in (CustomScope needs 68.0), so the port
	// talks to each org at the newest version it offers and never below the configured one.
	String restVersion() {
		if (!NEWEST_VERSION.containsKey(namedCredential)) {
			NEWEST_VERSION.put(namedCredential, newestVersion());
		}
		return higherVersion(apiVersion, NEWEST_VERSION.get(namedCredential));
	}

	String newestVersion() {
		try {
			HttpResponse res = send('GET', '/services/data/', null);
			Object parsed = res.getStatusCode() >= 300 ? null : JSON.deserializeUntyped(res.getBody());
			String best = null;
			for (Object entry : parsed instanceof List<Object> ? (List<Object>) parsed : new List<Object>()) {
				Object ver = entry instanceof Map<String, Object> ? ((Map<String, Object>) entry).get('version') : null;
				best = higherVersion(best, ver == null ? null : String.valueOf(ver));
			}
			return best;
		} catch (Exception ex) {
			return null;
		}
	}

	@TestVisible
	static String higherVersion(String left, String right) {
		Decimal l = versionNumber(left);
		Decimal r = versionNumber(right);
		if (r == null) {
			return left;
		}
		return l == null || r > l ? right : left;
	}

	static Decimal versionNumber(String ver) {
		try {
			return String.isBlank(ver) ? null : Decimal.valueOf(ver);
		} catch (Exception ex) {
			return null;
		}
	}

	static Boolean hasConditionField(Map<String, Object> fields) {
		return fields != null &&
			(fields.containsKey('ConditionData') ||
			fields.containsKey('ExecuteOnConditionData') ||
			fields.containsKey('ResumeOnConditionData'));
	}

	static Boolean isDroConditionObject(String objectApi) {
		return objectApi == 'ProductFulfillmentScenario' ||
			objectApi == 'FulfillmentStepDefinition' ||
			objectApi == 'ProductFulfillmentDecompRule' ||
			objectApi == 'FulfillmentTaskAssignmentRule';
	}

	/**
	 * @description REST query including nextRecordsUrl recursion.
	 * @param soql Query text
	 * @return Flattened rows
	 */
	public List<Map<String, Object>> query(String soql) {
		String path =
			'/services/data/v' +
			restVersion() +
			'/query/?q=' +
			EncodingUtil.urlEncode(WD_KeyField.forOrg(this, soql), 'UTF-8');
		return collect(path, new List<Map<String, Object>>(), 0);
	}

	/**
	 * @description Runs several SOQL queries in one Composite Batch round trip, then pages each through
	 * nextRecordsUrl. Falls back to one query per call when the org does not answer the batch.
	 * @param soqls Query texts
	 * @return Rows per query, in the same order
	 */
	public List<List<Map<String, Object>>> queryMany(List<String> soqls) {
		List<List<Map<String, Object>>> out = new List<List<Map<String, Object>>>();
		if (soqls == null || soqls.isEmpty()) {
			return out;
		}
		List<String> urls = new List<String>();
		for (String soql : soqls) {
			urls.add('v' + restVersion() + '/query/?q=' + EncodingUtil.urlEncode(WD_KeyField.forOrg(this, soql), 'UTF-8'));
		}
		List<Object> results = batchGet(urls);
		if (results == null) {
			for (String soql : soqls) {
				out.add(query(soql));
			}
			return out;
		}
		for (Integer i = 0; i < soqls.size(); i++) {
			Map<String, Object> body = subResult(results[i], 'query');
			List<Map<String, Object>> acc = new List<Map<String, Object>>();
			appendRecords(acc, (List<Object>) body.get('records'));
			if (body.get('done') != true) {
				collect((String) body.get('nextRecordsUrl'), acc, 1);
			}
			out.add(acc);
		}
		return out;
	}

	/**
	 * @description Loads the describes this port has not cached yet in one Composite Batch round trip.
	 * @param objectApis sObject API names
	 */
	public void prefetchDescribes(List<String> objectApis) {
		List<String> wanted = new List<String>();
		List<String> urls = new List<String>();
		for (String objectApi : objectApis == null ? new List<String>() : objectApis) {
			if (String.isBlank(objectApi) || fieldCache.containsKey(objectApi) || wanted.contains(objectApi)) {
				continue;
			}
			String ver = isDroConditionObject(objectApi) ? conditionVersion() : restVersion();
			wanted.add(objectApi);
			urls.add('v' + ver + '/sobjects/' + objectApi + '/describe');
		}
		if (wanted.size() < 2) {
			return;
		}
		List<Object> results = batchGet(urls);
		if (results == null) {
			return;
		}
		for (Integer i = 0; i < wanted.size(); i++) {
			Map<String, Object> sub = results[i] instanceof Map<String, Object>
				? (Map<String, Object>) results[i]
				: new Map<String, Object>();
			if (toInt(sub.get('statusCode')) < 300 && sub.get('result') instanceof Map<String, Object>) {
				parseDescribe(wanted[i], JSON.serialize(sub.get('result')));
			}
		}
	}

	/** @description Composite Batch allows 25 subrequests per call. */
	static final Integer BATCH_LIMIT = 25;

	// Null when the batch endpoint answers with something other than a results list; callers then go one by one.
	List<Object> batchGet(List<String> urls) {
		List<Object> results = new List<Object>();
		for (Integer start = 0; start < urls.size(); start += BATCH_LIMIT) {
			List<Object> requests = new List<Object>();
			for (Integer i = start; i < Math.min(start + BATCH_LIMIT, urls.size()); i++) {
				requests.add(new Map<String, Object>{ 'method' => 'GET', 'url' => urls[i] });
			}
			HttpResponse res = send(
				'POST',
				'/services/data/v' + restVersion() + '/composite/batch',
				JSON.serialize(new Map<String, Object>{ 'batchRequests' => requests, 'haltOnError' => false })
			);
			if (res.getStatusCode() == 401) {
				throw new WD_Types.AppException(
					'Remote org session expired. Open Org status → Authorize. Paste a fresh Access Token and Instance URL from sf org display, then Connect with access token.'
				);
			}
			Object part;
			try {
				part = res.getStatusCode() >= 300 ? null : parseObject(res.getBody()).get('results');
			} catch (JSONException ex) {
				part = null;
			}
			if (!(part instanceof List<Object>) || ((List<Object>) part).size() != requests.size()) {
				return null;
			}
			results.addAll((List<Object>) part);
		}
		return results;
	}

	static Map<String, Object> subResult(Object raw, String action) {
		Map<String, Object> sub = raw instanceof Map<String, Object> ? (Map<String, Object>) raw : new Map<String, Object>();
		Object result = sub.get('result');
		if (toInt(sub.get('statusCode')) >= 300 || !(result instanceof Map<String, Object>)) {
			throw new WD_Types.AppException(errorMessage(JSON.serialize(result), action));
		}
		return (Map<String, Object>) result;
	}

	/**
	 * @description POST /sobjects/{type}/
	 * @param objectApi sObject API name
	 * @param fields Field map
	 * @return New Id
	 */
	public String createRecord(String objectApi, Map<String, Object> fields) {
		String path = '/services/data/v' + versionFor(objectApi, fields) + '/sobjects/' + objectApi + '/';
		HttpResponse res = send('POST', path, JSON.serialize(keepWritable(objectApi, fields, true)));
		Map<String, Object> body = parseObject(res.getBody());
		if (res.getStatusCode() >= 300) {
			throw new WD_Types.AppException(errorMessage(res.getBody(), 'create ' + objectApi));
		}
		return body == null ? null : (String) body.get('id');
	}

	/**
	 * @description PATCH /sobjects/{type}/{id}
	 * @param objectApi sObject API name
	 * @param recordId Target Id
	 * @param fields Delta fields
	 */
	public void updateRecord(String objectApi, String recordId, Map<String, Object> fields) {
		String path = '/services/data/v' + versionFor(objectApi, fields) + '/sobjects/' + objectApi + '/' + recordId;
		HttpResponse res = send('PATCH', path, JSON.serialize(keepWritable(objectApi, fields, false)));
		if (res.getStatusCode() >= 300) {
			throw new WD_Types.AppException(errorMessage(res.getBody(), 'update ' + objectApi));
		}
	}

	/**
	 * @description DELETE /sobjects/{type}/{id}
	 * @param objectApi sObject API name
	 * @param recordId Target Id
	 */
	public void deleteRecord(String objectApi, String recordId) {
		String path = '/services/data/v' + restVersion() + '/sobjects/' + objectApi + '/' + recordId;
		HttpResponse res = send('DELETE', path, null);
		if (res.getStatusCode() >= 300) {
			throw new WD_Types.AppException(errorMessage(res.getBody(), 'delete ' + objectApi));
		}
	}

	/** @description sObject Collections accept 200 records per call. */
	static final Integer COLLECTION_LIMIT = 200;

	/**
	 * @description sObject Collections create or update with partial success, 200 rows per call.
	 * @param objectApi sObject API name
	 * @param rows Field maps; update rows carry Id
	 * @param forCreate True for POST create, false for PATCH update
	 * @return One result per row, in order: id, success, message
	 */
	public List<Map<String, Object>> saveMany(String objectApi, List<Map<String, Object>> rows, Boolean forCreate) {
		List<Map<String, Object>> out = new List<Map<String, Object>>();
		if (rows == null || rows.isEmpty()) {
			return out;
		}
		for (Integer start = 0; start < rows.size(); start += COLLECTION_LIMIT) {
			List<Object> records = new List<Object>();
			for (Integer i = start; i < Math.min(start + COLLECTION_LIMIT, rows.size()); i++) {
				Map<String, Object> rec = keepWritable(objectApi, rows[i], forCreate == true);
				if (forCreate != true) {
					rec.put('Id', rows[i].get('Id'));
				}
				rec.put('attributes', new Map<String, Object>{ 'type' => objectApi });
				records.add(rec);
			}
			HttpResponse res = send(
				forCreate == true ? 'POST' : 'PATCH',
				'/services/data/v' + restVersion() + '/composite/sobjects',
				JSON.serialize(new Map<String, Object>{ 'allOrNone' => false, 'records' => records })
			);
			out.addAll(collectionResults(res, (forCreate == true ? 'create ' : 'update ') + objectApi));
		}
		return out;
	}

	/**
	 * @description sObject Collections delete with partial success, 200 Ids per call.
	 * @param ids Record Ids
	 * @return One result per Id, in order: id, success, message
	 */
	public List<Map<String, Object>> deleteMany(List<String> ids) {
		List<Map<String, Object>> out = new List<Map<String, Object>>();
		if (ids == null || ids.isEmpty()) {
			return out;
		}
		for (Integer start = 0; start < ids.size(); start += COLLECTION_LIMIT) {
			List<String> part = new List<String>();
			for (Integer i = start; i < Math.min(start + COLLECTION_LIMIT, ids.size()); i++) {
				part.add(ids[i]);
			}
			HttpResponse res = send(
				'DELETE',
				'/services/data/v' + restVersion() + '/composite/sobjects?allOrNone=false&ids=' + String.join(part, ','),
				null
			);
			out.addAll(collectionResults(res, 'delete'));
		}
		return out;
	}

	static List<Map<String, Object>> collectionResults(HttpResponse res, String action) {
		if (res.getStatusCode() == 401) {
			throw new WD_Types.AppException(
				'Remote org session expired. Open Org status → Authorize. Paste a fresh Access Token and Instance URL from sf org display, then Connect with access token.'
			);
		}
		if (res.getStatusCode() >= 300) {
			throw new WD_Types.AppException(errorMessage(res.getBody(), action));
		}
		Object parsed = JSON.deserializeUntyped(res.getBody());
		if (!(parsed instanceof List<Object>)) {
			throw new WD_Types.AppException(errorMessage(res.getBody(), action));
		}
		List<Map<String, Object>> out = new List<Map<String, Object>>();
		for (Object item : (List<Object>) parsed) {
			Map<String, Object> row = item instanceof Map<String, Object> ? (Map<String, Object>) item : new Map<String, Object>();
			List<String> messages = new List<String>();
			if (row.get('errors') instanceof List<Object>) {
				for (Object err : (List<Object>) row.get('errors')) {
					if (err instanceof Map<String, Object>) {
						messages.add(String.valueOf(((Map<String, Object>) err).get('message')));
					}
				}
			}
			out.add(
				new Map<String, Object>{
					'id' => row.get('id'),
					'success' => row.get('success') == true,
					'message' => String.join(messages, '; ')
				}
			);
		}
		return out;
	}

	/**
	 * @description Bulk API 2.0 update. Salesforce DRO mints RuleSet on UPDATE / bulk ingest, not REST INSERT.
	 * @param objectApi sObject API name
	 * @param recordId Target Id
	 * @param fields Fields to write, typically ConditionData
	 */
	public void ingestUpdate(String objectApi, String recordId, Map<String, Object> fields) {
		Map<String, Object> payload = keepWritable(objectApi, fields, false);
		payload.put('Id', recordId);
		ingestMany(objectApi, 'update', new List<Map<String, Object>>{ payload });
	}

	/**
	 * @description Bulk API 2.0 insert with ConditionData (Salesforce DRO API 67 path).
	 * @param objectApi sObject API name
	 * @param fields Create fields including ConditionData
	 * @return New Id
	 */
	public String ingestInsert(String objectApi, Map<String, Object> fields) {
		List<String> ids = ingestMany(objectApi, 'insert', new List<Map<String, Object>>{ fields });
		return ids.isEmpty() ? null : ids[0];
	}

	/**
	 * @description One Bulk API 2.0 job for many DRO condition rows.
	 * @param objectApi sObject API name
	 * @param operation insert or update
	 * @param rows Field maps
	 * @return New Ids for insert; empty for update
	 */
	public List<String> ingestMany(String objectApi, String operation, List<Map<String, Object>> rows) {
		if (rows == null || rows.isEmpty()) {
			return new List<String>();
		}
		Boolean forCreate = operation == 'insert';
		List<Map<String, Object>> payload = new List<Map<String, Object>>();
		for (Map<String, Object> row : rows) {
			Map<String, Object> kept = keepWritable(objectApi, row, forCreate);
			if (row != null && row.containsKey('Id')) {
				kept.put('Id', row.get('Id'));
			}
			payload.add(kept);
		}
		return runIngest(objectApi, operation, payload);
	}

	/**
	 * @description True only for a port made with asHost().
	 * @return Whether this port reads the app's own org
	 */
	public Boolean isHost() {
		return selfOrg;
	}

	Boolean selfOrg = false;

	/**
	 * @description Marks this port as reading the app's own org through its API, so host-only checks still apply.
	 * @return This port
	 */
	public WD_RemoteOrgPort asHost() {
		selfOrg = true;
		return this;
	}

	/**
	 * @description REST describe field names, cached per object on this port.
	 * @param objectApi sObject API name
	 * @return Lowercase names
	 */
	public Set<String> fieldNames(String objectApi) {
		loadDescribe(objectApi);
		return fieldCache.containsKey(objectApi) ? fieldCache.get(objectApi) : new Set<String>();
	}

	/**
	 * @description REST describe createable or updateable names.
	 * @param objectApi sObject API name
	 * @param forCreate Insert vs update
	 * @return Lowercase writable names
	 */
	public Set<String> writableFields(String objectApi, Boolean forCreate) {
		loadDescribe(objectApi);
		Map<String, Set<String>> cache = forCreate == true ? createableCache : updateableCache;
		return cache.containsKey(objectApi) ? cache.get(objectApi) : new Set<String>();
	}

	void loadDescribe(String objectApi) {
		if (String.isBlank(objectApi) || fieldCache.containsKey(objectApi)) {
			return;
		}
		String ver = isDroConditionObject(objectApi) ? conditionVersion() : restVersion();
		String path = '/services/data/v' + ver + '/sobjects/' + objectApi + '/describe';
		HttpResponse res = send('GET', path, null);
		if (res.getStatusCode() == 401) {
			throw new WD_Types.AppException(
				'Remote org session expired. Open Org status → Authorize. Paste a fresh Access Token and Instance URL from sf org display, then Connect with access token.'
			);
		}
		if (res.getStatusCode() >= 300) {
			throw new WD_Types.AppException(errorMessage(res.getBody(), 'describe ' + objectApi));
		}
		parseDescribe(objectApi, res.getBody());
	}

	Map<String, Object> keepWritable(String objectApi, Map<String, Object> fields, Boolean forCreate) {
		Map<String, Object> out = new Map<String, Object>();
		if (fields == null) {
			return out;
		}
		Map<String, Object> named = WD_KeyField.toOrg(fields);
		Set<String> allowed = writableFields(objectApi, forCreate);
		for (String fieldName : named.keySet()) {
			if (allowed.isEmpty() || allowed.contains(fieldName.toLowerCase())) {
				out.put(fieldName, named.get(fieldName));
			}
		}
		forceField(out, fields, 'ConditionData');
		forceField(out, fields, 'ExecuteOnConditionData');
		forceField(out, fields, 'ResumeOnConditionData');
		return out;
	}

	static void forceField(Map<String, Object> out, Map<String, Object> fields, String name) {
		if (fields != null && fields.containsKey(name)) {
			out.put(name, fields.get(name));
		}
	}

	final Map<String, Set<String>> createableCache = new Map<String, Set<String>>();
	final Map<String, Set<String>> updateableCache = new Map<String, Set<String>>();

	void parseDescribe(String objectApi, String body) {
		Set<String> names = new Set<String>();
		Set<String> createable = new Set<String>();
		Set<String> updateable = new Set<String>();
		Map<String, Object> described = parseObject(body);
		List<Object> fields = described == null ? null : (List<Object>) described.get('fields');
		if (fields != null) {
			for (Object field : fields) {
				if (!(field instanceof Map<String, Object>)) {
					continue;
				}
				Map<String, Object> row = (Map<String, Object>) field;
				String apiName = String.valueOf(row.get('name'));
				if (String.isBlank(apiName)) {
					continue;
				}
				String lower = apiName.toLowerCase();
				names.add(lower);
				if (row.get('createable') == true) {
					createable.add(lower);
				}
				if (row.get('updateable') == true) {
					updateable.add(lower);
				}
			}
		}
		fieldCache.put(objectApi, names);
		createableCache.put(objectApi, createable);
		updateableCache.put(objectApi, updateable);
	}

	List<Map<String, Object>> collect(String path, List<Map<String, Object>> acc, Integer depth) {
		if (depth > 8 || String.isBlank(path)) {
			return acc;
		}
		HttpResponse res = send('GET', path, null);
		if (res.getStatusCode() == 401) {
			throw new WD_Types.AppException(
				'Remote org session expired. Open Org status → Authorize. Paste a fresh Access Token and Instance URL from sf org display, then Connect with access token.'
			);
		}
		if (res.getStatusCode() >= 300) {
			throw new WD_Types.AppException(errorMessage(res.getBody(), 'query'));
		}
		Map<String, Object> body = parseObject(res.getBody());
		List<Object> records = body == null ? null : (List<Object>) body.get('records');
		appendRecords(acc, records);
		Boolean done = body == null || body.get('done') == true;
		if (done) {
			return acc;
		}
		String next = body == null ? null : (String) body.get('nextRecordsUrl');
		return collect(next, acc, depth + 1);
	}

	static void appendRecords(List<Map<String, Object>> acc, List<Object> records) {
		if (records == null) {
			return;
		}
		for (Object rec : records) {
			acc.add(WD_KeyField.fromOrg(WD_RecordUtil.flatten((Map<String, Object>) rec)));
		}
	}

	HttpResponse send(String method, String path, String jsonBody) {
		return send(method, path, jsonBody, 'application/json');
	}

	HttpResponse send(String method, String path, String jsonBody, String contentType) {
		HttpRequest req = new HttpRequest();
		req.setMethod(method);
		req.setEndpoint(endpoint(path));
		req.setHeader('Authorization', 'Bearer ' + accessToken);
		if (String.isNotBlank(contentType)) {
			req.setHeader('Content-Type', contentType);
		}
		req.setTimeout(120000);
		if (jsonBody != null) {
			req.setBody(jsonBody);
		}
		return new Http().send(req);
	}

	List<String> runIngest(String objectApi, String operation, List<Map<String, Object>> rows) {
		String ver = conditionVersion();
		String root = '/services/data/v' + ver + '/jobs/ingest';
		HttpResponse created = send(
			'POST',
			root,
			JSON.serialize(
				new Map<String, Object>{
					'object' => objectApi,
					'operation' => operation,
					'contentType' => 'CSV',
					'lineEnding' => 'LF'
				}
			)
		);
		if (created.getStatusCode() >= 300) {
			throw new WD_Types.AppException(errorMessage(created.getBody(), 'ingest create ' + objectApi));
		}
		String jobId = (String) parseObject(created.getBody()).get('id');
		if (String.isBlank(jobId)) {
			throw new WD_Types.AppException('ingest create ' + objectApi + ' returned no job id');
		}
		HttpResponse putCsv = send('PUT', root + '/' + jobId + '/batches', toCsv(rows), 'text/csv');
		if (putCsv.getStatusCode() >= 300) {
			throw new WD_Types.AppException(errorMessage(putCsv.getBody(), 'ingest upload ' + objectApi));
		}
		HttpResponse closed = send(
			'PATCH',
			root + '/' + jobId,
			JSON.serialize(new Map<String, Object>{ 'state' => 'UploadComplete' })
		);
		if (closed.getStatusCode() >= 300) {
			throw new WD_Types.AppException(errorMessage(closed.getBody(), 'ingest close ' + objectApi));
		}
		Map<String, Object> job = waitJob(root + '/' + jobId);
		String state = job == null ? '' : String.valueOf(job.get('state'));
		Integer failed = toInt(job == null ? null : job.get('numberRecordsFailed'));
		if (state == 'Failed' || state == 'Aborted' || failed > 0) {
			HttpResponse fail = send('GET', root + '/' + jobId + '/failedResults', null);
			throw new WD_Types.AppException(
				'ingest ' +
				objectApi +
				' ' +
				state +
				': ' +
				(fail.getBody() == null ? '' : fail.getBody())
			);
		}
		if (state != 'JobComplete') {
			throw new WD_Types.AppException('ingest ' + objectApi + ' timed out in state ' + state);
		}
		if (operation != 'insert') {
			return new List<String>();
		}
		HttpResponse ok = send('GET', root + '/' + jobId + '/successfulResults', null);
		if (ok.getStatusCode() >= 300) {
			throw new WD_Types.AppException(errorMessage(ok.getBody(), 'ingest results ' + objectApi));
		}
		List<String> ids = parseSuccessIds(ok.getBody());
		if (ids.isEmpty()) {
			throw new WD_Types.AppException('ingest insert ' + objectApi + ' returned no Id');
		}
		return ids;
	}

	Map<String, Object> waitJob(String jobPath) {
		Map<String, Object> job = new Map<String, Object>();
		for (Integer i = 0; i < 15; i++) {
			if (i > 0) {
				pauseMs(1000);
			}
			HttpResponse res = send('GET', jobPath, null);
			if (res.getStatusCode() >= 300) {
				throw new WD_Types.AppException(errorMessage(res.getBody(), 'ingest poll'));
			}
			job = parseObject(res.getBody());
			String state = String.valueOf(job.get('state'));
			if (state == 'JobComplete' || state == 'Failed' || state == 'Aborted') {
				return job;
			}
		}
		return job;
	}

	static void pauseMs(Integer ms) {
		Long until = Datetime.now().getTime() + ms;
		Integer spin = 0;
		while (Datetime.now().getTime() < until && Limits.getCpuTime() < 50000) {
			spin++;
		}
		if (spin < 0) {
			spin = 0;
		}
	}

	static Integer toInt(Object raw) {
		if (raw == null) {
			return 0;
		}
		if (raw instanceof Integer) {
			return (Integer) raw;
		}
		if (raw instanceof Decimal) {
			return ((Decimal) raw).intValue();
		}
		String text = String.valueOf(raw);
		if (String.isBlank(text) || text == 'null') {
			return 0;
		}
		return Integer.valueOf(text.contains('.') ? text.substringBefore('.') : text);
	}

	static String toCsv(List<Map<String, Object>> rows) {
		Set<String> names = new Set<String>();
		for (Map<String, Object> row : rows) {
			if (row != null) {
				names.addAll(row.keySet());
			}
		}
		List<String> headers = new List<String>(names);
		headers.sort();
		List<String> lines = new List<String>{ String.join(headers, ',') };
		for (Map<String, Object> row : rows) {
			List<String> cells = new List<String>();
			for (String header : headers) {
				cells.add(csvCell(row == null ? null : row.get(header)));
			}
			lines.add(String.join(cells, ','));
		}
		return String.join(lines, '\n') + '\n';
	}

	static String csvCell(Object raw) {
		if (raw == null) {
			return '';
		}
		return '"' + String.valueOf(raw).replace('"', '""') + '"';
	}

	static List<String> parseSuccessIds(String csv) {
		List<String> ids = new List<String>();
		if (String.isBlank(csv)) {
			return ids;
		}
		String text = csv.replace('\r\n', '\n').replace('\r', '\n');
		List<String> lines = text.split('\n');
		if (lines.isEmpty()) {
			return ids;
		}
		List<String> header = csvLine(lines[0]);
		Integer idx = -1;
		for (Integer i = 0; i < header.size(); i++) {
			if (header[i] == 'sf__Id' || header[i] == 'Id') {
				idx = i;
				break;
			}
		}
		if (idx < 0) {
			idx = 0;
		}
		for (Integer i = 1; i < lines.size(); i++) {
			if (String.isBlank(lines[i])) {
				continue;
			}
			List<String> cells = csvLine(lines[i]);
			if (idx < cells.size() && String.isNotBlank(cells[idx])) {
				ids.add(cells[idx]);
			}
		}
		return ids;
	}

	static List<String> csvLine(String line) {
		List<String> out = new List<String>();
		if (line == null) {
			return out;
		}
		Boolean inQ = false;
		String cur = '';
		for (Integer i = 0; i < line.length(); i++) {
			String ch = line.substring(i, i + 1);
			if (inQ) {
				if (ch == '"') {
					if (i + 1 < line.length() && line.substring(i + 1, i + 2) == '"') {
						cur += '"';
						i++;
					} else {
						inQ = false;
					}
				} else {
					cur += ch;
				}
			} else if (ch == '"') {
				inQ = true;
			} else if (ch == ',') {
				out.add(cur);
				cur = '';
			} else {
				cur += ch;
			}
		}
		out.add(cur);
		return out;
	}

	String endpoint(String path) {
		String suffix = path;
		if (suffix != null && suffix.startsWith('http')) {
			Integer idx = suffix.indexOf('/services/');
			suffix = idx < 0 ? suffix : suffix.substring(idx);
		}
		return 'callout:' + namedCredential + suffix;
	}

	static Map<String, Object> parseObject(String body) {
		if (String.isBlank(body)) {
			return new Map<String, Object>();
		}
		Object parsed = JSON.deserializeUntyped(body);
		if (parsed instanceof Map<String, Object>) {
			return (Map<String, Object>) parsed;
		}
		return new Map<String, Object>();
	}

	static String errorMessage(String body, String action) {
		if (String.isBlank(body)) {
			return 'Remote ' + action + ' failed';
		}
		try {
			Object parsed = JSON.deserializeUntyped(body);
			if (parsed instanceof List<Object>) {
				List<Object> arr = (List<Object>) parsed;
				if (!arr.isEmpty() && arr[0] instanceof Map<String, Object>) {
					Map<String, Object> first = (Map<String, Object>) arr[0];
					return action + ': ' + String.valueOf(first.get('message'));
				}
			}
		} catch (Exception ignore) {
			return action + ': ' + body;
		}
		return action + ': ' + body;
	}
}
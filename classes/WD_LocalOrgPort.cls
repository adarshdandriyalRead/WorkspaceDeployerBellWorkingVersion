/**
 * Host-org port: SOQL and DML in the app's own Salesforce org.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 * @description Used when source or target is the app host. Lightning rules go through this org's own
 * Lightning domain, so they need a job with no earlier write: Apex cannot call out with uncommitted work, and
 * Lightning cannot see rows this transaction has not committed.
 */
public with sharing class WD_LocalOrgPort implements WD_OrgPort, WD_LightningRules {
	String lightningToken;

	/**
	 * @description Mints the scenario Ruleset on this org through Lightning createRules.
	 * @param scenarioId ProductFulfillmentScenario Id
	 * @param conditionJson ConditionData to compile
	 * @return New Ruleset Id
	 */
	public String mintScenarioRule(String scenarioId, String conditionJson) {
		String token = lightningSession();
		try {
			return WD_LightningRuleMinter.createScenarioRule(domainUrl(), token, scenarioId, conditionJson);
		} catch (WD_Types.AppException ex) {
			throw withHint(ex);
		}
	}

	/**
	 * @description Re-saves the scenario's rules on this org so they match ConditionData.
	 * @param scenarioId ProductFulfillmentScenario Id
	 * @param conditionJson ConditionData the rules must match
	 * @return already-matches, created-rule Id, or rebuilt-rule counts
	 */
	public String syncScenarioRule(String scenarioId, String conditionJson) {
		String token = lightningSession();
		try {
			return WD_LightningRuleMinter.syncScenarioRules(domainUrl(), token, scenarioId, conditionJson);
		} catch (WD_Types.AppException ex) {
			throw withHint(ex);
		}
	}

	/**
	 * @description Compiled rule keys per scenario or step on this org.
	 * @param recordIds ProductFulfillmentScenario or FulfillmentStepDefinition Ids
	 * @param resumeOn True for the step Resume On rules
	 * @return Record Id to condition keys
	 */
	public Map<String, List<String>> lightningRuleKeys(List<String> recordIds, Boolean resumeOn) {
		String token = lightningSession();
		try {
			return WD_LightningRuleMinter.ruleKeys(domainUrl(), token, recordIds, resumeOn);
		} catch (WD_Types.AppException ex) {
			throw withHint(ex);
		}
	}

	/**
	 * @description Makes the step's Execution or Resume On rules on this org match its condition JSON.
	 * @param stepId FulfillmentStepDefinition Id
	 * @param conditionJson ExecuteOnConditionData or ResumeOnConditionData
	 * @param resumeOn True for Resume On
	 * @return already-matches, created-rule Id, or rebuilt-rule counts
	 */
	public String syncStepRule(String stepId, String conditionJson, Boolean resumeOn) {
		String token = lightningSession();
		try {
			return WD_LightningRuleMinter.syncRules(domainUrl(), token, stepId, conditionJson, resumeOn);
		} catch (WD_Types.AppException ex) {
			throw withHint(ex);
		}
	}

	String lightningSession() {
		if (Limits.getDmlStatements() > 0) {
			throw new WD_Types.AppException(
				'Lightning rules on this org must run before any write in the same job; the deploy saves them in the next batch'
			);
		}
		if (String.isBlank(lightningToken)) {
			lightningToken = WD_OrgGateway.hostLightningToken();
		}
		return lightningToken;
	}

	static String domainUrl() {
		return URL.getOrgDomainUrl().toExternalForm();
	}

	static WD_Types.AppException withHint(WD_Types.AppException ex) {
		String msg = ex.getMessage() == null ? '' : ex.getMessage();
		if (!msg.startsWith('Lightning session')) {
			return ex;
		}
		return new WD_Types.AppException(msg.removeEnd(' Re-authorize the connection.') + '. ' + WD_OrgGateway.HOST_LIGHTNING_HINT);
	}

	/**
	 * @description Local SOQL with relationship flattening.
	 * @param soql Query text
	 * @return Flattened rows
	 */
	public List<Map<String, Object>> query(String soql) {
		List<Map<String, Object>> rows = new List<Map<String, Object>>();
		if (String.isBlank(soql)) {
			return rows;
		}
		for (SObject sob : Database.query(WD_KeyField.forOrg(this, soql))) {
			rows.add(WD_KeyField.fromOrg(WD_RecordUtil.flattenSObject(sob)));
		}
		return rows;
	}

	/**
	 * @description Inserts a definition record in this org.
	 * @param objectApi sObject API name
	 * @param fields Field values
	 * @return New Id
	 */
	public String createRecord(String objectApi, Map<String, Object> fields) {
		SObject sob = newRecord(objectApi, keepWritable(objectApi, fields, true));
		SObjectAccessDecision dec = Security.stripInaccessible(AccessType.CREATABLE, new List<SObject>{ sob });
		List<SObject> safe = dec.getRecords();
		insert safe;
		return safe[0].Id;
	}

	/**
	 * @description Patches fields on an existing host record.
	 * @param objectApi sObject API name
	 * @param recordId Target Id
	 * @param fields Delta fields only
	 */
	public void updateRecord(String objectApi, String recordId, Map<String, Object> fields) {
		Map<String, Object> withId = keepWritable(objectApi, fields, false);
		withId.put('Id', recordId);
		SObject sob = newRecord(objectApi, withId);
		SObjectAccessDecision dec = Security.stripInaccessible(AccessType.UPDATABLE, new List<SObject>{ sob });
		update dec.getRecords();
	}

	/**
	 * @description Deletes a definition record in this org.
	 * @param objectApi sObject API name
	 * @param recordId Target Id
	 */
	public void deleteRecord(String objectApi, String recordId) {
		Schema.SObjectType token = Schema.getGlobalDescribe().get(objectApi);
		if (token == null || String.isBlank(recordId)) {
			throw new WD_Types.AppException('Cannot delete ' + objectApi);
		}
		SObject sob = token.newSObject(recordId);
		if (!token.getDescribe().isDeletable()) {
			throw new WD_Types.AppException('Cannot delete ' + objectApi);
		}
		delete sob;
	}

	/**
	 * @description Partial-success insert or update of many host records.
	 * @param objectApi sObject API name
	 * @param rows Field maps; update rows carry Id
	 * @param forCreate True for insert, false for update
	 * @return One result per row, in order: id, success, message
	 */
	public List<Map<String, Object>> saveMany(String objectApi, List<Map<String, Object>> rows, Boolean forCreate) {
		List<Map<String, Object>> out = new List<Map<String, Object>>();
		if (rows == null || rows.isEmpty()) {
			return out;
		}
		List<SObject> sobs = new List<SObject>();
		for (Map<String, Object> row : rows) {
			Map<String, Object> kept = keepWritable(objectApi, row, forCreate == true);
			if (forCreate != true) {
				kept.put('Id', row.get('Id'));
			}
			sobs.add(newRecord(objectApi, kept));
		}
		List<SObject> safe = Security.stripInaccessible(
				forCreate == true ? AccessType.CREATABLE : AccessType.UPDATABLE,
				sobs
			)
			.getRecords();
		List<Database.SaveResult> results = forCreate == true ? Database.insert(safe, false) : Database.update(safe, false);
		for (Database.SaveResult res : results) {
			out.add(new Map<String, Object>{ 'id' => res.getId(), 'success' => res.isSuccess(), 'message' => messages(res.getErrors()) });
		}
		return out;
	}

	/**
	 * @description Partial-success delete of many host records.
	 * @param ids Record Ids
	 * @return One result per Id, in order: id, success, message
	 */
	public List<Map<String, Object>> deleteMany(List<String> ids) {
		List<Map<String, Object>> out = new List<Map<String, Object>>();
		if (ids == null || ids.isEmpty()) {
			return out;
		}
		List<Id> typed = new List<Id>();
		for (String one : ids) {
			typed.add(Id.valueOf(one));
		}
		for (Database.DeleteResult res : Database.delete(typed, false)) {
			out.add(new Map<String, Object>{ 'id' => res.getId(), 'success' => res.isSuccess(), 'message' => messages(res.getErrors()) });
		}
		return out;
	}

	static String messages(List<Database.Error> errors) {
		List<String> out = new List<String>();
		for (Database.Error err : errors == null ? new List<Database.Error>() : errors) {
			out.add(err.getMessage());
		}
		return String.join(out, '; ');
	}

	/**
	 * @description Always true for this port.
	 * @return True
	 */
	public Boolean isHost() {
		return true;
	}

	/**
	 * @description Schema field names on the host org.
	 * @param objectApi sObject API name
	 * @return Lowercase names
	 */
	public Set<String> fieldNames(String objectApi) {
		if (String.isBlank(objectApi)) {
			return new Set<String>();
		}
		if (hostFields.containsKey(objectApi)) {
			return hostFields.get(objectApi);
		}
		Schema.SObjectType token = Schema.getGlobalDescribe().get(objectApi);
		Set<String> names = new Set<String>();
		if (token != null) {
			for (String fieldName : token.getDescribe().fields.getMap().keySet()) {
				names.add(fieldName.toLowerCase());
			}
		}
		hostFields.put(objectApi, names);
		return names;
	}

	/**
	 * @description Schema-createable or updateable field names (not FLS).
	 * @param objectApi sObject API name
	 * @param forCreate Insert vs update
	 * @return Lowercase writable names
	 */
	public Set<String> writableFields(String objectApi, Boolean forCreate) {
		Map<String, Set<String>> cache = forCreate == true ? hostCreateable : hostUpdateable;
		if (cache.containsKey(objectApi)) {
			return cache.get(objectApi);
		}
		Set<String> names = new Set<String>();
		Schema.SObjectType token = String.isBlank(objectApi) ? null : Schema.getGlobalDescribe().get(objectApi);
		if (token != null) {
			for (Schema.SObjectField field : token.getDescribe().fields.getMap().values()) {
				Schema.DescribeFieldResult d = field.getDescribe();
				if (forCreate == true ? d.isCreateable() : d.isUpdateable()) {
					names.add(d.getName().toLowerCase());
				}
			}
		}
		cache.put(objectApi, names);
		return names;
	}

	static Map<String, Set<String>> hostFields = new Map<String, Set<String>>();
	static Map<String, Set<String>> hostCreateable = new Map<String, Set<String>>();
	static Map<String, Set<String>> hostUpdateable = new Map<String, Set<String>>();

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
		return out;
	}

	static SObject newRecord(String objectApi, Map<String, Object> fields) {
		Schema.SObjectType token = Schema.getGlobalDescribe().get(objectApi);
		if (token == null) {
			throw new WD_Types.AppException('Unknown sObject ' + objectApi);
		}
		SObject sob = token.newSObject();
		if (fields == null) {
			return sob;
		}
		Map<String, Schema.SObjectField> fieldMap = token.getDescribe().fields.getMap();
		for (String fieldName : fields.keySet()) {
			putOne(sob, fieldMap, fieldName, fields.get(fieldName));
		}
		return sob;
	}

	static void putOne(SObject sob, Map<String, Schema.SObjectField> fieldMap, String fieldName, Object val) {
		if (!fieldMap.containsKey(fieldName) || fieldName.contains('.')) {
			return;
		}
		Schema.DisplayType kind = fieldMap.get(fieldName).getDescribe().getType();
		sob.put(fieldName, coerce(kind, val));
	}

	@TestVisible
	static Object coerce(Schema.DisplayType kind, Object val) {
		if (val == null) {
			return null;
		}
		if (kind == Schema.DisplayType.Boolean) {
			return val instanceof Boolean ? val : String.valueOf(val).toLowerCase() == 'true';
		}
		if (kind == Schema.DisplayType.Integer) {
			if (val instanceof Integer) {
				return (Integer) val;
			}
			if (val instanceof Decimal) {
				return ((Decimal) val).intValue();
			}
			return Integer.valueOf(String.valueOf(val).substringBefore('.'));
		}
		if (kind == Schema.DisplayType.Double || kind == Schema.DisplayType.Currency) {
			return val instanceof Decimal ? val : Decimal.valueOf(String.valueOf(val));
		}
		return val;
	}
}
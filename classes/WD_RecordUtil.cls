/**
 * Map flattening, SOQL quoting, and field compare helpers for workspace graphs.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 * @description Pure functions used by extract, diff, and deploy.
 */
public with sharing class WD_RecordUtil {
	static final Pattern SF_ID = Pattern.compile('[a-zA-Z0-9]{18}|[a-zA-Z0-9]{15}');

	/**
	 * @description Quotes a SOQL string literal.
	 * @param value Raw value
	 * @return Quoted escaped literal
	 */
	public static String soqlQuote(String value) {
		String raw = value == null ? '' : value;
		return '\'' + String.escapeSingleQuotes(raw) + '\'';
	}

	/**
	 * @description Hides access tokens and session Ids that a callout exception can echo back.
	 * @param text Message
	 * @return Message with tokens replaced
	 */
	public static String redactTokens(String text) {
		if (String.isBlank(text)) {
			return text;
		}
		return text.replaceAll('(?i)Bearer\\s+\\S+', 'Bearer [hidden]').replaceAll('00D[A-Za-z0-9]{12,15}![A-Za-z0-9._]+', '[session hidden]');
	}

	/**
	 * @description Runs several queries; a remote port sends them in one round trip.
	 * @param port Org port
	 * @param soqls Query texts
	 * @return Rows per query, in the same order
	 */
	public static List<List<Map<String, Object>>> queryAll(WD_OrgPort port, List<String> soqls) {
		if (port instanceof WD_RemoteOrgPort) {
			return ((WD_RemoteOrgPort) port).queryMany(soqls);
		}
		List<List<Map<String, Object>>> out = new List<List<Map<String, Object>>>();
		for (String soql : soqls) {
			out.add(port.query(soql));
		}
		return out;
	}

	/**
	 * @description Loads several describes in one round trip on a remote port; the host reads them locally.
	 * @param port Org port
	 * @param objectApis sObject API names
	 */
	public static void prefetchDescribes(WD_OrgPort port, List<String> objectApis) {
		if (port instanceof WD_RemoteOrgPort) {
			((WD_RemoteOrgPort) port).prefetchDescribes(objectApis);
		}
	}

	/**
	 * @description Only CREATE and UPDATE rows copy to the target; EXTRA is unlink-only and ORDER is information only.
	 * @param row Diff row
	 * @return True when deploy may apply the row
	 */
	public static Boolean isDeployable(WD_Diff_Item__c row) {
		return row != null &&
			(row.Change_Type__c == WD_Constants.CHANGE_CREATE || row.Change_Type__c == WD_Constants.CHANGE_UPDATE);
	}

	/**
	 * @description Moving a step to another swimlane or changing a dependency's scope changes how live orders run, so
	 * Select all deltas leaves these UPDATE rows for the user to tick.
	 * @param row Diff row
	 * @return True when the row must be ticked by hand
	 */
	public static Boolean isOptIn(WD_Diff_Item__c row) {
		if (row == null || row.Change_Type__c != WD_Constants.CHANGE_UPDATE || String.isBlank(row.Differing_Fields__c)) {
			return false;
		}
		return (row.Kind__c == 'Step' && row.Differing_Fields__c.contains('StepDefinitionGroupId')) ||
			(row.Kind__c == 'Dependency' &&
			(row.Differing_Fields__c.contains('DependencyScope') || row.Differing_Fields__c.contains('CustomScope')));
	}

	static final Pattern ID_SHAPE = Pattern.compile('[a-zA-Z0-9]{15}([a-zA-Z0-9]{3})?');

	/**
	 * @description True for a record Id. Ids differ between orgs, so such a value is re-pointed or left alone, never compared.
	 * @param value Field value
	 * @return Whether it is an Id
	 */
	public static Boolean looksLikeId(Object value) {
		if (!(value instanceof String)) {
			return value instanceof Id;
		}
		String text = (String) value;
		if (!ID_SHAPE.matcher(text).matches() || !text.containsAny('0123456789')) {
			return false;
		}
		try {
			Id.valueOf(text);
			return true;
		} catch (Exception ex) {
			return false;
		}
	}

	/**
	 * @description Field value whatever the case of its API name in the row.
	 * @param row Flattened row
	 * @param field Field API name, any case
	 * @return Value or null
	 */
	public static Object valueOf(Map<String, Object> row, String field) {
		String key = keyIn(row, field);
		return key == null ? null : row.get(key);
	}

	/**
	 * @description The row's own spelling of a field API name.
	 * @param row Flattened row
	 * @param field Field API name, any case
	 * @return Key in the row, or null
	 */
	public static String keyIn(Map<String, Object> row, String field) {
		if (row == null || field == null) {
			return null;
		}
		if (row.containsKey(field)) {
			return field;
		}
		for (String key : row.keySet()) {
			if (key.equalsIgnoreCase(field)) {
				return key;
			}
		}
		return null;
	}

	public static Boolean isBindOnly(List<WD_Diff_Item__c> selected) {
		if (selected == null || selected.isEmpty()) {
			return false;
		}
		for (WD_Diff_Item__c row : selected) {
			if (
				row.Kind__c != 'ScenarioRule' ||
				row.Change_Type__c != WD_Constants.CHANGE_UPDATE ||
				String.isBlank(row.Target_Id__c) ||
				String.isBlank(row.Source_Id__c)
			) {
				return false;
			}
		}
		return true;
	}

	/**
	 * @description Case-insensitive trim used as a match key.
	 * @param value Name or key
	 * @return Lowercased trimmed text
	 */
	public static String normKey(String value) {
		return value == null ? '' : value.trim().toLowerCase();
	}

	/**
	 * @description Trims Global_Key__c; blank becomes empty.
	 * @param value Global key
	 * @return Trimmed key
	 */
	public static String globKey(String value) {
		return value == null ? '' : value.trim();
	}

	/**
	 * @description 15-char Salesforce Id prefix used when REST mixes 15 and 18.
	 * @param recId Id value
	 * @return First 15 characters, or the original when shorter
	 */
	public static String id15(String recId) {
		if (String.isBlank(recId) || recId.length() < 15) {
			return recId == null ? '' : recId;
		}
		return recId.substring(0, 15);
	}

	/**
	 * @description Stores target Id under both the full and 15-char source Id.
	 * @param idMap Source-to-target map
	 * @param sourceId Source record Id
	 * @param targetId Target record Id
	 */
	public static void putIds(Map<String, String> idMap, String sourceId, String targetId) {
		if (idMap == null || String.isBlank(sourceId) || String.isBlank(targetId)) {
			return;
		}
		idMap.put(sourceId, targetId);
		String shortId = id15(sourceId);
		if (shortId != sourceId) {
			idMap.put(shortId, targetId);
		}
	}

	/**
	 * @description Looks up a remapped Id using 18- or 15-char keys.
	 * @param idMap Source-to-target map
	 * @param sourceId Source record Id
	 * @return Target Id or null
	 */
	public static String mappedId(Map<String, String> idMap, String sourceId) {
		if (idMap == null || String.isBlank(sourceId)) {
			return null;
		}
		String hit = idMap.get(sourceId);
		if (String.isNotBlank(hit)) {
			return hit;
		}
		return idMap.get(id15(sourceId));
	}

	/**
	 * @description Finds a graph row by 18- or 15-char Id.
	 * @param rows Graph rows
	 * @param recId Id to match
	 * @return Row or null
	 */
	public static Map<String, Object> rowById(List<Map<String, Object>> rows, String recId) {
		if (rows == null || String.isBlank(recId)) {
			return null;
		}
		String want = id15(recId);
		for (Map<String, Object> row : rows) {
			String sid = strVal(row, 'Id');
			// Apex == ignores case; 15-char Ids are case-sensitive (021cMAA and 021CMAQ are different records).
			if (sid != null && (sid.equals(recId) || id15(sid).equals(want))) {
				return row;
			}
		}
		return null;
	}

	/**
	 * @description Name plus swimlane group, used to match steps uniquely.
	 * @param row Graph row
	 * @return name or name|group
	 */
	public static String nameGroupKey(Map<String, Object> row) {
		String name = normKey(strVal(row, 'Name'));
		String grp = normKey(strVal(row, '_group'));
		return String.isBlank(grp) ? name : name + '|' + grp;
	}

	/**
	 * @description Scenario identity: swimlane + Name + ProductCode + Classification Code.
	 * @param row Scenario graph row
	 * @return Match key
	 */
	public static String scenarioIdentityKey(Map<String, Object> row) {
		return nameGroupKey(row) +
			'|' +
			normKey(strVal(row, 'Product.ProductCode')) +
			'|' +
			normKey(strVal(row, 'ProductClassification.Code'));
	}

	/**
	 * @description SOQL WHERE for one scenario Name on a swimlane, including product/class.
	 * @param name Scenario Name
	 * @param lane Group Name
	 * @param srcRow Source scenario
	 * @return WHERE body (no WHERE keyword)
	 */
	public static String scenarioMatchClause(String name, String lane, Map<String, Object> srcRow) {
		String product = strVal(srcRow, 'Product.ProductCode');
		String classCode = strVal(srcRow, 'ProductClassification.Code');
		String soql =
			'Name = ' +
			soqlQuote(name) +
			' AND FulfillmentStepDefnGroup.Name = ' +
			soqlQuote(lane);
		if (String.isBlank(product)) {
			soql += ' AND ProductId = null';
		} else {
			soql += ' AND Product.ProductCode = ' + soqlQuote(product);
		}
		if (String.isBlank(classCode)) {
			soql += ' AND ProductClassificationId = null';
		} else {
			soql += ' AND ProductClassification.Code = ' + soqlQuote(classCode);
		}
		return soql;
	}

	/**
	 * @description Error text when a dependency end cannot be remapped.
	 * @param srcRow Source dependency
	 * @param depId Remapped dependent step Id
	 * @param onId Remapped depends-on step Id
	 * @return Message including step names
	 */
	public static String missingDepEnds(Map<String, Object> srcRow, String depId, String onId) {
		List<String> missing = new List<String>();
		if (String.isBlank(depId)) {
			missing.add('dependent step "' + stepLabel(srcRow, 'FulfillmentStepDefinition') + '"');
		}
		if (String.isBlank(onId)) {
			missing.add('depends-on step "' + stepLabel(srcRow, 'DependsOnStepDefinition') + '"');
		}
		return 'Dependency skipped: ' + String.join(missing, ' and ') + ' is not on the target yet';
	}

	/**
	 * @description Error text when a target dependency already holds the Global_Key but links other steps.
	 * @param existing Target dependency row with both step lookups
	 * @param payload Remapped create payload
	 * @return Message, or null when both ends match
	 */
	public static String depEndsConflict(Map<String, Object> existing, Map<String, Object> payload) {
		Boolean sameDep = id15(strVal(existing, 'FulfillmentStepDefinitionId')) ==
			id15(strVal(payload, 'FulfillmentStepDefinitionId'));
		Boolean sameOn = id15(strVal(existing, 'DependsOnStepDefinitionId')) ==
			id15(strVal(payload, 'DependsOnStepDefinitionId'));
		if (sameDep && sameOn) {
			return null;
		}
		return WD_KeyField.name() + ' is already on target dependency ' + strVal(existing, 'Id') + ' linking ' +
			stepLabel(existing, 'DependsOnStepDefinition') + ' → ' + stepLabel(existing, 'FulfillmentStepDefinition') +
			'. A dependency cannot move to another step: re-key or remove that record, then deploy again';
	}

	static String stepLabel(Map<String, Object> srcRow, String rel) {
		String name = strVal(srcRow, rel + '.Name');
		String grp = strVal(srcRow, rel + '.StepDefinitionGroup.Name');
		if (String.isBlank(name)) {
			name = '(unknown)';
		}
		return String.isBlank(grp) ? name : name + ' (' + grp + ')';
	}

	/**
	 * @description Reads a string from a loosely typed graph row.
	 * @param row Record map
	 * @param field Field name
	 * @return String or empty
	 */
	public static String strVal(Map<String, Object> row, String field) {
		if (row == null || !row.containsKey(field) || row.get(field) == null) {
			return '';
		}
		return String.valueOf(row.get(field));
	}

	/**
	 * @description True when two field values should be treated as the same.
	 * @param left Source value
	 * @param right Target value
	 * @return True when equal after blank/bool normalize
	 */
	public static Boolean valuesEqual(Object left, Object right) {
		if (left instanceof Boolean || right instanceof Boolean) {
			return asBool(left) == asBool(right);
		}
		String a = left == null ? '' : String.valueOf(left).trim();
		String b = right == null ? '' : String.valueOf(right).trim();
		return a == b;
	}

	/**
	 * @description Fingerprint ConditionData so Salesforce Ids do not count as diffs.
	 * @param raw JSON or text
	 * @return Normalized text
	 */
	public static String conditionFingerprint(String raw) {
		if (String.isBlank(raw)) {
			return '';
		}
		String stripped = SF_ID.matcher(raw).replaceAll('<<SF_ID>>');
		return stripped.replaceAll('DFO_[A-Za-z0-9_]+', 'DFO_*');
	}

	public static String stripDfoApiNames(String raw) {
		if (String.isBlank(raw)) {
			return raw;
		}
		try {
			Map<String, Object> cond = (Map<String, Object>) JSON.deserializeUntyped(raw);
			if (cond == null) {
				return raw;
			}
			cond.remove('apiName');
			List<Object> rules = (List<Object>) cond.get('Rules');
			if (rules != null) {
				for (Object ruleObj : rules) {
					if (ruleObj instanceof Map<String, Object>) {
						((Map<String, Object>) ruleObj).remove('apiName');
					}
				}
			}
			return JSON.serialize(cond);
		} catch (Exception ex) {
			return raw;
		}
	}

	/**
	 * @description Flattens relationship maps from REST records.
	 * @param rec REST or local map
	 * @return Flat map with Relationship.Field keys
	 */
	public static Map<String, Object> flatten(Map<String, Object> rec) {
		Map<String, Object> row = new Map<String, Object>();
		if (rec == null) {
			return row;
		}
		for (String key : rec.keySet()) {
			if (key == 'attributes') {
				continue;
			}
			Object val = rec.get(key);
			putFlat(row, key, val);
		}
		return row;
	}

	/**
	 * @description Flattens an sObject queried locally.
	 * @param sob Record
	 * @return Flat map
	 */
	public static Map<String, Object> flattenSObject(SObject sob) {
		if (sob == null) {
			return new Map<String, Object>();
		}
		return flatten(sob.getPopulatedFieldsAsMap());
	}

	/**
	 * @description Chunks Ids for SOQL IN clauses.
	 * @param ids All Ids
	 * @return Groups of up to 100
	 */
	public static List<List<String>> chunkIds(List<String> ids) {
		List<List<String>> parts = new List<List<String>>();
		if (ids == null || ids.isEmpty()) {
			return parts;
		}
		List<String> current = new List<String>();
		for (String one : ids) {
			current.add(one);
			if (current.size() == 100) {
				parts.add(current);
				current = new List<String>();
			}
		}
		if (!current.isEmpty()) {
			parts.add(current);
		}
		return parts;
	}

	/**
	 * @description Builds `('id','id')` for SOQL.
	 * @param ids Id chunk
	 * @return Parenthesized list
	 */
	public static String inClause(List<String> ids) {
		List<String> quoted = new List<String>();
		if (ids == null) {
			return '()';
		}
		for (String one : ids) {
			quoted.add(soqlQuote(one));
		}
		return '(' + String.join(quoted, ',') + ')';
	}

	static void putFlat(Map<String, Object> row, String key, Object val) {
		if (val instanceof SObject) {
			Map<String, Object> nested = ((SObject) val).getPopulatedFieldsAsMap();
			putNested(row, key, nested);
			return;
		}
		if (val instanceof Map<String, Object>) {
			putNested(row, key, (Map<String, Object>) val);
			return;
		}
		row.put(key, val);
	}

	static void putNested(Map<String, Object> row, String prefix, Map<String, Object> nested) {
		if (nested == null) {
			return;
		}
		for (String nestedKey : nested.keySet()) {
			if (nestedKey == 'attributes') {
				continue;
			}
			putFlat(row, prefix + '.' + nestedKey, nested.get(nestedKey));
		}
	}

	static Boolean asBool(Object val) {
		if (val == null) {
			return false;
		}
		if (val instanceof Boolean) {
			return (Boolean) val;
		}
		return String.valueOf(val).toLowerCase() == 'true';
	}

	/**
	 * @description Requires read on the type.
	 * @param sobjType sObject token
	 */
	public static void assertRead(Schema.SObjectType sobjType) {
		if (sobjType == null || !sobjType.getDescribe().isAccessible()) {
			throw new WD_Types.AppException('No read access to ' + typeName(sobjType));
		}
	}

	/**
	 * @description Requires create on the type.
	 * @param sobjType sObject token
	 */
	public static void assertCreate(Schema.SObjectType sobjType) {
		if (sobjType == null || !sobjType.getDescribe().isCreateable()) {
			throw new WD_Types.AppException('No create access to ' + typeName(sobjType));
		}
	}

	/**
	 * @description Requires update on the type.
	 * @param sobjType sObject token
	 */
	public static void assertUpdate(Schema.SObjectType sobjType) {
		if (sobjType == null || !sobjType.getDescribe().isUpdateable()) {
			throw new WD_Types.AppException('No update access to ' + typeName(sobjType));
		}
	}

	/**
	 * @description Requires delete on the type.
	 * @param sobjType sObject token
	 */
	public static void assertDelete(Schema.SObjectType sobjType) {
		if (sobjType == null || !sobjType.getDescribe().isDeletable()) {
			throw new WD_Types.AppException('No delete access to ' + typeName(sobjType));
		}
	}

	/**
	 * @description Sandbox or production, from the My Domain. The login URL only decides when the host is not a My Domain.
	 * @param instanceUrl Instance or My Domain URL
	 * @param loginUrl Login host
	 * @return True for a sandbox
	 */
	public static Boolean isSandboxOrg(String instanceUrl, String loginUrl) {
		String host = String.isBlank(instanceUrl) ? '' : instanceUrl.toLowerCase();
		if (host.contains('.my.salesforce.com')) {
			return host.contains('.sandbox.my.salesforce.com');
		}
		return loginUrl != null && loginUrl.toLowerCase().contains('test.salesforce.com');
	}

	/**
	 * @description Endpoint of a Named Credential, without a trailing slash.
	 * @param developerName Named Credential DeveloperName
	 * @return Endpoint, or null when the credential is missing or has none
	 */
	public static String credentialEndpoint(String developerName) {
		if (!Schema.sObjectType.NamedCredential.isAccessible()) {
			return null;
		}
		for (NamedCredential nc : [SELECT Endpoint FROM NamedCredential WHERE DeveloperName = :developerName LIMIT 1]) {
			return String.isBlank(nc.Endpoint) ? null : nc.Endpoint.trim().removeEnd('/');
		}
		return null;
	}

	static String typeName(Schema.SObjectType sobjType) {
		if (sobjType == null) {
			return 'unknown';
		}
		return sobjType.getDescribe().getName();
	}
}
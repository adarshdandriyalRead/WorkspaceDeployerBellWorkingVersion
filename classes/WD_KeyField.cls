/**
 * The field a project keys its DRO definition records by.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-19
 * @group P2O Team
 * @description Inside the app every row, payload and WD_Diff_Item__c carries the key as Global_Key__c. The org ports
 * rename it to the field on the Default WD_Rule_Api__mdt record, and leave key columns out of a query when that
 * object (or the object a lookup points to) does not have the field, so matching falls back to name.
 */
public with sharing class WD_KeyField {
	/** @description Name the key has inside the app. */
	public static final String LOGICAL = 'Global_Key__c';
	static final Pattern API_NAME = Pattern.compile('[A-Za-z][A-Za-z0-9_]*__c');
	static final Pattern SELECT_LIST = Pattern.compile('(?is)^\\s*SELECT\\s+(.+?)\\s+FROM\\s+(\\w+)');
	static final Map<String, String> LOOKUP_OBJECTS = new Map<String, String>{
		'fulfillmentstepdefinitiongroup' => 'FulfillmentStepDefinitionGroup',
		'amendgroup' => 'FulfillmentStepDefinitionGroup',
		'cancelledgroup' => 'FulfillmentStepDefinitionGroup',
		'fulfillmentstepdefinition' => 'FulfillmentStepDefinition',
		'dependsonstepdefinition' => 'FulfillmentStepDefinition',
		'listmappinggroup' => 'ValTfrmGrp'
	};
	@TestVisible
	static String configured;

	/**
	 * @description Key field API name on the orgs: Key_Field__c on the Default WD_Rule_Api__mdt, else Global_Key__c.
	 * @return Field API name
	 */
	public static String name() {
		if (configured == null) {
			WD_Rule_Api__mdt row = WD_Rule_Api__mdt.getInstance('Default');
			configured = validName(row == null ? null : row.Key_Field__c);
		}
		return configured;
	}

	/**
	 * @description Blank means Global_Key__c. Anything else must be a custom field API name, because it goes into SOQL.
	 * @param raw Setting value
	 * @return Field API name
	 */
	@TestVisible
	static String validName(String raw) {
		String value = String.isBlank(raw) ? LOGICAL : raw.trim();
		if (!API_NAME.matcher(value).matches()) {
			throw new WD_Types.AppException(
				'WD_Rule_Api__mdt Default Key Field must be a custom field API name such as Global_Key__c, not ' + value
			);
		}
		return value;
	}

	/**
	 * @description The org name for a field the app lists: the key becomes the configured field, others stay.
	 * @param field Field the app uses
	 * @return Field name on the org
	 */
	public static String physical(String field) {
		return field != null && field.equalsIgnoreCase(LOGICAL) ? name() : field;
	}

	/**
	 * @description Whether the object has the key field on that org. A port with no describe (tests) or a describe
	 * that cannot be read counts as having it, so the query behaves as before.
	 * @param port Org port
	 * @param objectApi sObject API name
	 * @return True when the key can be queried and written
	 */
	public static Boolean has(WD_OrgPort port, String objectApi) {
		Set<String> names;
		try {
			names = port.fieldNames(objectApi);
		} catch (Exception ex) {
			names = null;
		}
		return names == null || names.isEmpty() || names.contains(name().toLowerCase());
	}

	/**
	 * @description SOQL for that org: drops key columns the object or its lookup lacks, then names the configured field.
	 * WHERE clauses are not touched; callers check has() before filtering by the key. App objects are left alone.
	 * @param port Org port
	 * @param soql Query text using Global_Key__c
	 * @return Query text for the org
	 */
	public static String forOrg(WD_OrgPort port, String soql) {
		if (String.isBlank(soql) || !soql.containsIgnoreCase(LOGICAL)) {
			return soql;
		}
		Matcher head = SELECT_LIST.matcher(soql);
		if (!head.find() || head.group(2).startsWithIgnoreCase('WD_')) {
			return soql;
		}
		List<String> kept = new List<String>();
		for (String col : head.group(1).split(',')) {
			if (usable(port, head.group(2), col.trim())) {
				kept.add(col.trim());
			}
		}
		String fitted = 'SELECT ' + String.join(kept, ', ') + soql.substring(head.end(1));
		return name() == LOGICAL ? fitted : fitted.replaceAll('(?i)\\b' + LOGICAL + '\\b', name());
	}

	static Boolean usable(WD_OrgPort port, String objectApi, String col) {
		if (col.equalsIgnoreCase(LOGICAL)) {
			return has(port, objectApi);
		}
		if (!col.endsWithIgnoreCase('.' + LOGICAL)) {
			return true;
		}
		String related = LOOKUP_OBJECTS.get(col.substringBefore('.').toLowerCase());
		return related == null || has(port, related);
	}

	/**
	 * @description Renames the configured field back to Global_Key__c in a flattened row, including lookup paths.
	 * @param row Flattened row from the org
	 * @return Row the app reads
	 */
	public static Map<String, Object> fromOrg(Map<String, Object> row) {
		String field = name();
		if (field == LOGICAL) {
			return row;
		}
		Map<String, Object> out = new Map<String, Object>();
		for (String key : row.keySet()) {
			out.put(renamed(key, field, LOGICAL), row.get(key));
		}
		return out;
	}

	/**
	 * @description Renames Global_Key__c to the configured field in a write payload.
	 * @param fields Payload the app built, not null
	 * @return Payload for the org
	 */
	public static Map<String, Object> toOrg(Map<String, Object> fields) {
		String field = name();
		if (field == LOGICAL || !fields.containsKey(LOGICAL)) {
			return fields;
		}
		Map<String, Object> out = new Map<String, Object>(fields);
		out.remove(LOGICAL);
		out.put(field, fields.get(LOGICAL));
		return out;
	}

	static String renamed(String key, String fromName, String toName) {
		if (key.equalsIgnoreCase(fromName)) {
			return toName;
		}
		String tail = '.' + fromName;
		return key.endsWithIgnoreCase(tail) ? key.left(key.length() - tail.length()) + '.' + toName : key;
	}

	/**
	 * @description Rows by key. A key on more than one record is left out, so those rows match by name instead.
	 * @param rows Rows carrying Global_Key__c
	 * @return Key to its only row
	 */
	public static Map<String, Map<String, Object>> indexUnique(List<Map<String, Object>> rows) {
		Map<String, Map<String, Object>> idx = new Map<String, Map<String, Object>>();
		Set<String> shared = new Set<String>();
		for (Map<String, Object> row : rows == null ? new List<Map<String, Object>>() : rows) {
			String key = WD_RecordUtil.globKey(WD_RecordUtil.strVal(row, LOGICAL));
			Map<String, Object> before = String.isBlank(key) ? null : idx.put(key, row);
			if (before != null && WD_RecordUtil.strVal(before, 'Id') != WD_RecordUtil.strVal(row, 'Id')) {
				shared.add(key);
			}
		}
		for (String key : shared) {
			idx.remove(key);
		}
		return idx;
	}
}
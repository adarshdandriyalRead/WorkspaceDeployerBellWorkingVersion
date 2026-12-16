/**
 * Keeps a remote target's condition JSON before a deploy overwrites it, and puts it back when the Lightning rule
 * step then fails before any rule was saved.
 *
 * @author Adarsh Dandriyal
 * @date 2026-12-16
 * @group P2O Team
 * @description A condition JSON write never recompiles the Ruleset, so putting the old JSON back leaves the record
 * as it was. Once a rule write was sent the compiled rules may have changed, so the new JSON stays and the message
 * says so.
 */
public with sharing class WD_RuleRestore {
	static final Set<String> CONDITION_FIELDS = new Set<String>{ 'ConditionData', 'ExecuteOnConditionData', 'ResumeOnConditionData' };
	// Only these rows sync a Lightning rule after the JSON write.
	static final Set<String> RULE_KINDS = new Set<String>{ 'ScenarioRule', 'ExecutionRule', 'ResumeRule' };

	/** @description Condition JSON of one target record before the deploy wrote it. */
	public class Snapshot {
		/** @description sObject API name. */
		public String objectApi;
		/** @description Target record Id. */
		public String recordId;
		/** @description Field to old value. */
		public Map<String, Object> values = new Map<String, Object>();
	}

	/**
	 * @description Snapshot from values the caller already read.
	 * @param objectApi sObject API name
	 * @param recordId Target record Id
	 * @param values Field to old value
	 * @return Snapshot
	 */
	public static Snapshot kept(String objectApi, String recordId, Map<String, Object> values) {
		Snapshot snap = new Snapshot();
		snap.objectApi = objectApi;
		snap.recordId = recordId;
		snap.values = values;
		return snap;
	}

	/**
	 * @description Reads the condition fields a write is about to change on a remote target. Null when the write
	 * changes none, the target is not remote, or the read fails.
	 * @param port Target port
	 * @param item Diff row whose target record is written
	 * @param fields Fields the write changes
	 * @return Snapshot or null
	 */
	public static Snapshot before(WD_OrgPort port, WD_Diff_Item__c item, Set<String> fields) {
		List<String> kept = conditionFields(fields);
		String objectApi = item.Object_Api_Name__c;
		String recordId = item.Target_Id__c;
		if (kept.isEmpty() || !restorable(port, item)) {
			return null;
		}
		List<Map<String, Object>> rows;
		try {
			rows = port.query(
				'SELECT ' + String.join(kept, ', ') + ' FROM ' + objectApi + ' WHERE Id = ' + WD_RecordUtil.soqlQuote(recordId) + ' LIMIT 1'
			);
		} catch (Exception ex) {
			return null;
		}
		if (rows.isEmpty()) {
			return null;
		}
		Map<String, Object> values = new Map<String, Object>();
		for (String field : kept) {
			values.put(field, rows[0].get(field));
		}
		return kept(objectApi, recordId, values);
	}

	static List<String> conditionFields(Set<String> fields) {
		List<String> kept = new List<String>();
		for (String field : fields) {
			if (CONDITION_FIELDS.contains(field)) {
				kept.add(field);
			}
		}
		return kept;
	}

	static Boolean restorable(WD_OrgPort port, WD_Diff_Item__c item) {
		return RULE_KINDS.contains(item.Kind__c) && port instanceof WD_RemoteOrgPort && String.isNotBlank(item.Target_Id__c);
	}

	/**
	 * @description After a failed Lightning rule step: puts the old JSON back when no rule write was sent.
	 * @param port Target port
	 * @param snap What the record held before, or null
	 * @return Sentence to append to the row message, starting with ". ", or blank
	 */
	public static String afterFailure(WD_OrgPort port, Snapshot snap) {
		if (snap == null || snap.values.isEmpty()) {
			return '';
		}
		if (WD_RuleSync.wrote(snap.recordId)) {
			return '. A Lightning rule write was sent before the failure, so the new conditions were kept; open the record on the target and check its rules';
		}
		try {
			port.updateRecord(snap.objectApi, snap.recordId, snap.values);
			return '. The old conditions were put back, so the record is as it was';
		} catch (Exception ex) {
			return '. Putting the old conditions back failed too (' + WD_RecordUtil.redactTokens(ex.getMessage()) +
				'); open record ' + snap.recordId + ' on the target and fix its conditions';
		}
	}
}

/**
 * Read/write port for one Salesforce org (host local or remote REST).
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 * @description Implemented by WD_LocalOrgPort and WD_RemoteOrgPort.
 */
public interface WD_OrgPort {
	/**
	 * @description Runs SOQL and returns flattened rows.
	 * @param soql Query text
	 * @return Rows
	 */
	List<Map<String, Object>> query(String soql);

	/**
	 * @description Inserts one definition row.
	 * @param objectApi sObject API name
	 * @param fields Field map including Global_Key__c
	 * @return New target Id
	 */
	String createRecord(String objectApi, Map<String, Object> fields);

	/**
	 * @description Patches selected fields on an existing row.
	 * @param objectApi sObject API name
	 * @param recordId Target Id
	 * @return void
	 */
	void updateRecord(String objectApi, String recordId, Map<String, Object> fields);

	/**
	 * @description Deletes one definition row. Used to unlink EXTRA swimlanes, scenarios, and deps.
	 * @param objectApi sObject API name
	 * @param recordId Target Id
	 */
	void deleteRecord(String objectApi, String recordId);

	/**
	 * @description True when this port is the app host (local DML).
	 * @return Host flag
	 */
	Boolean isHost();

	/**
	 * @description Lowercase field API names on the sObject. Empty set skips filtering (test doubles).
	 * @param objectApi sObject API name
	 * @return Field names
	 */
	Set<String> fieldNames(String objectApi);

	/**
	 * @description Lowercase fields that can be set on insert or update. Empty set keeps every field (tests).
	 * @param objectApi sObject API name
	 * @param forCreate True for insert, false for update
	 * @return Writable field names
	 */
	Set<String> writableFields(String objectApi, Boolean forCreate);
}
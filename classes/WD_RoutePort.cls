/**
 * Test org port that answers SOQL by fragment and records writes.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-06
 * @group P2O Team
 */
@IsTest
public class WD_RoutePort implements WD_OrgPort {
    final List<String> fragments = new List<String>();
    final Map<String, List<Map<String, Object>>> results = new Map<String, List<Map<String, Object>>>();
    /** @description Query fragments that throw. */
    public Set<String> failing = new Set<String>();
    /** @description When true, updateRecord throws. */
    public Boolean failUpdate = false;
    /** @description Port answer for isHost. */
    public Boolean host = false;
    /** @description Every write as "op object id". */
    public List<String> writes = new List<String>();
    /** @description Field maps of every update, in order. */
    public List<Map<String, Object>> updated = new List<Map<String, Object>>();

    /**
     * @description Adds rows for queries that contain the fragment; the first match answers.
     * @param fragment SOQL text
     * @param rows Rows
     * @return This port
     */
    public WD_RoutePort answer(String fragment, List<Map<String, Object>> rows) {
        fragments.add(fragment);
        results.put(fragment, rows);
        return this;
    }

    /**
     * @description Routed query.
     * @param soql Query text
     * @return Rows
     */
    public List<Map<String, Object>> query(String soql) {
        for (String bad : failing) {
            if (soql.contains(bad)) {
                throw new WD_Types.AppException('query failed: ' + bad);
            }
        }
        for (String fragment : fragments) {
            if (soql.contains(fragment)) {
                return results.get(fragment);
            }
        }
        return new List<Map<String, Object>>();
    }

    /**
     * @description Records a create.
     * @param objectApi sObject API name
     * @param fields Field values
     * @return Fake Id
     */
    public String createRecord(String objectApi, Map<String, Object> fields) {
        writes.add('create ' + objectApi);
        return 'a0Z' + String.valueOf(writes.size()).leftPad(12, '0');
    }

    /**
     * @description Records an update.
     * @param objectApi sObject API name
     * @param recordId Record Id
     * @param fields Field values
     */
    public void updateRecord(String objectApi, String recordId, Map<String, Object> fields) {
        if (failUpdate) {
            throw new WD_Types.AppException('update failed');
        }
        writes.add('update ' + objectApi + ' ' + recordId);
        updated.add(fields);
    }

    /**
     * @description Records a delete.
     * @param objectApi sObject API name
     * @param recordId Record Id
     */
    public void deleteRecord(String objectApi, String recordId) {
        writes.add('delete ' + objectApi + ' ' + recordId);
    }

    /**
     * @description Host flag.
     * @return host
     */
    public Boolean isHost() {
        return host;
    }

    /** @description Lowercase describe names per object; objects not listed have every field. */
    public Map<String, Set<String>> fields = new Map<String, Set<String>>();

    /**
     * @description Describe names from fields, else empty (every field).
     * @param objectApi sObject API name
     * @return Lowercase names
     */
    public Set<String> fieldNames(String objectApi) {
        return fields.containsKey(objectApi) ? fields.get(objectApi) : new Set<String>();
    }

    /**
     * @description Empty means every field.
     * @param objectApi sObject API name
     * @param forCreate Insert vs update
     * @return Empty set
     */
    public Set<String> writableFields(String objectApi, Boolean forCreate) {
        return new Set<String>();
    }
}
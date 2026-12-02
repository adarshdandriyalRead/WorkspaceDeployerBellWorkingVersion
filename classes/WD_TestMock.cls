/**
 * Http and org-port doubles for Workspace Deployer tests.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 */
@IsTest
public class WD_TestMock implements WD_OrgPort, HttpCalloutMock {
    /** @description When true, INSERT with ConditionData mints a fake ScenarioRuleId. */
    public Boolean mintOnCreate = false;
    /** @description When true, ConditionData patch stamps a fake ScenarioRuleId like API 67 mint. */
    public Boolean mintOnConditionPatch = false;
    /** @description Query rows keyed by sObject token found in SOQL. */
    public Map<String, List<Map<String, Object>>> byObject = new Map<String, List<Map<String, Object>>>();
    /** @description Created payloads. */
    public List<Map<String, Object>> created = new List<Map<String, Object>>();
    /** @description Updated payloads. */
    public List<Map<String, Object>> updated = new List<Map<String, Object>>();
    /** @description HTTP body for SOAP/REST. */
    public String body = '{"done":true,"records":[]}';
    /** @description HTTP status. */
    public Integer statusCode = 200;
    /** @description Body per endpoint fragment; first fragment the endpoint contains wins over body. */
    public Map<String, String> bodyByPath = new Map<String, String>();
    /** @description Last HTTP endpoint the callout mock saw. */
    public String lastEndpoint;
    /** @description Last HTTP method the callout mock saw. */
    public String lastMethod;
    /** @description Last HTTP body the callout mock saw. */
    public String lastBody;
    /** @description Last Content-Type the callout mock saw. */
    public String lastContentType;
    /** @description Rows for a query that contains the fragment; checked before byObject. */
    public Map<String, List<Map<String, Object>>> byFragment = new Map<String, List<Map<String, Object>>>();

    /**
     * @description Routes SOQL to canned rows.
     * @param soql Query
     * @return Rows
     */
    public List<Map<String, Object>> query(String soql) {
        for (String fragment : byFragment.keySet()) {
            if (soql != null && soql.contains(fragment)) {
                return byFragment.get(fragment);
            }
        }
        String q = soql == null ? '' : soql.toLowerCase();
        if (q.contains('from rulesetversion')) {
            return rows('rulesetversion');
        }
        if (q.contains('from ruleset')) {
            return rows('ruleset');
        }
        if (q.contains('from fulfillmentworkspaceitem')) {
            return rows('item');
        }
        if (q.contains('from fulfillmentstepdefinitiongroup')) {
            return rows('group');
        }
        if (q.contains('from fulfillmentstepdependencydef')) {
            return rows('dep');
        }
        if (q.contains('from productfulfillmentscenario')) {
            if (q.contains('global_key__c =')) {
                return filterKey(rows('scenario'), soql);
            }
            return filterEquals(rows('scenario'), soql, 'Id');
        }
        if (q.contains('from fulfillmentstepdefinition')) {
            return filterKey(rows('step'), soql);
        }
        if (q.contains('from integrationproviderdef')) {
            return rows('integration');
        }
        if (q.contains('from productclassification')) {
            return rows('classification');
        }
        if (q.contains('from product2')) {
            return rows('product');
        }
        if (q.contains('from context')) {
            return rows('context');
        }
        return rows('workspace');
    }

    /**
     * @description Records a create.
     * @param objectApi Type
     * @param fields Payload
     * @return Fake Id
     */
    public String createRecord(String objectApi, Map<String, Object> fields) {
        created.add(fields);
        String newId = 'a00CREATED000001AAA';
        if (objectApi == 'ProductFulfillmentScenario') {
            Map<String, Object> row = new Map<String, Object>(
                fields == null ? new Map<String, Object>() : fields
            );
            row.put('Id', newId);
            if (mintOnCreate == true && fields != null && fields.containsKey('ConditionData')) {
                row.put('ScenarioRuleId', '9QwMINTED000001AAA');
            } else if (!row.containsKey('ScenarioRuleId')) {
                row.put('ScenarioRuleId', null);
            }
            List<Map<String, Object>> sc = new List<Map<String, Object>>(rows('scenario'));
            sc.add(row);
            byObject.put('scenario', sc);
        }
        return newId;
    }

    /**
     * @description Records an update.
     * @param objectApi Type
     * @param recordId Id
     * @param fields Payload
     */
    public void updateRecord(String objectApi, String recordId, Map<String, Object> fields) {
        Map<String, Object> copy = fields == null ? new Map<String, Object>() : new Map<String, Object>(fields);
        copy.put('Id', recordId);
        updated.add(copy);
        if (mintOnConditionPatch && copy.containsKey('ConditionData')) {
            for (Map<String, Object> row : rows('scenario')) {
                if (WD_RecordUtil.strVal(row, 'Id') == recordId) {
                    Object rawJson = copy.get('ConditionData');
                    row.put('ConditionData', rawJson);
                    Boolean hasJson = rawJson instanceof String && String.isNotBlank((String) rawJson);
                    row.put('ScenarioRuleId', hasJson ? '9QwMINTED000001AAA' : null);
                }
            }
        }
    }

    /**
     * @description Records a delete.
     * @param objectApi Type
     * @param recordId Id
     */
    public void deleteRecord(String objectApi, String recordId) {
        updated.add(new Map<String, Object>{ 'Id' => recordId, '_delete' => objectApi });
    }

    /**
     * @description Not the host.
     * @return False
     */
    public Boolean isHost() {
        return false;
    }

    /**
     * @description Empty set means extract keeps every requested field.
     * @param objectApi sObject API name
     * @return Empty set
     */
    public Set<String> fieldNames(String objectApi) {
        return new Set<String>();
    }

    /**
     * @description Empty set means apply keeps every requested field.
     * @param objectApi sObject API name
     * @param forCreate Insert vs update
     * @return Empty set
     */
    public Set<String> writableFields(String objectApi, Boolean forCreate) {
        return new Set<String>();
    }

    /**
     * @description Canned HTTP.
     * @param req Request
     * @return Response
     */
    public HttpResponse respond(HttpRequest req) {
        lastEndpoint = req.getEndpoint();
        lastMethod = req.getMethod();
        lastBody = req.getBody();
        lastContentType = req.getHeader('Content-Type');
        HttpResponse res = new HttpResponse();
        String ep = lastEndpoint == null ? '' : lastEndpoint;
        if (ep.contains('/jobs/ingest')) {
            return ingestRespond(req, res);
        }
        res.setStatusCode(statusCode);
        res.setBody(body);
        for (String fragment : bodyByPath.keySet()) {
            if (ep.contains(fragment)) {
                res.setBody(bodyByPath.get(fragment));
                break;
            }
        }
        res.setHeader('Content-Type', 'application/json');
        return res;
    }

    HttpResponse ingestRespond(HttpRequest req, HttpResponse res) {
        res.setHeader('Content-Type', 'application/json');
        String method = req.getMethod();
        String ep = req.getEndpoint() == null ? '' : req.getEndpoint();
        if (method == 'POST') {
            res.setStatusCode(200);
            res.setBody('{"id":"750xx0000000001AAA","state":"Open"}');
            return res;
        }
        if (method == 'PUT') {
            res.setStatusCode(201);
            res.setBody('');
            return res;
        }
        if (method == 'PATCH') {
            res.setStatusCode(204);
            res.setBody('');
            return res;
        }
        if (ep.contains('successfulResults')) {
            res.setStatusCode(200);
            res.setHeader('Content-Type', 'text/csv');
            res.setBody('sf__Id,sf__Created\n1axBULK000000001AAA,true');
            return res;
        }
        if (ep.contains('failedResults')) {
            res.setStatusCode(200);
            res.setHeader('Content-Type', 'text/csv');
            res.setBody('sf__Error\nnone');
            return res;
        }
        res.setStatusCode(200);
        res.setBody('{"id":"750xx0000000001AAA","state":"JobComplete","numberRecordsFailed":0}');
        return res;
    }

    List<Map<String, Object>> rows(String key) {
        return byObject.containsKey(key) ? byObject.get(key) : new List<Map<String, Object>>();
    }

    List<Map<String, Object>> filterEquals(List<Map<String, Object>> data, String soql, String field) {
        if (data == null || String.isBlank(soql) || String.isBlank(field)) {
            return data;
        }
        String q = soql.toLowerCase();
        String token = ' ' + field.toLowerCase() + ' =';
        Integer at = q.indexOf(token);
        if (at < 0) {
            return data;
        }
        String rest = soql.substring(at);
        Integer q1 = rest.indexOf('\'');
        Integer q2 = rest.indexOf('\'', q1 + 1);
        if (q1 < 0 || q2 < 0) {
            return data;
        }
        String want = rest.substring(q1 + 1, q2);
        List<Map<String, Object>> out = new List<Map<String, Object>>();
        for (Map<String, Object> row : data) {
            String have = WD_RecordUtil.strVal(row, field);
            if (have == want || WD_RecordUtil.id15(have) == WD_RecordUtil.id15(want)) {
                out.add(row);
            }
        }
        return out;
    }

    List<Map<String, Object>> filterKey(List<Map<String, Object>> rows, String soql) {
        String q = soql == null ? '' : soql;
        Integer at = q.toLowerCase().indexOf('global_key__c =');
        if (at < 0 || rows == null) {
            return rows;
        }
        String rest = q.substring(at);
        Integer q1 = rest.indexOf('\'');
        Integer q2 = rest.indexOf('\'', q1 + 1);
        if (q1 < 0 || q2 < 0) {
            return rows;
        }
        String want = WD_RecordUtil.globKey(rest.substring(q1 + 1, q2));
        List<Map<String, Object>> out = new List<Map<String, Object>>();
        for (Map<String, Object> row : rows) {
            if (WD_RecordUtil.globKey(WD_RecordUtil.strVal(row, 'Global_Key__c')) == want) {
                out.add(row);
            }
        }
        return out;
    }
}
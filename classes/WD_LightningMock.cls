/**
 * Lightning condition editor mock shared by the rule minter and rule sync tests: session hand-off, getRuleset,
 * createRules, editRule, deleteRule and target REST.
 *
 * @author Adarsh Dandriyal
 * @date 2026-12-16
 * @group P2O Team
 */
@IsTest
public class WD_LightningMock implements HttpCalloutMock {
    static final String LX = 'https://acme--atlantic.sandbox.lightning.force.com';
    static final String RULE =
        '{"apiName":"DFO_1axSRC_RS_Rule_#","SequenceNumber":"#","Filter":"All",' +
        '"Criteria":[{"criteriaName":"Criteria_1","Conditions":[{"variableName":"STITags_X","operator":"Equals",' +
        '"valueDataType":"boolean","value":"true","valueType":"Literal","sequenceNumber":"1"}],"ConditionLogic":"1",' +
        '"SequenceNumber":"1"}],"Variables":[{"collection":true,"name":"STITags_X","dataType":"boolean","type":"Tag",' +
        '"fieldType":"INPUT,OUTPUT","contextTag":"X","category":"STITags"}]}';
    /** @description One-rule scenario ConditionData with a source apiName. */
    public static final String ONE_RULE = '{"apiName":"DFO_1axSRC_RS","Rules":[' + RULE.replace('#', '1') + ']}';
    /** @description Two-rule scenario ConditionData, rule 2 listed first. */
    public static final String TWO_RULES =
        '{"apiName":"DFO_1axSRC_RS","Rules":[' + RULE.replace('#', '2') + ',' + RULE.replace('#', '1') + ']}';

    /**
     * @description getRuleset AllRulesData for one compiled rule STITags.X equals value.
     * @param value Condition value
     * @return AllRulesData JSON
     */
    public static String compiledRule(String value) {
        return JSON.serialize(
            new Map<String, Object>{
                '9QaAu0000000001AAA' => new Map<String, Object>{
                    'ruleSequenceNumber' => 1,
                    'ruleAPIName' => 'DFO_TGT_RS_Rule_1',
                    'conditions' => new List<Object>{
                        new Map<String, Object>{ 'sequence' => '1', 'resource' => 'STITags.X', 'operator' => 'equals', 'value' => value }
                    }
                }
            }
        );
    }

    /**
     * @description getRuleset AllRulesData for rule 1 STITags.X equals value and rule 2 STITags.Y equals SupplementalOrder.
     * @param value Rule 1 condition value
     * @return AllRulesData JSON
     */
    public static String twoCompiledRules(String value) {
        Map<String, Object> rules = (Map<String, Object>) JSON.deserializeUntyped(compiledRule(value));
        rules.put(
            '9QaAu0000000002AAA',
            new Map<String, Object>{
                'ruleSequenceNumber' => 2,
                'ruleAPIName' => 'DFO_TGT_RS_Rule_2',
                'expression' => '1',
                'conditions' => new List<Object>{
                    new Map<String, Object>{ 'sequence' => '1', 'resource' => 'STITags.Y', 'operator' => 'equals', 'value' => 'SupplementalOrder' }
                }
            }
        );
        return JSON.serialize(rules);
    }

    public Integer existingRules = 0;
    public String rulesetId = '9QwAu0000000001AAA';
    public String createReturn;
    public String allRules;
    public Boolean failReads = false;
    public Integer auraPosts = 0;
    public String savedBody;
    public WD_TestMock rest = new WD_TestMock();
    public List<String> createdRules = new List<String>();
    public List<String> editedRules = new List<String>();
    public List<String> deletedRules = new List<String>();
    public String rulesAfterDelete;
    public String rulesetIdAfterDelete;
    public Boolean refuseDelete = false;
    public String lastAuraRequest;
    public String lastAuraCookie;
    public List<String> recsessionShadows = new List<String>{ 'CookieConsentPolicy', 'LSKey-c$CookieConsentPolicy', 'BrowserId' };
    public List<String> oneAppShadows = new List<String>();

    String firstUnsent(HttpRequest req, List<String> shadows) {
        String sent = '; ' + (req.getHeader('Cookie') == null ? '' : req.getHeader('Cookie'));
        for (String name : shadows) {
            if (!sent.contains('; ' + name + '=')) {
                return name;
            }
        }
        return null;
    }

    /**
     * @description Answers one callout.
     * @param req Request
     * @return Response
     */
    public HttpResponse respond(HttpRequest req) {
        HttpResponse res = new HttpResponse();
        String url = req.getEndpoint();
        if (url.startsWith('callout:')) {
            return restReply(req, url);
        }
        if (url.contains('/visualforce/session')) {
            res.setStatusCode(302);
            res.setHeader('Location', LX + '/visualforce/recsession?sid=abc&inst=Au&retURL=x');
        } else if (url.contains('/visualforce/recsession')) {
            res.setStatusCode(302);
            String shadow = firstUnsent(req, recsessionShadows);
            res.setHeader(
                'Set-Cookie',
                shadow == null
                    ? 'sid_Client=c1; Path=/; Expires=Sat, 26 Sep 2027 21:00:00 GMT, sid=LXSID; Path=/; Secure'
                    : shadow + '=s1; Path=/'
            );
        } else if (url.endsWith('/one/one.app')) {
            res.setStatusCode(200);
            String shadow = firstUnsent(req, oneAppShadows);
            res.setHeader('Set-Cookie', shadow == null ? '__Host-ERIC_PROD-1=CSRF%3D1; Path=/; Secure' : shadow + '=a1; Path=/');
            res.setBody(
                'x%22app%22%3A%22one%3Aone%22%2C%22fwuid%22%3A%22FW123%22%2C%22loaded%22%3A%7B' +
                '%22APPLICATION%40markup%3A%2F%2Fone%3Aone%22%3A%22APP456%22%7D'
            );
        } else if (url.contains('/aura')) {
            lastAuraRequest = EncodingUtil.urlDecode(req.getBody(), 'UTF-8');
            lastAuraCookie = req.getHeader('Cookie');
            auraPosts++;
            res.setStatusCode(200);
            res.setBody(auraReply());
        }
        return res;
    }

    HttpResponse restReply(HttpRequest req, String url) {
        if (url.contains('/query')) {
            HttpResponse res = new HttpResponse();
            String soql = EncodingUtil.urlDecode(url.substringAfter('q='), 'UTF-8');
            res.setStatusCode(200);
            res.setBody(JSON.serialize(new Map<String, Object>{ 'done' => true, 'records' => rest.query(soql) }));
            return res;
        }
        if (url.contains('/composite/sobjects')) {
            return savedReply(req);
        }
        rest.body = '{"fields":[{"name":"Id","updateable":true},{"name":"ConditionData","updateable":true}]}';
        return rest.respond(req);
    }

    HttpResponse savedReply(HttpRequest req) {
        savedBody = req.getBody();
        List<Object> results = new List<Object>();
        Map<String, Object> sent = (Map<String, Object>) JSON.deserializeUntyped(savedBody);
        for (Object rec : (List<Object>) sent.get('records')) {
            results.add(new Map<String, Object>{ 'id' => ((Map<String, Object>) rec).get('Id'), 'success' => true, 'errors' => new List<Object>() });
        }
        HttpResponse res = new HttpResponse();
        res.setStatusCode(200);
        res.setBody(JSON.serialize(results));
        return res;
    }

    String auraReply() {
        if (createReturn != null && !lastAuraRequest.contains('ACTION$getRuleset')) {
            return createReturn;
        }
        Map<String, Object> message = (Map<String, Object>) JSON.deserializeUntyped(
            lastAuraRequest.substringBetween('message=', '&aura.context=')
        );
        List<Object> replies = new List<Object>();
        for (Object raw : (List<Object>) message.get('actions')) {
            Map<String, Object> action = (Map<String, Object>) raw;
            replies.add(
                new Map<String, Object>{
                    'id' => action.get('id'),
                    'state' => failReads ? 'ERROR' : 'SUCCESS',
                    'returnValue' => valueFor((String) action.get('descriptor'), (Map<String, Object>) action.get('params'))
                }
            );
        }
        return JSON.serialize(new Map<String, Object>{ 'actions' => replies });
    }

    Map<String, Object> valueFor(String descriptor, Map<String, Object> params) {
        Map<String, Object> value = new Map<String, Object>();
        if (descriptor.endsWith('getRuleset')) {
            value.put('RulesetExists', existingRules == 0 ? 'false' : 'true');
            if (existingRules > 0) {
                value.put('RulesetId', rulesetId);
                value.put('RuleCount', String.valueOf(existingRules));
                value.put('AllRulesData', allRules);
            }
        } else if (descriptor.endsWith('editRule')) {
            editedRules.add((String) params.get('ruleApiName'));
            value.put('RulesetId', rulesetId);
        } else if (descriptor.endsWith('deleteRule')) {
            deleteRule(params, value);
        } else {
            String ruleJson = (String) params.get('ruleJsonString');
            createdRules.add((String) ((Map<String, Object>) JSON.deserializeUntyped(ruleJson)).get('SequenceNumber'));
            value.put('RulesetId', rulesetId);
        }
        return value;
    }

    void deleteRule(Map<String, Object> params, Map<String, Object> value) {
        deletedRules.add((String) params.get('ruleApiName'));
        if (refuseDelete) {
            value.put('Exception', 'Rule is in use');
            return;
        }
        existingRules--;
        allRules = rulesAfterDelete == null ? allRules : rulesAfterDelete;
        rulesetId = rulesetIdAfterDelete == null ? rulesetId : rulesetIdAfterDelete;
    }
}

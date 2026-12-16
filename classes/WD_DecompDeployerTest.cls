/**
 * Tests for the Decomposition Rule Deployer: graph read, remap, planning, apply with condition compile, job and
 * controller.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-05
 * @group P2O Team
 */
@IsTest
public class WD_DecompDeployerTest {
    /** @description Source ConditionData. */
    public static final String COND_SRC = '{"apiName":"DFO_src_RS","Rules":[{"apiName":"DFO_src_RS","SequenceNumber":"1","Filter":"All"}]}';
    static final String COND_OLD = '{"Rules":[{"SequenceNumber":"1","Filter":"Any"}]}';

    /**
     * @description Active System Administrator to run tests as.
     * @return User
     */
    public static User admin() {
        return [
            SELECT Id
            FROM User
            WHERE Profile.Name = :Constants.PROFILE_SYSTEM_ADMIN AND IsActive = true
            ORDER BY CreatedDate DESC
            LIMIT 1
        ];
    }

    /**
     * @description Fake 18-character Id.
     * @param prefix Key prefix
     * @param n Number
     * @return Id text
     */
    public static String fid(String prefix, Integer n) {
        return prefix + '0000000000' + String.valueOf(n).leftPad(2, '0') + 'AAA';
    }

    /**
     * @description In-memory org that answers the deployer's queries, records writes and compiles conditions.
     */
    public class FakeOrg implements WD_OrgPort, WD_LightningRules {
        /** @description Decomposition rule rows. */
        public List<Map<String, Object>> rules = new List<Map<String, Object>>();
        /** @description Enrichment rule rows. */
        public List<Map<String, Object>> children = new List<Map<String, Object>>();
        List<Map<String, Object>> groups = new List<Map<String, Object>>();
        List<Map<String, Object>> products = new List<Map<String, Object>>();
        List<Map<String, Object>> classes = new List<Map<String, Object>>();
        List<Map<String, Object>> attrs = new List<Map<String, Object>>();
        List<Map<String, Object>> tags = new List<Map<String, Object>>();
        /** @description Every write and compile, in order. */
        public List<String> writes = new List<String>();
        Map<String, Map<String, Object>> createdById = new Map<String, Map<String, Object>>();
        Set<String> compiledIds = new Set<String>();
        Boolean failCompile = false;
        Boolean noCompiled = false;
        Boolean failDelete = false;
        Boolean failUpdate = false;
        /** @description Compiled rule keys by record Id, as the condition editor returns them. */
        public Map<String, List<String>> ruleKeys;
        /** @description Makes the compiled rule read fail. */
        public Boolean failRuleRead = false;
        Integer counter = 0;

        FakeOrg product(String code) {
            products.add(new Map<String, Object>{ 'Id' => fid('01t', products.size() + 1) + code, 'ProductCode' => code });
            return this;
        }

        FakeOrg code(List<Map<String, Object>> rows, String prefix, String code) {
            rows.add(new Map<String, Object>{ 'Id' => fid(prefix, rows.size() + 1), 'Code' => code });
            return this;
        }

        Map<String, Object> rule(List<String> idNameKey, List<String> srcDest) {
            Map<String, Object> row = new Map<String, Object>{ 'Id' => idNameKey[0], 'Name' => idNameKey[1], 'Global_Key__c' => idNameKey[2] };
            if (srcDest[0].startsWith('Class ')) {
                row.put('SourceProductClassificationId', fid('11B', 1));
                row.put('SourceProductClassification.Code', srcDest[0].removeStart('Class '));
            } else if (srcDest[0] != null) {
                row.put('SourceProductId', fid('01t', 90));
                row.put('SourceProduct.ProductCode', srcDest[0]);
            }
            row.put('DestinationProductId', fid('01t', 91));
            row.put('DestinationProduct.ProductCode', srcDest[1]);
            rules.add(row);
            return row;
        }

        Map<String, Object> child(List<String> idRuleKey, List<String> fromTo) {
            Map<String, Object> row = new Map<String, Object>{
                'Id' => idRuleKey[0],
                'DecompositionRuleId' => idRuleKey[1],
                'Global_Key__c' => idRuleKey[2],
                'SourceType' => fromTo[0],
                'DestinationType' => fromTo[2],
                'CalculationMethod' => 'Ad-verbatim',
                'RuleEnforcement' => 'AllRequests'
            };
            putEnd(row, 'Source', new List<String>{ fromTo[0], fromTo[1] });
            putEnd(row, 'Destination', new List<String>{ fromTo[2], fromTo[3] });
            children.add(row);
            return row;
        }

        void putEnd(Map<String, Object> row, String side, List<String> typeRef) {
            String ref = typeRef[1];
            if (typeRef[0] == 'Attribute') {
                row.put(side + 'AttributeDefinitionId', fid('0tj', 50));
                row.put(side + 'AttributeDefinition.Code', ref);
            } else {
                row.put(side + 'ContextTag', ref);
            }
        }

        /**
         * @description Answers a query from the in-memory rows.
         * @param soql SOQL
         * @return Rows
         */
        public List<Map<String, Object>> query(String soql) {
            String q = soql.toLowerCase();
            if (q.contains('from productfulfillmentdecomprule where id in')) {
                List<Map<String, Object>> out = new List<Map<String, Object>>();
                for (String recId : compiledIds) {
                    out.add(new Map<String, Object>{ 'Id' => recId, 'ExecuteOnRuleId' => fid('9Qw', 1) });
                }
                return out;
            }
            Map<String, List<Map<String, Object>>> byObject = new Map<String, List<Map<String, Object>>>{
                'from productfulfillmentdecomprule' => rules,
                'from productdecompenrichmentrule' => children,
                'from valtfrmgrp' => groups,
                'from product2' => products,
                'from productclassification' => classes,
                'from attributedefinition' => attrs,
                'from contexttag' => tags
            };
            for (String token : byObject.keySet()) {
                if (q.contains(token)) {
                    return byObject.get(token);
                }
            }
            return new List<Map<String, Object>>();
        }

        /**
         * @description Records a create.
         * @param objectApi Object
         * @param values Fields
         * @return New Id
         */
        public String createRecord(String objectApi, Map<String, Object> values) {
            counter++;
            String newId = fid('NEW', counter);
            writes.add('create ' + objectApi);
            createdById.put(newId, new Map<String, Object>(values));
            return newId;
        }

        /**
         * @description Records an update.
         * @param objectApi Object
         * @param recordId Record Id
         * @param values Fields
         */
        public void updateRecord(String objectApi, String recordId, Map<String, Object> values) {
            if (failUpdate && values.size() == 1 && values.containsKey('ConditionData')) {
                throw new WD_Types.AppException('put back refused');
            }
            writes.add('update ' + objectApi + ' ' + recordId + ' ' + JSON.serialize(values));
        }

        /**
         * @description Records a delete.
         * @param objectApi Object
         * @param recordId Record Id
         */
        public void deleteRecord(String objectApi, String recordId) {
            if (failDelete) {
                throw new WD_Types.AppException('delete refused');
            }
            writes.add('delete ' + objectApi + ' ' + recordId);
        }

        /**
         * @description Never the host org.
         * @return False
         */
        public Boolean isHost() {
            return false;
        }

        /**
         * @description No field filter.
         * @param objectApi Object
         * @return Empty set
         */
        public Set<String> fieldNames(String objectApi) {
            return new Set<String>();
        }

        /**
         * @description No field filter.
         * @param objectApi Object
         * @param forCreate Create flag
         * @return Empty set
         */
        public Set<String> writableFields(String objectApi, Boolean forCreate) {
            return new Set<String>();
        }

        /**
         * @description Unused.
         * @param scenarioId Scenario Id
         * @param conditionJson Condition
         * @return Null
         */
        public String mintScenarioRule(String scenarioId, String conditionJson) {
            return null;
        }

        /**
         * @description Unused.
         * @param scenarioId Scenario Id
         * @param conditionJson Condition
         * @return Null
         */
        public String syncScenarioRule(String scenarioId, String conditionJson) {
            return null;
        }

        /**
         * @description Compiled condition keys the test set, else null.
         * @param recordIds Record Ids
         * @param resumeOn Resume flag
         * @return ruleKeys
         */
        public Map<String, List<String>> lightningRuleKeys(List<String> recordIds, Boolean resumeOn) {
            if (failRuleRead) {
                throw new WD_Types.AppException('Lightning getRuleset HTTP 500');
            }
            return ruleKeys;
        }

        /**
         * @description Compiles a condition, or fails when asked to.
         * @param stepId Rule Id
         * @param conditionJson Condition
         * @param resumeOn Resume flag
         * @return Result text
         */
        public String syncStepRule(String stepId, String conditionJson, Boolean resumeOn) {
            if (failCompile) {
                throw new WD_Types.AppException('Lightning createRules: not supported');
            }
            writes.add('compile ' + stepId + ' ' + conditionJson);
            if (!noCompiled) {
                compiledIds.add(stepId);
            }
            return 'created-rule ' + fid('9Qw', 1);
        }
    }

    /** @description Source rule Fibe Rule. */
    public static final String S1 = fid('S0R', 1);
    /** @description Source rule Cond Rule. */
    public static final String S2 = fid('S0R', 2);
    /** @description Source rule Same Rule. */
    public static final String S3 = fid('S0R', 3);
    /** @description Target rule Same Rule. */
    public static final String T3 = fid('T0R', 3);

    // Source: Fibe Rule (missing, two enrichment rules), Cond Rule (missing, condition), Same Rule (on both, differs),
    // Missing Product (product not on target), Twin (two target rules match), Uncoded (product without code),
    // Legacy (matches by identity, target has no Global Key).
    /**
     * @description Source org with the rules listed above.
     * @return Fake org
     */
    public static FakeOrg source() {
        FakeOrg org = new FakeOrg();
        org.rule(new List<String>{ S1, 'Fibe Rule', 'gk-1' }, new List<String>{ 'O_FIBE', 'T_FIBE' }).put('Priority', 1);
        Map<String, Object> grouped = org.child(new List<String>{ fid('S0C', 1), S1, 'cgk-1' }, new List<String>{ 'Attribute', 'ATT_A', 'Attribute', 'ATT_B' });
        grouped.put('ListMappingGroupId', fid('1B8', 1));
        grouped.put('ListMappingGroup.Name', 'Grp1');
        grouped.put('ListMappingGroup.Global_Key__c', 'g-1');
        org.child(new List<String>{ fid('S0C', 2), S1, null }, new List<String>{ 'Field', 'Tag1', 'Field', 'Tag2' });
        Map<String, Object> cond = org.rule(new List<String>{ S2, 'Cond Rule', 'gk-2' }, new List<String>{ 'Class PC_X', 'T_SHIP' });
        cond.put('ConditionData', COND_SRC);
        cond.put('ExecuteOnRuleId', fid('9Qw', 7));
        cond.put('ExecuteOnRule.Name', 'DFO_src_RS');
        Map<String, Object> same = org.rule(new List<String>{ S3, 'Same Rule', 'gk-3' }, new List<String>{ 'O_TV', 'T_TV' });
        same.put('Priority', 2);
        same.put('ConditionData', COND_SRC);
        same.put('ExecuteOnRuleId', fid('9Qw', 8));
        org.child(new List<String>{ fid('S0C', 3), S3, 'cgk-3' }, new List<String>{ 'Field', 'Tag3', 'Attribute', 'ATT_B' });
        org.rule(new List<String>{ fid('S0R', 4), 'Missing Product', 'gk-4' }, new List<String>{ 'O_NONE', 'T_TV' });
        org.rule(new List<String>{ fid('S0R', 5), 'Twin', null }, new List<String>{ 'O_TV', 'T_TV' });
        org.rule(new List<String>{ fid('S0R', 6), 'Uncoded', 'gk-6' }, new List<String>{ 'O_TV', 'T_TV' }).put('SourceProduct.ProductCode', '');
        org.rule(new List<String>{ fid('S0R', 7), 'Legacy', 'gk-7' }, new List<String>{ 'O_TV', 'T_FIBE' });
        return org;
    }

    // Target: Same Rule (other priority, condition and calculation, one extra enrichment rule), two Twins, Legacy.
    /**
     * @description Target org with the rules listed above.
     * @return Fake org
     */
    public static FakeOrg target() {
        FakeOrg org = new FakeOrg();
        for (String code : new List<String>{ 'O_FIBE', 'T_FIBE', 'T_SHIP', 'O_TV', 'T_TV' }) {
            org.product(code);
        }
        org.code(org.classes, '11B', 'PC_X').code(org.attrs, '0tj', 'ATT_A').code(org.attrs, '0tj', 'ATT_B');
        org.groups.add(new Map<String, Object>{ 'Id' => fid('1B8', 9), 'Name' => 'Grp1', 'Global_Key__c' => 'g-1' });
        for (String tag : new List<String>{ 'Tag1', 'Tag2', 'Tag3' }) {
            org.tags.add(new Map<String, Object>{ 'Title' => tag });
        }
        Map<String, Object> same = org.rule(new List<String>{ T3, 'Same Rule', 'gk-3' }, new List<String>{ 'O_TV', 'T_TV' });
        same.put('Priority', 5);
        same.put('ConditionData', COND_OLD);
        same.put('ExecuteOnRuleId', fid('9Qw', 9));
        org.child(new List<String>{ fid('T0C', 3), T3, null }, new List<String>{ 'Field', 'Tag3', 'Attribute', 'ATT_B' }).put('CalculationMethod', 'Static-Lookup');
        org.child(new List<String>{ fid('T0C', 9), T3, null }, new List<String>{ 'Field', 'Extra', 'Field', 'Extra2' });
        org.rule(new List<String>{ fid('T0R', 5), 'Twin', null }, new List<String>{ 'O_TV', 'T_TV' });
        org.rule(new List<String>{ fid('T0R', 6), 'Twin', null }, new List<String>{ 'O_TV', 'T_TV' });
        org.rule(new List<String>{ fid('T0R', 7), 'Legacy', null }, new List<String>{ 'O_TV', 'T_FIBE' });
        return org;
    }

    static WD_DecompPlanner.Result build(String mode, FakeOrg src, FakeOrg tgt) {
        return WD_DecompPlanner.build(new WD_DecompPlanner.Scope(mode, null), src, tgt);
    }

    /**
     * @description Plan of the rule with this name.
     * @param res Planner result
     * @param name Rule name
     * @return Plan, or null
     */
    public static WD_DecompPlanner.Plan byName(WD_DecompPlanner.Result res, String name) {
        for (WD_DecompPlanner.Plan plan : res.plans) {
            if (plan.name == name) {
                return plan;
            }
        }
        return null;
    }

    @IsTest
    static void graphReadsCodesChildrenAndMatches() {
        System.runAs(admin()) {
            WD_DecompGraph.Snapshot snap = WD_DecompGraph.load(source());
            WD_DecompGraph.Rule fibe = snap.byGlobalKey.get('gk-1');
            System.assertEquals('O_FIBE → T_FIBE', fibe.label());
            System.assertEquals(2, fibe.children.size());
            System.assertEquals('Attribute ATT_A → Attribute ATT_B', fibe.children[0].label());
            System.assertEquals('Grp1', fibe.children[0].groupRef());
            System.assertEquals('Class PC_X', snap.byGlobalKey.get('gk-2').sourceRef);
            System.assertEquals('DFO_src_RS', snap.byGlobalKey.get('gk-2').ruleSet);
            System.assertEquals(new List<String>{ 'SourceProduct' }, snap.byGlobalKey.get('gk-6').uncoded);
            WD_DecompGraph.Snapshot tgt = WD_DecompGraph.load(target());
            System.assertEquals(T3, tgt.match(snap.byGlobalKey.get('gk-3')).id, 'Global Key match');
            System.assertEquals(fid('T0R', 7), tgt.match(snap.byGlobalKey.get('gk-7')).id, 'identity match');
            WD_DecompGraph.Rule twin = WD_DecompGraph.toRule(source().rules[4]);
            System.assertEquals('Twin', twin.name);
            System.assertEquals(null, tgt.match(twin));
            System.assertEquals(2, tgt.sameIdentity(twin));
        }
    }

    @IsTest
    static void createPlansMissingRulesAndHolds() {
        System.runAs(admin()) {
            WD_DecompPlanner.Result res = build(WD_Constants.CONTEXT_MODE_CREATE, source(), target());
            WD_DecompPlanner.Plan fibe = byName(res, 'Fibe Rule');
            System.assertEquals(WD_Constants.CHANGE_CREATE, fibe.change);
            System.assertEquals(2, fibe.childOps.size());
            System.assertEquals(fibe.ruleOp, fibe.childOps[0].needs.get('DecompositionRuleId'));
            System.assertEquals(fid('1B8', 9), fibe.childOps[0].fields.get('ListMappingGroupId'));
            System.assertEquals(fid('0tj', 1), fibe.childOps[0].fields.get('SourceAttributeDefinitionId'));
            System.assertEquals(fid('0tj', 2), fibe.childOps[0].fields.get('DestinationAttributeIdentifier'));
            System.assertEquals(1, fibe.ruleOp.fields.get('Priority'));

            WD_DecompPlanner.Plan cond = byName(res, 'Cond Rule');
            System.assert(!cond.condition.contains('DFO_src_RS'), 'compiled names are stripped');
            System.assertEquals(fid('11B', 1), cond.ruleOp.fields.get('SourceProductClassificationId'));

            System.assert(byName(res, 'Missing Product').blockers[0].contains('ProductCode O_NONE is not on the target'));
            System.assert(byName(res, 'Twin').blockers[0].contains('2 target rules'));
            System.assert(byName(res, 'Uncoded').blockers[0].contains('has no code'));
            System.assertEquals(null, byName(res, 'Same Rule'), 'modify only');
            System.assertEquals(null, byName(res, 'Legacy'), 'modify only');
            System.assertEquals(5, res.plans.size());
        }
    }

    @IsTest
    static void refsHoldDuplicateCodesAndSplitLongLists() {
        System.runAs(admin()) {
            FakeOrg tgt = target().product('T_TV');
            List<WD_DecompGraph.Rule> rules = new List<WD_DecompGraph.Rule>();
            for (Integer i = 0; i < 101; i++) {
                rules.add(
                    WD_DecompGraph.toRule(
                        new Map<String, Object>{ 'Id' => fid('S2R', i), 'DestinationProductId' => 'x', 'DestinationProduct.ProductCode' => 'P' + i }
                    )
                );
            }
            WD_DecompRefs refs = WD_DecompRefs.load(tgt, rules);
            List<String> blockers = new List<String>();
            System.assertEquals(null, refs.product('T_TV', blockers));
            System.assert(blockers[0].contains('on 2 target records'), blockers);
            System.assertEquals(null, refs.attribute('ATT_NONE', blockers));
            System.assertEquals(2, blockers.size());
        }
    }

    @IsTest
    static void missingContextTagHoldsCreateAndModify() {
        System.runAs(admin()) {
            FakeOrg tgt = target();
            tgt.tags.remove(1);
            WD_DecompPlanner.Plan fibe = byName(build(WD_Constants.CONTEXT_MODE_CREATE, source(), tgt), 'Fibe Rule');
            System.assertEquals(WD_Constants.CHANGE_HOLD, fibe.change);
            System.assert(fibe.blockers[0].contains('context tag Tag2 is not in an active context definition'), fibe.blockers);
            System.assertEquals(1, fibe.blockers.size(), 'Tag1 is on the target');
            System.assertEquals(null, fibe.ruleOp);

            tgt = target();
            tgt.tags.remove(2);
            System.assertEquals(
                WD_Constants.CHANGE_UPDATE,
                byName(build(WD_Constants.CONTEXT_MODE_MODIFY, source(), tgt), 'Same Rule').change,
                'an unchanged tag is not checked'
            );
            tgt.children[0].put('Global_Key__c', 'cgk-3');
            tgt.children[0].put('SourceContextTag', 'OldTag');
            WD_DecompPlanner.Plan same = byName(build(WD_Constants.CONTEXT_MODE_MODIFY, source(), tgt), 'Same Rule');
            System.assertEquals(WD_Constants.CHANGE_HOLD, same.change);
            System.assert(String.join(same.blockers, ' ').contains('context tag Tag3'), same.blockers);
            System.assert(same.ops.isEmpty() && same.childOps.isEmpty(), 'nothing is written');
        }
    }

    @IsTest
    static void modifyListsEveryDifference() {
        System.runAs(admin()) {
            WD_DecompPlanner.Result res = build(WD_Constants.CONTEXT_MODE_MODIFY, source(), target());
            WD_DecompPlanner.Plan same = byName(res, 'Same Rule');
            System.assertEquals(WD_Constants.CHANGE_UPDATE, same.change);
            String actions = String.join(same.actions, '\n');
            System.assert(actions.contains('Priority: 5 → 2'), actions);
            System.assert(actions.contains('Condition differs'), actions);
            System.assert(actions.contains('CalculationMethod: Static-Lookup → Ad-verbatim'), actions);
            System.assert(actions.contains('Stamp Global Key cgk-3'), actions);
            System.assert(String.join(same.notes, ' ').contains('Target-only enrichment Field Extra'), same.notes);
            System.assertEquals(COND_OLD, same.oldCondition);

            WD_DecompPlanner.Plan legacy = byName(res, 'Legacy');
            System.assertEquals('Stamp Global Key gk-7', legacy.actions[0]);
            System.assertEquals(WD_Constants.CHANGE_HOLD, byName(res, 'Twin').change);
            System.assertEquals(null, byName(res, 'Fibe Rule'), 'create only');
        }
    }

    @IsTest
    static void modifyCoversSourceDestinationAndConditionCases() {
        System.runAs(admin()) {
            FakeOrg src = source();
            src.rules[2].put('Name', 'Renamed');
            src.rules[2].put('DestinationProduct.ProductCode', 'T_FIBE');
            src.rules[2].put('SourceProduct.ProductCode', 'O_FIBE');
            src.rules[2].put('ConditionData', null);
            src.children[2].put('DestinationAttributeDefinition.Code', 'ATT_A');
            src.children[2].put('ListMappingGroup.Name', 'Grp1');
            FakeOrg tgt = target();
            tgt.children[0].put('Global_Key__c', 'cgk-3');
            WD_DecompPlanner.Plan plan = byName(build(WD_Constants.CONTEXT_MODE_MODIFY, src, tgt), 'Renamed');
            String actions = String.join(plan.actions, '\n');
            System.assert(actions.contains('Name: Same Rule → Renamed'), actions);
            System.assert(actions.contains('Source: O_TV → O_FIBE'), actions);
            System.assert(actions.contains('Destination: T_TV → T_FIBE'), actions);
            System.assert(actions.contains('Destination attribute: ATT_B → ATT_A'), actions);
            System.assert(actions.contains('Value transform group: (none) → Grp1'), actions);
            System.assert(String.join(plan.notes, ' ').contains('condition the source rule does not have'), plan.notes);

            FakeOrg uncompiled = target();
            uncompiled.rules[0].put('ConditionData', COND_SRC);
            uncompiled.rules[0].put('ExecuteOnRuleId', null);
            uncompiled.rules[0].put('Priority', 2);
            WD_DecompPlanner.Plan compileOnly = byName(build(WD_Constants.CONTEXT_MODE_MODIFY, source(), uncompiled), 'Same Rule');
            System.assert(String.join(compileOnly.actions, ' ').contains('not compiled on the target'), compileOnly.actions);
            System.assertNotEquals(null, compileOnly.condition);
        }
    }

    @IsTest
    static void deletePlansChildrenFirst() {
        System.runAs(admin()) {
            FakeOrg tgt = target();
            WD_DecompPlanner.Result res = build(WD_Constants.CONTEXT_MODE_DELETE, null, tgt);
            System.assertEquals(4, res.plans.size());
            WD_DecompPlanner.Plan same = byName(res, 'Same Rule');
            System.assertEquals(3, same.ops.size());
            System.assert(same.notes[0].contains('compiled condition'), same.notes);
            WD_DecompApply.run(tgt, new List<WD_DecompPlanner.Plan>{ same });
            System.assertEquals('delete ProductDecompEnrichmentRule ' + fid('T0C', 3), tgt.writes[0], 'children first');
            System.assertEquals('delete ProductFulfillmentDecompRule ' + T3, tgt.writes[2]);
        }
    }

    @IsTest
    static void applyCompilesConditionThenCreatesChildren() {
        System.runAs(admin()) {
            FakeOrg tgt = target();
            WD_DecompPlanner.Result res = build(WD_Constants.CONTEXT_MODE_CREATE, source(), tgt);
            WD_DecompPlanner.Plan fibe = byName(res, 'Fibe Rule');
            WD_DecompPlanner.Plan cond = byName(res, 'Cond Rule');
            WD_DecompApply.run(tgt, new List<WD_DecompPlanner.Plan>{ fibe, cond });
            System.assertEquals(null, cond.compileError);
            System.assert(cond.ruleOp.ok());
            System.assert(tgt.writes[2].startsWith('compile ' + cond.ruleOp.resultId), tgt.writes);
            System.assertEquals(fibe.ruleOp.resultId, tgt.createdById.get(fibe.childOps[0].resultId).get('DecompositionRuleId'));
            System.assertEquals(1, WD_DecompApply.compileCount(new List<WD_DecompPlanner.Plan>{ fibe, cond }));
        }
    }

    @IsTest
    static void failedCompileRemovesNewRule() {
        System.runAs(admin()) {
            FakeOrg tgt = target();
            tgt.failCompile = true;
            WD_DecompPlanner.Plan cond = byName(build(WD_Constants.CONTEXT_MODE_CREATE, source(), tgt), 'Cond Rule');
            WD_DecompApply.run(tgt, new List<WD_DecompPlanner.Plan>{ cond });
            System.assert(cond.compileError.contains('removed again'), cond.compileError);
            System.assert(!cond.ruleOp.ok());
            System.assertEquals('delete ProductFulfillmentDecompRule ' + cond.ruleOp.resultId, tgt.writes[1]);

            FakeOrg silent = target();
            silent.noCompiled = true;
            silent.failDelete = true;
            WD_DecompPlanner.Plan again = byName(build(WD_Constants.CONTEXT_MODE_CREATE, source(), silent), 'Cond Rule');
            WD_DecompApply.run(silent, new List<WD_DecompPlanner.Plan>{ again });
            System.assert(again.compileError.contains('saved no compiled condition'), again.compileError);
            System.assert(again.compileError.contains('Removing the new rule failed too'), again.compileError);
        }
    }

    @IsTest
    static void failedCompileOnModifyPutsOldConditionBack() {
        System.runAs(admin()) {
            FakeOrg tgt = target();
            tgt.failCompile = true;
            WD_DecompPlanner.Plan same = byName(build(WD_Constants.CONTEXT_MODE_MODIFY, source(), tgt), 'Same Rule');
            WD_DecompApply.run(tgt, new List<WD_DecompPlanner.Plan>{ same });
            System.assert(same.compileError.contains('old condition was put back'), same.compileError);
            System.assert(tgt.writes[1].contains(COND_OLD.replace('"', '\\"')), tgt.writes);

            FakeOrg stuck = target();
            stuck.failCompile = true;
            WD_DecompPlanner.Plan again = byName(build(WD_Constants.CONTEXT_MODE_MODIFY, source(), stuck), 'Same Rule');
            again.ruleOp.fields.remove('ConditionData');
            WD_DecompApply.run(stuck, new List<WD_DecompPlanner.Plan>{ again });
            System.assert(again.compileError.contains('not changed'), again.compileError);

            FakeOrg refuses = target();
            refuses.failCompile = true;
            refuses.failUpdate = true;
            WD_DecompPlanner.Plan third = byName(build(WD_Constants.CONTEXT_MODE_MODIFY, source(), refuses), 'Same Rule');
            WD_DecompApply.run(refuses, new List<WD_DecompPlanner.Plan>{ third });
            System.assert(third.compileError.contains('Putting the old condition back failed too'), third.compileError);
        }
    }

    @IsTest
    static void portWithoutLightningRulesCannotCompile() {
        System.runAs(admin()) {
            WD_DecompPlanner.Plan cond = byName(build(WD_Constants.CONTEXT_MODE_CREATE, source(), target()), 'Cond Rule');
            WD_TestMock mock = new WD_TestMock();
            WD_DecompApply.run(mock, new List<WD_DecompPlanner.Plan>{ cond });
            System.assert(cond.compileError.contains('cannot save Lightning rules'), cond.compileError);
            System.assertEquals(mock, WD_DecompJob.writePort(mock));
        }
    }

    /**
     * @description Inserts a source and a target connection.
     * @return Connections, source first
     */
    public static List<WD_Org_Connection__c> connections() {
        List<WD_Org_Connection__c> rows = new List<WD_Org_Connection__c>{
            new WD_Org_Connection__c(
                Name = 'DecSource',
                Alias__c = 'Bell-DevAtlantic',
                Auth_Type__c = WD_Constants.AUTH_SESSION,
                Status__c = WD_Constants.STATUS_CONNECTED,
                Org_Id__c = '00D000000000001AAA'
            ),
            new WD_Org_Connection__c(
                Name = 'DecTarget',
                Alias__c = 'bell-QAAtlantic',
                Auth_Type__c = WD_Constants.AUTH_SESSION,
                Status__c = WD_Constants.STATUS_CONNECTED,
                Org_Id__c = '00D000000000002AAA'
            )
        };
        insert rows;
        return rows;
    }

    /**
     * @description Row Ids of a session with this change; null for every row.
     * @param sessionId Session Id
     * @param change Change type, or null
     * @return Row Ids in sort order
     */
    public static List<Id> pick(Id sessionId, String change) {
        List<Id> out = new List<Id>();
        for (WD_Types.DiffView row : WD_WorkspaceDeployerCtrl.listDiffs(sessionId)) {
            if (row.changeType == change || change == null) {
                out.add(row.id);
            }
        }
        return out;
    }

    @IsTest
    static void checkThenDeployThroughController() {
        System.runAs(admin()) {
            List<WD_Org_Connection__c> conns = connections();
            FakeOrg tgt = target();
            WD_OrgGateway.mockPorts.put(conns[0].Id, source());
            WD_OrgGateway.mockPorts.put(conns[1].Id, tgt);
            Test.startTest();
            WD_Types.SessionView view = WD_DecompDeployerCtrl.startCheck(conns[0].Id, conns[1].Id, 'create');
            Test.stopTest();
            view = WD_WorkspaceDeployerCtrl.getSession(view.id);
            System.assertEquals(WD_Constants.SESSION_READY, view.status, '' + view.errorMessage);
            System.assertEquals(2, view.createCount);
            System.assertEquals(3, view.skipCount);
            System.assert(view.resultSummary.contains('2 missing on the target'), view.resultSummary);

            List<Id> ids = pick(view.id, null);
            view = WD_DecompDeployerCtrl.saveSelection(view.id, ids);
            System.assertEquals(2, view.selectedCount, 'held rows are never ticked');
            view = WD_DecompDeployerCtrl.startApply(view.id);
            System.assertEquals(WD_Constants.SESSION_DEPLOYING, view.status);
            new WD_DecompJob(view.id, true).execute(null);
            view = WD_WorkspaceDeployerCtrl.getSession(view.id);
            System.assertEquals(WD_Constants.SESSION_DONE, view.status, '' + view.errorMessage);
            for (WD_Diff_Item__c row : [
                SELECT Deploy_Status__c, Deploy_Message__c, Target_Id__c, Kind__c
                FROM WD_Diff_Item__c
                WHERE Session__c = :view.id AND Selected__c = true
            ]) {
                System.assertEquals('Created', row.Deploy_Status__c, row.Deploy_Message__c);
                System.assertEquals(WD_DecompJob.KIND, row.Kind__c);
                System.assert(String.isNotBlank(row.Target_Id__c));
            }
        }
    }

    @IsTest
    static void modifyAndDeleteRunsReportRowResults() {
        System.runAs(admin()) {
            List<WD_Org_Connection__c> conns = connections();
            FakeOrg tgt = target();
            tgt.failCompile = true;
            WD_OrgGateway.mockPorts.put(conns[0].Id, source());
            WD_OrgGateway.mockPorts.put(conns[1].Id, tgt);
            WD_Types.SessionView view = WD_DecompDeployerCtrl.startCheck(conns[0].Id, conns[1].Id, 'modify');
            new WD_DecompJob(view.id, false).execute(null);
            WD_DecompDeployerCtrl.saveSelection(view.id, pick(view.id, WD_Constants.CHANGE_UPDATE));
            new WD_DecompJob(view.id, true).execute(null);
            view = WD_WorkspaceDeployerCtrl.getSession(view.id);
            System.assertEquals(WD_Constants.SESSION_ERROR, view.status);
            System.assert(view.resultSummary.contains('1 of 2'), view.resultSummary);

            WD_Types.SessionView del = WD_DecompDeployerCtrl.startCheck(conns[0].Id, conns[1].Id, 'delete');
            new WD_DecompJob(del.id, false).execute(null);
            del = WD_WorkspaceDeployerCtrl.getSession(del.id);
            System.assertEquals(4, del.updateCount);
            WD_DecompDeployerCtrl.saveSelection(del.id, pick(del.id, WD_Constants.CHANGE_DELETE));
            new WD_DecompJob(del.id, true).execute(null);
            System.assertEquals(WD_Constants.SESSION_DONE, WD_WorkspaceDeployerCtrl.getSession(del.id).status);
        }
    }

    @IsTest
    static void guardsAndErrors() {
        System.runAs(admin()) {
            List<WD_Org_Connection__c> conns = connections();
            List<String> errors = new List<String>();
            List<List<Object>> bad = new List<List<Object>>{
                new List<Object>{ null, conns[1].Id, 'create' },
                new List<Object>{ conns[0].Id, conns[0].Id, 'create' },
                new List<Object>{ conns[0].Id, conns[1].Id, 'merge' }
            };
            for (List<Object> args : bad) {
                try {
                    WD_DecompDeployerCtrl.startCheck((Id) args[0], (Id) args[1], (String) args[2]);
                } catch (AuraHandledException ex) {
                    errors.add(ex.getMessage());
                }
            }
            System.assertEquals(3, errors.size(), errors);

            WD_OrgGateway.mockPorts.put(conns[0].Id, source());
            WD_OrgGateway.mockPorts.put(conns[1].Id, target());
            WD_Types.SessionView view = WD_DecompDeployerCtrl.startCheck(conns[0].Id, conns[1].Id, 'create');
            try {
                WD_DecompDeployerCtrl.startApply(view.id);
            } catch (AuraHandledException ex) {
                errors.add(ex.getMessage());
            }
            new WD_DecompJob(view.id, false).execute(null);
            try {
                WD_DecompDeployerCtrl.startApply(view.id);
            } catch (AuraHandledException ex) {
                errors.add(ex.getMessage());
            }
            new WD_DecompJob(view.id, true).execute(null);
            System.assert(WD_WorkspaceDeployerCtrl.getSession(view.id).errorMessage.contains('Tick at least one row'));

            WD_Deploy_Session__c other = new WD_Deploy_Session__c(
                Source_Connection__c = conns[0].Id,
                Target_Connection__c = conns[1].Id,
                Workspace_Name__c = 'Not a decomposition run'
            );
            insert other;
            try {
                WD_DecompDeployerCtrl.saveSelection(other.Id, new List<Id>());
            } catch (AuraHandledException ex) {
                errors.add(ex.getMessage());
            }
            new WD_DecompJob(other.Id, false).execute(null);
            System.assertEquals(WD_Constants.SESSION_ERROR, [SELECT Status__c FROM WD_Deploy_Session__c WHERE Id = :other.Id].Status__c);
            System.assertEquals(6, errors.size(), errors);
            System.assertEquals(null, WD_DecompJob.config('{bad'));
        }
    }

    @IsTest
    static void deployReplansAndCapsConditions() {
        System.runAs(admin()) {
            List<WD_Org_Connection__c> conns = connections();
            FakeOrg src = source();
            for (Integer i = 0; i < WD_DecompApply.MAX_COMPILES; i++) {
                src.rule(new List<String>{ fid('S1R', i), 'Cond ' + i, 'cgk-' + i }, new List<String>{ 'Class PC_X', 'T_SHIP' }).put('ConditionData', COND_SRC);
            }
            FakeOrg tgt = target();
            WD_OrgGateway.mockPorts.put(conns[0].Id, src);
            WD_OrgGateway.mockPorts.put(conns[1].Id, tgt);
            WD_Types.SessionView view = WD_DecompDeployerCtrl.startCheck(conns[0].Id, conns[1].Id, 'create');
            new WD_DecompJob(view.id, false).execute(null);
            WD_DecompDeployerCtrl.saveSelection(view.id, pick(view.id, null));
            new WD_DecompJob(view.id, true).execute(null);
            System.assert(WD_WorkspaceDeployerCtrl.getSession(view.id).errorMessage.contains('Tick at most'));
            System.assertEquals(0, tgt.writes.size(), 'nothing was changed');

            WD_Diff_Item__c row = new WD_Diff_Item__c();
            System.assertEquals(false, WD_DecompRows.applyResult(row, null));
            System.assert(row.Deploy_Message__c.contains('already matches'));
            WD_DecompPlanner.Plan held = byName(build(WD_Constants.CONTEXT_MODE_CREATE, source(), target()), 'Twin');
            System.assertEquals(false, WD_DecompRows.applyResult(row, held));
            System.assert(row.Deploy_Message__c.startsWith('Now on hold'));
        }
    }
}
/**
 * Tests for choosing parts of a decomposition rule row: rule fields, execution rule and enrichment rules.
 *
 * @author Adarsh Dandriyal
 * @date 2026-12-15
 * @group P2O Team
 */
@IsTest
private class WD_DecompPartsTest {
    static WD_DecompPlanner.Scope scope(String mode, Map<String, Set<String>> skipped) {
        WD_DecompPlanner.Scope out = new WD_DecompPlanner.Scope(mode, null);
        out.skipped = skipped;
        return out;
    }

    static String fid(String prefix, Integer n) {
        return WD_DecompDeployerTest.fid(prefix, n);
    }

    @IsTest
    static void modifyCanSkipExecutionRuleAndOneEnrichment() {
        System.runAs(WD_DecompDeployerTest.admin()) {
            String enr = WD_DecompParts.ENRICHMENT_PREFIX + fid('S0C', 3);
            WD_DecompDeployerTest.FakeOrg tgt = WD_DecompDeployerTest.target();
            Map<String, Set<String>> skipped = new Map<String, Set<String>>{
                WD_DecompDeployerTest.S3 => new Set<String>{ WD_DecompParts.CONDITION, enr }
            };
            WD_DecompPlanner.Result res = WD_DecompPlanner.build(
                scope(WD_Constants.CONTEXT_MODE_MODIFY, skipped),
                WD_DecompDeployerTest.source(),
                tgt
            );
            WD_DecompPlanner.Plan same = WD_DecompDeployerTest.byName(res, 'Same Rule');
            System.assertEquals(null, same.condition, 'the execution rule is left as it is');
            System.assertEquals(2, same.ruleOp.fields.get('Priority'));
            System.assert(!same.ruleOp.fields.containsKey('ConditionData'));
            System.assert(same.childOps.isEmpty(), 'the unticked enrichment rule is not written');
            System.assertEquals(2, same.skippedText.size(), same.skippedText);
            Map<String, WD_DecompParts.Part> parts = WD_DecompParts.byId(same.parts);
            System.assert(parts.containsKey('field:Priority'), parts.keySet());
            System.assertEquals(WD_DecompParts.GROUP_EXECUTION, parts.get(WD_DecompParts.CONDITION).groupName);
            WD_DecompApply.run(tgt, new List<WD_DecompPlanner.Plan>{ same });
            System.assert(!String.join(tgt.writes, ' ').contains('compile'), tgt.writes);
            WD_Diff_Item__c row = WD_DecompRows.toRow(null, same, 1);
            System.assert(WD_DecompRows.applyResult(row, same), row.Deploy_Message__c);
            System.assert(row.Deploy_Message__c.contains('Left out, as you chose'), row.Deploy_Message__c);
            System.assertEquals(3, WD_DecompParts.parse(row.Parts_Json__c).size(), row.Parts_Json__c);
        }
    }

    @IsTest
    static void createCanSkipExecutionRuleButNotTheRule() {
        System.runAs(WD_DecompDeployerTest.admin()) {
            Map<String, Set<String>> skipped = new Map<String, Set<String>>{
                WD_DecompDeployerTest.S1 => new Set<String>{ WD_DecompParts.RULE, WD_DecompParts.ENRICHMENT_PREFIX + fid('S0C', 2) },
                WD_DecompDeployerTest.S2 => new Set<String>{ WD_DecompParts.CONDITION }
            };
            WD_DecompPlanner.Result res = WD_DecompPlanner.build(
                scope(WD_Constants.CONTEXT_MODE_CREATE, skipped),
                WD_DecompDeployerTest.source(),
                WD_DecompDeployerTest.target()
            );
            WD_DecompPlanner.Plan cond = WD_DecompDeployerTest.byName(res, 'Cond Rule');
            System.assertEquals(null, cond.condition);
            System.assert(!cond.ruleOp.fields.containsKey('ConditionData'));
            System.assert(String.join(cond.notes, ' ').contains('no execution rule'), cond.notes);
            System.assert(String.isNotBlank(WD_DecompParts.byId(cond.parts).get(WD_DecompParts.CONDITION).warning));
            WD_DecompPlanner.Plan fibe = WD_DecompDeployerTest.byName(res, 'Fibe Rule');
            System.assertNotEquals(null, fibe.ruleOp, 'the rule part is locked on create');
            System.assert(WD_DecompParts.byId(fibe.parts).get(WD_DecompParts.RULE).locked);
            System.assertEquals(1, fibe.childOps.size());
        }
    }

    @IsTest
    static void deleteCanRemoveOnlyChosenEnrichment() {
        System.runAs(WD_DecompDeployerTest.admin()) {
            String keep = WD_DecompParts.ENRICHMENT_PREFIX + fid('T0C', 9);
            WD_DecompDeployerTest.FakeOrg tgt = WD_DecompDeployerTest.target();
            Map<String, Set<String>> skipped = new Map<String, Set<String>>{
                WD_DecompDeployerTest.T3 => new Set<String>{ WD_DecompParts.RULE, keep }
            };
            WD_DecompPlanner.Plan same = WD_DecompDeployerTest.byName(
                WD_DecompPlanner.build(scope(WD_Constants.CONTEXT_MODE_DELETE, skipped), null, tgt),
                'Same Rule'
            );
            System.assertEquals(null, same.ruleOp, 'the rule stays');
            System.assertEquals(1, same.ops.size());
            System.assert(same.actions[0].contains('(the rule stays)'), same.actions);
            System.assert(WD_DecompParts.byId(same.parts).get(keep).followsRule);
            WD_DecompApply.run(tgt, new List<WD_DecompPlanner.Plan>{ same });
            System.assertEquals(new List<String>{ 'delete ProductDecompEnrichmentRule ' + fid('T0C', 3) }, tgt.writes);

            skipped.get(WD_DecompDeployerTest.T3).add(WD_DecompParts.ENRICHMENT_PREFIX + fid('T0C', 3));
            WD_DecompPlanner.Plan none = WD_DecompDeployerTest.byName(
                WD_DecompPlanner.build(scope(WD_Constants.CONTEXT_MODE_DELETE, skipped), null, WD_DecompDeployerTest.target()),
                'Same Rule'
            );
            WD_Diff_Item__c row = new WD_Diff_Item__c();
            System.assertEquals(false, WD_DecompRows.applyResult(row, none));
            System.assert(row.Deploy_Message__c.startsWith('Nothing written'), row.Deploy_Message__c);
        }
    }

    @IsTest
    static void partChoiceIsStoredValidatedAndDeployed() {
        System.runAs(WD_DecompDeployerTest.admin()) {
            List<WD_Org_Connection__c> conns = WD_DecompDeployerTest.connections();
            WD_DecompDeployerTest.FakeOrg tgt = WD_DecompDeployerTest.target();
            WD_OrgGateway.mockPorts.put(conns[0].Id, WD_DecompDeployerTest.source());
            WD_OrgGateway.mockPorts.put(conns[1].Id, tgt);
            WD_Types.SessionView view = WD_DecompDeployerCtrl.startCheck(conns[0].Id, conns[1].Id, 'modify');
            new WD_DecompJob(view.id, false).execute(null);
            Map<String, Id> rowIds = new Map<String, Id>();
            for (WD_Types.DiffView row : WD_WorkspaceDeployerCtrl.listDiffs(view.id)) {
                rowIds.put(row.recordName, row.id);
            }
            System.assertEquals(2, WD_DecompDeployerCtrl.listParts(view.id).size(), 'held rows have no parts');
            Id same = rowIds.get('Same Rule');
            Id legacy = rowIds.get('Legacy');
            List<String> errors = new List<String>();
            for (String bad : new List<String>{ '{"' + legacy + '":["globalKey"]}', '{bad' }) {
                try {
                    WD_DecompDeployerCtrl.saveChoices(view.id, new List<Id>{ legacy }, bad);
                } catch (AuraHandledException ex) {
                    errors.add(ex.getMessage());
                }
            }
            System.assertEquals(2, errors.size(), errors);
            WD_DecompDeployerCtrl.saveChoices(view.id, new List<Id>{ same }, '{"' + same + '":["condition"]}');
            WD_Diff_Item__c saved = [SELECT Parts_Json__c FROM WD_Diff_Item__c WHERE Id = :same];
            System.assertEquals(new Set<String>{ WD_DecompParts.CONDITION }, WD_DecompParts.skipped(saved.Parts_Json__c));
            new WD_DecompJob(view.id, true).execute(null);
            System.assert(!String.join(tgt.writes, ' ').contains('compile'), tgt.writes);
            WD_Diff_Item__c done = [SELECT Deploy_Status__c, Deploy_Message__c FROM WD_Diff_Item__c WHERE Id = :same];
            System.assertEquals('Updated', done.Deploy_Status__c, done.Deploy_Message__c);
            System.assert(done.Deploy_Message__c.contains('Execution rule'), done.Deploy_Message__c);
        }
    }

    @IsTest
    static void partsRulesForLockedAndDeleteRows() {
        System.runAs(WD_DecompDeployerTest.admin()) {
            List<WD_DecompParts.Part> parts = new List<WD_DecompParts.Part>{
                WD_DecompParts.part(WD_DecompParts.RULE, WD_DecompParts.GROUP_RULE, 'Delete rule').about('R'),
                WD_DecompParts.part('enr:1', WD_DecompParts.GROUP_ENRICHMENT, 'Delete enrichment').about('E')
            };
            parts[1].followsRule = true;
            String raw = WD_DecompParts.toJson(parts);
            String chosen = WD_DecompParts.choose(raw, new Set<String>{ 'enr:1' }, 'R');
            System.assert(WD_DecompParts.skipped(chosen).isEmpty(), 'deleting the rule takes its enrichment rules');
            chosen = WD_DecompParts.choose(raw, new Set<String>{ WD_DecompParts.RULE }, 'R');
            System.assertEquals(new Set<String>{ WD_DecompParts.RULE }, WD_DecompParts.skipped(chosen));
            parts[0].lock();
            String message = '';
            try {
                WD_DecompParts.choose(WD_DecompParts.toJson(parts), new Set<String>{ WD_DecompParts.RULE }, 'R');
            } catch (WD_Types.AppException ex) {
                message = ex.getMessage();
            }
            System.assert(message.contains('always deployed'), message);
            System.assertEquals(null, WD_DecompParts.toJson(new List<WD_DecompParts.Part>()));
            System.assert(WD_DecompParts.parse('{bad').isEmpty());
            System.assertEquals(null, WD_DecompParts.choose(null, new Set<String>(), 'R'));
            System.assert(WD_DecompParts.offByRow('').isEmpty());
            System.assertEquals(
                'A\nLeft out, as you chose: B',
                WD_DecompParts.message(new List<String>{ 'A' }, new List<String>{ 'B' })
            );
        }
    }

    @IsTest
    static void staleCompiledConditionIsRecompiled() {
        System.runAs(WD_DecompDeployerTest.admin()) {
            WD_DecompDeployerTest.FakeOrg matching = WD_DecompDeployerTest.target();
            matching.rules[0].put('ConditionData', WD_DecompDeployerTest.COND_SRC);
            matching.rules[0].put('Priority', 2);
            matching.children[0].put('Global_Key__c', 'cgk-3');
            matching.children[0].put('CalculationMethod', null);
            WD_DecompPlanner.Plan unread = modify(matching);
            matching.failRuleRead = true;
            WD_DecompPlanner.Plan failed = modify(matching);
            matching.failRuleRead = false;
            matching.ruleKeys = new Map<String, List<String>>{
                WD_DecompDeployerTest.T3 => new List<String>{ '1|stitags_y|equals|supplementalorder' }
            };
            WD_DecompPlanner.Plan stale = modify(matching);
            System.assert(unread == null || unread.condition == null, 'no compiled rules read: nothing to recompile');
            System.assert(failed == null || failed.condition == null, 'a failed read flags nothing');
            System.assert(String.join(stale.actions, ' ').contains('does not match its condition'), stale.actions);
            System.assertNotEquals(null, stale.condition);
            System.assertEquals(null, stale.oldCondition, 'the JSON is not rewritten');
        }
    }

    static WD_DecompPlanner.Plan modify(WD_DecompDeployerTest.FakeOrg tgt) {
        WD_DecompPlanner.Result res = WD_DecompPlanner.build(
            scope(WD_Constants.CONTEXT_MODE_MODIFY, new Map<String, Set<String>>()),
            WD_DecompDeployerTest.source(),
            tgt
        );
        return WD_DecompDeployerTest.byName(res, 'Same Rule');
    }
}

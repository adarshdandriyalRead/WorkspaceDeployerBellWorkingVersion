/**
 * Context tag hydration check across any mapping (OrderEntitiesMapping, AssetRecoveryCtx_Inbound, …).
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-29
 * @group P2O Team
 */
@IsTest
private class WD_ContextCheckTest {
    static final String ORDER_MAP = 'OrderEntitiesMapping';
    static final String ASSET_MAP = 'AssetRecoveryCtx_Inbound';
    static final String STC = 'SalesTransactionContextExt';
    static final String ARC = 'AssetRecoveryCtx';
    static final String CSC = 'ConsumerSalesContextExt';

    /** @description Canned context rows for one org, routed by the query shape. */
    class ContextPort implements WD_OrgPort {
        List<Map<String, Object>> tags = new List<Map<String, Object>>();
        List<Map<String, Object>> nodeTags = new List<Map<String, Object>>();
        List<Map<String, Object>> mappings = new List<Map<String, Object>>();
        List<Map<String, Object>> hydration = new List<Map<String, Object>>();
        List<Map<String, Object>> holders = new List<Map<String, Object>>();
        List<Map<String, Object>> defaults = new List<Map<String, Object>>{
            new Map<String, Object>{ 'Title' => ORDER_MAP, 'ContextDefinitionVersion.ContextDefinition.DeveloperName' => STC },
            new Map<String, Object>{ 'Title' => ASSET_MAP, 'ContextDefinitionVersion.ContextDefinition.DeveloperName' => ARC }
        };
        List<Map<String, Object>> libraries = new List<Map<String, Object>>();
        List<Map<String, Object>> rulesets = new List<Map<String, Object>>();
        Set<String> fields = new Set<String>();
        Boolean fail = false;
        Boolean failLibraries = false;

        public List<Map<String, Object>> query(String soql) {
            if (fail) {
                throw new WD_Types.AppException('context read failed');
            }
            if (soql.contains('FROM RuleLibraryVersion') || soql.contains('FROM Ruleset ')) {
                return libraryRows(soql);
            }
            if (soql.contains('FROM ContextTag WHERE ContextAttribute.')) {
                return tags;
            }
            if (soql.contains('FROM ContextTag')) {
                return nodeTags;
            }
            if (soql.contains('FROM ContextAttributeMapping')) {
                return mappings;
            }
            if (soql.contains('WHERE QueryAttribute IN')) {
                return holders;
            }
            if (soql.contains('FROM ContextAttrHydrationDetail')) {
                return hydration;
            }
            return defaults;
        }
        public String createRecord(String objectApi, Map<String, Object> values) {
            return null;
        }
        public void updateRecord(String objectApi, String recordId, Map<String, Object> values) {
            return;
        }
        public void deleteRecord(String objectApi, String recordId) {
            return;
        }
        public Boolean isHost() {
            return false;
        }
        public Set<String> fieldNames(String objectApi) {
            return fields;
        }
        public Set<String> writableFields(String objectApi, Boolean forCreate) {
            return new Set<String>();
        }

        ContextPort tag(String title, String attrId, String def, Boolean isTransient) {
            tags.add(
                new Map<String, Object>{
                    'Title' => title,
                    'ContextAttributeId' => attrId,
                    'ContextAttribute.IsTransient' => isTransient,
                    'ContextAttribute.ContextNode.ContextDefinitionVersion.ContextDefinition.DeveloperName' => def
                }
            );
            return this;
        }

        ContextPort mapped(String mapId, String attrId, String mappingTitle) {
            mappings.add(
                new Map<String, Object>{
                    'Id' => mapId,
                    'ContextAttributeId' => attrId,
                    'ContextNodeMapping.ContextMapping.Title' => mappingTitle
                }
            );
            return this;
        }

        ContextPort hydrates(String rowId, String mapId, String obj, String field, String parentId) {
            hydration.add(
                new Map<String, Object>{
                    'Id' => rowId,
                    'ContextAttributeMappingId' => mapId,
                    'ObjectName' => obj,
                    'QueryAttribute' => field,
                    'ParentHydrationDetailId' => parentId
                }
            );
            return this;
        }

        List<Map<String, Object>> libraryRows(String soql) {
            if (failLibraries) {
                throw new WD_Types.AppException('no RuleLibraryVersion');
            }
            return soql.contains('FROM Ruleset ') ? rulesets : libraries;
        }

        /**
         * @description Active library versions are read newest first, so add them newest first.
         * @param def Context definition of the version
         * @param created Version CreatedDate as REST returns it
         * @return This port
         */
        ContextPort library(String def, String created) {
            libraries.add(new Map<String, Object>{ 'ContextDefinitionName' => def, 'CreatedDate' => created });
            return this;
        }

        ContextPort ruleset(String rulesetId, String created) {
            rulesets.add(new Map<String, Object>{ 'Id' => rulesetId, 'CreatedDate' => created });
            return this;
        }
    }

    static String rule(List<String> tags) {
        List<String> vars = new List<String>();
        for (String tag : tags) {
            vars.add('{"name":"STITags_' + tag + '","dataType":"string","type":"Tag","contextTag":"' + tag + '"}');
        }
        return '{"Rules":[{"SequenceNumber":"1","Criteria":[],"Variables":[' + String.join(vars, ',') + ']}]}';
    }

    static WD_GraphExtractor.Graph graph() {
        WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
        src.steps.add(
            new Map<String, Object>{
                'Id' => 'stepA',
                'Name' => 'Create Subscriber',
                '_group' => 'Lane',
                'ExecuteOnConditionData' => rule(new List<String>{ 'Bpp__c', 'Nrf__c', 'Gone__c', 'Ok__c', 'Temp__c' }),
                'ResumeOnConditionData' => rule(new List<String>{ 'NodeTag' })
            }
        );
        src.steps.add(new Map<String, Object>{ 'Id' => 'stepB', 'Name' => 'Clean', '_group' => 'Lane', 'ExecuteOnConditionData' => rule(new List<String>{ 'Ok__c' }) });
        src.scenarios.add(new Map<String, Object>{ 'Id' => 'scA', 'Name' => 'Scenario A', '_group' => 'Lane', 'ConditionData' => rule(new List<String>{ 'Lonely__c', 'Other__c' }) });
        return src;
    }

    static ContextPort source() {
        ContextPort src = new ContextPort();
        src.tag('Bpp__c', 'sBpp', STC, false).mapped('smBpp', 'sBpp', ORDER_MAP)
            .hydrates('sh1', 'smBpp', 'OrderItem', 'Order', null)
            .hydrates('sh2', 'smBpp', 'Order', 'Bpp__c', 'sh1');
        src.tag('Nrf__c', 'sNrf', ARC, false).mapped('smNrf', 'sNrf', ASSET_MAP)
            .hydrates('sh3', 'smNrf', 'Asset_Recovery__c', 'Nrf_DateTime__c', null);
        src.tag('Ok__c', 'sOk', STC, false).mapped('smOk', 'sOk', ORDER_MAP)
            .hydrates('sh4', 'smOk', 'OrderItem', 'Ok__c', null);
        src.tag('Gone__c', 'sGone', STC, false).mapped('smGone', 'sGone', ORDER_MAP)
            .hydrates('sh5', 'smGone', 'OrderItem', 'Gone__c', null);
        src.tag('Temp__c', 'sTemp', STC, false).mapped('smTemp', 'sTemp', ORDER_MAP)
            .hydrates('sh6', 'smTemp', 'OrderItem', 'Temp__c', null);
        src.tag('Lonely__c', 'sLonely', STC, false);
        src.tag('Other__c', 'sOther', ARC, false).mapped('smOther', 'sOther', ASSET_MAP)
            .hydrates('sh7', 'smOther', 'Asset_Recovery__c', 'Missing_Field__c', null);
        return src;
    }

    static ContextPort target() {
        ContextPort tgt = new ContextPort();
        tgt.tag('Bpp__c', 'tBpp', STC, false).mapped('tmBpp', 'tBpp', ORDER_MAP);
        tgt.tag('Nrf__c', 'tNrf', ARC, false);
        tgt.tag('Ok__c', 'tOk', STC, false).mapped('tmOk', 'tOk', ORDER_MAP).hydrates('th1', 'tmOk', 'OrderItem', 'Ok__c', null);
        tgt.tag('Temp__c', 'tTemp', STC, true);
        tgt.tag('Lonely__c', 'tLonely', STC, false);
        tgt.tag('Other__c', 'tOther', ARC, false);
        tgt.nodeTags.add(new Map<String, Object>{ 'Title' => 'NodeTag' });
        tgt.holders.add(
            new Map<String, Object>{
                'ObjectName' => 'Asset_Recovery__c',
                'QueryAttribute' => 'Nrf_DateTime__c',
                'ContextAttributeMapping.ContextAttribute.Title' => 'Nrf_Date__c',
                'ContextAttributeMapping.ContextNodeMapping.ContextMapping.Title' => ASSET_MAP
            }
        );
        tgt.fields = new Set<String>{ 'Id', 'Name' };
        return tgt;
    }

    /** @description Each gap names the tag, the mapping it is missing from, the source path and the holder. */
    @IsTest
    static void notesNameTagMappingAndHolder() {
        Test.startTest();
        WD_ContextCheck.Result res = WD_ContextCheck.run(source(), target(), graph());
        Test.stopTest();
        System.assertEquals(null, res.skipped);
        String note = res.notes.get('stepA');
        System.assert(note != null, res.notes);
        System.assert(
            note.contains('Bpp__c is mapped but has no hydration rows in ' + ORDER_MAP + ' (' + STC + ')'),
            note
        );
        System.assert(note.contains('source hydrates it from OrderItem.Order > Order.Bpp__c'), note);
        System.assert(note.contains('Nrf__c has no mapping in ' + ASSET_MAP + ' (' + ARC + ')'), note);
        System.assert(note.contains('target attribute Nrf_Date__c already hydrates that path'), note);
        System.assert(note.contains('Gone__c is not a context tag on the target'), note);
        System.assert(!note.contains('Ok__c') && !note.contains('Temp__c') && !note.contains('NodeTag'), note);
        System.assert(note.startsWith('Execution rule: '), note);
        System.assert(!note.contains('Resume On rule'), note);
        System.assertEquals(false, res.notes.containsKey('stepB'), 'fully hydrated tag has no note');
        String scenario = res.notes.get('scA');
        System.assert(scenario.contains('Lonely__c is not hydrated on the source or the target in ' + ORDER_MAP), scenario);
        System.assert(scenario.contains('Asset_Recovery__c.Missing_Field__c does not exist on the target'), scenario);
    }

    /** @description Tags that exist only on the target still need hydration there. */
    @IsTest
    static void targetOnlyTagNeedsHydration() {
        ContextPort src = new ContextPort();
        ContextPort tgt = new ContextPort();
        tgt.tag('Bpp__c', 'tBpp', STC, false);
        WD_GraphExtractor.Graph g = new WD_GraphExtractor.Graph();
        g.steps.add(new Map<String, Object>{ 'Id' => 'stepA', 'ResumeOnConditionData' => rule(new List<String>{ 'Bpp__c' }) });
        WD_ContextCheck.Result res = WD_ContextCheck.run(src, tgt, g);
        System.assert(res.notes.get('stepA').startsWith('Resume On rule: Bpp__c is not hydrated on the target'), res.notes);
    }

    /** @description A tag that lives in another context definition on the target is named with the definition. */
    @IsTest
    static void tagInOtherDefinition() {
        ContextPort src = new ContextPort();
        src.tag('Moved__c', 'sMoved', ARC, false).mapped('smMoved', 'sMoved', ASSET_MAP)
            .hydrates('sh1', 'smMoved', 'Asset_Recovery__c', 'Moved__c', null);
        src.tag('Flag__c', 'sFlag', STC, false).mapped('smFlag', 'sFlag', ORDER_MAP)
            .hydrates('sh2', 'smFlag', 'OrderItem', 'Flag__c', null);
        ContextPort tgt = new ContextPort();
        tgt.tag('Moved__c', 'tMoved', STC, false);
        tgt.tag('Flag__c', 'tFlag', STC, false);
        tgt.fields = null;
        WD_GraphExtractor.Graph g = new WD_GraphExtractor.Graph();
        g.scenarios.add(new Map<String, Object>{ 'Id' => 'scA', 'ConditionData' => rule(new List<String>{ 'Moved__c', 'Flag__c' }) });
        WD_ContextCheck.Result res = WD_ContextCheck.run(src, tgt, g);
        String note = res.notes.get('scA');
        System.assert(note.contains('Moved__c is not in context definition ' + ARC + ' on the target'), note);
        System.assert(note.contains('Flag__c has no mapping in ' + ORDER_MAP), note);
        System.assert(!note.contains('does not exist on the target'), 'unreadable fields are not reported missing');
    }

    /**
     * @description Source like bell-QAAtlantic: Suppress__c sits in both SalesTransactionContextExt and
     * ConsumerSalesContextExt, an empty DRO_RuleLibrary is active on SalesTransactionContextExt, DRORuleLibrary v13 on
     * ConsumerSalesContextExt, and DRORuleLibraryGeneric on AssetRecoveryCtx.
     * @return Source port
     */
    static ContextPort atlanticSource() {
        ContextPort src = new ContextPort()
            .library(CSC, '2026-11-25T09:43:36.000+0000')
            .library(ARC, '2026-06-19T13:15:03.000+0000')
            .library(STC, '2026-05-09T18:06:25.000+0000')
            .ruleset('rsNew', '2026-11-25T11:19:33.000+0000')
            .ruleset('rsAsset', '2026-07-01T10:00:00.000+0000')
            .ruleset('rsOld', '2026-05-01T10:00:00.000+0000');
        src.tag('Suppress__c', 'sStc', STC, false).mapped('smStc', 'sStc', ORDER_MAP)
            .hydrates('sh1', 'smStc', 'FulfillmentOrderLineItem', 'Suppress__c', null);
        src.tag('Suppress__c', 'sCsc', CSC, false).mapped('smCsc', 'sCsc', 'ConsumerMapping')
            .hydrates('sh2', 'smCsc', 'FulfillmentOrderLineItem', 'Suppress__c', null);
        src.tag('Partial__c', 'sPart', CSC, false).mapped('smPart', 'sPart', 'ConsumerMapping')
            .hydrates('sh3', 'smPart', 'FulfillmentOrderLineItem', 'Partial__c', null);
        src.tag('Nrf__c', 'sNrf', ARC, false).mapped('smNrf', 'sNrf', ASSET_MAP)
            .hydrates('sh4', 'smNrf', 'Asset_Recovery__c', 'Nrf__c', null);
        return src;
    }

    /**
     * @description Source step row with an Execution rule.
     * @param recId Step Id
     * @param rulesetId ExecuteOnRuleId
     * @param tags Tags the rule reads
     * @return Step row
     */
    static Map<String, Object> step(String recId, String rulesetId, List<String> tags) {
        return new Map<String, Object>{ 'Id' => recId, 'ExecuteOnRuleId' => rulesetId, 'ExecuteOnConditionData' => rule(tags) };
    }

    /**
     * @description Each rule is checked only in the definition it is compiled under: the rebuilt rule in
     * ConsumerSalesContextExt, the Asset Recovery rule in AssetRecoveryCtx.
     */
    @IsTest
    static void ruleIsCheckedInItsOwnDefinition() {
        ContextPort tgt = new ContextPort();
        tgt.tag('Suppress__c', 'tCsc', CSC, false).mapped('tmCsc', 'tCsc', 'ConsumerMapping')
            .hydrates('th1', 'tmCsc', 'FulfillmentOrderLineItem', 'Suppress__c', null);
        tgt.tag('Nrf__c', 'tNrf', ARC, false).mapped('tmNrf', 'tNrf', ASSET_MAP)
            .hydrates('th2', 'tmNrf', 'Asset_Recovery__c', 'Nrf__c', null);
        tgt.tag('Partial__c', 'tPartStc', STC, false).mapped('tmPart', 'tPartStc', ORDER_MAP)
            .hydrates('th3', 'tmPart', 'FulfillmentOrderLineItem', 'Partial__c', null);
        WD_GraphExtractor.Graph g = new WD_GraphExtractor.Graph();
        g.steps.add(step('stepA', 'rsNew', new List<String>{ 'Suppress__c' }));
        g.steps.add(step('stepB', 'rsAsset', new List<String>{ 'Nrf__c' }));
        g.scenarios.add(new Map<String, Object>{ 'Id' => 'scA', 'ScenarioRuleId' => 'rsNew', 'ConditionData' => rule(new List<String>{ 'Partial__c' }) });
        WD_ContextCheck.Result res = WD_ContextCheck.run(atlanticSource(), tgt, g);
        System.assertEquals(false, res.notes.containsKey('stepA'), res.notes);
        System.assertEquals(false, res.notes.containsKey('stepB'), res.notes);
        String scenario = res.notes.get('scA');
        System.assert(scenario.contains('Partial__c is not in context definition ' + CSC + ' on the target'), scenario);
    }

    /** @description The rule's definition is named even when another definition holds the tag on the target. */
    @IsTest
    static void ruleDefinitionIsNamed() {
        ContextPort tgt = new ContextPort();
        tgt.tag('Suppress__c', 'tStc', STC, false).mapped('tmStc', 'tStc', ORDER_MAP)
            .hydrates('th1', 'tmStc', 'FulfillmentOrderLineItem', 'Suppress__c', null);
        tgt.tag('Partial__c', 'tPart', CSC, false).mapped('tmPart', 'tPart', 'ConsumerMapping');
        tgt.tag('Idle__c', 'tIdle', STC, false);
        tgt.tag('Idle__c', 'tIdleCsc', CSC, false);
        WD_GraphExtractor.Graph g = new WD_GraphExtractor.Graph();
        g.steps.add(step('stepA', 'rsNew', new List<String>{ 'Suppress__c', 'Partial__c' }));
        g.steps.add(step('stepB', null, new List<String>{ 'Partial__c', 'Idle__c' }));
        WD_ContextCheck.Result res = WD_ContextCheck.run(atlanticSource(), tgt, g);
        String note = res.notes.get('stepA');
        System.assert(note.contains('Suppress__c is not in context definition ' + CSC + ' on the target'), note);
        System.assert(!note.contains(STC), note);
        System.assert(note.contains('Partial__c is mapped but has no hydration rows in ConsumerMapping (' + CSC + ')'), note);
        String idle = res.notes.get('stepB');
        System.assert(idle.contains('Idle__c is not hydrated on the target (' + CSC + ')'), idle);
        System.assert(!idle.contains(STC), idle);
    }

    /**
     * @description A Ruleset older than every active version that holds its tags takes the newest of them; with no
     * library read, every source definition is accepted.
     */
    @IsTest
    static void inferenceFallsBack() {
        ContextPort tgt = new ContextPort();
        tgt.tag('Suppress__c', 'tStc', STC, false).mapped('tmStc', 'tStc', ORDER_MAP)
            .hydrates('th1', 'tmStc', 'FulfillmentOrderLineItem', 'Suppress__c', null);
        WD_GraphExtractor.Graph g = new WD_GraphExtractor.Graph();
        g.steps.add(step('stepA', 'rsOld', new List<String>{ 'Suppress__c' }));
        WD_ContextCheck.Result res = WD_ContextCheck.run(atlanticSource(), tgt, g);
        System.assert(res.notes.get('stepA').contains('Suppress__c is not in context definition ' + CSC), res.notes);
        ContextPort unread = atlanticSource();
        unread.failLibraries = true;
        WD_ContextCheck.Result loose = WD_ContextCheck.run(unread, tgt, g);
        System.assertEquals(null, loose.skipped);
        System.assertEquals(false, loose.notes.containsKey('stepA'), loose.notes);
    }

    /** @description A read failure is reported instead of failing the compare; no tags means nothing to read. */
    @IsTest
    static void failureIsReportedAsSkipped() {
        ContextPort broken = new ContextPort();
        broken.fail = true;
        WD_ContextCheck.Result res = WD_ContextCheck.run(broken, target(), graph());
        System.assert(res.skipped != null && res.skipped.contains('context read failed'), res.skipped);
        System.assert(res.notes.isEmpty());
        WD_ContextCheck.Result none = WD_ContextCheck.run(broken, broken, new WD_GraphExtractor.Graph());
        System.assertEquals(null, none.skipped);
        System.assertEquals(new List<String>{ 'A', 'B' }, WD_ContextCheck.tagsIn('{"contextTag":"A","x":{"contextTag" : "B"},"contextTag":"A"}'));
        System.assertEquals(0, WD_ContextCheck.tagsIn(null).size());
    }

    /** @description CONTEXT rows are information only and carry the note onto the step and scenario. */
    @IsTest
    static void diffAddsContextRows() {
        WD_GraphExtractor.Graph src = graph();
        src.workspace = new Map<String, Object>{ 'Id' => 'wsA', 'Name' => 'Change Fulfillment Workspace' };
        WD_GraphExtractor.Graph tgt = new WD_GraphExtractor.Graph();
        Map<String, String> notes = new Map<String, String>{ 'stepA' => 'Execution rule: X has no mapping', 'scA' => 'Scenario rule: Y' };
        WD_Org_Connection__c src1 = new WD_Org_Connection__c(Name = 'S', Alias__c = 'CtxSrc', Auth_Type__c = WD_Constants.AUTH_HOST, Status__c = WD_Constants.STATUS_CONNECTED);
        WD_Org_Connection__c tgt1 = new WD_Org_Connection__c(Name = 'T', Alias__c = 'CtxTgt', Auth_Type__c = WD_Constants.AUTH_HOST, Status__c = WD_Constants.STATUS_CONNECTED);
        insert new List<WD_Org_Connection__c>{ src1, tgt1 };
        WD_Deploy_Session__c session = new WD_Deploy_Session__c(
            Source_Connection__c = src1.Id,
            Target_Connection__c = tgt1.Id,
            Workspace_Name__c = 'Change Fulfillment Workspace',
            Status__c = 'New'
        );
        insert session;
        List<WD_Diff_Item__c> rows = WD_DiffEngine.diff(session.Id, src, tgt, notes);
        List<WD_Diff_Item__c> contexts = new List<WD_Diff_Item__c>();
        for (WD_Diff_Item__c row : rows) {
            if (row.Change_Type__c == WD_Constants.CHANGE_CONTEXT) {
                contexts.add(row);
                System.assertEquals('Context', row.Kind__c);
                System.assertEquals(false, WD_RecordUtil.isDeployable(row));
            }
        }
        System.assertEquals(2, contexts.size());
        insert rows;
        System.assertEquals(
            2,
            [SELECT COUNT() FROM WD_Diff_Item__c WHERE Session__c = :session.Id AND Change_Type__c = :WD_Constants.CHANGE_CONTEXT]
        );
    }

    /** @description Condition notes name what each side has, the logic, and a blank Lightning rule pointer. */
    @IsTest
    static void conditionNotesNameTheDifference() {
        String note = WD_DiffEngine.conditionNote(
            new List<String>{ 'STITags_A|Equals|true', 'STITags_B|Equals|' },
            new List<String>{ 'STITags_A|Equals|false', 'STITags_B|Equals|' },
            '{"ConditionLogic":"1 AND 2"}',
            '{"ConditionLogic":"1 OR 2"}'
        );
        System.assert(note.contains('Source only: STITags_A Equals true'), note);
        System.assert(note.contains('Target only: STITags_A Equals false'), note);
        System.assert(note.contains('Condition logic: source "1 AND 2", target "1 OR 2"'), note);
        String empty = WD_DiffEngine.conditionNote(new List<String>{ 'STITags_B|Equals|' }, new List<String>(), '{}', null);
        System.assert(empty.contains('Target has no conditions. Source: STITags_B Equals (blank)'), empty);
        String same = WD_DiffEngine.conditionNote(new List<String>{ 'A|Equals|1' }, new List<String>{ 'A|Equals|1' }, '{}', '{}');
        System.assert(same.contains('different order or data type'), same);
        System.assert(
            WD_DiffEngine.staleNote('ConditionData', new Map<String, Object>()).startsWith('ScenarioRuleId is blank on the target'),
            'blank scenario rule'
        );
        System.assert(
            WD_DiffEngine.staleNote('ExecuteOnConditionData', new Map<String, Object>{ 'ExecuteOnRuleId' => '9Qw1' })
                .contains('does not match its conditions'),
            'stale rule'
        );
        System.assertEquals(
            'x Bearer [hidden] y [session hidden]',
            WD_RecordUtil.redactTokens('x Bearer abc.def y 00DAu00000JDKVp!AQEAabc.123')
        );
    }
}
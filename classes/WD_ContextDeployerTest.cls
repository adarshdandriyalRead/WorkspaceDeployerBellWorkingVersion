/**
 * Tests for the Context Attribute Deployer: graph read, planning, apply order, job, controller and port batches.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-06
 * @group P2O Team
 */
@IsTest
private class WD_ContextDeployerTest {
    static final String DEF = 'SalesTransactionContextExt';
    static final String MAP_TITLE = 'OrderEntitiesMapping';

    static User admin() {
        return [
            SELECT Id
            FROM User
            WHERE Profile.Name = :Constants.PROFILE_SYSTEM_ADMIN AND IsActive = true
            ORDER BY CreatedDate DESC
            LIMIT 1
        ];
    }

    static String fid(String prefix, Integer n) {
        return prefix + '0000000000' + String.valueOf(n).leftPad(2, '0') + 'AAA';
    }

    /**
     * @description In-memory org that answers the Context Attribute Deployer's queries and records writes.
     */
    class FakeOrg implements WD_OrgPort {
        List<Map<String, Object>> versions = new List<Map<String, Object>>();
        List<Map<String, Object>> nodes = new List<Map<String, Object>>();
        List<Map<String, Object>> attrs = new List<Map<String, Object>>();
        List<Map<String, Object>> attrTags = new List<Map<String, Object>>();
        List<Map<String, Object>> nodeTags = new List<Map<String, Object>>();
        List<Map<String, Object>> mappings = new List<Map<String, Object>>();
        List<Map<String, Object>> nodeMaps = new List<Map<String, Object>>();
        List<Map<String, Object>> attrMaps = new List<Map<String, Object>>();
        List<Map<String, Object>> hyd = new List<Map<String, Object>>();
        Map<String, Set<String>> fields = new Map<String, Set<String>>();
        Set<String> updatable = new Set<String>();
        Set<String> failCreate = new Set<String>();
        List<String> writes = new List<String>();
        Map<String, Map<String, Object>> createdById = new Map<String, Map<String, Object>>();
        Integer counter = 0;

        FakeOrg version(String recId) {
            versions.add(
                new Map<String, Object>{
                    'Id' => recId,
                    'VersionNumber' => 3,
                    'ContextDefinition.DeveloperName' => DEF,
                    'ContextDefinition.MasterLabel' => DEF
                }
            );
            mappings.add(new Map<String, Object>{ 'Title' => MAP_TITLE, 'IsDefault' => true, 'ContextDefinitionVersionId' => recId });
            return this;
        }

        FakeOrg node(String recId, String title) {
            nodes.add(new Map<String, Object>{ 'Id' => recId, 'Title' => title });
            return this;
        }

        FakeOrg nodeMap(String recId, String nodeId, String objectName) {
            nodeMaps.add(
                new Map<String, Object>{
                    'Id' => recId,
                    'ContextNodeId' => nodeId,
                    'Object' => objectName,
                    'ContextMapping.Title' => MAP_TITLE
                }
            );
            return this;
        }

        FakeOrg attr(String recId, String nodeId, String title, Boolean inherited, Boolean transient) {
            attrs.add(
                new Map<String, Object>{
                    'Id' => recId,
                    'Title' => title,
                    'ContextNodeId' => nodeId,
                    'InheritedFrom' => inherited ? 'SalesTransactionContext__stdctx/x' : null,
                    'DataType' => 'string',
                    'FieldType' => 'inputoutput',
                    'IsTransient' => transient
                }
            );
            return this;
        }

        FakeOrg tag(String recId, String attrId, String title) {
            attrTags.add(new Map<String, Object>{ 'Id' => recId, 'Title' => title, 'ContextAttributeId' => attrId, 'InheritedFrom' => null });
            return this;
        }

        FakeOrg attrMap(String recId, String attrId, String nodeMapId, String input) {
            attrMaps.add(
                new Map<String, Object>{
                    'Id' => recId,
                    'ContextAttributeId' => attrId,
                    'ContextNodeMappingId' => nodeMapId,
                    'ContextInputAttributeName' => input,
                    'InheritedFrom' => null
                }
            );
            return this;
        }

        FakeOrg hydration(String recId, String mapId, String parentId, String objectName, String query) {
            hyd.add(
                new Map<String, Object>{
                    'Id' => recId,
                    'ContextAttributeMappingId' => mapId,
                    'ParentHydrationDetailId' => parentId,
                    'ObjectName' => objectName,
                    'QueryAttribute' => query,
                    'InheritedFrom' => null
                }
            );
            return this;
        }

        public List<Map<String, Object>> query(String soql) {
            String q = soql.toLowerCase();
            if (q.contains('from contextdefinitionversion')) {
                return versions;
            }
            if (q.contains('from contextnodemapping')) {
                return nodeMaps;
            }
            if (q.contains('from contextnode ')) {
                return nodes;
            }
            if (q.contains('from contextattrhydrationdetail')) {
                return hyd;
            }
            if (q.contains('from contextattributemapping')) {
                return attrMaps;
            }
            if (q.contains('from contextattribute ')) {
                return attrs;
            }
            if (q.contains('from contexttag')) {
                return q.contains('where contextattribute.') ? attrTags : nodeTags;
            }
            if (q.contains('from contextmapping')) {
                return mappings;
            }
            return new List<Map<String, Object>>();
        }

        public String createRecord(String objectApi, Map<String, Object> values) {
            if (failCreate.contains(objectApi)) {
                throw new WD_Types.AppException('Many-to-one mapping isn\'t allowed');
            }
            counter++;
            String newId = fid('NEW', counter);
            writes.add('create ' + objectApi);
            createdById.put(newId, new Map<String, Object>(values));
            return newId;
        }

        public void updateRecord(String objectApi, String recordId, Map<String, Object> values) {
            writes.add('update ' + objectApi + ' ' + recordId + ' ' + JSON.serialize(values));
        }

        public void deleteRecord(String objectApi, String recordId) {
            writes.add('delete ' + objectApi + ' ' + recordId);
        }

        public Boolean isHost() {
            return false;
        }

        public Set<String> fieldNames(String objectApi) {
            return fields.containsKey(objectApi) ? fields.get(objectApi) : new Set<String>();
        }

        public Set<String> writableFields(String objectApi, Boolean forCreate) {
            return objectApi == 'ContextAttribute' && forCreate != true ? updatable : new Set<String>();
        }
    }

    static final String SV = fid('11V', 1);
    static final String TV = fid('11V', 2);
    static final String SN1 = fid('11N', 1);
    static final String SN2 = fid('11N', 2);
    static final String TN1 = fid('11N', 3);
    static final String SNM = fid('11Q', 1);
    static final String TNM = fid('11Q', 2);

    /**
     * Source: NewAttr__c (missing on target, 2-row hydration chain), Changed__c (differs), Held__c (tag taken on the
     * target), Orphan__c (node missing on target), Std__c (standard, missing), NoField__c (field missing on target).
     */
    static FakeOrg source() {
        FakeOrg org = new FakeOrg().version(SV).node(SN1, 'SalesTransactionItem').node(SN2, 'Extra');
        org.nodeMap(SNM, SN1, 'OrderItem');
        org.attr(fid('11A', 1), SN1, 'NewAttr__c', false, false)
            .tag(fid('11T', 1), fid('11A', 1), 'NewAttr__c')
            .attrMap(fid('11M', 1), fid('11A', 1), SNM, 'NewAttr__c')
            .hydration(fid('11P', 1), fid('11M', 1), null, 'OrderItem', 'Product2')
            .hydration(fid('11P', 2), fid('11M', 1), fid('11P', 1), 'Product2', 'Code__c');
        org.attr(fid('11A', 2), SN1, 'Changed__c', false, false)
            .tag(fid('11T', 2), fid('11A', 2), 'ChangedTag')
            .attrMap(fid('11M', 2), fid('11A', 2), SNM, 'NewInput')
            .hydration(fid('11P', 3), fid('11M', 2), null, 'OrderItem', 'New__c');
        org.attr(fid('11A', 3), SN1, 'Held__c', false, false).tag(fid('11T', 3), fid('11A', 3), 'Taken');
        org.attr(fid('11A', 4), SN2, 'Orphan__c', false, false);
        org.attr(fid('11A', 5), SN1, 'Std__c', true, false).tag(fid('11T', 5), fid('11A', 5), 'StdTag');
        org.attr(fid('11A', 6), SN1, 'NoField__c', false, false)
            .attrMap(fid('11M', 6), fid('11A', 6), SNM, 'NoField__c')
            .hydration(fid('11P', 6), fid('11M', 6), null, 'OrderItem', 'Missing__c');
        return org;
    }

    /** Target: Changed__c (transient, old input and path, owns tag Taken) and TargetOnly__c with a custom chain. */
    static FakeOrg target() {
        FakeOrg org = new FakeOrg().version(TV).node(TN1, 'SalesTransactionItem');
        org.nodeMap(TNM, TN1, 'OrderItem');
        org.attr(fid('22A', 2), TN1, 'Changed__c', false, true)
            .tag(fid('22T', 2), fid('22A', 2), 'Taken')
            .attrMap(fid('22M', 2), fid('22A', 2), TNM, 'OldInput')
            .hydration(fid('22P', 3), fid('22M', 2), null, 'OrderItem', 'Old__c');
        org.attr(fid('22A', 7), TN1, 'TargetOnly__c', false, false)
            .attrMap(fid('22M', 7), fid('22A', 7), TNM, 'TargetOnly__c')
            .hydration(fid('22P', 7), fid('22M', 7), null, 'OrderItem', 'Order')
            .hydration(fid('22P', 8), fid('22M', 7), fid('22P', 7), 'Order', 'Flag__c');
        org.fields.put('OrderItem', new Set<String>{ 'product2id', 'new__c', 'old__c', 'orderid' });
        org.fields.put('Product2', new Set<String>{ 'code__c' });
        return org;
    }

    @IsTest
    static void graphReadsTitlesTagsAndPaths() {
        WD_ContextGraph.Snapshot snap = WD_ContextGraph.load(target(), DEF, MAP_TITLE);
        System.assert(snap.found());
        WD_ContextGraph.Attr one = snap.attrs.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'TargetOnly__c'));
        System.assertNotEquals(null, one);
        WD_ContextGraph.AttrMap mapped = one.maps.get(WD_ContextGraph.nodeMapKey(MAP_TITLE, 'SalesTransactionItem', 'OrderItem'));
        Map<String, List<WD_ContextGraph.Hyd>> paths = mapped.paths();
        System.assertEquals(1, paths.size());
        System.assertEquals('OrderItem.Order > Order.Flag__c', WD_ContextGraph.pathLabel(paths.values()[0]));
        System.assertEquals(WD_ContextGraph.attrKey('SalesTransactionItem', 'Changed__c'), snap.tagOwners.get('taken'));
        System.assert(one.hasCustom());
        List<WD_ContextGraph.Definition> defs = WD_ContextGraph.definitions(target());
        System.assertEquals(DEF, defs[0].developerName);
        System.assertEquals(MAP_TITLE, defs[0].defaultMapping);
        System.assertEquals(3, defs[0].version);
        FakeOrg empty = new FakeOrg();
        System.assertEquals(false, WD_ContextGraph.load(empty, DEF, null).found());
    }

    @IsTest
    static void createPlansMissingAttributesAndHolds() {
        WD_ContextPlanner.Result res = WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_CREATE, DEF, null, source(), target(), null);
        WD_ContextPlanner.Plan created = res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'NewAttr__c'));
        System.assertEquals(WD_Constants.CHANGE_CREATE, created.change);
        System.assertEquals(5, created.ops.size(), 'attribute, tag, mapping and two hydration rows');
        System.assert(String.join(created.actions, '\n').contains('Hydrate OrderItem.Product2 > Product2.Code__c'), created.actions);

        WD_ContextPlanner.Plan taken = res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'Held__c'));
        System.assertEquals(WD_Constants.CHANGE_HOLD, taken.change);
        System.assert(taken.blockers[0].contains('Tag Taken already belongs to SalesTransactionItem / Changed__c'), taken.blockers);

        WD_ContextPlanner.Plan orphan = res.byKey.get(WD_ContextGraph.attrKey('Extra', 'Orphan__c'));
        System.assert(orphan.blockers[0].contains('Node Extra is not on the target'), orphan.blockers);

        WD_ContextPlanner.Plan noField = res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'NoField__c'));
        System.assert(noField.blockers[0].contains('Field OrderItem.Missing__c is not on the target'), noField.blockers);

        System.assertEquals(null, res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'Changed__c')), 'modify only');
        System.assert(res.notes[0].startsWith('1 standard attribute'), res.notes);
    }

    @IsTest
    static void modifyAlignsFieldsTagsInputAndPaths() {
        FakeOrg tgt = target();
        tgt.attrTags.remove(0);
        WD_ContextPlanner.Result res = WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_MODIFY, DEF, null, source(), tgt, null);
        WD_ContextPlanner.Plan plan = res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'Changed__c'));
        System.assertEquals(WD_Constants.CHANGE_UPDATE, plan.change);
        String actions = String.join(plan.actions, '\n');
        System.assert(actions.contains('IsTransient: true → false'), actions);
        System.assert(actions.contains('Add tag ChangedTag'), actions);
        System.assert(actions.contains('Change input in OrderEntitiesMapping: OldInput → NewInput'), actions);
        System.assert(actions.contains('Hydrate OrderItem.New__c'), actions);
        System.assert(actions.contains('Remove target-only hydration OrderItem.Old__c'), actions);

        WD_ContextApply.run(tgt, plan.ops);
        System.assert(tgt.writes[0].startsWith('delete ContextAttrHydrationDetail'), 'deletes run first: ' + tgt.writes);
        for (WD_ContextApply.Op op : plan.ops) {
            System.assert(op.ok(), op.label + ' ' + op.error);
        }
    }

    @IsTest
    static void modifyHoldsFieldSalesforceWillNotChange() {
        FakeOrg tgt = target();
        tgt.updatable = new Set<String>{ 'description' };
        WD_ContextPlanner.Result res = WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_MODIFY, DEF, MAP_TITLE, source(), tgt, null);
        WD_ContextPlanner.Plan plan = res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'Changed__c'));
        System.assertEquals(WD_Constants.CHANGE_HOLD, plan.change);
        System.assert(String.join(plan.blockers, ' ').contains('IsTransient differs'), plan.blockers);
    }

    @IsTest
    static void deletePlansCustomMappingsChildrenFirst() {
        FakeOrg tgt = target();
        WD_ContextPlanner.Result res = WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_DELETE, DEF, null, null, tgt, null);
        WD_ContextPlanner.Plan plan = res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'TargetOnly__c'));
        System.assertEquals(WD_Constants.CHANGE_DELETE, plan.change);
        System.assertEquals(3, plan.ops.size());
        System.assert(plan.notes[0].contains('stay'), plan.notes);
        WD_ContextApply.run(tgt, plan.ops);
        System.assertEquals('delete ContextAttrHydrationDetail ' + fid('22P', 8), tgt.writes[0], 'child first');
        System.assertEquals('delete ContextAttrHydrationDetail ' + fid('22P', 7), tgt.writes[1]);
        System.assertEquals('delete ContextAttributeMapping ' + fid('22M', 7), tgt.writes[2]);
    }

    @IsTest
    static void applyCreatesParentsFirstAndSkipsDependents() {
        FakeOrg tgt = target();
        WD_ContextPlanner.Result res = WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_CREATE, DEF, null, source(), tgt, null);
        WD_ContextPlanner.Plan plan = res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'NewAttr__c'));
        WD_ContextApply.run(tgt, plan.ops);
        System.assertEquals('create ContextAttribute', tgt.writes[0]);
        System.assertEquals('create ContextAttrHydrationDetail', tgt.writes[4]);
        WD_ContextApply.Op child = plan.ops[4];
        WD_ContextApply.Op root = plan.ops[3];
        System.assertEquals(root.resultId, tgt.createdById.get(child.resultId).get('ParentHydrationDetailId'));
        System.assertEquals(plan.attributeOp.resultId, tgt.createdById.get(plan.ops[1].resultId).get('ContextAttributeId'));

        FakeOrg failing = target();
        failing.failCreate.add('ContextAttribute');
        WD_ContextPlanner.Plan again = WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_CREATE, DEF, null, source(), failing, null)
            .byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'NewAttr__c'));
        WD_ContextApply.run(failing, again.ops);
        System.assert(again.attributeOp.error.contains('Many-to-one'), again.attributeOp.error);
        System.assert(again.ops[4].error.startsWith('Skipped:'), again.ops[4].error);
        System.assertEquals(0, failing.writes.size());
    }

    @IsTest
    static void missingTargetDefinitionIsHeld() {
        WD_ContextPlanner.Result res = WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_CREATE, DEF, null, source(), new FakeOrg(), null);
        System.assertEquals(1, res.plans.size());
        System.assertEquals(WD_Constants.CHANGE_HOLD, res.plans[0].change);
        System.assert(res.plans[0].blockers[0].contains('no active version on the target'), res.plans[0].blockers);
        String failure;
        try {
            WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_CREATE, DEF, null, new FakeOrg(), target(), null);
        } catch (WD_Types.AppException ex) {
            failure = ex.getMessage();
        }
        System.assert(failure.contains('on the source'), failure);
    }

    static List<WD_Org_Connection__c> connections() {
        WD_Org_Connection__c src = new WD_Org_Connection__c(
            Name = 'CtxSource',
            Alias__c = 'Bell-UAT',
            Auth_Type__c = WD_Constants.AUTH_SESSION,
            Status__c = WD_Constants.STATUS_CONNECTED,
            Org_Id__c = '00D000000000001AAA'
        );
        WD_Org_Connection__c tgt = new WD_Org_Connection__c(
            Name = 'CtxTarget',
            Alias__c = 'Bell-QaAtlantic',
            Auth_Type__c = WD_Constants.AUTH_SESSION,
            Status__c = WD_Constants.STATUS_CONNECTED,
            Org_Id__c = '00D000000000002AAA'
        );
        List<WD_Org_Connection__c> rows = new List<WD_Org_Connection__c>{ src, tgt };
        insert rows;
        return rows;
    }

    @IsTest
    static void checkThenDeployThroughController() {
        System.runAs(admin()) {
            List<WD_Org_Connection__c> conns = connections();
            FakeOrg tgt = target();
            WD_OrgGateway.mockPorts.put(conns[0].Id, source());
            WD_OrgGateway.mockPorts.put(conns[1].Id, tgt);
            List<WD_ContextGraph.Definition> defs = WD_ContextDeployerCtrl.listDefinitions(conns[0].Id);
            System.assertEquals(DEF, defs[0].developerName);

            Test.startTest();
            WD_Types.SessionView view = WD_ContextDeployerCtrl.startCheck(conns[0].Id, conns[1].Id, 'create', DEF, '');
            Test.stopTest();

            view = WD_WorkspaceDeployerCtrl.getSession(view.id);
            System.assertEquals(WD_Constants.SESSION_READY, view.status, '' + view.errorMessage);
            System.assertEquals(1, view.createCount);
            System.assertEquals(3, view.skipCount);
            System.assert(view.resultSummary.contains('1 missing on the target'), view.resultSummary);

            List<Id> pick = new List<Id>();
            Id held;
            for (WD_Types.DiffView row : WD_WorkspaceDeployerCtrl.listDiffs(view.id)) {
                if (row.changeType == WD_Constants.CHANGE_CREATE) {
                    pick.add(row.id);
                } else {
                    held = row.id;
                }
            }
            pick.add(held);
            view = WD_ContextDeployerCtrl.saveSelection(view.id, pick);
            System.assertEquals(1, view.selectedCount, 'held rows are never ticked');

            view = WD_ContextDeployerCtrl.startApply(view.id);
            System.assertEquals(WD_Constants.SESSION_DEPLOYING, view.status);
            new WD_ContextJob(view.id, true).execute(null);
            view = WD_WorkspaceDeployerCtrl.getSession(view.id);
            System.assertEquals(WD_Constants.SESSION_DONE, view.status, '' + view.errorMessage);
            WD_Diff_Item__c row = [SELECT Deploy_Status__c, Deploy_Message__c, Target_Id__c FROM WD_Diff_Item__c WHERE Id = :pick[0]];
            System.assertEquals('Created', row.Deploy_Status__c, '' + row.Deploy_Message__c);
            System.assert(String.isNotBlank(row.Target_Id__c));
            System.assertEquals(5, tgt.writes.size());
        }
    }

    @IsTest
    static void deployReportsRowErrorsAndStartApplyGuards() {
        System.runAs(admin()) {
            List<WD_Org_Connection__c> conns = connections();
            FakeOrg tgt = target();
            tgt.failCreate.add('ContextAttribute');
            WD_OrgGateway.mockPorts.put(conns[0].Id, source());
            WD_OrgGateway.mockPorts.put(conns[1].Id, tgt);
            WD_Types.SessionView view = WD_ContextDeployerCtrl.startCheck(conns[0].Id, conns[1].Id, 'create', DEF, MAP_TITLE);
            new WD_ContextJob(view.id, false).execute(null);
            String guard;
            try {
                WD_ContextDeployerCtrl.startApply(view.id);
            } catch (AuraHandledException ex) {
                guard = ex.getMessage();
            }
            System.assert(guard.contains('Tick at least one row'), guard);
            List<Id> pick = new List<Id>();
            for (WD_Diff_Item__c row : [SELECT Id FROM WD_Diff_Item__c WHERE Session__c = :view.id AND Change_Type__c = 'CREATE']) {
                pick.add(row.Id);
            }
            WD_ContextDeployerCtrl.saveSelection(view.id, pick);
            new WD_ContextJob(view.id, true).execute(null);
            view = WD_WorkspaceDeployerCtrl.getSession(view.id);
            System.assertEquals(WD_Constants.SESSION_ERROR, view.status);
            System.assertEquals(1, view.errorCount);
            WD_Diff_Item__c row = [SELECT Deploy_Status__c, Deploy_Message__c FROM WD_Diff_Item__c WHERE Id = :pick[0]];
            System.assertEquals('Error', row.Deploy_Status__c);
            System.assert(row.Deploy_Message__c.contains('Many-to-one'), row.Deploy_Message__c);
        }
    }

    @IsTest
    static void deleteRunThroughJob() {
        System.runAs(admin()) {
            List<WD_Org_Connection__c> conns = connections();
            FakeOrg tgt = target();
            WD_OrgGateway.mockPorts.put(conns[0].Id, source());
            WD_OrgGateway.mockPorts.put(conns[1].Id, tgt);
            WD_Types.SessionView view = WD_ContextDeployerCtrl.startCheck(conns[0].Id, conns[1].Id, 'delete', DEF, null);
            new WD_ContextJob(view.id, false).execute(null);
            view = WD_WorkspaceDeployerCtrl.getSession(view.id);
            System.assertEquals(2, view.updateCount, 'both target attributes have custom mappings');
            List<Id> pick = new List<Id>();
            for (WD_Diff_Item__c row : [SELECT Id FROM WD_Diff_Item__c WHERE Session__c = :view.id AND Record_Name__c = 'TargetOnly__c']) {
                pick.add(row.Id);
            }
            WD_ContextDeployerCtrl.saveSelection(view.id, pick);
            new WD_ContextJob(view.id, true).execute(null);
            System.assertEquals('Deleted', [SELECT Deploy_Status__c FROM WD_Diff_Item__c WHERE Id = :pick[0]].Deploy_Status__c);
            System.assertEquals(3, tgt.writes.size());
        }
    }

    @IsTest
    static void startCheckValidatesInputs() {
        System.runAs(admin()) {
            List<WD_Org_Connection__c> conns = connections();
            System.assert(checkError(null, conns[1].Id, 'create', DEF).contains('Select a source and target org first'));
            System.assert(checkError(conns[0].Id, conns[0].Id, 'create', DEF).contains('different orgs'));
            System.assert(checkError(conns[0].Id, conns[1].Id, 'merge', DEF).contains('Pick Create, Modify or Delete'));
            System.assert(checkError(conns[0].Id, conns[1].Id, 'create', ' ').contains('Pick a context definition'));
            String failure;
            try {
                WD_ContextDeployerCtrl.listDefinitions(null);
            } catch (AuraHandledException ex) {
                failure = ex.getMessage();
            }
            System.assert(failure.contains('Select a source and target org first'), failure);
            System.assertEquals(null, WD_ContextJob.config(null));
            System.assertEquals(null, WD_ContextJob.config('{"type":"workspace"}'));
            System.assertEquals(null, WD_ContextJob.config('not json'));
        }
    }

    @IsTest
    static void thisOrgWritesThroughItsOwnApi() {
        System.runAs(admin()) {
            WD_OrgPort remote = new WD_RemoteOrgPort('WD_X', 'tok', '66.0');
            System.assert(WD_ContextJob.writePort(remote) === remote, 'connected orgs keep their port');
            WD_OrgGateway.mockHostSession = 'host-session';
            WD_OrgGateway.mockOrgDomain = 'https://no-such-org.example.com';
            String failure;
            try {
                WD_ContextJob.writePort(new WD_LocalOrgPort());
            } catch (WD_Types.AppException ex) {
                failure = ex.getMessage();
            }
            System.assert(failure.contains('needs a WD_ Named Credential'), failure);
            NamedCredential cred;
            for (NamedCredential nc : [SELECT DeveloperName, Endpoint FROM NamedCredential ORDER BY DeveloperName]) {
                if (cred == null && nc.DeveloperName.startsWith('WD_') && String.isNotBlank(nc.Endpoint)) {
                    cred = nc;
                }
            }
            if (cred != null) {
                WD_OrgGateway.mockOrgDomain = cred.Endpoint + '/';
                WD_OrgPort self = WD_ContextJob.writePort(new WD_LocalOrgPort());
                System.assert(self instanceof WD_RemoteOrgPort, 'this org is written over REST');
                System.assertEquals(false, self.isHost());
                System.assertEquals(cred.DeveloperName, WD_OrgGateway.selfCredential(cred.Endpoint));
            }
        }
    }

    static String checkError(Id src, Id tgt, String mode, String definition) {
        try {
            WD_ContextDeployerCtrl.startCheck(src, tgt, mode, definition, null);
        } catch (AuraHandledException ex) {
            return ex.getMessage();
        }
        return '';
    }

    @IsTest
    static void jobMarksSessionErrorWhenSourceHasNoDefinition() {
        System.runAs(admin()) {
            List<WD_Org_Connection__c> conns = connections();
            WD_OrgGateway.mockPorts.put(conns[0].Id, new FakeOrg());
            WD_OrgGateway.mockPorts.put(conns[1].Id, target());
            WD_Types.SessionView view = WD_ContextDeployerCtrl.startCheck(conns[0].Id, conns[1].Id, 'modify', DEF, null);
            new WD_ContextJob(view.id, false).execute(null);
            view = WD_WorkspaceDeployerCtrl.getSession(view.id);
            System.assertEquals(WD_Constants.SESSION_ERROR, view.status);
            System.assert(view.errorMessage.contains('no active version on the source'), view.errorMessage);
            String failure;
            try {
                WD_ContextDeployerCtrl.saveSelection(conns[0].Id, new List<Id>());
            } catch (AuraHandledException ex) {
                failure = ex.getMessage();
            }
            System.assert(failure.contains('Context session not found'), failure);
        }
    }

    @IsTest
    static void remotePortBatchesWrites() {
        System.runAs(admin()) {
            WD_TestMock mock = new WD_TestMock();
            mock.bodyByPath.put('/describe', '{"fields":[]}');
            mock.bodyByPath.put(
                '/composite/sobjects',
                '[{"id":"11Pxx0000000001AAA","success":true,"errors":[]},' +
                '{"id":null,"success":false,"errors":[{"statusCode":"FIELD_INTEGRITY_EXCEPTION","message":"Many-to-one mapping isn\'t allowed"}]}]'
            );
            Test.setMock(HttpCalloutMock.class, mock);
            WD_RemoteOrgPort port = new WD_RemoteOrgPort('WD_Bell_Qa', 'TOKEN', '67.0');
            Test.startTest();
            List<Map<String, Object>> created = port.saveMany(
                'ContextAttrHydrationDetail',
                new List<Map<String, Object>>{
                    new Map<String, Object>{ 'ObjectName' => 'OrderItem', 'QueryAttribute' => 'A__c' },
                    new Map<String, Object>{ 'ObjectName' => 'OrderItem', 'QueryAttribute' => 'B__c' }
                },
                true
            );
            System.assertEquals('POST', mock.lastMethod);
            System.assert(mock.lastBody.contains('"allOrNone":false'), mock.lastBody);
            port.saveMany('ContextAttribute', new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => 'x', 'IsKey' => true } }, false);
            System.assertEquals('PATCH', mock.lastMethod);
            List<Map<String, Object>> removed = port.deleteMany(new List<String>{ '11Pxx0000000001AAA', '11Pxx0000000002AAA' });
            System.assert(mock.lastEndpoint.contains('ids=11Pxx0000000001AAA,11Pxx0000000002AAA'), mock.lastEndpoint);
            mock.bodyByPath.put('/composite/sobjects', '{"message":"nope"}');
            String failure;
            try {
                port.deleteMany(new List<String>{ 'x' });
            } catch (WD_Types.AppException ex) {
                failure = ex.getMessage();
            }
            Test.stopTest();
            System.assertEquals(true, created[0].get('success'));
            System.assertEquals('Many-to-one mapping isn\'t allowed', created[1].get('message'));
            System.assertEquals(2, removed.size());
            System.assertNotEquals(null, failure);
            System.assertEquals(0, port.saveMany('ContextTag', null, true).size());
            System.assertEquals(0, port.deleteMany(null).size());
        }
    }

    @IsTest
    static void remoteBatchThroughApply() {
        System.runAs(admin()) {
            WD_TestMock mock = new WD_TestMock();
            mock.bodyByPath.put('/describe', '{"fields":[]}');
            mock.bodyByPath.put('/composite/sobjects', '[{"id":"11Txx0000000001AAA","success":true,"errors":[]}]');
            Test.setMock(HttpCalloutMock.class, mock);
            WD_RemoteOrgPort port = new WD_RemoteOrgPort('WD_Bell_Qa', 'TOKEN', '67.0');
            WD_ContextApply.Op tag = new WD_ContextApply.Op(WD_ContextApply.ACTION_CREATE, 'ContextTag', 'tag A');
            tag.fields.put('Title', 'A');
            WD_ContextApply.Op del = new WD_ContextApply.Op(WD_ContextApply.ACTION_DELETE, 'ContextAttrHydrationDetail', 'hydration');
            del.recordId = '11Pxx0000000009AAA';
            Test.startTest();
            WD_ContextApply.run(port, new List<WD_ContextApply.Op>{ tag, del });
            Test.stopTest();
            System.assertEquals('11Txx0000000001AAA', tag.resultId);
            System.assert(del.ok());
        }
    }

    @IsTest
    static void localPortBatchesWrites() {
        System.runAs(admin()) {
            WD_LocalOrgPort port = new WD_LocalOrgPort();
            List<Map<String, Object>> created = port.saveMany(
                'WD_Org_Connection__c',
                new List<Map<String, Object>>{ new Map<String, Object>{ 'Name' => 'LocalBatch', 'Alias__c' => 'Batch-One' } },
                true
            );
            System.assertEquals(true, created[0].get('success'), created[0].get('message'));
            Id recId = (Id) created[0].get('id');
            List<Map<String, Object>> updated = port.saveMany(
                'WD_Org_Connection__c',
                new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => recId, 'Alias__c' => 'Batch-Two' } },
                false
            );
            System.assertEquals(true, updated[0].get('success'), updated[0].get('message'));
            System.assertEquals('Batch-Two', [SELECT Alias__c FROM WD_Org_Connection__c WHERE Id = :recId].Alias__c);
            WD_ContextApply.Op del = new WD_ContextApply.Op(WD_ContextApply.ACTION_DELETE, 'WD_Org_Connection__c', 'connection');
            del.recordId = recId;
            WD_ContextApply.run(port, new List<WD_ContextApply.Op>{ del });
            System.assert(del.ok(), del.error);
            System.assertEquals(0, [SELECT COUNT() FROM WD_Org_Connection__c WHERE Id = :recId]);
            System.assertEquals(0, port.saveMany('WD_Org_Connection__c', null, true).size());
            System.assertEquals(0, port.deleteMany(new List<String>()).size());
        }
    }

    @IsTest
    static void localPortCoercesValuesAndReportsFailures() {
        System.runAs(admin()) {
            WD_LocalOrgPort port = new WD_LocalOrgPort();
            List<Map<String, Object>> saved = port.saveMany(
                'WD_Deploy_Session__c',
                new List<Map<String, Object>>{
                    new Map<String, Object>{
                        'Workspace_Name__c' => 'Coerce',
                        'Status__c' => WD_Constants.SESSION_READY,
                        'Create_Count__c' => '3',
                        'Update_Count__c' => 2,
                        'Unlink_Run__c' => 'TRUE',
                        'No_Such_Field__c' => 'x'
                    }
                },
                true
            );
            System.assertEquals(true, saved[0].get('success'), saved[0].get('message'));
            Id recId = (Id) saved[0].get('id');

            System.assertEquals(true, port.deleteMany(new List<String>{ recId })[0].get('success'));
            Map<String, Object> again = port.deleteMany(new List<String>{ recId })[0];
            System.assertEquals(false, again.get('success'));
            System.assert(String.isNotBlank((String) again.get('message')));

            String unknown;
            try {
                port.saveMany('No_Such_Object__c', new List<Map<String, Object>>{ new Map<String, Object>{ 'Name' => 'x' } }, true);
            } catch (WD_Types.AppException ex) {
                unknown = ex.getMessage();
            }
            System.assert(unknown.contains('Unknown sObject'), unknown);
            String noDelete;
            try {
                port.deleteRecord('No_Such_Object__c', recId);
            } catch (WD_Types.AppException ex) {
                noDelete = ex.getMessage();
            }
            System.assert(noDelete.contains('Cannot delete'), noDelete);
            System.assertEquals(0, port.fieldNames('').size());
            System.assertEquals(0, port.writableFields('', true).size());
            System.assert(port.fieldNames('WD_Deploy_Session__c').contains('create_count__c'));
            System.assertEquals(0, port.query('').size());
        }
    }

    static void inherit(List<Map<String, Object>> rows) {
        rows[rows.size() - 1].put('InheritedFrom', 'SalesTransactionContext__stdctx/x');
    }

    static String joined(WD_ContextPlanner.Plan plan) {
        return String.join(plan.actions, '\n') + '\n' + String.join(plan.notes, '\n') + '\n' + String.join(plan.blockers, '\n');
    }

    @IsTest
    static void deleteSkipsUnmappedAndStandardOnlyAttributes() {
        FakeOrg tgt = target();
        tgt.attr(fid('22A', 10), TN1, 'Bare__c', false, false);
        tgt.attr(fid('22A', 11), TN1, 'StdOnly__c', false, false).attrMap(fid('22M', 11), fid('22A', 11), TNM, 'StdOnly__c');
        inherit(tgt.attrMaps);
        WD_ContextPlanner.Result res = WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_DELETE, DEF, null, null, tgt, null);
        System.assertEquals(null, res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'Bare__c')));
        System.assertEquals(null, res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'StdOnly__c')));
        System.assert(String.join(res.notes, ' ').contains('1 attribute(s) with only standard mappings'), res.notes);
        String failure;
        try {
            WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_DELETE, DEF, null, null, new FakeOrg(), null);
        } catch (WD_Types.AppException ex) {
            failure = ex.getMessage();
        }
        System.assert(failure.contains('no active version on the target'), failure);
    }

    @IsTest
    static void modifyCoversTagsStandardRowsAndPathMerges() {
        String tnm2 = fid('22Q', 3);
        FakeOrg src = source();
        src.attrTags.add(
            new Map<String, Object>{ 'Id' => fid('11T', 9), 'Title' => 'StdChangedTag', 'ContextAttributeId' => fid('11A', 2), 'InheritedFrom' => 'x' }
        );
        src.tag(fid('11T', 10), fid('11A', 2), 'NodeTag');
        src.attr(fid('11A', 20), SN1, 'Same__c', false, false).tag(fid('11T', 20), fid('11A', 20), 'SameTag');
        src.attr(fid('11A', 21), SN1, 'StdMap__c', false, false).attrMap(fid('11M', 21), fid('11A', 21), SNM, 'StdMap__c');
        src.attr(fid('11A', 22), SN1, 'Paths__c', false, false).attrMap(fid('11M', 22), fid('11A', 22), SNM, 'Paths__c');
        src.attr(fid('11A', 23), SN1, 'Paths2__c', false, false)
            .attrMap(fid('11M', 23), fid('11A', 23), SNM, 'P2')
            .hydration(fid('11P', 23), fid('11M', 23), null, 'OrderItem', 'Product2')
            .hydration(fid('11P', 24), fid('11M', 23), fid('11P', 23), 'Product2', 'Code__c')
            .hydration(fid('11P', 25), fid('11M', 23), null, 'OrderItem', 'New__c');

        FakeOrg tgt = target();
        tgt.tag(fid('22T', 9), fid('22A', 2), 'ChangedTag');
        tgt.nodeTags.add(new Map<String, Object>{ 'Id' => fid('22T', 10), 'Title' => 'NodeTag', 'ContextNodeId' => TN1 });
        tgt.nodeMap(tnm2, TN1, 'Order').attrMap(fid('22M', 9), fid('22A', 2), tnm2, 'Extra');
        tgt.attr(fid('22A', 5), TN1, 'Std__c', true, true);
        tgt.attr(fid('22A', 20), TN1, 'Same__c', false, false).tag(fid('22T', 20), fid('22A', 20), 'SameTag');
        tgt.attr(fid('22A', 21), TN1, 'StdMap__c', false, false).attrMap(fid('22M', 21), fid('22A', 21), TNM, 'StdMap__c');
        inherit(tgt.attrMaps);
        tgt.attr(fid('22A', 22), TN1, 'Paths__c', false, false)
            .attrMap(fid('22M', 22), fid('22A', 22), TNM, 'Paths__c')
            .hydration(fid('22P', 22), fid('22M', 22), null, 'OrderItem', 'Order');
        tgt.attr(fid('22A', 23), TN1, 'Paths2__c', false, false)
            .attrMap(fid('22M', 23), fid('22A', 23), TNM, 'P2')
            .hydration(fid('22P', 23), fid('22M', 23), null, 'OrderItem', 'Product2')
            .hydration(fid('22P', 25), fid('22M', 23), null, 'OrderItem', 'New__c');

        WD_ContextPlanner.Result res = WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_MODIFY, DEF, null, src, tgt, null);
        String changed = joined(res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'Changed__c')));
        System.assert(changed.contains('The target also maps it in'), changed);
        System.assert(changed.contains('Standard tag StdChangedTag'), changed);
        System.assert(changed.contains('Tag NodeTag already belongs to node SalesTransactionItem'), changed);
        System.assert(changed.contains('already hydrates OrderItem.New__c'), changed);
        System.assert(!changed.contains('Add tag ChangedTag'), changed);

        String std = joined(res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'Std__c')));
        System.assert(std.contains('Standard attribute fields differ'), std);
        System.assertEquals(null, res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'Same__c')), 'nothing to change');
        System.assertEquals(null, res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'StdMap__c')), 'standard target mapping');
        System.assertEquals(null, res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'Paths__c')), 'target-only paths kept');

        WD_ContextPlanner.Plan merged = res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'Paths2__c'));
        String paths = joined(merged);
        System.assert(paths.contains('Hydrate OrderItem.Product2 > Product2.Code__c'), paths);
        System.assert(!paths.contains('Remove target-only hydration'), paths);
        System.assertEquals(1, merged.ops.size(), 'only the missing leaf row');
        System.assertEquals(fid('22P', 23), merged.ops[0].fields.get('ParentHydrationDetailId'));
    }

    @IsTest
    static void createHoldsMissingNodeMappingAndTakenPath() {
        String snm2 = fid('11Q', 4);
        FakeOrg src = source();
        src.nodeMap(snm2, SN1, 'Asset');
        src.attr(fid('11A', 30), SN1, 'NoNodeMap__c', false, false).attrMap(fid('11M', 30), fid('11A', 30), snm2, 'NoNodeMap__c');
        src.attr(fid('11A', 31), SN1, 'Clash__c', false, false)
            .attrMap(fid('11M', 31), fid('11A', 31), SNM, 'Clash__c')
            .hydration(fid('11P', 31), fid('11M', 31), null, 'OrderItem', 'Order')
            .hydration(fid('11P', 32), fid('11M', 31), fid('11P', 31), 'Order', 'Flag__c');
        WD_ContextPlanner.Result res = WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_CREATE, DEF, null, src, target(), null);
        String noMap = joined(res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'NoNodeMap__c')));
        System.assert(noMap.contains('has no node mapping for SalesTransactionItem → Asset'), noMap);
        String clash = joined(res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'Clash__c')));
        System.assert(clash.contains('already hydrates OrderItem.Order > Order.Flag__c'), clash);
    }

    static FakeOrg renamedTarget() {
        FakeOrg tgt = target();
        for (Map<String, Object> row : tgt.nodeMaps) {
            row.put('ContextMapping.Title', 'TargetEntities');
        }
        return tgt;
    }

    @IsTest
    static void pairedMappingIsComparedUnderTargetTitle() {
        WD_ContextPlanner.Selection sel = new WD_ContextPlanner.Selection(DEF, null, 'OtherDef', null);
        sel.mappingPairs = new Map<String, String>{ MAP_TITLE => 'TargetEntities', 'Same' => 'same' };
        WD_ContextPlanner.Result res = WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_MODIFY, sel, source(), renamedTarget(), null);
        String changed = joined(res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'Changed__c')));
        System.assert(changed.contains('Change input in TargetEntities: OldInput → NewInput'), changed);
        System.assert(!changed.contains('The target also maps it'), changed);
        String notes = String.join(res.notes, ' | ');
        System.assert(notes.contains('compared with target OtherDef'), notes);
        System.assert(notes.contains('mappings paired: ' + MAP_TITLE + ' → TargetEntities'), notes);
        System.assert(!notes.contains('Same →'), 'identity pairs are not listed: ' + notes);

        WD_ContextPlanner.Selection one = new WD_ContextPlanner.Selection(DEF, MAP_TITLE, null, 'TargetEntities');
        WD_ContextPlanner.Plan created = WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_CREATE, one, source(), renamedTarget(), null)
            .byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'NewAttr__c'));
        System.assert(joined(created).contains('Map in TargetEntities'), joined(created));
        System.assertEquals(WD_Constants.CHANGE_CREATE, created.change);
    }

    @IsTest
    static void unpairedOrSkippedMappingsAreNotWritten() {
        WD_ContextPlanner.Selection unpaired = new WD_ContextPlanner.Selection(DEF, null, null, null);
        WD_ContextPlanner.Plan held = WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_CREATE, unpaired, source(), renamedTarget(), null)
            .byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'NewAttr__c'));
        System.assert(joined(held).contains('has no node mapping'), joined(held));

        WD_ContextPlanner.Selection skip = new WD_ContextPlanner.Selection(DEF, null, null, null);
        skip.mappingPairs = new Map<String, String>{ MAP_TITLE => '' };
        WD_ContextPlanner.Result res = WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_CREATE, skip, source(), renamedTarget(), null);
        WD_ContextPlanner.Plan plan = res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'NewAttr__c'));
        System.assertEquals(WD_Constants.CHANGE_CREATE, plan.change, joined(plan));
        System.assertEquals(2, plan.ops.size(), 'attribute and tag only');
        System.assert(String.join(res.notes, ' ').contains('not deployed (no target mapping picked): ' + MAP_TITLE), res.notes);

        WD_ContextGraph.Snapshot snap = WD_ContextGraph.load(source(), DEF, null);
        System.assertEquals(0, WD_ContextGraph.renameMappings(snap, null).size());
        WD_ContextGraph.renameMappings(snap, new Map<String, String>{ MAP_TITLE => 'Renamed' });
        System.assert(snap.nodeMapIds.containsKey(WD_ContextGraph.nodeMapKey('Renamed', 'SalesTransactionItem', 'OrderItem')), snap.nodeMapIds);
    }

    @IsTest
    static void pairedCheckRunsThroughControllerAndJob() {
        System.runAs(admin()) {
            List<WD_Org_Connection__c> conns = connections();
            FakeOrg tgt = renamedTarget();
            WD_OrgGateway.mockPorts.put(conns[0].Id, source());
            WD_OrgGateway.mockPorts.put(conns[1].Id, tgt);
            WD_Types.SessionView view = WD_ContextDeployerCtrl.startPairedCheck(
                conns[0].Id,
                conns[1].Id,
                'create',
                DEF,
                null,
                'OtherDef',
                null,
                new Map<String, String>{ MAP_TITLE => 'TargetEntities', 'Unused' => null }
            );
            WD_Deploy_Session__c session = [SELECT Workspace_Name__c, Workspace_Map_Json__c FROM WD_Deploy_Session__c WHERE Id = :view.id];
            System.assert(session.Workspace_Name__c.contains(DEF + ' → OtherDef'), session.Workspace_Name__c);
            WD_ContextJob.Config cfg = WD_ContextJob.config(session.Workspace_Map_Json__c);
            System.assertEquals('', cfg.mappingPairs.get('Unused'));
            new WD_ContextJob(view.id, false).execute(null);
            view = WD_WorkspaceDeployerCtrl.getSession(view.id);
            System.assertEquals(WD_Constants.SESSION_READY, view.status, '' + view.errorMessage);
            System.assertEquals(1, view.createCount, view.resultSummary);
            List<Id> pick = new List<Id>();
            for (WD_Diff_Item__c row : [SELECT Id FROM WD_Diff_Item__c WHERE Session__c = :view.id AND Change_Type__c = 'CREATE']) {
                pick.add(row.Id);
            }
            WD_ContextDeployerCtrl.saveSelection(view.id, pick);
            new WD_ContextJob(view.id, true).execute(null);
            view = WD_WorkspaceDeployerCtrl.getSession(view.id);
            System.assertEquals(WD_Constants.SESSION_DONE, view.status, '' + view.errorMessage);
            System.assert(view.resultSummary.startsWith('Deploy on OtherDef'), view.resultSummary);
            System.assertEquals(5, tgt.writes.size(), tgt.writes);

            WD_ContextJob.Config single = new WD_ContextJob.Config();
            single.definition = DEF;
            single.mapping = MAP_TITLE;
            single.targetMapping = 'TargetEntities';
            System.assertEquals(DEF + ' / ' + MAP_TITLE + ' → ' + DEF + ' / TargetEntities', single.label());
        }
    }

    @IsTest
    static void pairedCheckRejectsDuplicateOrAllSkipped() {
        System.runAs(admin()) {
            List<WD_Org_Connection__c> conns = connections();
            System.assert(
                pairError(conns, new Map<String, String>{ 'A' => 'Target', 'B' => 'target' }).contains('both point to target mapping'),
                'duplicate target'
            );
            System.assert(pairError(conns, new Map<String, String>{ 'A' => '', 'B' => null }).contains('Every mapping is skipped'), 'all skipped');
        }
    }

    static String pairError(List<WD_Org_Connection__c> conns, Map<String, String> pairs) {
        try {
            WD_ContextDeployerCtrl.startPairedCheck(conns[0].Id, conns[1].Id, 'modify', DEF, null, 'OtherDef', null, pairs);
        } catch (AuraHandledException ex) {
            return ex.getMessage();
        }
        return '';
    }

    @IsTest
    static void modifyIgnoresFieldsTargetDoesNotHave() {
        FakeOrg tgt = target();
        tgt.fields.put('ContextAttribute', new Set<String>{ 'datatype', 'fieldtype' });
        WD_ContextPlanner.Result res = WD_ContextPlanner.build(WD_Constants.CONTEXT_MODE_MODIFY, DEF, null, source(), tgt, null);
        String changed = joined(res.byKey.get(WD_ContextGraph.attrKey('SalesTransactionItem', 'Changed__c')));
        System.assert(!changed.contains('IsTransient'), changed);
    }
}
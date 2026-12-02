/**
 * Reads one Fulfillment Workspace graph from a WD_OrgPort.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 * @description Host uses SOQL; remote uses REST. One workspace Name per call.
 */
public with sharing class WD_GraphExtractor {
	static final List<String> WORKSPACE_FIELDS = new List<String>{
		'Id', 'Name', 'Description', 'Global_Key__c'
	};
	static final List<String> ITEM_FIELDS = new List<String>{
		'Id', 'Name', 'ShowOrder', 'Global_Key__c', 'FulfillmentWorkspaceId',
		'FulfillmentStepDefinitionGroupId', 'FulfillmentStepDefinitionGroup.Name',
		'FulfillmentStepDefinitionGroup.UsageType', 'FulfillmentStepDefinitionGroup.Global_Key__c'
	};
	static final List<String> GROUP_FIELDS = new List<String>{
		'Id', 'Name', 'UsageType', 'Global_Key__c'
	};
	static final List<String> STEP_FIELDS = new List<String>{
		'Id', 'Name', 'StepDefinitionGroupId', 'StepDefinitionGroup.Name', 'Scope',
		'ExecuteOnRuleId', 'FlowDefinitionName', 'StepType', 'IntegrationDefinitionNameId',
		'IntegrationDefinitionName.DeveloperName',
		'AssignedToId', 'ResumeOnRuleId', 'RunAsUserId', 'UsageType', 'OmniscriptName',
		'IsSkipBranch', 'TaskAllocationType', 'PointOfNoReturn', 'AmendGroupId', 'AmendGroup.Name',
		'AmendGroup.Global_Key__c', 'CancelledGroupId', 'CancelledGroup.Name',
		'CancelledGroup.Global_Key__c', 'ExecuteOn', 'DelayOf', 'DelayUnit',
		'ForcePlanFreezeDuringExecution', 'CustomBaseExecutionDate', 'CustomFulfillmentScope',
		'ExecuteOnConditionData', 'CustomConfigParameter', 'ResumeOnConditionData', 'Global_Key__c'
	};
	static final List<String> DEP_FIELDS = new List<String>{
		'Id', 'Name', 'FulfillmentStepDefinitionId', 'FulfillmentStepDefinition.Name',
		'FulfillmentStepDefinition.Global_Key__c', 'FulfillmentStepDefinition.StepDefinitionGroup.Name',
		'DependsOnStepDefinitionId', 'DependsOnStepDefinition.Name',
		'DependsOnStepDefinition.Global_Key__c', 'DependsOnStepDefinition.StepDefinitionGroup.Name',
		'DependencyScope', 'IsCompensateInReverse', 'PropagateStateToDependentStep', 'Global_Key__c'
	};
	static final List<String> SCENARIO_FIELDS = new List<String>{
		'Id', 'Name', 'FulfillmentStepDefnGroupId', 'FulfillmentStepDefnGroup.Name', 'ScenarioRuleId',
		'ProductId', 'Product.Name', 'Product.ProductCode', 'Action', 'Type', 'FulfillmentProcessId',
		'ProductClassificationId', 'ProductClassification.Name', 'ProductClassification.Code',
		'SourceIdentifier', 'SourceClassIdentifier', 'ConditionData', 'UsageType', 'Global_Key__c'
	};
	static final Map<String, List<String>> FIELD_LISTS = new Map<String, List<String>>{
		'FulfillmentWorkspace' => WORKSPACE_FIELDS,
		'FulfillmentWorkspaceItem' => ITEM_FIELDS,
		'FulfillmentStepDefinitionGroup' => GROUP_FIELDS,
		'FulfillmentStepDefinition' => STEP_FIELDS,
		'FulfillmentStepDependencyDef' => DEP_FIELDS,
		'ProductFulfillmentScenario' => SCENARIO_FIELDS
	};
	static final Set<String> SYSTEM_FIELDS = new Set<String>{
		'id', 'ownerid', 'createdbyid', 'createddate', 'lastmodifiedbyid', 'lastmodifieddate', 'systemmodstamp',
		'isdeleted', 'lastvieweddate', 'lastreferenceddate', 'currencyisocode'
	};
	static final List<String> AUDIT_FIELDS = new List<String>{
		'CreatedDate', 'CreatedBy.Name', 'LastModifiedDate', 'LastModifiedBy.Name'
	};
	/** @description Source insert order; the DRO designer lays out ties in a swimlane by it. */
	static final String CREATION_ORDER = ' ORDER BY CreatedDate, Id';

	/**
	 * @description Workspace graph in memory.
	 */
	public class Graph {
		/** @description Workspace header. */
		public Map<String, Object> workspace;
		/** @description Requested step fields this org's describe does not have. */
		public Set<String> missingStepFields = new Set<String>();
		/** @description Swimlane items. */
		public List<Map<String, Object>> items = new List<Map<String, Object>>();
		/** @description Groups by Id. */
		public Map<String, Map<String, Object>> groups = new Map<String, Map<String, Object>>();
		/** @description Step definitions. */
		public List<Map<String, Object>> steps = new List<Map<String, Object>>();
		/** @description Dependency defs. */
		public List<Map<String, Object>> dependencies = new List<Map<String, Object>>();
		/** @description Scenarios. */
		public List<Map<String, Object>> scenarios = new List<Map<String, Object>>();
		/** @description Source ProductCodes that exist on this org (lowercase); null when not checked. */
		public Set<String> productCodes;
		/** @description Source ProductClassification Codes that exist on this org (lowercase); null when not checked. */
		public Set<String> classificationCodes;
		/** @description Per object, writable fields (lowercase) the app has no field list entry for. */
		public Map<String, Set<String>> extraFields = new Map<String, Set<String>>();
	}

	/**
	 * @description Writable fields on this org that the app has no special handling for. They are read, compared and
	 * copied as plain values, so a field added to a DRO object later moves without a code change.
	 * @param port Org port
	 * @param objectApi sObject API name
	 * @return Lowercase field names
	 */
	public static Set<String> extraFieldsOf(WD_OrgPort port, String objectApi) {
		return extraFields(objectApi, port.writableFields(objectApi, true));
	}

	@TestVisible
	static Set<String> extraFields(String objectApi, Set<String> writable) {
		Set<String> out = new Set<String>();
		List<String> listed = FIELD_LISTS.get(objectApi);
		if (writable == null || listed == null) {
			return out;
		}
		Set<String> known = new Set<String>(SYSTEM_FIELDS);
		known.add(WD_KeyField.name().toLowerCase());
		for (String field : listed) {
			known.add(field.toLowerCase());
		}
		for (String field : writable) {
			if (!known.contains(field.toLowerCase())) {
				out.add(field.toLowerCase());
			}
		}
		return out;
	}

	/**
	 * @description Records which product and classification codes used by source scenarios exist on the target, so
	 * Compare can tell a catalog gap (deploy cannot fix) from a scenario pointing at another product.
	 * @param port Target org port
	 * @param src Source graph
	 * @param tgt Target graph to fill
	 */
	public static void loadCatalogCodes(WD_OrgPort port, Graph src, Graph tgt) {
		Set<String> products = new Set<String>();
		Set<String> classes = new Set<String>();
		for (Map<String, Object> sc : src.scenarios) {
			addCode(products, WD_RecordUtil.strVal(sc, 'Product.ProductCode'));
			addCode(classes, WD_RecordUtil.strVal(sc, 'ProductClassification.Code'));
		}
		try {
			tgt.productCodes = codesOn(port, 'Product2', 'ProductCode', products);
			tgt.classificationCodes = codesOn(port, 'ProductClassification', 'Code', classes);
		} catch (Exception ex) {
			tgt.productCodes = null;
			tgt.classificationCodes = null;
		}
	}

	static void addCode(Set<String> codes, String code) {
		if (String.isNotBlank(code)) {
			codes.add(code);
		}
	}

	static Set<String> codesOn(WD_OrgPort port, String objectApi, String field, Set<String> wanted) {
		Set<String> found = new Set<String>();
		if (wanted.isEmpty()) {
			return found;
		}
		List<String> quoted = new List<String>();
		for (String code : wanted) {
			quoted.add(WD_RecordUtil.soqlQuote(code));
		}
		for (Map<String, Object> row : port.query(
			'SELECT ' + field + ' FROM ' + objectApi + ' WHERE ' + field + ' IN (' + String.join(quoted, ',') + ')'
		)) {
			String code = WD_RecordUtil.strVal(row, field);
			if (String.isNotBlank(code)) {
				found.add(code.toLowerCase());
			}
		}
		return found;
	}

	/**
	 * @description Lists FulfillmentWorkspace.Name values.
	 * @param port Org port
	 * @return Names
	 */
	public static List<String> workspaceNames(WD_OrgPort port) {
		List<String> names = new List<String>();
		if (port == null) {
			return names;
		}
		for (Map<String, Object> row : port.query('SELECT Name FROM FulfillmentWorkspace ORDER BY Name')) {
			String name = WD_RecordUtil.strVal(row, 'Name');
			if (String.isNotBlank(name)) {
				names.add(name);
			}
		}
		return names;
	}

	/**
	 * @description Extracts one named workspace.
	 * @param port Org port
	 * @param workspaceName FulfillmentWorkspace.Name
	 * @return Graph
	 */
	public static Graph extract(WD_OrgPort port, String workspaceName) {
		return loadGraph(port, workspaceName, true);
	}

	/**
	 * @description Extracts a workspace; empty graph when the Name is absent.
	 * @param port Org port
	 * @param workspaceName FulfillmentWorkspace.Name
	 * @return Graph, possibly empty
	 */
	public static Graph extractOptional(WD_OrgPort port, String workspaceName) {
		return loadGraph(port, workspaceName, false);
	}

	static final List<String> GRAPH_OBJECTS = new List<String>{
		'FulfillmentWorkspace', 'FulfillmentWorkspaceItem', 'FulfillmentStepDefinitionGroup',
		'FulfillmentStepDefinition', 'FulfillmentStepDependencyDef', 'ProductFulfillmentScenario'
	};
	static final String ITEM_ORDER = ' ORDER BY ShowOrder, CreatedDate, Id';
	static final Integer BLIND_LIST_MAX = 10;

	/**
	 * @description When Current Org is read through Apex, standard fields the other org has but Apex cannot see at
	 * the class API version are neither compared nor copied. Names them so Compare says so instead of a deploy error.
	 * @param sourcePort Source org port
	 * @param targetPort Target org port
	 * @return Sentence starting with ". " to append to the compare summary, or empty when nothing is hidden
	 */
	public static String hostBlindNote(WD_OrgPort sourcePort, WD_OrgPort targetPort) {
		if (sourcePort == null || targetPort == null || sourcePort.isHost() == targetPort.isHost()) {
			return '';
		}
		Boolean sourceIsHost = sourcePort.isHost();
		WD_OrgPort host = sourceIsHost ? sourcePort : targetPort;
		if (!(host instanceof WD_LocalOrgPort)) {
			return '';
		}
		return blindNote(hiddenFrom(host, sourceIsHost ? targetPort : sourcePort));
	}

	static List<String> hiddenFrom(WD_OrgPort host, WD_OrgPort other) {
		List<String> hidden = new List<String>();
		try {
			for (String objectApi : GRAPH_OBJECTS) {
				hidden.addAll(unseenFields(objectApi, host.fieldNames(objectApi), other.writableFields(objectApi, true)));
			}
		} catch (Exception ex) {
			hidden.clear();
		}
		return hidden;
	}

	@TestVisible
	static List<String> unseenFields(String objectApi, Set<String> seen, Set<String> writable) {
		List<String> out = new List<String>();
		if (seen == null || seen.isEmpty() || writable == null) {
			return out;
		}
		for (String field : writable) {
			String name = field.toLowerCase();
			if (!name.contains('__') && !seen.contains(name)) {
				out.add(objectApi + '.' + field);
			}
		}
		out.sort();
		return out;
	}

	@TestVisible
	static String blindNote(List<String> hidden) {
		if (hidden == null || hidden.isEmpty()) {
			return '';
		}
		List<String> shown = new List<String>();
		for (Integer i = 0; i < hidden.size() && i < BLIND_LIST_MAX; i++) {
			shown.add(hidden[i]);
		}
		String more = hidden.size() > BLIND_LIST_MAX ? ' and ' + (hidden.size() - BLIND_LIST_MAX) + ' more' : '';
		return '. Current Org is read through Apex, which cannot see ' + String.join(shown, ', ') + more +
			'. These fields are not compared or copied. Connect this org under its own alias with an access token ' +
			'so Current Org is read through its API';
	}

	// Remote reads go in three round trips: describes, workspace + items, then groups + steps + deps + scenarios.
	static Graph loadGraph(WD_OrgPort port, String workspaceName, Boolean required) {
		Graph graph = new Graph();
		WD_RecordUtil.prefetchDescribes(port, GRAPH_OBJECTS);
		for (String objectApi : GRAPH_OBJECTS) {
			graph.extraFields.put(objectApi, extraFieldsOf(port, objectApi));
		}
		List<List<Map<String, Object>>> head = WD_RecordUtil.queryAll(
			port,
			new List<String>{
				selectFrom(port, 'FulfillmentWorkspace', WORKSPACE_FIELDS) + ' WHERE Name = ' + WD_RecordUtil.soqlQuote(workspaceName),
				selectFrom(port, 'FulfillmentWorkspaceItem', ITEM_FIELDS) +
				' WHERE FulfillmentWorkspace.Name = ' + WD_RecordUtil.soqlQuote(workspaceName) + ITEM_ORDER
			}
		);
		List<Map<String, Object>> rows = head[0];
		List<Map<String, Object>> items = head[1];
		if (rows.isEmpty()) {
			rows = matchWorkspace(port, workspaceName);
			items = null;
		}
		if (rows.isEmpty()) {
			if (required) {
				throw new WD_Types.AppException('Workspace "' + workspaceName + '" was not found.');
			}
			return graph;
		}
		graph.workspace = rows[0];
		String wsId = WD_RecordUtil.strVal(graph.workspace, 'Id');
		graph.items = items == null
			? port.query(
				  selectFrom(port, 'FulfillmentWorkspaceItem', ITEM_FIELDS) +
				  ' WHERE FulfillmentWorkspaceId = ' + WD_RecordUtil.soqlQuote(wsId) + ITEM_ORDER
			  )
			: itemsOf(items, wsId);
		List<String> groupIds = itemGroupIds(graph.items);
		if (groupIds.isEmpty()) {
			return graph;
		}
		loadBody(port, graph, groupIds);
		WD_BreCompiler.markStaleRules(port, graph.scenarios);
		stampGroupNames(graph);
		return graph;
	}

	// Same-Name workspaces share the Name filter; keep the items of the one picked.
	static List<Map<String, Object>> itemsOf(List<Map<String, Object>> items, String wsId) {
		List<Map<String, Object>> out = new List<Map<String, Object>>();
		for (Map<String, Object> item : items) {
			String owner = WD_RecordUtil.strVal(item, 'FulfillmentWorkspaceId');
			if (String.isBlank(owner) || WD_RecordUtil.id15(owner) == WD_RecordUtil.id15(wsId)) {
				out.add(item);
			}
		}
		return out;
	}

	static void loadBody(WD_OrgPort port, Graph graph, List<String> groupIds) {
		noteMissingStepFields(port, graph);
		List<List<String>> parts = WD_RecordUtil.chunkIds(groupIds);
		List<String> soqls = new List<String>();
		for (List<String> part : parts) {
			String ids = WD_RecordUtil.inClause(part);
			soqls.add(selectFrom(port, 'FulfillmentStepDefinitionGroup', GROUP_FIELDS) + ' WHERE Id IN ' + ids);
			soqls.add(
				selectFrom(port, 'FulfillmentStepDefinition', STEP_FIELDS) + ' WHERE StepDefinitionGroupId IN ' + ids + CREATION_ORDER
			);
			soqls.add(
				selectFrom(port, 'FulfillmentStepDependencyDef', DEP_FIELDS) +
				' WHERE FulfillmentStepDefinition.StepDefinitionGroupId IN ' + ids + CREATION_ORDER
			);
			soqls.add(
				selectFrom(port, 'ProductFulfillmentScenario', SCENARIO_FIELDS) +
				' WHERE FulfillmentStepDefnGroupId IN ' + ids + CREATION_ORDER
			);
		}
		List<List<Map<String, Object>>> results = WD_RecordUtil.queryAll(port, soqls);
		List<Map<String, Object>> deps = new List<Map<String, Object>>();
		for (Integer i = 0; i < parts.size(); i++) {
			for (Map<String, Object> row : results[i * 4]) {
				graph.groups.put(WD_RecordUtil.strVal(row, 'Id'), row);
			}
			graph.steps.addAll(results[i * 4 + 1]);
			deps.addAll(results[i * 4 + 2]);
			graph.scenarios.addAll(results[i * 4 + 3]);
		}
		Set<String> owned = new Set<String>();
		for (Map<String, Object> step : graph.steps) {
			String recId = WD_RecordUtil.strVal(step, 'Id');
			if (String.isNotBlank(recId)) {
				owned.add(recId);
				owned.add(WD_RecordUtil.id15(recId));
			}
		}
		addOwnedDeps(graph.dependencies, deps, new Set<String>(), owned);
	}

	static void noteMissingStepFields(WD_OrgPort port, Graph graph) {
		Set<String> present = port.fieldNames('FulfillmentStepDefinition');
		if (present == null || present.isEmpty()) {
			return;
		}
		for (String field : STEP_FIELDS) {
			if (!field.contains('.') && !present.contains(WD_KeyField.physical(field).toLowerCase())) {
				graph.missingStepFields.add(field);
			}
		}
	}

	static List<Map<String, Object>> matchWorkspace(WD_OrgPort port, String workspaceName) {
		List<Map<String, Object>> hits = new List<Map<String, Object>>();
		String want = WD_RecordUtil.normKey(workspaceName);
		for (Map<String, Object> row : port.query(selectFrom(port, 'FulfillmentWorkspace', WORKSPACE_FIELDS))) {
			if (WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, 'Name')) == want) {
				hits.add(row);
			}
		}
		return hits;
	}

	/**
	 * @description Keeps arrows that start on this plan. Inbound arrows from Change/Disconnect/RMA stay on those plans.
	 */
	static void addOwnedDeps(
		List<Map<String, Object>> target,
		List<Map<String, Object>> rows,
		Set<String> seen,
		Set<String> ownedStepIds
	) {
		if (rows == null || ownedStepIds == null) {
			return;
		}
		List<Map<String, Object>> keep = new List<Map<String, Object>>();
		for (Map<String, Object> row : rows) {
			String parent = WD_RecordUtil.strVal(row, 'FulfillmentStepDefinitionId');
			if (ownedStepIds.contains(parent) || ownedStepIds.contains(WD_RecordUtil.id15(parent))) {
				keep.add(row);
			}
		}
		addUnique(target, keep, seen);
	}

	static String selectFrom(WD_OrgPort port, String objectApi, List<String> wanted) {
		List<String> requested = wanted == null ? new List<String>() : new List<String>(wanted);
		requested.addAll(AUDIT_FIELDS);
		List<String> extras = new List<String>(extraFieldsOf(port, objectApi));
		extras.sort();
		requested.addAll(extras);
		List<String> cols = keepFields(port.fieldNames(objectApi), requested);
		if (cols.isEmpty()) {
			throw new WD_Types.AppException('No queryable fields on ' + objectApi);
		}
		return 'SELECT ' + String.join(cols, ', ') + ' FROM ' + objectApi;
	}

	/**
	 * @description Drops fields the org describe does not have. Empty present keeps all (tests).
	 * @param present Lowercase field names
	 * @param wanted Requested SELECT list
	 * @return Fields to query
	 */
	@TestVisible
	static List<String> keepFields(Set<String> present, List<String> wanted) {
		List<String> out = new List<String>();
		Boolean filter = present != null && !present.isEmpty();
		if (wanted == null) {
			return out;
		}
		for (String field : wanted) {
			if (!filter || fieldAllowed(present, field)) {
				out.add(field);
			}
		}
		return out;
	}

	static Boolean fieldAllowed(Set<String> present, String field) {
		if (String.isBlank(field)) {
			return false;
		}
		if (!field.contains('.')) {
			return present.contains(WD_KeyField.physical(field).toLowerCase());
		}
		String rel = field.substringBefore('.');
		return present.contains((rel + 'Id').toLowerCase()) || present.contains(rel.toLowerCase());
	}

	static List<String> itemGroupIds(List<Map<String, Object>> items) {
		List<String> ids = new List<String>();
		Set<String> seen = new Set<String>();
		for (Map<String, Object> item : items) {
			String gid = WD_RecordUtil.strVal(item, 'FulfillmentStepDefinitionGroupId');
			if (String.isNotBlank(gid) && seen.add(gid)) {
				ids.add(gid);
			}
		}
		return ids;
	}

	static void addUnique(List<Map<String, Object>> target, List<Map<String, Object>> rows, Set<String> seen) {
		for (Map<String, Object> row : rows) {
			String recId = WD_RecordUtil.strVal(row, 'Id');
			if (seen.add(recId)) {
				target.add(row);
			}
		}
	}

	static void stampGroupNames(Graph graph) {
		for (Map<String, Object> step : graph.steps) {
			if (String.isBlank(WD_RecordUtil.strVal(step, 'StepDefinitionGroup.Name'))) {
				Map<String, Object> grp = graph.groups.get(WD_RecordUtil.strVal(step, 'StepDefinitionGroupId'));
				step.put('_group', grp == null ? '' : WD_RecordUtil.strVal(grp, 'Name'));
			} else {
				step.put('_group', WD_RecordUtil.strVal(step, 'StepDefinitionGroup.Name'));
			}
		}
		for (Map<String, Object> item : graph.items) {
			item.put('_group', WD_RecordUtil.strVal(item, 'FulfillmentStepDefinitionGroup.Name'));
		}
		for (Map<String, Object> sc : graph.scenarios) {
			sc.put('_group', WD_RecordUtil.strVal(sc, 'FulfillmentStepDefnGroup.Name'));
		}
		for (Map<String, Object> dep : graph.dependencies) {
			dep.put('_dependent_group', WD_RecordUtil.strVal(dep, 'FulfillmentStepDefinition.StepDefinitionGroup.Name'));
			dep.put('_dependent_step', WD_RecordUtil.strVal(dep, 'FulfillmentStepDefinition.Name'));
			dep.put('_depends_on_group', WD_RecordUtil.strVal(dep, 'DependsOnStepDefinition.StepDefinitionGroup.Name'));
			dep.put('_depends_on_step', WD_RecordUtil.strVal(dep, 'DependsOnStepDefinition.Name'));
		}
	}
}
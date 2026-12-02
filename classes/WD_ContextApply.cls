/**
 * Runs the Context Attribute Deployer's writes on the target org in dependency order.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-06
 * @group P2O Team
 * @description Deletes run first, deepest hydration row first. Creates and updates then run level by level: a row
 * waits for the rows whose new Id it needs (attribute, then tag / mapping, then hydration parent before child).
 * A remote target gets one sObject Collections call per object and level; the host uses partial-success DML.
 * One failed row never stops the others; rows that needed it are marked skipped.
 */
public with sharing class WD_ContextApply {
	/** @description Write action names. */
	public static final String ACTION_CREATE = 'create';
	/** @description Write action names. */
	public static final String ACTION_UPDATE = 'update';
	/** @description Write action names. */
	public static final String ACTION_DELETE = 'delete';

	static Integer nextRef = 0;

	/**
	 * @description One record write.
	 */
	public class Op {
		/** @description create, update or delete. */
		public String action;
		/** @description sObject API name. */
		public String objectApi;
		/** @description Target Id for update and delete. */
		public String recordId;
		/** @description Field values. */
		public Map<String, Object> fields = new Map<String, Object>();
		/** @description Field name to the earlier write whose new Id fills it. */
		public Map<String, Op> needs = new Map<String, Op>();
		/** @description Readable description for messages. */
		public String label;
		/** @description Hydration depth; deletes run deepest first. */
		public Integer depth = 0;
		/** @description New or written record Id. */
		public String resultId;
		/** @description Salesforce error, or why the row was skipped. */
		public String error;
		/** @description Unique number within this transaction. */
		public final Integer ref;

		/**
		 * @description Builds a write.
		 * @param action create, update or delete
		 * @param objectApi sObject API name
		 * @param label Readable description
		 */
		public Op(String action, String objectApi, String label) {
			this.action = action;
			this.objectApi = objectApi;
			this.label = label;
			this.ref = nextRef++;
		}

		/**
		 * @description True once the write succeeded.
		 * @return Done flag
		 */
		public Boolean ok() {
			return String.isBlank(error) && String.isNotBlank(resultId);
		}
	}

	/**
	 * @description Applies every write on the target port.
	 * @param port Target org port
	 * @param ops Writes from WD_ContextPlanner
	 */
	public static void run(WD_OrgPort port, List<Op> ops) {
		List<Op> deletes = new List<Op>();
		List<Op> writes = new List<Op>();
		for (Op one : ops == null ? new List<Op>() : ops) {
			if (one.action == ACTION_DELETE) {
				deletes.add(one);
			} else {
				writes.add(one);
			}
		}
		runDeletes(port, deletes);
		runWrites(port, writes);
	}

	static void runDeletes(WD_OrgPort port, List<Op> deletes) {
		Map<Integer, List<Op>> byDepth = new Map<Integer, List<Op>>();
		for (Op one : deletes) {
			if (!byDepth.containsKey(one.depth)) {
				byDepth.put(one.depth, new List<Op>());
			}
			byDepth.get(one.depth).add(one);
		}
		List<Integer> depths = new List<Integer>(byDepth.keySet());
		depths.sort();
		for (Integer i = depths.size() - 1; i >= 0; i--) {
			execute(port, ACTION_DELETE, null, byDepth.get(depths[i]));
		}
	}

	static void runWrites(WD_OrgPort port, List<Op> writes) {
		Map<Integer, Map<String, List<Op>>> byLevel = new Map<Integer, Map<String, List<Op>>>();
		Map<Integer, Integer> levels = new Map<Integer, Integer>();
		for (Op one : writes) {
			Integer level = levelOf(one, levels, 0);
			if (!byLevel.containsKey(level)) {
				byLevel.put(level, new Map<String, List<Op>>());
			}
			String batchOps = one.action + '|' + one.objectApi;
			if (!byLevel.get(level).containsKey(batchOps)) {
				byLevel.get(level).put(batchOps, new List<Op>());
			}
			byLevel.get(level).get(batchOps).add(one);
		}
		List<Integer> order = new List<Integer>(byLevel.keySet());
		order.sort();
		for (Integer level : order) {
			for (String batchOps : byLevel.get(level).keySet()) {
				List<Op> ready = new List<Op>();
				for (Op one : byLevel.get(level).get(batchOps)) {
					if (resolveNeeds(one)) {
						ready.add(one);
					}
				}
				execute(port, batchOps.substringBefore('|'), batchOps.substringAfter('|'), ready);
			}
		}
	}

	static Integer levelOf(Op one, Map<Integer, Integer> levels, Integer guard) {
		if (levels.containsKey(one.ref)) {
			return levels.get(one.ref);
		}
		Integer level = 0;
		if (guard < 20) {
			for (Op dep : one.needs.values()) {
				level = Math.max(level, levelOf(dep, levels, guard + 1) + 1);
			}
		}
		levels.put(one.ref, level);
		return level;
	}

	static Boolean resolveNeeds(Op one) {
		for (String field : one.needs.keySet()) {
			Op dep = one.needs.get(field);
			if (!dep.ok()) {
				one.error = 'Skipped: ' + dep.label + ' did not save.';
				return false;
			}
			one.fields.put(field, dep.resultId);
		}
		return true;
	}

	static void execute(WD_OrgPort port, String action, String objectApi, List<Op> batchOps) {
		if (batchOps == null || batchOps.isEmpty()) {
			return;
		}
		List<Map<String, Object>> results;
		try {
			results = batch(port, action, objectApi, batchOps);
		} catch (Exception ex) {
			String msg = WD_RecordUtil.redactTokens(ex.getMessage());
			for (Op one : batchOps) {
				one.error = msg;
			}
			return;
		}
		if (results == null) {
			oneByOne(port, action, objectApi, batchOps);
			return;
		}
		for (Integer i = 0; i < batchOps.size(); i++) {
			Map<String, Object> res = i < results.size() ? results[i] : new Map<String, Object>();
			if (res.get('success') == true) {
				batchOps[i].resultId = action == ACTION_CREATE ? (String) res.get('id') : batchOps[i].recordId;
			} else {
				String msg = (String) res.get('message');
				batchOps[i].error = String.isBlank(msg) ? 'Salesforce did not save this row.' : msg;
			}
		}
	}

	// Null when the port has no batch call (test doubles); the caller then writes one by one.
	static List<Map<String, Object>> batch(WD_OrgPort port, String action, String objectApi, List<Op> batchOps) {
		if (!(port instanceof WD_RemoteOrgPort) && !(port instanceof WD_LocalOrgPort)) {
			return null;
		}
		if (action == ACTION_DELETE) {
			List<String> ids = new List<String>();
			for (Op one : batchOps) {
				ids.add(one.recordId);
			}
			return port instanceof WD_RemoteOrgPort
				? ((WD_RemoteOrgPort) port).deleteMany(ids)
				: ((WD_LocalOrgPort) port).deleteMany(ids);
		}
		Boolean forCreate = action == ACTION_CREATE;
		List<Map<String, Object>> rows = new List<Map<String, Object>>();
		for (Op one : batchOps) {
			Map<String, Object> row = new Map<String, Object>(one.fields);
			if (!forCreate) {
				row.put('Id', one.recordId);
			}
			rows.add(row);
		}
		return port instanceof WD_RemoteOrgPort
			? ((WD_RemoteOrgPort) port).saveMany(objectApi, rows, forCreate)
			: ((WD_LocalOrgPort) port).saveMany(objectApi, rows, forCreate);
	}

	static void oneByOne(WD_OrgPort port, String action, String objectApi, List<Op> batchOps) {
		for (Op one : batchOps) {
			try {
				if (action == ACTION_CREATE) {
					one.resultId = port.createRecord(objectApi, one.fields);
				} else if (action == ACTION_UPDATE) {
					port.updateRecord(objectApi, one.recordId, one.fields);
					one.resultId = one.recordId;
				} else {
					port.deleteRecord(one.objectApi, one.recordId);
					one.resultId = one.recordId;
				}
			} catch (Exception ex) {
				one.error = WD_RecordUtil.redactTokens(ex.getMessage());
			}
		}
	}
}
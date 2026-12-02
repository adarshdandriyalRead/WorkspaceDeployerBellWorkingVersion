/**
 * Works out, per context attribute, what the Context Attribute Deployer would change on the target.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-06
 * @group P2O Team
 * @description Create: source attributes the target is missing, with their tags, mappings and hydration.
 * Modify: attributes on both orgs whose fields, tags, mappings or hydration paths differ; the target is made like the
 * source, but target-only mappings are only reported. Delete: the target attribute's custom mappings and hydration;
 * the attribute and its tags stay. Rows inherited from the standard base definition are never written.
 * A row that cannot be written safely is HOLD with the reason, never guessed.
 */
public with sharing class WD_ContextPlanner {
	/** @description Item key of the row that reports a definition missing on the target. */
	public static final String DEFINITION_KEY = '(definition)';

	/**
	 * @description Planner output.
	 */
	public class Result {
		/** @description One plan per attribute, sorted by node and attribute. */
		public List<Plan> plans = new List<Plan>();
		/** @description Plans keyed by attribute key. */
		public Map<String, Plan> byKey = new Map<String, Plan>();
		/** @description Run-level notes for the summary. */
		public List<String> notes = new List<String>();
	}

	/**
	 * @description What one attribute row would change.
	 */
	public class Plan {
		/** @description node/attribute key. */
		public String key;
		/** @description Node title. */
		public String node;
		/** @description Attribute title. */
		public String attribute;
		/** @description CREATE, UPDATE, DELETE or HOLD. */
		public String change;
		/** @description Source attribute Id. */
		public String sourceId;
		/** @description Target attribute Id. */
		public String targetId;
		/** @description Readable list of the writes. */
		public List<String> actions = new List<String>();
		/** @description Why the row cannot be written. */
		public List<String> blockers = new List<String>();
		/** @description Information only. */
		public List<String> notes = new List<String>();
		/** @description Writes. */
		public List<WD_ContextApply.Op> ops = new List<WD_ContextApply.Op>();
		/** @description The attribute create, when the attribute is new. */
		public WD_ContextApply.Op attributeOp;

		Plan(String node, String attribute) {
			this.node = node;
			this.attribute = attribute;
			this.key = WD_ContextGraph.attrKey(node, attribute);
		}
	}

	/**
	 * @description Which definition and mappings are read on each org. Attributes are matched by node and attribute
	 * title, so the two definitions may have different names; source mappings are re-keyed to the paired target titles.
	 */
	public class Selection {
		/** @description Source ContextDefinition.DeveloperName (the target's in delete mode). */
		public String sourceDefinition;
		/** @description Source ContextMapping title, or null for every mapping. */
		public String sourceMapping;
		/** @description Target ContextDefinition.DeveloperName. */
		public String targetDefinition;
		/** @description Target ContextMapping title paired with sourceMapping, or null for every mapping. */
		public String targetMapping;
		/** @description With every mapping: source title to target title; a blank target skips that mapping. */
		public Map<String, String> mappingPairs = new Map<String, String>();

		/**
		 * @description Blank target values default to the source values.
		 * @param sourceDefinition Source definition
		 * @param sourceMapping Source mapping or blank
		 * @param targetDefinition Target definition or blank
		 * @param targetMapping Target mapping or blank
		 */
		public Selection(String sourceDefinition, String sourceMapping, String targetDefinition, String targetMapping) {
			this.sourceDefinition = sourceDefinition;
			this.sourceMapping = String.isBlank(sourceMapping) ? null : sourceMapping;
			this.targetDefinition = String.isBlank(targetDefinition) ? sourceDefinition : targetDefinition;
			this.targetMapping = String.isBlank(targetMapping) ? this.sourceMapping : targetMapping;
		}

		/**
		 * @description Source to target mapping titles that differ, plus skipped mappings.
		 * @return Pairs
		 */
		public Map<String, String> pairs() {
			Map<String, String> out = new Map<String, String>();
			if (sourceMapping != null) {
				out.put(sourceMapping, targetMapping);
				return out;
			}
			if (mappingPairs != null) {
				for (String title : mappingPairs.keySet()) {
					String to = mappingPairs.get(title);
					if (String.isBlank(to) || WD_RecordUtil.normKey(to) != WD_RecordUtil.normKey(title)) {
						out.put(title, to);
					}
				}
			}
			return out;
		}
	}

	/**
	 * @description Reads both orgs and plans every attribute in scope, with the same definition and mapping on both.
	 * @param mode create, modify or delete
	 * @param definition ContextDefinition.DeveloperName
	 * @param mapping ContextMapping title, or blank for every mapping
	 * @param sourcePort Source org
	 * @param targetPort Target org
	 * @param onlyKeys Attribute keys to plan; null plans all
	 * @return Plans
	 */
	public static Result build(
		String mode,
		String definition,
		String mapping,
		WD_OrgPort sourcePort,
		WD_OrgPort targetPort,
		Set<String> onlyKeys
	) {
		return build(mode, new Selection(definition, mapping, null, null), sourcePort, targetPort, onlyKeys);
	}

	/**
	 * @description Reads both orgs and plans every attribute in scope.
	 * @param mode create, modify or delete
	 * @param sel Definitions and mappings per org
	 * @param sourcePort Source org
	 * @param targetPort Target org
	 * @param onlyKeys Attribute keys to plan; null plans all
	 * @return Plans
	 */
	public static Result build(String mode, Selection sel, WD_OrgPort sourcePort, WD_OrgPort targetPort, Set<String> onlyKeys) {
		Result out = new Result();
		WD_ContextGraph.Snapshot tgt = WD_ContextGraph.load(targetPort, sel.targetDefinition, sel.targetMapping);
		if (mode == WD_Constants.CONTEXT_MODE_DELETE) {
			if (!tgt.found()) {
				throw new WD_Types.AppException(sel.targetDefinition + ' has no active version on the target.');
			}
			planDeletes(out, tgt, onlyKeys);
			return finish(out);
		}
		WD_ContextGraph.Snapshot src = WD_ContextGraph.load(sourcePort, sel.sourceDefinition, sel.sourceMapping);
		if (!src.found()) {
			throw new WD_Types.AppException(sel.sourceDefinition + ' has no active version on the source.');
		}
		if (!tgt.found()) {
			Plan held = new Plan(DEFINITION_KEY, sel.targetDefinition);
			held.blockers.add(
				sel.targetDefinition +
				' has no active version on the target. Create or activate the definition in Setup → Context Definitions first, or pick another target definition, then check again.'
			);
			add(out, held);
			return finish(out);
		}
		noteSelection(out, sel, WD_ContextGraph.renameMappings(src, sel.pairs()));
		String mapping = sel.sourceMapping;
		prefetchHydrationObjects(targetPort, src);
		Planner planner = new Planner(mode, src, tgt, targetPort);
		Integer standardMissing = 0;
		for (WD_ContextGraph.Attr attr : src.attrs.values()) {
			if (onlyKeys != null && !onlyKeys.contains(attr.key)) {
				continue;
			}
			if (!inScope(attr, mapping)) {
				continue;
			}
			WD_ContextGraph.Attr onTarget = tgt.attrs.get(attr.key);
			if (onTarget == null && attr.inherited) {
				standardMissing++;
				continue;
			}
			if ((mode == WD_Constants.CONTEXT_MODE_CREATE) != (onTarget == null)) {
				continue;
			}
			Plan plan = planner.plan(attr, onTarget);
			if (plan != null) {
				add(out, plan);
			}
		}
		if (standardMissing > 0) {
			out.notes.add(
				standardMissing + ' standard attribute(s) from the base definition are not on the target; the target base version differs and they are not copied'
			);
		}
		return finish(out);
	}

	static void noteSelection(Result out, Selection sel, Set<String> dropped) {
		if (WD_RecordUtil.normKey(sel.sourceDefinition) != WD_RecordUtil.normKey(sel.targetDefinition)) {
			out.notes.add(
				'source ' + sel.sourceDefinition + ' is compared with target ' + sel.targetDefinition + ' by node and attribute title'
			);
		}
		List<String> renamed = new List<String>();
		for (String title : sel.pairs().keySet()) {
			String to = sel.pairs().get(title);
			if (String.isNotBlank(to) && WD_RecordUtil.normKey(to) != WD_RecordUtil.normKey(title)) {
				renamed.add(title + ' → ' + to);
			}
		}
		renamed.sort();
		if (!renamed.isEmpty()) {
			out.notes.add('mappings paired: ' + String.join(renamed, '; '));
		}
		List<String> skipped = new List<String>(dropped);
		skipped.sort();
		if (!skipped.isEmpty()) {
			out.notes.add('not deployed (no target mapping picked): ' + String.join(skipped, ', '));
		}
	}

	static Boolean inScope(WD_ContextGraph.Attr attr, String mapping) {
		if (String.isBlank(mapping)) {
			return attr.hasCustom();
		}
		for (WD_ContextGraph.AttrMap one : attr.maps.values()) {
			if (one.hasCustom()) {
				return true;
			}
		}
		return false;
	}

	static void prefetchHydrationObjects(WD_OrgPort targetPort, WD_ContextGraph.Snapshot src) {
		Set<String> objects = new Set<String>();
		for (WD_ContextGraph.Attr attr : src.attrs.values()) {
			for (WD_ContextGraph.AttrMap one : attr.maps.values()) {
				for (WD_ContextGraph.Hyd row : one.rows) {
					if (!row.inherited && String.isNotBlank(row.objectName)) {
						objects.add(row.objectName);
					}
				}
			}
		}
		try {
			WD_RecordUtil.prefetchDescribes(targetPort, new List<String>(objects));
		} catch (Exception ex) {
			// Field checks fall back to one describe per object.
			return;
		}
	}

	static void add(Result out, Plan plan) {
		if (plan.change == null) {
			plan.change = !plan.blockers.isEmpty()
				? WD_Constants.CHANGE_HOLD
				: (String.isBlank(plan.targetId) ? WD_Constants.CHANGE_CREATE : WD_Constants.CHANGE_UPDATE);
		}
		out.plans.add(plan);
		out.byKey.put(plan.key, plan);
	}

	static Result finish(Result out) {
		List<String> keys = new List<String>(out.byKey.keySet());
		keys.sort();
		out.plans.clear();
		for (String key : keys) {
			out.plans.add(out.byKey.get(key));
		}
		return out;
	}

	static void planDeletes(Result out, WD_ContextGraph.Snapshot tgt, Set<String> onlyKeys) {
		Integer standardOnly = 0;
		for (WD_ContextGraph.Attr attr : tgt.attrs.values()) {
			if (onlyKeys != null && !onlyKeys.contains(attr.key)) {
				continue;
			}
			if (attr.maps.isEmpty()) {
				continue;
			}
			Plan plan = new Plan(attr.node, attr.title);
			plan.targetId = attr.id;
			for (WD_ContextGraph.AttrMap one : attr.maps.values()) {
				if (one.inherited) {
					plan.notes.add('Standard mapping in ' + one.mapping + ' (' + one.objectName + ') stays; it comes from the base definition.');
					continue;
				}
				planMappingDelete(plan, one);
			}
			if (plan.ops.isEmpty()) {
				standardOnly++;
				continue;
			}
			List<String> tags = new List<String>();
			for (WD_ContextGraph.Tag tag : attr.tags) {
				tags.add(tag.title);
			}
			plan.notes.add(
				'The attribute' +
				(tags.isEmpty() ? '' : ' and its tag(s) ' + String.join(tags, ', ')) +
				' stay. Rules that read it fail with "missing mapping" until it is mapped again.'
			);
			plan.change = WD_Constants.CHANGE_DELETE;
			add(out, plan);
		}
		if (standardOnly > 0) {
			out.notes.add(standardOnly + ' attribute(s) with only standard mappings are not listed; standard mappings cannot be deleted');
		}
	}

	static void planMappingDelete(Plan plan, WD_ContextGraph.AttrMap one) {
		WD_ContextApply.Op mapOp = new WD_ContextApply.Op(
			WD_ContextApply.ACTION_DELETE,
			'ContextAttributeMapping',
			'mapping in ' + one.mapping
		);
		mapOp.recordId = one.id;
		mapOp.depth = -1;
		Map<String, Integer> depths = depthById(one.rows);
		List<String> paths = new List<String>();
		for (List<WD_ContextGraph.Hyd> chain : one.paths().values()) {
			paths.add(WD_ContextGraph.pathLabel(chain));
		}
		for (WD_ContextGraph.Hyd row : one.rows) {
			WD_ContextApply.Op del = new WD_ContextApply.Op(
				WD_ContextApply.ACTION_DELETE,
				'ContextAttrHydrationDetail',
				'hydration ' + row.objectName + '.' + row.queryAttribute
			);
			del.recordId = row.id;
			del.depth = depths.get(row.id);
			plan.ops.add(del);
		}
		plan.ops.add(mapOp);
		plan.actions.add(
			'Remove mapping in ' + one.mapping + ' (' + one.objectName + ', input ' + one.input + ')' +
			(paths.isEmpty() ? '' : ' and hydration ' + String.join(paths, '; '))
		);
	}

	static Map<String, Integer> depthById(List<WD_ContextGraph.Hyd> rows) {
		Map<String, WD_ContextGraph.Hyd> byId = new Map<String, WD_ContextGraph.Hyd>();
		for (WD_ContextGraph.Hyd row : rows) {
			byId.put(row.id, row);
		}
		Map<String, Integer> out = new Map<String, Integer>();
		for (WD_ContextGraph.Hyd row : rows) {
			Integer depth = 0;
			WD_ContextGraph.Hyd current = row;
			while (current != null && String.isNotBlank(current.parentId) && depth < 20) {
				current = byId.get(current.parentId);
				depth++;
			}
			out.put(row.id, depth);
		}
		return out;
	}

	/**
	 * @description Create / modify planning against one target snapshot.
	 */
	class Planner {
		final String mode;
		final WD_ContextGraph.Snapshot src;
		final WD_ContextGraph.Snapshot tgt;
		final WD_OrgPort targetPort;

		Planner(String mode, WD_ContextGraph.Snapshot src, WD_ContextGraph.Snapshot tgt, WD_OrgPort targetPort) {
			this.mode = mode;
			this.src = src;
			this.tgt = tgt;
			this.targetPort = targetPort;
		}

		Plan plan(WD_ContextGraph.Attr attr, WD_ContextGraph.Attr onTarget) {
			Plan plan = new Plan(attr.node, attr.title);
			plan.sourceId = attr.id;
			plan.targetId = onTarget == null ? null : onTarget.id;
			String nodeId = tgt.nodeIds.get(WD_RecordUtil.normKey(attr.node));
			if (nodeId == null) {
				plan.blockers.add(
					'Node ' + attr.node + ' is not on the target ' + tgt.definition +
					'. Add the node in Setup first (the version must be inactive to add nodes), then check again.'
				);
				return plan;
			}
			if (onTarget == null) {
				plan.attributeOp = new WD_ContextApply.Op(WD_ContextApply.ACTION_CREATE, 'ContextAttribute', 'attribute ' + attr.title);
				plan.attributeOp.fields.put('ContextNodeId', nodeId);
				plan.attributeOp.fields.put('Title', attr.title);
				for (String field : attr.fields.keySet()) {
					if (tgt.attributeFields.contains(field) && attr.fields.get(field) != null) {
						plan.attributeOp.fields.put(field, attr.fields.get(field));
					}
				}
				plan.ops.add(plan.attributeOp);
				plan.actions.add('Create attribute ' + attr.title + ' (' + attr.fields.get('DataType') + ') on node ' + attr.node);
			} else {
				planFields(plan, attr, onTarget);
			}
			planTags(plan, attr);
			for (WD_ContextGraph.AttrMap one : attr.maps.values()) {
				if (!one.inherited) {
					planMapping(plan, attr, one, onTarget == null ? null : onTarget.maps.get(one.nodeMapKey));
				}
			}
			if (onTarget != null) {
				for (WD_ContextGraph.AttrMap one : onTarget.maps.values()) {
					if (!one.inherited && !attr.maps.containsKey(one.nodeMapKey)) {
						plan.notes.add(
							'The target also maps it in ' + one.mapping + ' (' + one.objectName +
							'); left as is. Use Delete to remove that mapping.'
						);
					}
				}
			}
			if (plan.ops.isEmpty() && plan.blockers.isEmpty()) {
				return null;
			}
			return plan;
		}

		void planFields(Plan plan, WD_ContextGraph.Attr attr, WD_ContextGraph.Attr onTarget) {
			Map<String, Object> delta = new Map<String, Object>();
			List<String> labels = new List<String>();
			for (String field : attr.fields.keySet()) {
				if (!onTarget.fields.containsKey(field)) {
					continue;
				}
				Object want = attr.fields.get(field);
				Object have = onTarget.fields.get(field);
				if (WD_RecordUtil.valuesEqual(want, have) || (blank(want) && blank(have))) {
					continue;
				}
				delta.put(field, want);
				labels.add(field + ': ' + have + ' → ' + want);
			}
			if (delta.isEmpty()) {
				return;
			}
			if (attr.inherited || onTarget.inherited) {
				plan.notes.add('Standard attribute fields differ (' + String.join(labels, '; ') + '); left as is.');
				return;
			}
			Set<String> updatable = targetPort.writableFields('ContextAttribute', false);
			for (String field : new List<String>(delta.keySet())) {
				if (!updatable.isEmpty() && !updatable.contains(field.toLowerCase())) {
					plan.blockers.add(
						field + ' differs (target ' + onTarget.fields.get(field) + ', source ' + delta.get(field) +
						') and Salesforce does not allow changing it. Delete and re-create the attribute by hand.'
					);
					delta.remove(field);
				}
			}
			if (delta.isEmpty()) {
				return;
			}
			WD_ContextApply.Op op = new WD_ContextApply.Op(WD_ContextApply.ACTION_UPDATE, 'ContextAttribute', 'attribute ' + attr.title);
			op.recordId = onTarget.id;
			op.fields.putAll(delta);
			plan.ops.add(op);
			plan.actions.add('Update ' + String.join(labels, '; '));
		}

		void planTags(Plan plan, WD_ContextGraph.Attr attr) {
			for (WD_ContextGraph.Tag tag : attr.tags) {
				String owner = tgt.tagOwners.get(WD_RecordUtil.normKey(tag.title));
				if (owner == attr.key) {
					continue;
				}
				if (owner != null) {
					plan.blockers.add(
						'Tag ' + tag.title + ' already belongs to ' + ownerLabel(owner) +
						' on the target, so rules would read that one. Fix the target tag first.'
					);
					continue;
				}
				if (tag.inherited) {
					plan.notes.add('Standard tag ' + tag.title + ' is not on the target (base definition differs); not copied.');
					continue;
				}
				WD_ContextApply.Op op = new WD_ContextApply.Op(WD_ContextApply.ACTION_CREATE, 'ContextTag', 'tag ' + tag.title);
				op.fields.put('Title', tag.title);
				attach(plan, op, 'ContextAttributeId');
				plan.ops.add(op);
				plan.actions.add('Add tag ' + tag.title);
			}
		}

		void planMapping(Plan plan, WD_ContextGraph.Attr attr, WD_ContextGraph.AttrMap want, WD_ContextGraph.AttrMap have) {
			Map<String, List<WD_ContextGraph.Hyd>> wantPaths = want.paths();
			if (have == null) {
				String nodeMapId = tgt.nodeMapIds.get(want.nodeMapKey);
				if (nodeMapId == null) {
					plan.blockers.add(
						want.mapping + ' has no node mapping for ' + attr.node + ' → ' + want.objectName +
						' on the target. Add it in Setup first.'
					);
					return;
				}
				if (!pathsWritable(plan, attr, want, wantPaths.values())) {
					return;
				}
				WD_ContextApply.Op mapOp = new WD_ContextApply.Op(
					WD_ContextApply.ACTION_CREATE,
					'ContextAttributeMapping',
					'mapping in ' + want.mapping
				);
				mapOp.fields.put('ContextNodeMappingId', nodeMapId);
				mapOp.fields.put('ContextInputAttributeName', want.input);
				attach(plan, mapOp, 'ContextAttributeId');
				plan.ops.add(mapOp);
				plan.actions.add('Map in ' + want.mapping + ' (' + want.objectName + ', input ' + want.input + ')');
				Map<String, WD_ContextApply.Op> planned = new Map<String, WD_ContextApply.Op>();
				for (List<WD_ContextGraph.Hyd> chain : wantPaths.values()) {
					addPath(plan, want, null, mapOp, chain, planned);
				}
				return;
			}
			if (have.inherited) {
				plan.notes.add('The target mapping in ' + have.mapping + ' is standard; left as is.');
				return;
			}
			if (WD_RecordUtil.normKey(have.input) != WD_RecordUtil.normKey(want.input)) {
				WD_ContextApply.Op op = new WD_ContextApply.Op(WD_ContextApply.ACTION_UPDATE, 'ContextAttributeMapping', 'mapping in ' + want.mapping);
				op.recordId = have.id;
				op.fields.put('ContextInputAttributeName', want.input);
				plan.ops.add(op);
				plan.actions.add('Change input in ' + want.mapping + ': ' + have.input + ' → ' + want.input);
			}
			Map<String, List<WD_ContextGraph.Hyd>> havePaths = have.paths();
			List<List<WD_ContextGraph.Hyd>> missing = new List<List<WD_ContextGraph.Hyd>>();
			for (String key : wantPaths.keySet()) {
				if (!havePaths.containsKey(key)) {
					missing.add(wantPaths.get(key));
				}
			}
			if (!missing.isEmpty() && pathsWritable(plan, attr, want, missing)) {
				Map<String, WD_ContextApply.Op> planned = new Map<String, WD_ContextApply.Op>();
				for (List<WD_ContextGraph.Hyd> chain : missing) {
					addPath(plan, want, have, null, chain, planned);
				}
			}
			if (wantPaths.isEmpty()) {
				if (!havePaths.isEmpty()) {
					plan.notes.add(
						'The target hydrates it in ' + have.mapping + ' (' + String.join(labels(havePaths.values()), '; ') +
						') but the source does not; left as is.'
					);
				}
				return;
			}
			removeExtraPaths(plan, have, wantPaths, havePaths);
		}

		Boolean pathsWritable(
			Plan plan,
			WD_ContextGraph.Attr attr,
			WD_ContextGraph.AttrMap want,
			List<List<WD_ContextGraph.Hyd>> chains
		) {
			Boolean ok = true;
			for (List<WD_ContextGraph.Hyd> chain : chains) {
				for (WD_ContextGraph.Hyd row : chain) {
					if (!fieldOnTarget(row.objectName, row.queryAttribute)) {
						plan.blockers.add(
							'Field ' + row.objectName + '.' + row.queryAttribute +
							' is not on the target. Deploy the field first, then check again.'
						);
						ok = false;
					}
				}
				String owner = tgt.pathOwners.get(want.nodeMapKey + '|' + WD_ContextGraph.pathKey(chain));
				if (owner != null && owner != attr.key) {
					plan.blockers.add(
						'Target attribute ' + ownerLabel(owner) + ' already hydrates ' + WD_ContextGraph.pathLabel(chain) +
						' in ' + want.mapping + '. Salesforce allows one attribute per path; decide which keeps it.'
					);
					ok = false;
				}
			}
			return ok;
		}

		void addPath(
			Plan plan,
			WD_ContextGraph.AttrMap want,
			WD_ContextGraph.AttrMap have,
			WD_ContextApply.Op mapOp,
			List<WD_ContextGraph.Hyd> chain,
			Map<String, WD_ContextApply.Op> planned
		) {
			String parentId = null;
			WD_ContextApply.Op parentOp = null;
			Integer depth = 0;
			for (WD_ContextGraph.Hyd row : chain) {
				String step = WD_RecordUtil.normKey(row.objectName) + '.' + WD_RecordUtil.normKey(row.queryAttribute);
				String parentRef = parentOp != null ? 'op' + parentOp.ref : (parentId == null ? 'root' : WD_RecordUtil.id15(parentId));
				if (parentOp == null && have != null) {
					WD_ContextGraph.Hyd hit = existing(have.rows, row, parentId);
					if (hit != null) {
						parentId = hit.id;
						depth++;
						continue;
					}
				}
				WD_ContextApply.Op op = planned.get(parentRef + '|' + step);
				if (op == null) {
					op = new WD_ContextApply.Op(
						WD_ContextApply.ACTION_CREATE,
						'ContextAttrHydrationDetail',
						'hydration ' + row.objectName + '.' + row.queryAttribute
					);
					op.fields.put('ObjectName', row.objectName);
					op.fields.put('QueryAttribute', row.queryAttribute);
					if (have != null) {
						op.fields.put('ContextAttributeMappingId', have.id);
					} else {
						op.needs.put('ContextAttributeMappingId', mapOp);
					}
					if (parentOp != null) {
						op.needs.put('ParentHydrationDetailId', parentOp);
					} else if (parentId != null) {
						op.fields.put('ParentHydrationDetailId', parentId);
					}
					op.depth = depth;
					planned.put(parentRef + '|' + step, op);
					plan.ops.add(op);
				}
				parentOp = op;
				depth++;
			}
			plan.actions.add('Hydrate ' + WD_ContextGraph.pathLabel(chain) + ' in ' + want.mapping);
		}

		void removeExtraPaths(
			Plan plan,
			WD_ContextGraph.AttrMap have,
			Map<String, List<WD_ContextGraph.Hyd>> wantPaths,
			Map<String, List<WD_ContextGraph.Hyd>> havePaths
		) {
			Set<String> keep = new Set<String>();
			for (String key : havePaths.keySet()) {
				if (wantPaths.containsKey(key)) {
					for (WD_ContextGraph.Hyd row : havePaths.get(key)) {
						keep.add(row.id);
					}
				}
			}
			for (List<WD_ContextGraph.Hyd> wantChain : wantPaths.values()) {
				String parentId = null;
				for (WD_ContextGraph.Hyd row : wantChain) {
					WD_ContextGraph.Hyd hit = existing(have.rows, row, parentId);
					if (hit == null) {
						break;
					}
					keep.add(hit.id);
					parentId = hit.id;
				}
			}
			Set<String> removing = new Set<String>();
			for (String key : havePaths.keySet()) {
				if (wantPaths.containsKey(key)) {
					continue;
				}
				List<WD_ContextGraph.Hyd> chain = havePaths.get(key);
				Boolean removed = false;
				for (Integer i = chain.size() - 1; i >= 0; i--) {
					WD_ContextGraph.Hyd row = chain[i];
					if (keep.contains(row.id) || row.inherited) {
						break;
					}
					if (removing.add(row.id)) {
						WD_ContextApply.Op op = new WD_ContextApply.Op(
							WD_ContextApply.ACTION_DELETE,
							'ContextAttrHydrationDetail',
							'hydration ' + row.objectName + '.' + row.queryAttribute
						);
						op.recordId = row.id;
						op.depth = i;
						plan.ops.add(op);
						removed = true;
					}
				}
				if (removed) {
					plan.actions.add('Remove target-only hydration ' + WD_ContextGraph.pathLabel(chain) + ' from ' + have.mapping);
				}
			}
		}

		void attach(Plan plan, WD_ContextApply.Op op, String field) {
			if (plan.attributeOp != null) {
				op.needs.put(field, plan.attributeOp);
			} else {
				op.fields.put(field, plan.targetId);
			}
		}

		Boolean fieldOnTarget(String objectApi, String field) {
			if (String.isBlank(objectApi) || String.isBlank(field)) {
				return false;
			}
			Set<String> names;
			try {
				names = targetPort.fieldNames(objectApi);
			} catch (Exception ex) {
				return false;
			}
			if (names.isEmpty()) {
				return true;
			}
			String lower = field.toLowerCase();
			return names.contains(lower) ||
				names.contains(lower + 'id') ||
				(lower.endsWith('__r') && names.contains(lower.removeEnd('__r') + '__c'));
		}

		String ownerLabel(String owner) {
			if (owner.startsWith('node:')) {
				return 'node ' + owner.removeStart('node:');
			}
			WD_ContextGraph.Attr one = tgt.attrs.get(owner);
			return one == null ? owner : one.node + ' / ' + one.title;
		}
	}

	static WD_ContextGraph.Hyd existing(List<WD_ContextGraph.Hyd> rows, WD_ContextGraph.Hyd want, String parentId) {
		for (WD_ContextGraph.Hyd row : rows) {
			Boolean sameParent = String.isBlank(parentId)
				? String.isBlank(row.parentId)
				: WD_RecordUtil.id15(row.parentId) == WD_RecordUtil.id15(parentId);
			if (
				sameParent &&
				WD_RecordUtil.normKey(row.objectName) == WD_RecordUtil.normKey(want.objectName) &&
				WD_RecordUtil.normKey(row.queryAttribute) == WD_RecordUtil.normKey(want.queryAttribute)
			) {
				return row;
			}
		}
		return null;
	}

	static List<String> labels(List<List<WD_ContextGraph.Hyd>> chains) {
		List<String> out = new List<String>();
		for (List<WD_ContextGraph.Hyd> chain : chains) {
			out.add(WD_ContextGraph.pathLabel(chain));
		}
		return out;
	}

	static Boolean blank(Object value) {
		return value == null || String.isBlank(String.valueOf(value));
	}
}
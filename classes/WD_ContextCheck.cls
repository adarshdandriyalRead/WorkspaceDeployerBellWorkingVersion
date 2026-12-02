/**
 * Checks that every context tag a source rule reads is hydrated on the target the way the source hydrates it.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-29
 * @group P2O Team
 * @description Read-only. Works on any context definition and mapping (OrderEntitiesMapping, AssetEntitiesMapping,
 * AssetRecoveryCtx_Inbound, …): the mappings to check are the ones the source hydrates the tag's attribute in.
 * Each rule's tags are checked only in the context definition that rule is compiled under on the source
 * (WD_RuleContext): the source may carry the same tag in more definitions than the rule reads.
 */
public with sharing class WD_ContextCheck {
	static final Pattern TAG = Pattern.compile('"contextTag"\\s*:\\s*"([^"]+)"');
	static final Map<String, String> RULE_LABELS = new Map<String, String>{
		'ExecuteOnConditionData' => 'Execution rule',
		'ResumeOnConditionData' => 'Resume On rule',
		'ConditionData' => 'Scenario rule'
	};
	static final Map<String, String> RULE_POINTERS = new Map<String, String>{
		'ExecuteOnConditionData' => 'ExecuteOnRuleId',
		'ResumeOnConditionData' => 'ResumeOnRuleId',
		'ConditionData' => 'ScenarioRuleId'
	};
	static final Integer CHUNK = 100;
	/** @description Callouts a remote snapshot can use (two batched reads, paging, holder, describe and rule library lookups). */
	static final Integer REMOTE_CALLOUTS = 9;

	/** @description Tags per source row and rule, and the compiled rule behind each. */
	class Uses {
		Map<String, Map<String, Set<String>>> byRecord = new Map<String, Map<String, Set<String>>>();
		Map<String, WD_RuleContext.Rule> rules = new Map<String, WD_RuleContext.Rule>();
		Set<String> tags = new Set<String>();
	}

	/** @description Notes keyed by source step or scenario Id, plus why the check did not run. */
	public class Result {
		public Map<String, String> notes = new Map<String, String>();
		public String skipped;
	}

	/**
	 * @description Checks the tags used by every source step and scenario rule against the target.
	 * @param sourcePort Source org
	 * @param targetPort Target org
	 * @param src Source graph
	 * @return Notes per source row Id; skipped is set when the check could not run
	 */
	public static Result run(WD_OrgPort sourcePort, WD_OrgPort targetPort, WD_GraphExtractor.Graph src) {
		Result res = new Result();
		Uses uses = new Uses();
		collectTags(src == null ? null : src.steps, new List<String>{ 'ExecuteOnConditionData', 'ResumeOnConditionData' }, uses);
		collectTags(src == null ? null : src.scenarios, new List<String>{ 'ConditionData' }, uses);
		if (uses.tags.isEmpty()) {
			return res;
		}
		Integer needed = (sourcePort instanceof WD_RemoteOrgPort ? REMOTE_CALLOUTS : 0) +
			(targetPort instanceof WD_RemoteOrgPort ? REMOTE_CALLOUTS : 0);
		if (Limits.getLimitCallouts() - Limits.getCallouts() < needed) {
			res.skipped = 'Context tag check skipped: not enough callouts left in this compare.';
			return res;
		}
		try {
			Snapshot source = new Snapshot(sourcePort).load(uses.tags, false);
			WD_ContextCheck check = new WD_ContextCheck(source, new Snapshot(targetPort).load(uses.tags, true), targetPort);
			check.ruleDefs = WD_RuleContext.resolve(sourcePort, uses.rules, source.defsByTag());
			res.notes = check.notesFor(uses.byRecord);
		} catch (Exception ex) {
			res.skipped = 'Context tag check skipped: ' + ex.getMessage();
			BellLogger.warn('WD_ContextCheck', res.skipped, null, ex);
		}
		return res;
	}

	/**
	 * @description Context tags named in one ConditionData JSON.
	 * @param raw ConditionData
	 * @return Tags in first-seen order
	 */
	@TestVisible
	static List<String> tagsIn(String raw) {
		List<String> out = new List<String>();
		if (String.isBlank(raw)) {
			return out;
		}
		Matcher m = TAG.matcher(raw);
		while (m.find()) {
			if (!out.contains(m.group(1))) {
				out.add(m.group(1));
			}
		}
		return out;
	}

	static void collectTags(List<Map<String, Object>> rows, List<String> fields, Uses uses) {
		if (rows == null) {
			return;
		}
		for (Map<String, Object> row : rows) {
			String recId = WD_RecordUtil.strVal(row, 'Id');
			for (String field : fields) {
				List<String> found = tagsIn(WD_RecordUtil.strVal(row, field));
				if (found.isEmpty() || String.isBlank(recId)) {
					continue;
				}
				if (!uses.byRecord.containsKey(recId)) {
					uses.byRecord.put(recId, new Map<String, Set<String>>());
				}
				String rule = RULE_LABELS.get(field);
				uses.byRecord.get(recId).put(rule, new Set<String>(found));
				uses.rules.put(ruleKey(recId, rule), new WD_RuleContext.Rule(WD_RecordUtil.strVal(row, RULE_POINTERS.get(field)), new Set<String>(found)));
				uses.tags.addAll(found);
			}
		}
	}

	static String ruleKey(String recId, String rule) {
		return recId + '|' + rule;
	}

	final Snapshot src;
	final Snapshot tgt;
	final WD_OrgPort targetPort;
	final Map<String, List<Gap>> gapsByKey = new Map<String, List<Gap>>();
	final Map<String, Set<String>> fieldsByObject = new Map<String, Set<String>>();
	/** @description Context definition per rule key; a rule left out is checked against every source definition. */
	Map<String, String> ruleDefs = new Map<String, String>();

	WD_ContextCheck(Snapshot src, Snapshot tgt, WD_OrgPort targetPort) {
		this.src = src;
		this.tgt = tgt;
		this.targetPort = targetPort;
	}

	Map<String, String> notesFor(Map<String, Map<String, Set<String>>> uses) {
		for (String recId : uses.keySet()) {
			for (String rule : uses.get(recId).keySet()) {
				gapsOf(recId, rule, uses.get(recId).get(rule));
			}
		}
		fillHolders();
		Map<String, String> notes = new Map<String, String>();
		for (String recId : uses.keySet()) {
			List<String> parts = new List<String>();
			for (String rule : uses.get(recId).keySet()) {
				List<String> lines = new List<String>();
				for (Gap g : gapsOf(recId, rule, uses.get(recId).get(rule))) {
					lines.add(g.render());
				}
				if (!lines.isEmpty()) {
					parts.add(rule + ': ' + String.join(lines, '; '));
				}
			}
			if (!parts.isEmpty()) {
				notes.put(
					recId,
					(String.join(parts, ' | ') +
					'. Deploy does not change context mappings: fix the mapping on the target, then Compare again.').left(4000)
				);
			}
		}
		return notes;
	}

	/**
	 * @description Gaps for one tag in the rule's context definition.
	 * @param tag Context tag
	 * @param def Definition the rule is compiled under, or null to accept any definition the source holds it in
	 * @return Gaps, empty when the target holds and hydrates the tag there
	 */
	List<Gap> gapsFor(String tag, String def) {
		List<Gap> out = new List<Gap>();
		List<Attr> anywhere = tgt.byTag.get(tag);
		if (anywhere == null) {
			if (!tgt.nodeTags.contains(tag)) {
				out.add(new Gap(tag, null, null).because('is not a context tag on the target'));
			}
			return out;
		}
		List<Attr> onTarget = inScope(anywhere, def);
		List<Attr> onSource = src.byTag.get(tag);
		if (onSource == null) {
			return targetOnlyGaps(tag, onTarget, def);
		}
		List<Gap> best = bestShared(tag, inScope(onSource, def), onTarget);
		if (best != null) {
			return best;
		}
		if (servesRules(onTarget)) {
			return out;
		}
		String missingDef = def == null ? firstDefinition(onSource) : def;
		if (missingDef == null) {
			return out;
		}
		if (sameDefinition(onTarget, missingDef) != null) {
			out.add(new Gap(tag, missingDef, tgt.defaultMapping.get(missingDef)).because('is not hydrated on the target'));
		} else {
			out.add(new Gap(tag, missingDef, null).because('is not in context definition ' + missingDef + ' on the target'));
		}
		return out;
	}

	/**
	 * @description Gaps of one rule, each tag checked once per definition.
	 * @param recId Source step or scenario Id
	 * @param rule Rule label
	 * @param tags Tags the rule reads
	 * @return Gaps in tag order
	 */
	List<Gap> gapsOf(String recId, String rule, Set<String> tags) {
		String def = ruleDefs.get(ruleKey(recId, rule));
		List<Gap> out = new List<Gap>();
		for (String tag : tags) {
			String key = tag + '|' + WD_RecordUtil.normKey(def);
			if (!gapsByKey.containsKey(key)) {
				gapsByKey.put(key, gapsFor(tag, def));
			}
			out.addAll(gapsByKey.get(key));
		}
		return out;
	}

	/**
	 * @description Fewest gaps over the definitions both orgs hold the tag in; empty as soon as one definition is clean.
	 * @param tag Context tag
	 * @param onSource Source attributes for the tag in the rule's definition
	 * @param onTarget Target attributes for the tag in the rule's definition
	 * @return Gaps of the best shared definition, or null when no definition is shared
	 */
	List<Gap> bestShared(String tag, List<Attr> onSource, List<Attr> onTarget) {
		List<Gap> best;
		for (Attr s : onSource) {
			Attr t = s.isTransient ? null : sameDefinition(onTarget, s.def);
			if (t == null) {
				continue;
			}
			List<Gap> gaps = gapsBetween(tag, s, t);
			if (best == null || gaps.size() < best.size()) {
				best = gaps;
			}
			if (best.isEmpty()) {
				break;
			}
		}
		return best;
	}

	/**
	 * @description Gaps for one source attribute against the target attribute in the same definition.
	 * @param tag Context tag
	 * @param s Source attribute
	 * @param t Target attribute
	 * @return Gaps, empty when the target hydrates the tag where the source does
	 */
	List<Gap> gapsBetween(String tag, Attr s, Attr t) {
		List<Gap> out = new List<Gap>();
		if (t.isTransient) {
			return out;
		}
		if (s.hydratedMappings().isEmpty()) {
			if (!t.hydratesAnywhere()) {
				out.add(new Gap(tag, t.def, tgt.defaultMapping.get(t.def)).because('is not hydrated on the source or the target'));
			}
			return out;
		}
		for (String mapping : s.hydratedMappings()) {
			if (t.hydratesIn(mapping)) {
				continue;
			}
			Gap g = new Gap(tag, t.def, mapping);
			g.sourcePath = s.pathIn(mapping);
			g.leaf = s.leafIn(mapping);
			out.add(g.because(t.mappedIn(mapping) ? 'is mapped but has no hydration rows' : 'has no mapping'));
		}
		return out;
	}

	List<Gap> targetOnlyGaps(String tag, List<Attr> onTarget, String def) {
		List<Gap> out = new List<Gap>();
		if (onTarget.isEmpty()) {
			out.add(new Gap(tag, def, null).because('is not in context definition ' + def + ' on the target'));
			return out;
		}
		if (servesRules(onTarget)) {
			return out;
		}
		for (Attr t : onTarget) {
			out.add(new Gap(tag, t.def, tgt.defaultMapping.get(t.def)).because('is not hydrated on the target'));
		}
		return out;
	}

	/**
	 * @description Attributes in the rule's definition; every attribute when the definition is unknown.
	 * @param rows Attributes for one tag
	 * @param def Rule's context definition, or null
	 * @return Attributes in scope
	 */
	static List<Attr> inScope(List<Attr> rows, String def) {
		if (def == null) {
			return rows;
		}
		List<Attr> out = new List<Attr>();
		for (Attr a : rows) {
			if (a.def == def) {
				out.add(a);
			}
		}
		return out;
	}

	static Boolean servesRules(List<Attr> rows) {
		for (Attr a : rows) {
			if (a.isTransient || a.hydratesAnywhere()) {
				return true;
			}
		}
		return false;
	}

	static String firstDefinition(List<Attr> rows) {
		for (Attr a : rows) {
			if (!a.isTransient) {
				return a.def;
			}
		}
		return null;
	}

	static Attr sameDefinition(List<Attr> rows, String def) {
		for (Attr a : rows) {
			if (a.def == def) {
				return a;
			}
		}
		return null;
	}

	/** @description Names the target attribute that already holds a missing path, and a missing field. */
	void fillHolders() {
		Set<String> leafFields = new Set<String>();
		List<Gap> open = new List<Gap>();
		for (List<Gap> gaps : gapsByKey.values()) {
			for (Gap g : gaps) {
				if (g.leaf != null) {
					leafFields.add(g.leaf.field);
					open.add(g);
				}
			}
		}
		if (open.isEmpty()) {
			return;
		}
		List<String> soqls = new List<String>();
		for (List<String> part : chunks(new List<String>(leafFields))) {
			soqls.add(
				'SELECT ObjectName, QueryAttribute, ContextAttributeMapping.ContextAttribute.Title, ' +
				'ContextAttributeMapping.ContextNodeMapping.ContextMapping.Title FROM ContextAttrHydrationDetail ' +
				'WHERE QueryAttribute IN ' + inList(part)
			);
		}
		Map<String, String> holderByKey = new Map<String, String>();
		for (List<Map<String, Object>> rows : WD_RecordUtil.queryAll(tgt.port, soqls)) {
			for (Map<String, Object> row : rows) {
				holderByKey.put(
					holderKey(
						WD_RecordUtil.strVal(row, 'ContextAttributeMapping.ContextNodeMapping.ContextMapping.Title'),
						WD_RecordUtil.strVal(row, 'ObjectName'),
						WD_RecordUtil.strVal(row, 'QueryAttribute')
					),
					WD_RecordUtil.strVal(row, 'ContextAttributeMapping.ContextAttribute.Title')
				);
			}
		}
		List<Gap> unheld = new List<Gap>();
		Set<String> objects = new Set<String>();
		for (Gap g : open) {
			String holder = holderByKey.get(holderKey(g.mapping, g.leaf.obj, g.leaf.field));
			if (String.isNotBlank(holder) && holder != g.tag) {
				g.holder = holder;
			} else {
				unheld.add(g);
				objects.add(g.leaf.obj);
			}
		}
		prefetch(new List<String>(objects));
		for (Gap g : unheld) {
			g.fieldMissing = !fieldExists(g.leaf.obj, g.leaf.field);
		}
	}

	void prefetch(List<String> objects) {
		try {
			WD_RecordUtil.prefetchDescribes(targetPort, objects);
		} catch (Exception ex) {
			BellLogger.warn('WD_ContextCheck', 'Describe prefetch skipped: ' + ex.getMessage(), null, ex);
		}
	}

	Boolean fieldExists(String objectApi, String field) {
		if (String.isBlank(objectApi) || String.isBlank(field)) {
			return true;
		}
		if (!fieldsByObject.containsKey(objectApi)) {
			Set<String> names = new Set<String>();
			try {
				for (String name : targetPort.fieldNames(objectApi)) {
					names.add(name.toLowerCase());
				}
			} catch (Exception ex) {
				names = null;
			}
			fieldsByObject.put(objectApi, names);
		}
		Set<String> names = fieldsByObject.get(objectApi);
		return names == null || names.isEmpty() || names.contains(field.toLowerCase());
	}

	static String holderKey(String mapping, String obj, String field) {
		return WD_RecordUtil.normKey(mapping) + '|' + WD_RecordUtil.normKey(obj) + '|' + WD_RecordUtil.normKey(field);
	}

	static List<List<String>> chunks(List<String> values) {
		List<List<String>> out = new List<List<String>>();
		List<String> current = new List<String>();
		for (String v : values) {
			current.add(v);
			if (current.size() == CHUNK) {
				out.add(current);
				current = new List<String>();
			}
		}
		if (!current.isEmpty()) {
			out.add(current);
		}
		return out;
	}

	static String inList(List<String> values) {
		List<String> quoted = new List<String>();
		for (String v : values) {
			quoted.add(WD_RecordUtil.soqlQuote(v));
		}
		return '(' + String.join(quoted, ',') + ')';
	}

	class Gap {
		String tag;
		String def;
		String mapping;
		String reason;
		String sourcePath;
		Leaf leaf;
		String holder;
		Boolean fieldMissing = false;

		Gap(String tag, String def, String mapping) {
			this.tag = tag;
			this.def = def;
			this.mapping = mapping;
		}

		Gap because(String text) {
			reason = text;
			return this;
		}

		String render() {
			String line = tag + ' ' + reason;
			if (String.isNotBlank(mapping)) {
				line += ' in ' + mapping + (String.isBlank(def) ? '' : ' (' + def + ')');
			} else if (String.isNotBlank(def) && !reason.contains(def)) {
				line += ' (' + def + ')';
			}
			if (String.isNotBlank(sourcePath)) {
				line += '; source hydrates it from ' + sourcePath;
			}
			if (String.isNotBlank(holder)) {
				line += '; target attribute ' + holder + ' already hydrates that path, and a mapping allows one attribute per path';
			}
			if (fieldMissing) {
				line += '; ' + leaf.obj + '.' + leaf.field + ' does not exist on the target';
			}
			return line;
		}
	}

	class Leaf {
		String obj;
		String field;
		Leaf(String obj, String field) {
			this.obj = obj;
			this.field = field;
		}
	}

	class Attr {
		String id;
		String def;
		Boolean isTransient = false;
		/** @description Mapping Title → hydration paths (root > leaf). An empty list means mapped with no rows. */
		Map<String, List<String>> paths = new Map<String, List<String>>();
		Map<String, Leaf> leaves = new Map<String, Leaf>();

		Boolean mappedIn(String mapping) {
			return paths.containsKey(mapping);
		}
		Boolean hydratesIn(String mapping) {
			return paths.containsKey(mapping) && !paths.get(mapping).isEmpty();
		}
		Boolean hydratesAnywhere() {
			return !hydratedMappings().isEmpty();
		}
		List<String> hydratedMappings() {
			List<String> out = new List<String>();
			for (String mapping : paths.keySet()) {
				if (!paths.get(mapping).isEmpty()) {
					out.add(mapping);
				}
			}
			out.sort();
			return out;
		}
		String pathIn(String mapping) {
			return paths.containsKey(mapping) ? String.join(paths.get(mapping), ', ') : '';
		}
		Leaf leafIn(String mapping) {
			return leaves.get(mapping);
		}
	}

	class Snapshot {
		WD_OrgPort port;
		Map<String, List<Attr>> byTag = new Map<String, List<Attr>>();
		Set<String> nodeTags = new Set<String>();
		Map<String, String> defaultMapping = new Map<String, String>();

		Snapshot(WD_OrgPort port) {
			this.port = port;
		}

		/**
		 * @description Normalised context definitions holding each tag on this org.
		 * @return Tag to definitions
		 */
		Map<String, Set<String>> defsByTag() {
			Map<String, Set<String>> out = new Map<String, Set<String>>();
			for (String tag : byTag.keySet()) {
				Set<String> defs = new Set<String>();
				for (Attr a : byTag.get(tag)) {
					defs.add(WD_RecordUtil.normKey(a.def));
				}
				out.put(tag, defs);
			}
			return out;
		}

		/**
		 * @description Two round trips on a remote org: tags (plus node tags and default mappings for the target),
		 * then mappings with their hydration rows.
		 * @param tags Tags to read
		 * @param isTarget True to also read node tags and default mappings (only the target's are reported)
		 * @return This snapshot
		 */
		Snapshot load(Set<String> tags, Boolean isTarget) {
			List<List<String>> parts = chunks(new List<String>(tags));
			List<String> soqls = new List<String>();
			for (List<String> part : parts) {
				soqls.add(
					'SELECT Title, ContextAttributeId, ContextAttribute.IsTransient, ' +
					'ContextAttribute.ContextNode.ContextDefinitionVersion.ContextDefinition.DeveloperName ' +
					'FROM ContextTag WHERE ContextAttribute.ContextNode.ContextDefinitionVersion.IsActive = true ' +
					'AND Title IN ' + inList(part)
				);
			}
			if (isTarget) {
				for (List<String> part : parts) {
					soqls.add(
						'SELECT Title FROM ContextTag WHERE ContextNode.ContextDefinitionVersion.IsActive = true AND Title IN ' +
						inList(part)
					);
				}
				soqls.add(
					'SELECT Title, ContextDefinitionVersion.ContextDefinition.DeveloperName FROM ContextMapping ' +
					'WHERE IsDefault = true AND ContextDefinitionVersion.IsActive = true'
				);
			}
			List<List<Map<String, Object>>> results = WD_RecordUtil.queryAll(port, soqls);
			Map<String, Attr> attrs = new Map<String, Attr>();
			for (Integer i = 0; i < parts.size(); i++) {
				addTags(attrs, results[i]);
			}
			if (isTarget) {
				for (Integer i = parts.size(); i < parts.size() * 2; i++) {
					for (Map<String, Object> row : results[i]) {
						nodeTags.add(WD_RecordUtil.strVal(row, 'Title'));
					}
				}
				for (Map<String, Object> row : results[results.size() - 1]) {
					defaultMapping.put(
						WD_RecordUtil.strVal(row, 'ContextDefinitionVersion.ContextDefinition.DeveloperName'),
						WD_RecordUtil.strVal(row, 'Title')
					);
				}
			}
			loadMappings(attrs);
			return this;
		}

		void addTags(Map<String, Attr> attrs, List<Map<String, Object>> rows) {
			for (Map<String, Object> row : rows) {
				String tag = WD_RecordUtil.strVal(row, 'Title');
				String attrId = WD_RecordUtil.strVal(row, 'ContextAttributeId');
				Attr a = attrs.containsKey(attrId) ? attrs.get(attrId) : new Attr();
				a.id = attrId;
				a.def = WD_RecordUtil.strVal(row, 'ContextAttribute.ContextNode.ContextDefinitionVersion.ContextDefinition.DeveloperName');
				a.isTransient = String.valueOf(row.get('ContextAttribute.IsTransient')) == 'true';
				attrs.put(attrId, a);
				if (!byTag.containsKey(tag)) {
					byTag.put(tag, new List<Attr>());
				}
				byTag.get(tag).add(a);
			}
		}

		void loadMappings(Map<String, Attr> attrs) {
			List<List<String>> parts = chunks(new List<String>(attrs.keySet()));
			List<String> soqls = new List<String>();
			for (List<String> part : parts) {
				soqls.add(
					'SELECT Id, ContextAttributeId, ContextNodeMapping.ContextMapping.Title ' +
					'FROM ContextAttributeMapping WHERE ContextAttributeId IN ' + inList(part)
				);
				soqls.add(
					'SELECT Id, ContextAttributeMappingId, ObjectName, QueryAttribute, ParentHydrationDetailId ' +
					'FROM ContextAttrHydrationDetail WHERE ContextAttributeMapping.ContextAttributeId IN ' + inList(part)
				);
			}
			List<List<Map<String, Object>>> results = WD_RecordUtil.queryAll(port, soqls);
			Map<String, Attr> byMapping = new Map<String, Attr>();
			Map<String, String> mappingTitle = new Map<String, String>();
			Map<String, List<Map<String, Object>>> rowsByMap = new Map<String, List<Map<String, Object>>>();
			for (Integer i = 0; i < parts.size(); i++) {
				for (Map<String, Object> row : results[i * 2]) {
					Attr a = attrs.get(WD_RecordUtil.strVal(row, 'ContextAttributeId'));
					String title = WD_RecordUtil.strVal(row, 'ContextNodeMapping.ContextMapping.Title');
					if (a == null || String.isBlank(title)) {
						continue;
					}
					if (!a.paths.containsKey(title)) {
						a.paths.put(title, new List<String>());
					}
					String mapId = WD_RecordUtil.strVal(row, 'Id');
					byMapping.put(mapId, a);
					mappingTitle.put(mapId, title);
				}
				for (Map<String, Object> row : results[i * 2 + 1]) {
					String mapId = WD_RecordUtil.strVal(row, 'ContextAttributeMappingId');
					if (!rowsByMap.containsKey(mapId)) {
						rowsByMap.put(mapId, new List<Map<String, Object>>());
					}
					rowsByMap.get(mapId).add(row);
				}
			}
			for (String mapId : rowsByMap.keySet()) {
				Attr a = byMapping.get(mapId);
				if (a != null) {
					addPaths(a, mappingTitle.get(mapId), rowsByMap.get(mapId));
				}
			}
		}

		void addPaths(Attr a, String title, List<Map<String, Object>> rows) {
			Map<String, Map<String, Object>> byId = new Map<String, Map<String, Object>>();
			Set<String> parents = new Set<String>();
			for (Map<String, Object> row : rows) {
				byId.put(WD_RecordUtil.strVal(row, 'Id'), row);
				String parent = WD_RecordUtil.strVal(row, 'ParentHydrationDetailId');
				if (String.isNotBlank(parent)) {
					parents.add(parent);
				}
			}
			for (Map<String, Object> row : rows) {
				if (parents.contains(WD_RecordUtil.strVal(row, 'Id'))) {
					continue;
				}
				List<String> upward = new List<String>();
				Map<String, Object> cur = row;
				while (cur != null && upward.size() < 10) {
					upward.add(WD_RecordUtil.strVal(cur, 'ObjectName') + '.' + WD_RecordUtil.strVal(cur, 'QueryAttribute'));
					cur = byId.get(WD_RecordUtil.strVal(cur, 'ParentHydrationDetailId'));
				}
				List<String> chain = new List<String>();
				for (Integer i = upward.size() - 1; i >= 0; i--) {
					chain.add(upward[i]);
				}
				a.paths.get(title).add(String.join(chain, ' > '));
				if (!a.leaves.containsKey(title)) {
					a.leaves.put(
						title,
						new Leaf(WD_RecordUtil.strVal(row, 'ObjectName'), WD_RecordUtil.strVal(row, 'QueryAttribute'))
					);
				}
			}
		}
	}
}
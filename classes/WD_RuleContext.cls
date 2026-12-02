/**
 * Finds the context definition each compiled DRO rule is saved under.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-27
 * @group P2O Team
 * @description Read-only. An org that exposes RulesetVersion (the host with BRE) names the rule's own library
 * version. Other orgs expose no Ruleset to library link, so the version is inferred the way rule recompile places a
 * Ruleset: the newest active DRO library version created before the Ruleset whose definition holds every tag of the
 * rule. A library that holds no rules (an empty DRO_RuleLibrary) never wins, because the rules' tags or dates rule it out.
 */
public with sharing class WD_RuleContext {
	static final Integer CHUNK = 100;
	static final List<String> VERSION_CONTEXT_FIELDS = new List<String>{
		'RuleLibraryVersionSnapshot.RuleLibraryVersion.ContextDefinitionName',
		'RuleLibraryVersionSnapshot.ContextDefinitionName',
		'RuleLibraryVersionSnapshot.RuleLibraryVersion.RuleLibrary.ContextDefinitionName'
	};

	/** @description One compiled rule: its Ruleset and the tags its conditions read. */
	public class Rule {
		public String rulesetId;
		public Set<String> tags;

		/**
		 * @description Rule pointer and tags.
		 * @param rulesetId Ruleset Id (blank when the row has no compiled rule)
		 * @param tags Context tags the rule reads
		 */
		public Rule(String rulesetId, Set<String> tags) {
			this.rulesetId = rulesetId;
			this.tags = tags == null ? new Set<String>() : tags;
		}
	}

	class LibraryVersion {
		String def;
		Datetime created;
	}

	final WD_OrgPort port;
	final Map<String, Set<String>> defsByTag;
	final Map<String, Datetime> rulesetCreated = new Map<String, Datetime>();
	final List<LibraryVersion> versions = new List<LibraryVersion>();

	WD_RuleContext(WD_OrgPort port, Map<String, Set<String>> defsByTag) {
		this.port = port;
		this.defsByTag = defsByTag == null ? new Map<String, Set<String>>() : defsByTag;
	}

	/**
	 * @description Context definition per rule on the org the rules are compiled on.
	 * @param port Org that holds the compiled rules
	 * @param rules Rule key to rule
	 * @param defsByTag Normalised context definitions holding each tag on that org
	 * @return Rule key to context definition DeveloperName; a rule no definition fits is left out
	 */
	public static Map<String, String> resolve(WD_OrgPort port, Map<String, Rule> rules, Map<String, Set<String>> defsByTag) {
		if (port == null || rules == null || rules.isEmpty()) {
			return new Map<String, String>();
		}
		return new WD_RuleContext(port, defsByTag).resolveAll(rules);
	}

	Map<String, String> resolveAll(Map<String, Rule> rules) {
		Set<String> rulesetIds = new Set<String>();
		for (Rule r : rules.values()) {
			if (String.isNotBlank(r.rulesetId)) {
				rulesetIds.add(r.rulesetId);
			}
		}
		Map<String, String> exact = exactContexts(port, rulesetIds);
		Set<String> open = new Set<String>(rulesetIds);
		open.removeAll(exact.keySet());
		loadInference(open);
		Map<String, String> out = new Map<String, String>();
		for (String key : rules.keySet()) {
			Rule r = rules.get(key);
			String def = exact.containsKey(r.rulesetId) ? exact.get(r.rulesetId) : infer(r);
			if (String.isNotBlank(def)) {
				out.put(key, def);
			}
		}
		return out;
	}

	/**
	 * @description Library version context per Ruleset, read from the rule version where the org exposes it.
	 * @param port Org that holds the compiled rules
	 * @param rulesetIds Ruleset Ids
	 * @return Ruleset Id to context definition; empty when the org exposes no RulesetVersion
	 */
	@TestVisible
	static Map<String, String> exactContexts(WD_OrgPort port, Set<String> rulesetIds) {
		if (rulesetIds.isEmpty() || !port.isHost() || !WD_BreCompiler.hostHasBre()) {
			return new Map<String, String>();
		}
		try {
			VersionIndex index = new VersionIndex();
			index.load(port, rulesetIds);
			return index.contexts(port);
		} catch (Exception ex) {
			BellLogger.warn('WD_RuleContext', 'Rule versions not read, inferring the library: ' + ex.getMessage(), null, ex);
			return new Map<String, String>();
		}
	}

	/** @description Ruleset versions of the rules, and the context of each one's rule version (active first). */
	class VersionIndex {
		Map<String, String> rulesetByVersion = new Map<String, String>();
		Set<String> activeVersions = new Set<String>();
		Set<String> fromActive = new Set<String>();
		Map<String, String> out = new Map<String, String>();

		void load(WD_OrgPort port, Set<String> rulesetIds) {
			for (List<String> part : chunks(new List<String>(rulesetIds))) {
				for (Map<String, Object> row : port.query(
					'SELECT Id, RulesetId, Status FROM RulesetVersion WHERE RulesetId IN ' + inList(part)
				)) {
					String versionId = WD_RecordUtil.strVal(row, 'Id');
					rulesetByVersion.put(versionId, WD_RecordUtil.strVal(row, 'RulesetId'));
					if (WD_RecordUtil.strVal(row, 'Status') == 'Active') {
						activeVersions.add(versionId);
					}
				}
			}
		}

		Map<String, String> contexts(WD_OrgPort port) {
			for (List<String> part : chunks(new List<String>(rulesetByVersion.keySet()))) {
				for (Map<String, Object> row : port.query(
					'SELECT RulesetVersionId, ' + String.join(VERSION_CONTEXT_FIELDS, ', ') +
					' FROM RuleVersion WHERE RulesetVersionId IN ' + inList(part)
				)) {
					take(row);
				}
			}
			return out;
		}

		void take(Map<String, Object> row) {
			String versionId = WD_RecordUtil.strVal(row, 'RulesetVersionId');
			String rulesetId = rulesetByVersion.get(versionId);
			String def = versionContext(row);
			if (String.isBlank(def) || rulesetId == null || fromActive.contains(rulesetId)) {
				return;
			}
			if (activeVersions.contains(versionId)) {
				fromActive.add(rulesetId);
				out.put(rulesetId, def);
			} else if (!out.containsKey(rulesetId)) {
				out.put(rulesetId, def);
			}
		}
	}

	static String versionContext(Map<String, Object> row) {
		for (String field : VERSION_CONTEXT_FIELDS) {
			String def = WD_RecordUtil.strVal(row, field);
			if (String.isNotBlank(def)) {
				return def;
			}
		}
		return null;
	}

	void loadInference(Set<String> rulesetIds) {
		List<String> soqls = new List<String>{
			'SELECT ContextDefinitionName, CreatedDate FROM RuleLibraryVersion ' +
			'WHERE Status = \'Active\' AND RuleLibrary.UsageType = \'Dfo\' ORDER BY CreatedDate DESC'
		};
		for (List<String> part : chunks(new List<String>(rulesetIds))) {
			soqls.add('SELECT Id, CreatedDate FROM Ruleset WHERE Id IN ' + inList(part));
		}
		try {
			List<List<Map<String, Object>>> results = WD_RecordUtil.queryAll(port, soqls);
			for (Map<String, Object> row : results[0]) {
				LibraryVersion v = new LibraryVersion();
				v.def = WD_RecordUtil.strVal(row, 'ContextDefinitionName');
				v.created = toDatetime(row.get('CreatedDate'));
				if (String.isNotBlank(v.def)) {
					versions.add(v);
				}
			}
			for (Integer i = 1; i < results.size(); i++) {
				for (Map<String, Object> row : results[i]) {
					rulesetCreated.put(WD_RecordUtil.strVal(row, 'Id'), toDatetime(row.get('CreatedDate')));
				}
			}
		} catch (Exception ex) {
			versions.clear();
			rulesetCreated.clear();
			BellLogger.warn('WD_RuleContext', 'Rule library versions not read: ' + ex.getMessage(), null, ex);
		}
	}

	/**
	 * @description Newest active library version created before the Ruleset that holds every tag of the rule;
	 * the newest one holding every tag when none is older than the Ruleset.
	 * @param r Rule
	 * @return Context definition, or null when no active version holds the rule's tags
	 */
	String infer(Rule r) {
		Datetime created = String.isBlank(r.rulesetId) ? null : rulesetCreated.get(r.rulesetId);
		String newest;
		for (LibraryVersion v : versions) {
			if (!holdsAll(v.def, r.tags)) {
				continue;
			}
			if (created == null || v.created == null || v.created <= created) {
				return v.def;
			}
			newest = newest == null ? v.def : newest;
		}
		return newest;
	}

	Boolean holdsAll(String def, Set<String> tags) {
		String key = WD_RecordUtil.normKey(def);
		for (String tag : tags) {
			Set<String> defs = defsByTag.get(tag);
			if (defs != null && !defs.contains(key)) {
				return false;
			}
		}
		return true;
	}

	@TestVisible
	static Datetime toDatetime(Object raw) {
		if (raw instanceof Datetime) {
			return (Datetime) raw;
		}
		if (raw == null || String.isBlank(String.valueOf(raw))) {
			return null;
		}
		try {
			return Datetime.valueOfGmt(String.valueOf(raw).replace('T', ' ').left(19));
		} catch (Exception ex) {
			return null;
		}
	}

	static List<List<String>> chunks(List<String> values) {
		List<List<String>> out = new List<List<String>>();
		for (Integer start = 0; start < values.size(); start += CHUNK) {
			List<String> part = new List<String>();
			for (Integer i = start; i < Math.min(start + CHUNK, values.size()); i++) {
				part.add(values[i]);
			}
			out.add(part);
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
}
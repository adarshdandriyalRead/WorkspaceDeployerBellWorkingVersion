/**
 * Reads product decomposition rules and their enrichment rules from one org for the Decomposition Rule Deployer.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-05
 * @group P2O Team
 * @description Lookups are read as codes (ProductCode, classification Code, attribute Code, transform group) so
 * rules can be matched and remapped across orgs. The *Identifier fields only mirror the lookup Ids and are not read.
 */
public with sharing class WD_DecompGraph {
	/** @description Decomposition rule object. */
	public static final String RULE_OBJECT = 'ProductFulfillmentDecompRule';
	/** @description Enrichment rule object. */
	public static final String CHILD_OBJECT = 'ProductDecompEnrichmentRule';

	static final String RULE_SOQL =
		'SELECT Id, Name, Priority, Global_Key__c, SourceProductId, SourceProduct.ProductCode, ' +
		'SourceProductClassificationId, SourceProductClassification.Code, DestinationProductId, ' +
		'DestinationProduct.ProductCode, ExecuteOnRuleId, ExecuteOnRule.Name, ConditionData FROM ' +
		RULE_OBJECT +
		' ORDER BY Name';
	static final String CHILD_SOQL =
		'SELECT Id, Global_Key__c, DecompositionRuleId, SourceType, SourceApiName, SourceContextTag, ' +
		'SourceAttributeDefinitionId, SourceAttributeDefinition.Code, DestinationType, DestinationApiName, ' +
		'DestinationContextTag, DestinationAttributeDefinitionId, DestinationAttributeDefinition.Code, ' +
		'CalculationMethod, CalculationDefinitionId, RuleEnforcement, ListMappingGroupId, ListMappingGroup.Name, ' +
		'ListMappingGroup.Global_Key__c FROM ' +
		CHILD_OBJECT +
		' ORDER BY Name';
	// Lightning session hand-off before the first condition editor read.
	static final Integer SESSION_CALLOUTS = 8;
	static final Map<String, String> CODE_FIELDS = new Map<String, String>{
		'SourceProductId' => 'SourceProduct.ProductCode',
		'SourceProductClassificationId' => 'SourceProductClassification.Code',
		'DestinationProductId' => 'DestinationProduct.ProductCode'
	};

	/**
	 * @description One decomposition rule.
	 */
	public class Rule {
		/** @description Record Id. */
		public String id;
		/** @description Rule name. */
		public String name;
		/** @description Global_Key__c, trimmed. */
		public String globalKey;
		/** @description Priority as text; blank when empty. */
		public String priority;
		/** @description Source product code, or Class plus the classification code. */
		public String sourceRef;
		/** @description Destination product code. */
		public String destRef;
		/** @description ConditionData. */
		public String condition;
		/** @description Compiled condition ruleset name, blank when none. */
		public String ruleSet;
		/** @description True when the compiled condition read from the org differs from ConditionData. */
		public Boolean staleRule = false;
		/** @description Source product code (blank when the source is a classification). */
		public String sourceProductCode;
		/** @description Source classification code. */
		public String sourceClassCode;
		/** @description Lookups whose record has no code, so they cannot be matched on another org. */
		public List<String> uncoded = new List<String>();
		/** @description Enrichment rules of this rule. */
		public List<Child> children = new List<Child>();

		/**
		 * @description Name, source, destination and priority: the match used when Global Keys do not meet.
		 * @return Identity key
		 */
		public String identity() {
			return WD_RecordUtil.normKey(name) + '|' + WD_RecordUtil.normKey(sourceRef) + '|' +
				WD_RecordUtil.normKey(destRef) + '|' + WD_RecordUtil.normKey(priority);
		}

		/**
		 * @description Source to destination.
		 * @return Label
		 */
		public String label() {
			return sourceRef + ' → ' + destRef;
		}

		/**
		 * @description True when the rule has a compiled condition.
		 * @return Compiled flag
		 */
		public Boolean compiled() {
			return String.isNotBlank(ruleSet);
		}
	}

	/**
	 * @description One enrichment rule.
	 */
	public class Child {
		/** @description Record Id. */
		public String id;
		/** @description Global_Key__c, trimmed. */
		public String globalKey;
		/** @description What is read: attribute code, context tag or API name. */
		public String sourceRef;
		/** @description What is written: attribute code, context tag or API name. */
		public String destRef;
		/** @description Flattened record. */
		public Map<String, Object> row;

		/**
		 * @description Source and destination: the match used when Global Keys do not meet.
		 * @return Identity key
		 */
		public String identity() {
			return WD_RecordUtil.normKey(label());
		}

		/**
		 * @description Readable source to destination.
		 * @return Label
		 */
		public String label() {
			return WD_RecordUtil.strVal(row, 'SourceType') + ' ' + sourceRef + ' → ' +
				WD_RecordUtil.strVal(row, 'DestinationType') + ' ' + destRef;
		}

		/**
		 * @description Value transform group, as Global Key or name.
		 * @return Group label, blank when none
		 */
		public String groupRef() {
			return WD_RecordUtil.strVal(row, 'ListMappingGroup.Name');
		}
	}

	/**
	 * @description Every rule of one org.
	 */
	public class Snapshot {
		/** @description Rules sorted by name. */
		public List<Rule> rules = new List<Rule>();
		/** @description Rules by Global Key. */
		public Map<String, Rule> byGlobalKey = new Map<String, Rule>();
		/** @description Rules by identity. */
		public Map<String, List<Rule>> byIdentity = new Map<String, List<Rule>>();

		/**
		 * @description The rule on this org that is the same rule as other: Global Key first, then a single
		 * rule with the same name, source, destination and priority.
		 * @param other Rule from the other org
		 * @return Matching rule, or null
		 */
		public Rule match(Rule other) {
			if (String.isNotBlank(other.globalKey) && byGlobalKey.containsKey(other.globalKey)) {
				return byGlobalKey.get(other.globalKey);
			}
			List<Rule> same = byIdentity.get(other.identity());
			return same != null && same.size() == 1 ? same[0] : null;
		}

		/**
		 * @description Rules on this org with the same name, source, destination and priority as other.
		 * @param other Rule from the other org
		 * @return Count
		 */
		public Integer sameIdentity(Rule other) {
			List<Rule> same = byIdentity.get(other.identity());
			return same == null ? 0 : same.size();
		}
	}

	/**
	 * @description Reads every decomposition rule and enrichment rule of one org.
	 * @param port Org port
	 * @return Snapshot
	 */
	public static Snapshot load(WD_OrgPort port) {
		List<List<Map<String, Object>>> rows = WD_RecordUtil.queryAll(port, new List<String>{ RULE_SOQL, CHILD_SOQL });
		Snapshot snap = new Snapshot();
		Map<String, Rule> byId = new Map<String, Rule>();
		for (Map<String, Object> row : rows[0]) {
			Rule one = toRule(row);
			snap.rules.add(one);
			byId.put(WD_RecordUtil.id15(one.id), one);
			if (String.isNotBlank(one.globalKey)) {
				snap.byGlobalKey.put(one.globalKey, one);
			}
			if (!snap.byIdentity.containsKey(one.identity())) {
				snap.byIdentity.put(one.identity(), new List<Rule>());
			}
			snap.byIdentity.get(one.identity()).add(one);
		}
		for (Map<String, Object> row : rows[1]) {
			Rule parent = byId.get(WD_RecordUtil.id15(WD_RecordUtil.strVal(row, 'DecompositionRuleId')));
			if (parent != null) {
				parent.children.add(toChild(row));
			}
		}
		return snap;
	}

	/**
	 * @description Flags rules whose compiled condition, read through the condition editor, differs from their
	 * ConditionData. Best effort: when the rules cannot be read, nothing is flagged.
	 * @param port Org port
	 * @param rules Rules of that org
	 */
	public static void markStaleRules(WD_OrgPort port, List<Rule> rules) {
		Map<String, Rule> byId = compiledById(rules);
		if (!canRead(port, byId.size())) {
			return;
		}
		Map<String, List<String>> compiled;
		try {
			compiled = ((WD_LightningRules) port).lightningRuleKeys(new List<String>(byId.keySet()), false);
		} catch (Exception ex) {
			BellLogger.warn('WD_DecompGraph', 'Compiled condition check skipped: ' + ex.getMessage(), null, ex);
			return;
		}
		for (String recId : compiled == null ? new Set<String>() : compiled.keySet()) {
			Rule one = byId.get(recId);
			if (one != null && compiled.get(recId) != WD_LightningRuleMinter.conditionKeys(one.condition)) {
				one.staleRule = true;
			}
		}
	}

	static Map<String, Rule> compiledById(List<Rule> rules) {
		Map<String, Rule> byId = new Map<String, Rule>();
		for (Rule one : rules) {
			if (one.compiled() && String.isNotBlank(one.condition)) {
				byId.put(one.id, one);
			}
		}
		return byId;
	}

	static Boolean canRead(WD_OrgPort port, Integer rules) {
		Integer needed = rules / WD_LightningRuleMinter.READ_BATCH + 1 + SESSION_CALLOUTS;
		return rules > 0 && port instanceof WD_LightningRules && Limits.getLimitCallouts() - Limits.getCallouts() >= needed;
	}

	@TestVisible
	static Rule toRule(Map<String, Object> row) {
		Rule one = new Rule();
		one.id = WD_RecordUtil.strVal(row, 'Id');
		one.name = WD_RecordUtil.strVal(row, 'Name');
		one.globalKey = WD_RecordUtil.globKey(WD_RecordUtil.strVal(row, 'Global_Key__c'));
		one.priority = WD_RecordUtil.strVal(row, 'Priority');
		one.condition = WD_RecordUtil.strVal(row, 'ConditionData');
		one.ruleSet = WD_RecordUtil.strVal(row, 'ExecuteOnRuleId');
		if (one.compiled() && String.isNotBlank(WD_RecordUtil.strVal(row, 'ExecuteOnRule.Name'))) {
			one.ruleSet = WD_RecordUtil.strVal(row, 'ExecuteOnRule.Name');
		}
		one.sourceProductCode = code(row, 'SourceProductId', one.uncoded);
		one.sourceClassCode = code(row, 'SourceProductClassificationId', one.uncoded);
		one.sourceRef = String.isNotBlank(one.sourceClassCode) ? 'Class ' + one.sourceClassCode : one.sourceProductCode;
		one.destRef = code(row, 'DestinationProductId', one.uncoded);
		return one;
	}

	@TestVisible
	static Child toChild(Map<String, Object> row) {
		Child one = new Child();
		one.row = row;
		one.id = WD_RecordUtil.strVal(row, 'Id');
		one.globalKey = WD_RecordUtil.globKey(WD_RecordUtil.strVal(row, 'Global_Key__c'));
		one.sourceRef = firstOf(row, new List<String>{ 'SourceAttributeDefinition.Code', 'SourceContextTag', 'SourceApiName' });
		one.destRef = firstOf(
			row,
			new List<String>{ 'DestinationAttributeDefinition.Code', 'DestinationContextTag', 'DestinationApiName' }
		);
		return one;
	}

	// A lookup set to a record with no code is reported so it is held, never matched on a blank code.
	static String code(Map<String, Object> row, String idField, List<String> uncoded) {
		if (String.isBlank(WD_RecordUtil.strVal(row, idField))) {
			return '';
		}
		String value = WD_RecordUtil.strVal(row, CODE_FIELDS.get(idField)).trim();
		if (String.isBlank(value)) {
			uncoded.add(idField.removeEnd('Id'));
		}
		return value;
	}

	static String firstOf(Map<String, Object> row, List<String> fields) {
		for (String field : fields) {
			String value = WD_RecordUtil.strVal(row, field);
			if (String.isNotBlank(value)) {
				return value;
			}
		}
		return '';
	}
}
/**
 * Target-org Ids for the products, classifications, attributes and value transform groups that decomposition
 * rules point to, and the context tags their field mappings use.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-05
 * @group P2O Team
 * @description Matched by ProductCode, Code, and Global Key then name for transform groups. A code that is missing or
 * used by more than one target record is a blocker, never a guess.
 */
public with sharing class WD_DecompRefs {
	static final Integer IN_CHUNK = 100;

	static final Map<String, String> LABELS = new Map<String, String>{
		'product' => 'Product with ProductCode ',
		'class' => 'Product classification ',
		'attr' => 'Attribute ',
		'group' => 'Value transform group '
	};

	final Map<String, Map<String, List<String>>> indexes = new Map<String, Map<String, List<String>>>{
		'product' => new Map<String, List<String>>(),
		'class' => new Map<String, List<String>>(),
		'attr' => new Map<String, List<String>>(),
		'group' => new Map<String, List<String>>()
	};
	final Map<String, String> groupsByKey = new Map<String, String>();
	final Set<String> tags = new Set<String>();

	/**
	 * @description Reads the target records the given source rules need.
	 * @param target Target org
	 * @param rules Source rules
	 * @return Lookup Ids
	 */
	public static WD_DecompRefs load(WD_OrgPort target, List<WD_DecompGraph.Rule> rules) {
		Set<String> productCodes = new Set<String>();
		Set<String> classCodes = new Set<String>();
		Set<String> attrCodes = new Set<String>();
		Set<String> tagNames = new Set<String>();
		for (WD_DecompGraph.Rule one : rules) {
			addCode(productCodes, one.sourceProductCode);
			addCode(productCodes, one.destRef);
			addCode(classCodes, one.sourceClassCode);
			for (WD_DecompGraph.Child child : one.children) {
				addCode(attrCodes, WD_RecordUtil.strVal(child.row, 'SourceAttributeDefinition.Code'));
				addCode(attrCodes, WD_RecordUtil.strVal(child.row, 'DestinationAttributeDefinition.Code'));
				addCode(tagNames, WD_RecordUtil.strVal(child.row, 'SourceContextTag'));
				addCode(tagNames, WD_RecordUtil.strVal(child.row, 'DestinationContextTag'));
			}
		}
		Batch batch = new Batch();
		batch.soqls.add('SELECT Id, Name, Global_Key__c FROM ValTfrmGrp');
		batch.kinds.add('group');
		batch.add('product', 'SELECT Id, ProductCode FROM Product2 WHERE ProductCode', productCodes);
		batch.add('class', 'SELECT Id, Code FROM ProductClassification WHERE Code', classCodes);
		batch.add('attr', 'SELECT Id, Code FROM AttributeDefinition WHERE Code', attrCodes);
		batch.add('tag', 'SELECT Title FROM ContextTag WHERE ContextAttribute.ContextNode.ContextDefinitionVersion.IsActive = true AND Title', tagNames);
		batch.add('tag', 'SELECT Title FROM ContextTag WHERE ContextNode.ContextDefinitionVersion.IsActive = true AND Title', tagNames);
		WD_DecompRefs out = new WD_DecompRefs();
		List<List<Map<String, Object>>> results = WD_RecordUtil.queryAll(target, batch.soqls);
		for (Integer i = 0; i < results.size(); i++) {
			out.absorb(batch.kinds[i], results[i]);
		}
		return out;
	}

	static void addCode(Set<String> codes, String value) {
		if (String.isNotBlank(value)) {
			codes.add(value);
		}
	}

	class Batch {
		List<String> soqls = new List<String>();
		List<String> kinds = new List<String>();

		// selectUpToIn ends just before IN; codes are split so no query grows too long.
		void add(String kind, String selectUpToIn, Set<String> codes) {
			List<String> quoted = new List<String>();
			for (String one : codes) {
				quoted.add(WD_RecordUtil.soqlQuote(one));
				if (quoted.size() == IN_CHUNK) {
					flush(kind, selectUpToIn, quoted);
				}
			}
			if (!quoted.isEmpty()) {
				flush(kind, selectUpToIn, quoted);
			}
		}

		void flush(String kind, String selectUpToIn, List<String> quoted) {
			soqls.add(selectUpToIn + ' IN (' + String.join(quoted, ',') + ')');
			kinds.add(kind);
			quoted.clear();
		}
	}

	void absorb(String kind, List<Map<String, Object>> rows) {
		if (kind == 'tag') {
			for (Map<String, Object> row : rows) {
				tags.add(WD_RecordUtil.strVal(row, 'Title').trim());
			}
			return;
		}
		Map<String, List<String>> index = indexes.get(kind);
		for (Map<String, Object> row : rows) {
			String recId = WD_RecordUtil.strVal(row, 'Id');
			String code = WD_RecordUtil.strVal(row, 'Code');
			if (kind == 'group') {
				String gk = WD_RecordUtil.globKey(WD_RecordUtil.strVal(row, 'Global_Key__c'));
				if (String.isNotBlank(gk)) {
					groupsByKey.put(gk, recId);
				}
				code = WD_RecordUtil.strVal(row, 'Name');
			} else if (kind == 'product') {
				code = WD_RecordUtil.strVal(row, 'ProductCode');
			}
			put(index, code, recId);
		}
	}

	static void put(Map<String, List<String>> index, String code, String recId) {
		String key = WD_RecordUtil.normKey(code);
		if (!index.containsKey(key)) {
			index.put(key, new List<String>());
		}
		if (!index.get(key).contains(recId)) {
			index.get(key).add(recId);
		}
	}

	/**
	 * @description Target Product2 Id for a ProductCode.
	 * @param code ProductCode
	 * @param blockers Gets the reason when there is no single product
	 * @return Id, or null
	 */
	public String product(String code, List<String> blockers) {
		return single('product', code, blockers);
	}

	/**
	 * @description Target ProductClassification Id for a Code.
	 * @param code Classification code
	 * @param blockers Gets the reason when there is no single classification
	 * @return Id, or null
	 */
	public String classification(String code, List<String> blockers) {
		return single('class', code, blockers);
	}

	/**
	 * @description Target AttributeDefinition Id for a Code.
	 * @param code Attribute code
	 * @param blockers Gets the reason when there is no single attribute
	 * @return Id, or null
	 */
	public String attribute(String code, List<String> blockers) {
		return single('attr', code, blockers);
	}

	/**
	 * @description Target ValTfrmGrp Id: Global Key first, then a single group with the same name.
	 * @param child Source enrichment rule
	 * @param blockers Gets the reason when there is no match
	 * @return Id, or null
	 */
	public String transformGroup(WD_DecompGraph.Child child, List<String> blockers) {
		String gk = WD_RecordUtil.globKey(WD_RecordUtil.strVal(child.row, 'ListMappingGroup.Global_Key__c'));
		if (String.isNotBlank(gk) && groupsByKey.containsKey(gk)) {
			return groupsByKey.get(gk);
		}
		return single('group', child.groupRef(), blockers);
	}

	/**
	 * @description Adds a blocker when a context tag is in no active context definition on the target.
	 * @param tag Context tag of a field mapping
	 * @param label What uses the tag, for the message
	 * @param blockers Gets the reason when the tag is missing
	 */
	public void contextTag(String tag, String label, List<String> blockers) {
		if (String.isBlank(tag) || tags.contains(tag.trim())) {
			return;
		}
		blockers.add(
			label + ': context tag ' + tag.trim() + ' is not in an active context definition on the target. ' +
			'Deploy it first with Deploy Context Attributes, then check again.'
		);
	}

	String single(String kind, String code, List<String> blockers) {
		List<String> ids = indexes.get(kind).get(WD_RecordUtil.normKey(code));
		String what = LABELS.get(kind) + code;
		if (ids == null || ids.isEmpty()) {
			blockers.add(what + ' is not on the target. Deploy it first, then check again.');
			return null;
		}
		if (ids.size() > 1) {
			blockers.add(what + ' is on ' + ids.size() + ' target records. Make it unique on the target, then check again.');
			return null;
		}
		return ids[0];
	}
}
/**
 * Reads one context definition's active version from an org for the Context Attribute Deployer.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-06
 * @group P2O Team
 * @description Read-only. Every row is keyed by titles (node / attribute / mapping / sObject / hydration path), never
 * by Id, so the same attribute can be matched across two orgs.
 */
public with sharing class WD_ContextGraph {
	/** @description Attribute fields copied on create and compared on modify, when the org has them. */
	public static final List<String> ATTRIBUTE_FIELDS = new List<String>{
		'DataType',
		'FieldType',
		'IsKey',
		'IsValue',
		'IsTransient',
		'DomainSet',
		'DisplayName',
		'Description',
		'IsCustomMappingAllowed',
		'IsLocalizationDisabled'
	};

	/**
	 * @description One definition's active version on one org.
	 */
	public class Snapshot {
		/** @description ContextDefinition.DeveloperName. */
		public String definition;
		/** @description Active ContextDefinitionVersion Id; null when the org has no active version. */
		public String versionId;
		/** @description Attribute fields this org returned. */
		public List<String> attributeFields = new List<String>();
		/** @description Lowercase node title to node Id. */
		public Map<String, String> nodeIds = new Map<String, String>();
		/** @description Node mapping key (mapping/node/sObject) to ContextNodeMapping Id. */
		public Map<String, String> nodeMapIds = new Map<String, String>();
		/** @description Attribute key (node/attribute) to attribute. */
		public Map<String, Attr> attrs = new Map<String, Attr>();
		/** @description Lowercase tag title to the attribute key that owns it, or node:Title for node tags. */
		public Map<String, String> tagOwners = new Map<String, String>();
		/** @description Node mapping key + '|' + path key to the attribute key that hydrates that path. */
		public Map<String, String> pathOwners = new Map<String, String>();

		/**
		 * @description True when the org has an active version of the definition.
		 * @return Found flag
		 */
		public Boolean found() {
			return versionId != null;
		}
	}

	/**
	 * @description One context attribute with its tags and mappings.
	 */
	public class Attr {
		/** @description Record Id. */
		public String id;
		/** @description node/attribute key. */
		public String key;
		/** @description Node title as stored. */
		public String node;
		/** @description Attribute title as stored. */
		public String title;
		/** @description True when the row comes from the standard base definition. */
		public Boolean inherited = false;
		/** @description ATTRIBUTE_FIELDS values the org returned. */
		public Map<String, Object> fields = new Map<String, Object>();
		/** @description Tags on this attribute. */
		public List<Tag> tags = new List<Tag>();
		/** @description Mappings keyed by node mapping key. */
		public Map<String, AttrMap> maps = new Map<String, AttrMap>();

		/**
		 * @description True when the definition customised this attribute (custom row, tag or mapping).
		 * @return Custom flag
		 */
		public Boolean hasCustom() {
			if (!inherited) {
				return true;
			}
			for (Tag tag : tags) {
				if (!tag.inherited) {
					return true;
				}
			}
			for (AttrMap one : maps.values()) {
				if (one.hasCustom()) {
					return true;
				}
			}
			return false;
		}
	}

	/**
	 * @description One ContextTag.
	 */
	public class Tag {
		/** @description Record Id. */
		public String id;
		/** @description Title. */
		public String title;
		/** @description True when inherited from the base definition. */
		public Boolean inherited = false;
	}

	/**
	 * @description One ContextAttributeMapping with its hydration rows.
	 */
	public class AttrMap {
		/** @description Record Id. */
		public String id;
		/** @description mapping/node/sObject key. */
		public String nodeMapKey;
		/** @description ContextMapping title. */
		public String mapping;
		/** @description ContextNodeMapping.Object. */
		public String objectName;
		/** @description ContextInputAttributeName. */
		public String input;
		/** @description True when inherited from the base definition. */
		public Boolean inherited = false;
		/** @description Hydration rows. */
		public List<Hyd> rows = new List<Hyd>();

		/**
		 * @description True when this mapping or any of its hydration rows is custom.
		 * @return Custom flag
		 */
		public Boolean hasCustom() {
			if (!inherited) {
				return true;
			}
			for (Hyd row : rows) {
				if (!row.inherited) {
					return true;
				}
			}
			return false;
		}

		/**
		 * @description Root-to-leaf hydration chains keyed by path key.
		 * @return Chains
		 */
		public Map<String, List<Hyd>> paths() {
			Map<String, Hyd> byId = new Map<String, Hyd>();
			Set<String> parents = new Set<String>();
			for (Hyd row : rows) {
				byId.put(row.id, row);
				if (String.isNotBlank(row.parentId)) {
					parents.add(row.parentId);
				}
			}
			Map<String, List<Hyd>> out = new Map<String, List<Hyd>>();
			for (Hyd row : rows) {
				if (parents.contains(row.id)) {
					continue;
				}
				List<Hyd> leafFirst = new List<Hyd>();
				Hyd current = row;
				while (current != null && leafFirst.size() < 20) {
					leafFirst.add(current);
					current = String.isBlank(current.parentId) ? null : byId.get(current.parentId);
				}
				List<Hyd> chain = new List<Hyd>();
				for (Integer i = leafFirst.size() - 1; i >= 0; i--) {
					chain.add(leafFirst[i]);
				}
				out.put(pathKey(chain), chain);
			}
			return out;
		}
	}

	/**
	 * @description One ContextAttrHydrationDetail.
	 */
	public class Hyd {
		/** @description Record Id. */
		public String id;
		/** @description ParentHydrationDetailId. */
		public String parentId;
		/** @description ObjectName. */
		public String objectName;
		/** @description QueryAttribute. */
		public String queryAttribute;
		/** @description True when inherited from the base definition. */
		public Boolean inherited = false;
	}

	/**
	 * @description One active definition for the picker.
	 */
	public class Definition {
		/** @description ContextDefinition.DeveloperName. */
		@AuraEnabled
		public String developerName { get; set; }
		/** @description ContextDefinition.MasterLabel. */
		@AuraEnabled
		public String label { get; set; }
		/** @description Active VersionNumber. */
		@AuraEnabled
		public Integer version { get; set; }
		/** @description ContextMapping titles of the active version. */
		@AuraEnabled
		public List<String> mappings { get; set; }
		/** @description Default ContextMapping title. */
		@AuraEnabled
		public String defaultMapping { get; set; }
	}

	/**
	 * @description Active definitions and their mappings on one org.
	 * @param port Org port
	 * @return Definitions sorted by DeveloperName
	 */
	public static List<Definition> definitions(WD_OrgPort port) {
		List<List<Map<String, Object>>> res = WD_RecordUtil.queryAll(
			port,
			new List<String>{
				'SELECT Id, VersionNumber, ContextDefinition.DeveloperName, ContextDefinition.MasterLabel ' +
				'FROM ContextDefinitionVersion WHERE IsActive = true ORDER BY ContextDefinition.DeveloperName',
				'SELECT Title, IsDefault, ContextDefinitionVersionId FROM ContextMapping ' +
				'WHERE ContextDefinitionVersion.IsActive = true ORDER BY Title'
			}
		);
		Map<String, Definition> byVersion = new Map<String, Definition>();
		List<Definition> out = new List<Definition>();
		for (Map<String, Object> row : res[0]) {
			Definition one = new Definition();
			one.developerName = WD_RecordUtil.strVal(row, 'ContextDefinition.DeveloperName');
			one.label = WD_RecordUtil.strVal(row, 'ContextDefinition.MasterLabel');
			Object ver = row.get('VersionNumber');
			one.version = ver == null ? null : Integer.valueOf(String.valueOf(ver).substringBefore('.'));
			one.mappings = new List<String>();
			byVersion.put(WD_RecordUtil.id15(WD_RecordUtil.strVal(row, 'Id')), one);
			out.add(one);
		}
		for (Map<String, Object> row : res[1]) {
			Definition owner = byVersion.get(WD_RecordUtil.id15(WD_RecordUtil.strVal(row, 'ContextDefinitionVersionId')));
			if (owner == null) {
				continue;
			}
			String title = WD_RecordUtil.strVal(row, 'Title');
			owner.mappings.add(title);
			if (row.get('IsDefault') == true) {
				owner.defaultMapping = title;
			}
		}
		return out;
	}

	/**
	 * @description Loads one definition's active version.
	 * @param port Org port
	 * @param definition ContextDefinition.DeveloperName
	 * @param mapping ContextMapping title to limit mappings and hydration to; blank reads every mapping
	 * @return Snapshot; versionId stays null when the org has no active version
	 */
	public static Snapshot load(WD_OrgPort port, String definition, String mapping) {
		Snapshot snap = new Snapshot();
		snap.definition = definition;
		List<Map<String, Object>> versions = port.query(
			'SELECT Id FROM ContextDefinitionVersion WHERE IsActive = true AND ContextDefinition.DeveloperName = ' +
			WD_RecordUtil.soqlQuote(definition) +
			' LIMIT 1'
		);
		if (versions.isEmpty()) {
			return snap;
		}
		snap.versionId = WD_RecordUtil.strVal(versions[0], 'Id');
		String ver = WD_RecordUtil.soqlQuote(snap.versionId);
		String onlyMap = String.isBlank(mapping) ? '' : ' AND ContextNodeMapping.ContextMapping.Title = ' + WD_RecordUtil.soqlQuote(mapping);
		String onlyHyd = String.isBlank(mapping)
			? ''
			: ' AND ContextAttributeMapping.ContextNodeMapping.ContextMapping.Title = ' + WD_RecordUtil.soqlQuote(mapping);
		snap.attributeFields = attributeFields(port);
		List<String> attrSelect = new List<String>{ 'Id', 'Title', 'ContextNodeId', 'InheritedFrom' };
		attrSelect.addAll(snap.attributeFields);
		List<List<Map<String, Object>>> res = WD_RecordUtil.queryAll(
			port,
			new List<String>{
				'SELECT Id, Title FROM ContextNode WHERE ContextDefinitionVersionId = ' + ver,
				'SELECT ' + String.join(attrSelect, ', ') + ' FROM ContextAttribute WHERE ContextNode.ContextDefinitionVersionId = ' + ver,
				'SELECT Id, Title, ContextAttributeId, InheritedFrom FROM ContextTag ' +
				'WHERE ContextAttribute.ContextNode.ContextDefinitionVersionId = ' + ver,
				'SELECT Id, Title, ContextNodeId FROM ContextTag WHERE ContextNode.ContextDefinitionVersionId = ' + ver,
				'SELECT Id, ContextNodeId, Object, ContextMapping.Title FROM ContextNodeMapping ' +
				'WHERE ContextMapping.ContextDefinitionVersionId = ' + ver,
				'SELECT Id, ContextAttributeId, ContextNodeMappingId, ContextInputAttributeName, InheritedFrom ' +
				'FROM ContextAttributeMapping WHERE ContextNodeMapping.ContextMapping.ContextDefinitionVersionId = ' + ver + onlyMap,
				'SELECT Id, ContextAttributeMappingId, ObjectName, QueryAttribute, ParentHydrationDetailId, InheritedFrom ' +
				'FROM ContextAttrHydrationDetail ' +
				'WHERE ContextAttributeMapping.ContextNodeMapping.ContextMapping.ContextDefinitionVersionId = ' + ver + onlyHyd
			}
		);
		Map<String, String> nodeTitles = new Map<String, String>();
		for (Map<String, Object> row : res[0]) {
			String title = WD_RecordUtil.strVal(row, 'Title');
			snap.nodeIds.put(WD_RecordUtil.normKey(title), WD_RecordUtil.strVal(row, 'Id'));
			nodeTitles.put(WD_RecordUtil.id15(WD_RecordUtil.strVal(row, 'Id')), title);
		}
		Map<String, Attr> attrById = readAttributes(snap, res[1], nodeTitles);
		readTags(snap, res[2], res[3], attrById, nodeTitles);
		Map<String, List<String>> nodeMapById = new Map<String, List<String>>();
		for (Map<String, Object> row : res[4]) {
			String node = nodeTitles.get(WD_RecordUtil.id15(WD_RecordUtil.strVal(row, 'ContextNodeId')));
			String mappingTitle = WD_RecordUtil.strVal(row, 'ContextMapping.Title');
			String objectName = WD_RecordUtil.strVal(row, 'Object');
			String key = nodeMapKey(mappingTitle, node, objectName);
			snap.nodeMapIds.put(key, WD_RecordUtil.strVal(row, 'Id'));
			nodeMapById.put(WD_RecordUtil.id15(WD_RecordUtil.strVal(row, 'Id')), new List<String>{ key, mappingTitle, objectName });
		}
		Map<String, AttrMap> mapById = readMappings(res[5], attrById, nodeMapById);
		readHydration(res[6], mapById);
		for (Attr one : snap.attrs.values()) {
			for (AttrMap am : one.maps.values()) {
				for (String path : am.paths().keySet()) {
					snap.pathOwners.put(am.nodeMapKey + '|' + path, one.key);
				}
			}
		}
		return snap;
	}

	static List<String> attributeFields(WD_OrgPort port) {
		Set<String> names = port.fieldNames('ContextAttribute');
		List<String> out = new List<String>();
		for (String field : ATTRIBUTE_FIELDS) {
			if (names.isEmpty() || names.contains(field.toLowerCase())) {
				out.add(field);
			}
		}
		return out;
	}

	static Map<String, Attr> readAttributes(Snapshot snap, List<Map<String, Object>> rows, Map<String, String> nodeTitles) {
		Map<String, Attr> byId = new Map<String, Attr>();
		for (Map<String, Object> row : rows) {
			String node = nodeTitles.get(WD_RecordUtil.id15(WD_RecordUtil.strVal(row, 'ContextNodeId')));
			if (node == null) {
				continue;
			}
			Attr one = new Attr();
			one.id = WD_RecordUtil.strVal(row, 'Id');
			one.node = node;
			one.title = WD_RecordUtil.strVal(row, 'Title');
			one.key = attrKey(node, one.title);
			one.inherited = String.isNotBlank(WD_RecordUtil.strVal(row, 'InheritedFrom'));
			for (String field : snap.attributeFields) {
				one.fields.put(field, row.get(field));
			}
			snap.attrs.put(one.key, one);
			byId.put(WD_RecordUtil.id15(one.id), one);
		}
		return byId;
	}

	static void readTags(
		Snapshot snap,
		List<Map<String, Object>> attrTags,
		List<Map<String, Object>> nodeTags,
		Map<String, Attr> attrById,
		Map<String, String> nodeTitles
	) {
		for (Map<String, Object> row : attrTags) {
			Attr owner = attrById.get(WD_RecordUtil.id15(WD_RecordUtil.strVal(row, 'ContextAttributeId')));
			if (owner == null) {
				continue;
			}
			Tag tag = new Tag();
			tag.id = WD_RecordUtil.strVal(row, 'Id');
			tag.title = WD_RecordUtil.strVal(row, 'Title');
			tag.inherited = String.isNotBlank(WD_RecordUtil.strVal(row, 'InheritedFrom'));
			owner.tags.add(tag);
			snap.tagOwners.put(WD_RecordUtil.normKey(tag.title), owner.key);
		}
		for (Map<String, Object> row : nodeTags) {
			String key = WD_RecordUtil.normKey(WD_RecordUtil.strVal(row, 'Title'));
			if (!snap.tagOwners.containsKey(key)) {
				snap.tagOwners.put(key, 'node:' + nodeTitles.get(WD_RecordUtil.id15(WD_RecordUtil.strVal(row, 'ContextNodeId'))));
			}
		}
	}

	static Map<String, AttrMap> readMappings(
		List<Map<String, Object>> rows,
		Map<String, Attr> attrById,
		Map<String, List<String>> nodeMapById
	) {
		Map<String, AttrMap> byId = new Map<String, AttrMap>();
		for (Map<String, Object> row : rows) {
			Attr owner = attrById.get(WD_RecordUtil.id15(WD_RecordUtil.strVal(row, 'ContextAttributeId')));
			List<String> nodeMap = nodeMapById.get(WD_RecordUtil.id15(WD_RecordUtil.strVal(row, 'ContextNodeMappingId')));
			if (owner == null || nodeMap == null || owner.maps.containsKey(nodeMap[0])) {
				continue;
			}
			AttrMap one = new AttrMap();
			one.id = WD_RecordUtil.strVal(row, 'Id');
			one.nodeMapKey = nodeMap[0];
			one.mapping = nodeMap[1];
			one.objectName = nodeMap[2];
			one.input = WD_RecordUtil.strVal(row, 'ContextInputAttributeName');
			one.inherited = String.isNotBlank(WD_RecordUtil.strVal(row, 'InheritedFrom'));
			owner.maps.put(one.nodeMapKey, one);
			byId.put(WD_RecordUtil.id15(one.id), one);
		}
		return byId;
	}

	static void readHydration(List<Map<String, Object>> rows, Map<String, AttrMap> mapById) {
		for (Map<String, Object> row : rows) {
			AttrMap owner = mapById.get(WD_RecordUtil.id15(WD_RecordUtil.strVal(row, 'ContextAttributeMappingId')));
			if (owner == null) {
				continue;
			}
			Hyd one = new Hyd();
			one.id = WD_RecordUtil.strVal(row, 'Id');
			one.parentId = WD_RecordUtil.strVal(row, 'ParentHydrationDetailId');
			one.objectName = WD_RecordUtil.strVal(row, 'ObjectName');
			one.queryAttribute = WD_RecordUtil.strVal(row, 'QueryAttribute');
			one.inherited = String.isNotBlank(WD_RecordUtil.strVal(row, 'InheritedFrom'));
			owner.rows.add(one);
		}
	}

	/**
	 * @description Re-keys a source snapshot to the target's mapping titles, so a source mapping can be compared with a
	 * target mapping that has another name. A pair with a blank target drops that source mapping.
	 * @param snap Snapshot to change
	 * @param pairs Source mapping title to target mapping title
	 * @return Source mapping titles that were dropped
	 */
	public static Set<String> renameMappings(Snapshot snap, Map<String, String> pairs) {
		Set<String> dropped = new Set<String>();
		if (pairs == null || pairs.isEmpty()) {
			return dropped;
		}
		Map<String, String> byTitle = new Map<String, String>();
		for (String title : pairs.keySet()) {
			byTitle.put(WD_RecordUtil.normKey(title), pairs.get(title));
		}
		for (Attr one : snap.attrs.values()) {
			Map<String, AttrMap> rekeyed = new Map<String, AttrMap>();
			for (AttrMap am : one.maps.values()) {
				String norm = WD_RecordUtil.normKey(am.mapping);
				if (byTitle.containsKey(norm)) {
					String to = byTitle.get(norm);
					if (String.isBlank(to)) {
						dropped.add(am.mapping);
						continue;
					}
					am.mapping = to;
					am.nodeMapKey = nodeMapKey(to, one.node, am.objectName);
				}
				rekeyed.put(am.nodeMapKey, am);
			}
			one.maps = rekeyed;
		}
		snap.nodeMapIds = renameKeys(snap.nodeMapIds, byTitle);
		snap.pathOwners = renameKeys(snap.pathOwners, byTitle);
		return dropped;
	}

	static Map<String, String> renameKeys(Map<String, String> source, Map<String, String> byTitle) {
		Map<String, String> out = new Map<String, String>();
		for (String key : source.keySet()) {
			String prefix = key.substringBefore('/');
			if (!byTitle.containsKey(prefix)) {
				out.put(key, source.get(key));
			} else if (String.isNotBlank(byTitle.get(prefix))) {
				out.put(WD_RecordUtil.normKey(byTitle.get(prefix)) + '/' + key.substringAfter('/'), source.get(key));
			}
		}
		return out;
	}

	/**
	 * @description Case-insensitive node/attribute key.
	 * @param node Node title
	 * @param title Attribute title
	 * @return Key
	 */
	public static String attrKey(String node, String title) {
		return WD_RecordUtil.normKey(node) + '/' + WD_RecordUtil.normKey(title);
	}

	/**
	 * @description Case-insensitive mapping/node/sObject key.
	 * @param mapping ContextMapping title
	 * @param node Node title
	 * @param objectName ContextNodeMapping.Object
	 * @return Key
	 */
	public static String nodeMapKey(String mapping, String node, String objectName) {
		return WD_RecordUtil.normKey(mapping) + '/' + WD_RecordUtil.normKey(node) + '/' + WD_RecordUtil.normKey(objectName);
	}

	/**
	 * @description Case-insensitive key of one root-to-leaf hydration chain.
	 * @param chain Rows root first
	 * @return Key
	 */
	public static String pathKey(List<Hyd> chain) {
		List<String> parts = new List<String>();
		for (Hyd row : chain) {
			parts.add(WD_RecordUtil.normKey(row.objectName) + '.' + WD_RecordUtil.normKey(row.queryAttribute));
		}
		return String.join(parts, ' > ');
	}

	/**
	 * @description Readable hydration chain, for example OrderItem.Product2 > Product2.BasedOnCode__c.
	 * @param chain Rows root first
	 * @return Label
	 */
	public static String pathLabel(List<Hyd> chain) {
		List<String> parts = new List<String>();
		for (Hyd row : chain) {
			parts.add(row.objectName + '.' + row.queryAttribute);
		}
		return String.join(parts, ' > ');
	}
}
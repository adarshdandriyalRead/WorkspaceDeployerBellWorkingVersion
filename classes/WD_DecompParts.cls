/**
 * Parts of one decomposition rule row that the user can deploy or skip in the Decomposition Rule Deployer.
 *
 * @author Adarsh Dandriyal
 * @date 2026-12-15
 * @group P2O Team
 * @description Each write of a plan belongs to one part: a rule field, the Global Key stamp, the execution rule
 * (condition) or one enrichment rule. Part Ids stay the same when deploy re-plans the row (enrichment parts carry the
 * record Id), so deploy leaves out exactly the parts the user unticked. A row without stored parts deploys every part.
 */
public with sharing class WD_DecompParts {
	/** @description Part Id of the rule itself (create or delete). */
	public static final String RULE = 'rule';
	/** @description Part Id of the execution rule: the condition and its Lightning compile. */
	public static final String CONDITION = 'condition';
	/** @description Part Id of the Global Key stamp. */
	public static final String GLOBAL_KEY = 'globalKey';
	/** @description Part Id prefix of one rule field. */
	public static final String FIELD_PREFIX = 'field:';
	/** @description Part Id prefix of one enrichment rule. */
	public static final String ENRICHMENT_PREFIX = 'enr:';
	/** @description Group of the rule and its fields. */
	public static final String GROUP_RULE = 'Rule';
	/** @description Group of the execution rule. */
	public static final String GROUP_EXECUTION = 'Execution rule';
	/** @description Group of the enrichment rules. */
	public static final String GROUP_ENRICHMENT = 'Enrichment rules';
	/** @description Longest part list stored on a row; WD_Diff_Item__c.Parts_Json__c length. */
	public static final Integer MAX_JSON = 131072;

	/**
	 * @description One part of a row.
	 */
	public class Part {
		/** @description Stable part Id. */
		public String id;
		/** @description Group shown in the parts panel. */
		public String groupName;
		/** @description What the part writes. */
		public String label;
		/** @description The change, for example old value to new value. */
		public String detail;
		/** @description True when the part is always deployed. */
		public Boolean locked = false;
		/** @description False when the user unticked the part. */
		public Boolean ticked = true;
		/** @description True when deploying the rule part forces this part too (delete mode). */
		public Boolean followsRule = false;
		/** @description Shown in red when the part is unticked. */
		public String warning;

		/**
		 * @description Marks the part as always deployed.
		 * @return This part
		 */
		public Part lock() {
			locked = true;
			return this;
		}

		/**
		 * @description Sets the change shown next to the part.
		 * @param text The change, for example old value to new value
		 * @return This part
		 */
		public Part about(String text) {
			detail = text;
			return this;
		}
	}

	/**
	 * @description New part.
	 * @param id Stable part Id
	 * @param groupName Group
	 * @param label What the part writes
	 * @return Part
	 */
	public static Part part(String id, String groupName, String label) {
		Part one = new Part();
		one.id = id;
		one.groupName = groupName;
		one.label = label;
		return one;
	}

	/**
	 * @description Parts by Id.
	 * @param parts Parts
	 * @return Parts by Id
	 */
	public static Map<String, Part> byId(List<Part> parts) {
		Map<String, Part> out = new Map<String, Part>();
		for (Part one : parts) {
			out.put(one.id, one);
		}
		return out;
	}

	/**
	 * @description Part list as stored on the row; null when there is none or it is too long to store.
	 * @param parts Parts
	 * @return JSON, or null
	 */
	public static String toJson(List<Part> parts) {
		if (parts == null || parts.isEmpty()) {
			return null;
		}
		String raw = JSON.serialize(parts);
		return raw.length() > MAX_JSON ? null : raw;
	}

	/**
	 * @description Reads a stored part list.
	 * @param raw Parts_Json__c
	 * @return Parts; empty when none or unreadable
	 */
	public static List<Part> parse(String raw) {
		if (String.isBlank(raw)) {
			return new List<Part>();
		}
		try {
			return (List<Part>) JSON.deserialize(raw, List<Part>.class);
		} catch (Exception ex) {
			return new List<Part>();
		}
	}

	/**
	 * @description Part Ids the user unticked on a row.
	 * @param raw Parts_Json__c
	 * @return Unticked part Ids
	 */
	public static Set<String> skipped(String raw) {
		Set<String> out = new Set<String>();
		for (Part one : parse(raw)) {
			if (one.ticked == false && one.locked != true) {
				out.add(one.id);
			}
		}
		return out;
	}

	/**
	 * @description Stores the user's choice on a row's parts.
	 * @param raw Parts_Json__c
	 * @param off Part Ids the user unticked
	 * @param rowName Rule name, for messages
	 * @return New Parts_Json__c
	 */
	public static String choose(String raw, Set<String> off, String rowName) {
		List<Part> parts = parse(raw);
		if (parts.isEmpty()) {
			return raw;
		}
		Boolean ruleOn = hasPart(parts, RULE) && !off.contains(RULE);
		Integer onCount = 0;
		for (Part one : parts) {
			Boolean wantOff = off.contains(one.id);
			if (wantOff && one.locked == true) {
				throw new WD_Types.AppException(rowName + ': ' + one.label + ' is always deployed and cannot be skipped.');
			}
			one.ticked = !wantOff || (one.followsRule == true && ruleOn);
			if (one.ticked) {
				onCount++;
			}
		}
		if (onCount == 0) {
			throw new WD_Types.AppException(rowName + ': every part is unticked. Tick at least one part, or untick the row.');
		}
		return JSON.serialize(parts);
	}

	static Boolean hasPart(List<Part> parts, String id) {
		return byId(parts).containsKey(id);
	}

	/**
	 * @description Ticks or unticks a row; a ticked row also stores its part choice. True when the row changed.
	 * @param row Diff row with Selected__c, Record_Name__c and Parts_Json__c
	 * @param flag True to tick the row
	 * @param off Part Ids the user unticked; null when none
	 * @return Changed flag
	 */
	public static Boolean chooseRow(WD_Diff_Item__c row, Boolean flag, Set<String> off) {
		Boolean changed = row.Selected__c != flag;
		row.Selected__c = flag;
		if (flag && String.isNotBlank(row.Parts_Json__c)) {
			String parts = choose(row.Parts_Json__c, off == null ? new Set<String>() : off, row.Record_Name__c);
			changed = changed || parts != row.Parts_Json__c;
			row.Parts_Json__c = parts;
		}
		return changed;
	}

	/**
	 * @description Deploy message of a row: what was written, then what the user left out.
	 * @param actions Writes
	 * @param skippedText Parts left out
	 * @return Message
	 */
	public static String message(List<String> actions, List<String> skippedText) {
		List<String> lines = new List<String>(actions);
		if (!skippedText.isEmpty()) {
			lines.add('Left out, as you chose: ' + String.join(skippedText, '; '));
		}
		return String.join(lines, '\n').left(32000);
	}

	/**
	 * @description Reads the unticked parts the Lightning component sends: {"rowId": ["partId", ..]}.
	 * @param raw JSON from the component; blank means nothing unticked
	 * @return Unticked part Ids by row Id
	 */
	public static Map<Id, Set<String>> offByRow(String raw) {
		Map<Id, Set<String>> out = new Map<Id, Set<String>>();
		if (String.isBlank(raw)) {
			return out;
		}
		Map<String, Object> rows;
		try {
			rows = (Map<String, Object>) JSON.deserializeUntyped(raw);
		} catch (Exception ex) {
			throw new WD_Types.AppException('The part choice could not be read. Reload the page and try again.');
		}
		for (String rowId : rows.keySet()) {
			Set<String> ids = new Set<String>();
			for (Object one : (List<Object>) rows.get(rowId)) {
				ids.add(String.valueOf(one));
			}
			out.put((Id) rowId, ids);
		}
		return out;
	}
}

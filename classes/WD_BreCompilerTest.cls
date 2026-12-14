/**
 * Tests for ConditionData → Lightning BRE key parsing.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 */
@IsTest
private class WD_BreCompilerTest {
	@IsTest
	static void parseDesiredReadsFiveConditions() {
		String raw =
			'{"apiName":"DFO_x_RS","Rules":[{"apiName":"DFO_x_RS_Rule_1","Variables":[' +
			'{"name":"STITags_OIIsMacdOrder__c","dataType":"boolean","contextTag":"OIIsMacdOrder__c"},' +
			'{"name":"STITags_CancellationReason__c","dataType":"string","contextTag":"CancellationReason__c"}' +
			'],"Criteria":[{"ConditionLogic":"1 AND (2)","Conditions":[' +
			'{"variableName":"STITags_OIIsMacdOrder__c","operator":"Equals","value":"true","sequenceNumber":"1","valueDataType":"boolean"},' +
			'{"variableName":"STITags_CancellationReason__c","operator":"NotEquals","value":"Fraud","sequenceNumber":"2","valueDataType":"string"}' +
			']}]}]}';
		Test.startTest();
		List<String> keys = WD_BreCompiler.desiredKeys(raw);
		List<String> compiled = WD_BreCompiler.compiledKeys(
			'{"variables":[{"id":106,"name":"STITags_OIIsMacdOrder__c"}],"criteria":[{"conditions":[' +
			'{"ruleVariable":106,"operator":0,"value":"true"}]}]}'
		);
		Test.stopTest();
		System.assertEquals(2, keys.size(), keys.toString());
		System.assertEquals('STITags_OIIsMacdOrder__c|Equals|true', keys[0]);
		System.assertEquals('STITags_CancellationReason__c|NotEquals|Fraud', keys[1]);
		System.assertEquals(1, compiled.size());
		System.assertEquals(false, keys == compiled);
		System.assertEquals(false, WD_BreCompiler.hostHasBre() && keys.isEmpty());
	}

	@IsTest
	static void ruleOrderDoesNotChangeKeys() {
		String ruleOne =
			'{"SequenceNumber":"1","Criteria":[{"ConditionLogic":"1","Conditions":[' +
			'{"variableName":"STITags_OIIsMacdOrder__c","operator":"Equals","value":"true","sequenceNumber":"1"}]}]}';
		String ruleTwo =
			'{"SequenceNumber":"2","Criteria":[{"ConditionLogic":"1","Conditions":[' +
			'{"variableName":"STITags_OrderIsSwap__c","operator":"Equals","value":"true","sequenceNumber":"1"}]}]}';
		List<String> inOrder = WD_BreCompiler.desiredKeys('{"Rules":[' + ruleOne + ',' + ruleTwo + ']}');
		List<String> reversed = WD_BreCompiler.desiredKeys('{"Rules":[' + ruleTwo + ',' + ruleOne + ']}');
		System.assertEquals(2, inOrder.size(), inOrder.toString());
		System.assertEquals(inOrder, reversed);
		System.assertEquals('STITags_OIIsMacdOrder__c|Equals|true', reversed[0]);
	}

	@IsTest
	static void logicIsPartOfTheRuleIdentity() {
		String cond =
			'{"Rules":[{"Variables":[{"name":"STITags_A","category":"STITags"},{"name":"STITags_B","category":"STITags"}],' +
			'"Criteria":[{"ConditionLogic":"#","Conditions":[' +
			'{"variableName":"STITags_A","operator":"Equals","value":"1","sequenceNumber":"1"},' +
			'{"variableName":"STITags_B","operator":"Equals","value":"2","sequenceNumber":"2"}]}]}]}';
		String vdAnd =
			'{"variables":[{"id":1,"name":"STITags_A"},{"id":2,"name":"STITags_B"}],"criteria":[{"conditionLogicType":0,' +
			'"conditionLogic":"1 OR 2","conditions":[{"ruleVariable":1,"operator":0,"value":"1"},{"ruleVariable":2,"operator":0,"value":"2"}]}]}';
		String vdCustom = vdAnd.replace('"conditionLogicType":0', '"conditionLogicType":2');

		System.assertEquals('1AND2AND3', WD_BreCompiler.normLogic('1 and (2 AND 3)', 3));
		System.assertEquals('(1OR2)AND3', WD_BreCompiler.normLogic('(1 OR 2) AND 3', 3));
		System.assertEquals('1AND2', WD_BreCompiler.normLogic(null, 2));
		System.assertEquals('1AND2', WD_BreCompiler.compiledLogic(vdAnd));
		System.assertEquals('1OR2', WD_BreCompiler.compiledLogic(vdCustom));
		System.assertEquals(new List<String>{ '1OR2' }, WD_BreCompiler.logicKeys(cond.replace('#', '1 OR 2')));
		System.assertNotEquals(
			WD_BreCompiler.desiredSignature(cond.replace('#', '1 AND 2')),
			WD_BreCompiler.desiredSignature(cond.replace('#', '1 OR 2'))
		);
		System.assertEquals(
			WD_BreCompiler.compiledKeys(vdAnd),
			WD_BreCompiler.desiredKeys(cond.replace('#', '1 OR 2'))
		);
		System.assertNotEquals(WD_BreCompiler.compiledSignature(vdAnd), WD_BreCompiler.desiredSignature(cond.replace('#', '1 OR 2')));
		System.assertEquals(
			new List<String>{ 'STITags_A|STTags', 'STITags_B|STITags' },
			WD_BreCompiler.categoryKeys(cond.replaceFirst('"category":"STITags"', '"category":"STTags"'))
		);
	}

	@IsTest
	static void storedKeysAreHandedOutAsCopies() {
		String cond =
			'{"Rules":[{"Variables":[{"name":"STITags_A","category":"STITags"}],"Criteria":[{"ConditionLogic":"1",' +
			'"Conditions":[{"variableName":"STITags_A","operator":"Equals","value":"1","sequenceNumber":"1"}]}]}]}';
		System.runAs(new User(Id = UserInfo.getUserId())) {
			Test.startTest();
			List<String> signature = WD_BreCompiler.desiredSignature(cond);
			List<String> keys = WD_BreCompiler.desiredKeys(cond);
			keys.add('edited');
			WD_BreCompiler.logicKeys(cond).add('edited');
			WD_BreCompiler.categoryKeys(cond).clear();
			List<String> conditionKeys = WD_LightningRuleMinter.conditionKeys(cond);
			Integer conditionCount = conditionKeys.size();
			conditionKeys.add('edited');
			Test.stopTest();
			System.assertEquals(new List<String>{ 'STITags_A|Equals|1', 'LOGIC|1' }, signature);
			System.assertEquals(new List<String>{ 'STITags_A|Equals|1' }, WD_BreCompiler.desiredKeys(cond));
			System.assertEquals(new List<String>{ '1' }, WD_BreCompiler.logicKeys(cond));
			System.assertEquals(new List<String>{ 'STITags_A|STITags' }, WD_BreCompiler.categoryKeys(cond));
			System.assertEquals(signature, WD_BreCompiler.desiredSignature(cond));
			System.assertEquals(conditionCount, WD_LightningRuleMinter.conditionKeys(cond).size());
			System.assertEquals(true, WD_BreCompiler.desiredKeys(null).isEmpty());
			System.assertEquals(true, WD_BreCompiler.desiredSignature('').isEmpty());
		}
	}

	@IsTest
	static void contextComesFromTheRuleLibraryFirst() {
		String library = 'RuleLibraryVersionSnapshot.RuleLibraryVersion.RuleLibrary.ContextDefinitionName';
		String libraryVersion = 'RuleLibraryVersionSnapshot.RuleLibraryVersion.ContextDefinitionName';
		String snapshot = 'RuleLibraryVersionSnapshot.ContextDefinitionName';
		String stored = '{"contextDefinitionId":"FulfillmentAssetContextExt","criteria":[]}';
		System.assertEquals(
			'ConsumerSalesContextExt',
			WD_BreCompiler.contextDefinitionOf(
				new Map<String, Object>{
					library => 'ConsumerSalesContextExt',
					libraryVersion => 'LibraryVersionCtx',
					snapshot => 'SnapshotCtx',
					'VersionDetail' => stored
				}
			)
		);
		System.assertEquals(
			'LibraryVersionCtx',
			WD_BreCompiler.contextDefinitionOf(
				new Map<String, Object>{ library => '', libraryVersion => 'LibraryVersionCtx', snapshot => 'SnapshotCtx' }
			)
		);
		System.assertEquals('SnapshotCtx', WD_BreCompiler.contextDefinitionOf(new Map<String, Object>{ snapshot => 'SnapshotCtx' }));
		System.assertEquals(
			'FulfillmentAssetContextExt',
			WD_BreCompiler.contextDefinitionOf(new Map<String, Object>{ 'VersionDetail' => stored })
		);
		System.assertEquals('', WD_BreCompiler.contextDefinitionOf(new Map<String, Object>{ 'VersionDetail' => '{"criteria":[]}' }));
		System.assertEquals('', WD_BreCompiler.contextDefinitionOf(null));
	}

	@IsTest
	static void emptyConditionSkips() {
		System.assertEquals(0, WD_BreCompiler.desiredKeys('').size());
		System.assertEquals(0, WD_BreCompiler.compiledKeys(null).size());
		WD_TestMock mock = new WD_TestMock();
		WD_BreCompiler.markStaleRules(mock, new List<Map<String, Object>>());
		String token = WD_BreCompiler.syncScenario(mock, '1axxx', '{"Rules":[]}');
		System.assertEquals('skip-empty', token);
	}

	@IsTest
	static void bindLocalRulesetUsesUnusedShell() {
		WD_TestMock mock = new WD_TestMock();
		mock.byObject.put(
			'scenario',
			new List<Map<String, Object>>{
				new Map<String, Object>{
					'Id' => '1ax000000000001AAA',
					'ScenarioRuleId' => null,
					'ConditionData' => '{"Rules":[{"Variables":[{"name":"STITags_X","dataType":"boolean","contextTag":"X"}],"Criteria":[{"ConditionLogic":"1","Conditions":[{"variableName":"STITags_X","operator":"Equals","value":"true","sequenceNumber":"1","valueDataType":"boolean"}]}]}]}'
				}
			}
		);
		mock.byObject.put('step', new List<Map<String, Object>>());
		mock.byObject.put(
			'ruleset',
			new List<Map<String, Object>>{
				new Map<String, Object>{ 'Id' => '9Qw000000000001AAA', 'Name' => 'DFO_abc_RS' }
			}
		);
		String raw =
			'{"Rules":[{"Variables":[{"name":"STITags_X","dataType":"boolean","contextTag":"X"}],"Criteria":[{"ConditionLogic":"1","Conditions":[{"variableName":"STITags_X","operator":"Equals","value":"true","sequenceNumber":"1","valueDataType":"boolean"}]}]}]}';
		Test.startTest();
		String token = WD_BreCompiler.syncScenario(mock, '1ax000000000001AAA', raw);
		Test.stopTest();
		System.assertEquals('skip-no-shell', token);
		Boolean bound = false;
		for (Map<String, Object> row : mock.updated) {
			if (row.get('ScenarioRuleId') == '9Qw000000000001AAA') {
				bound = true;
			}
		}
		System.assertEquals(false, bound);
	}

	@IsTest
	static void bindMintsRulesetOnConditionPatch() {
		WD_TestMock mock = new WD_TestMock();
		mock.mintOnConditionPatch = true;
		mock.byObject.put(
			'scenario',
			new List<Map<String, Object>>{
				new Map<String, Object>{
					'Id' => '1ax000000000001AAA',
					'ScenarioRuleId' => null,
					'ConditionData' => '{"apiName":"DFO_src_RS","Rules":[{"apiName":"DFO_src_RS_Rule_1","Variables":[{"name":"STITags_X","dataType":"boolean","contextTag":"X"}],"Criteria":[{"ConditionLogic":"1","Conditions":[{"variableName":"STITags_X","operator":"Equals","value":"true","sequenceNumber":"1","valueDataType":"boolean"}]}]}]}'
				}
			}
		);
		mock.byObject.put('step', new List<Map<String, Object>>());
		mock.byObject.put('ruleset', new List<Map<String, Object>>());
		String raw =
			'{"apiName":"DFO_src_RS","Rules":[{"apiName":"DFO_src_RS_Rule_1","Variables":[{"name":"STITags_X","dataType":"boolean","contextTag":"X"}],"Criteria":[{"ConditionLogic":"1","Conditions":[{"variableName":"STITags_X","operator":"Equals","value":"true","sequenceNumber":"1","valueDataType":"boolean"}]}]}]}';
		Test.startTest();
		String token = WD_BreCompiler.syncScenario(mock, '1ax000000000001AAA', raw);
		String stripped = WD_RecordUtil.stripDfoApiNames(raw);
		Test.stopTest();
		System.assertEquals('bound-ruleset', token);
		System.assertEquals(null, WD_BindCache.remintedScenarioId);
		System.assertEquals(false, stripped.contains('DFO_src_RS'));
		System.assertEquals(true, mock.created.isEmpty());
		Boolean wroteJson = false;
		for (Map<String, Object> row : mock.updated) {
			if (row.get('Id') == '1ax000000000001AAA' && row.containsKey('ConditionData')) {
				wroteJson = true;
			}
		}
		System.assertEquals(true, wroteJson);
		System.assertEquals('9QwMINTED000001AAA', mock.byObject.get('scenario')[0].get('ScenarioRuleId'));
	}

	@IsTest
	static void bindMintsRulesetOnInsert() {
		WD_TestMock mock = new WD_TestMock();
		mock.mintOnConditionPatch = true;
		mock.byObject.put(
			'scenario',
			new List<Map<String, Object>>{
				new Map<String, Object>{
					'Id' => '1ax000000000001AAA',
					'Name' => 'WML - Inbox',
					'Action' => 'Add',
					'UsageType' => 'Fulfillment',
					'FulfillmentStepDefnGroupId' => '13o000000000001AAA',
					'Global_Key__c' => 'gk-sc-1',
					'ScenarioRuleId' => null,
					'ConditionData' => '{"Rules":[{"Variables":[{"name":"STITags_X","dataType":"boolean","contextTag":"X"}],"Criteria":[{"ConditionLogic":"1","Conditions":[{"variableName":"STITags_X","operator":"Equals","value":"true","sequenceNumber":"1","valueDataType":"boolean"}]}]}]}'
				}
			}
		);
		mock.byObject.put('step', new List<Map<String, Object>>());
		mock.byObject.put('ruleset', new List<Map<String, Object>>());
		String raw =
			'{"Rules":[{"Variables":[{"name":"STITags_X","dataType":"boolean","contextTag":"X"}],"Criteria":[{"ConditionLogic":"1","Conditions":[{"variableName":"STITags_X","operator":"Equals","value":"true","sequenceNumber":"1","valueDataType":"boolean"}]}]}]}';
		Test.startTest();
		String token = WD_BreCompiler.syncScenario(mock, '1ax000000000001AAA', raw);
		Test.stopTest();
		System.assertEquals('bound-ruleset', token);
		System.assertEquals(null, WD_BindCache.remintedScenarioId);
		System.assertEquals(true, mock.created.isEmpty());
	}

	@IsTest
	static void bindCacheHandsOutDistinctShells() {
		WD_TestMock mock = new WD_TestMock();
		mock.byObject.put('scenario', new List<Map<String, Object>>());
		mock.byObject.put('step', new List<Map<String, Object>>());
		mock.byObject.put(
			'ruleset',
			new List<Map<String, Object>>{
				new Map<String, Object>{ 'Id' => '9Qw000000000001AAA', 'Name' => 'DFO_aaa_RS' },
				new Map<String, Object>{ 'Id' => '9Qw000000000002AAA', 'Name' => 'DFO_bbb_RS' }
			}
		);
		Test.startTest();
		String first = WD_BindCache.takeUnused(mock);
		String second = WD_BindCache.takeUnused(mock);
		Test.stopTest();
		System.assertEquals('9Qw000000000001AAA', first);
		System.assertEquals('9Qw000000000002AAA', second);
		System.assertEquals('DFO_aaa_RS', WD_BindCache.apiName(mock, first));
		System.assertEquals(false, WD_BindCache.stepOwns(mock, first));
	}

	@IsTest
	static void scenarioRuleUpdatesAreBindOnly() {
		WD_Diff_Item__c row = new WD_Diff_Item__c(
			Kind__c = 'ScenarioRule',
			Change_Type__c = WD_Constants.CHANGE_UPDATE,
			Source_Id__c = '1ax000000000001AAA',
			Target_Id__c = '1ax000000000002AAA'
		);
		System.assertEquals(true, WD_RecordUtil.isBindOnly(new List<WD_Diff_Item__c>{ row }));
		row.Kind__c = 'Scenario';
		System.assertEquals(false, WD_RecordUtil.isBindOnly(new List<WD_Diff_Item__c>{ row }), 'scenario field rows must write their fields');
		row.Kind__c = 'Step';
		System.assertEquals(false, WD_RecordUtil.isBindOnly(new List<WD_Diff_Item__c>{ row }));
		System.assertEquals(false, WD_RecordUtil.isBindOnly(new List<WD_Diff_Item__c>()));
	}
}
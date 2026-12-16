/**
 * Tests for the host-org Lightning rule compile path of WD_BreCompiler, run against a fake rule store.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-06
 * @group P2O Team
 */
@IsTest
private class WD_BreCompilerHostTest {
	static final String ONE_VD =
		'{"contextDefinitionId":"FulfillmentAssetContextExt","variables":[{"id":201,"name":"STITags_A"}],' +
		'"criteria":[{"conditionLogicType":0,"conditions":[{"ruleVariable":201,"operator":0,"value":"true"}]}]}';

	static Id fid(String prefix, Integer n) {
		String num = String.valueOf(n);
		return Id.valueOf(prefix + '0'.repeat(12 - num.length()) + num);
	}

	static String cond(String logic, List<String> specs) {
		List<String> vars = new List<String>();
		List<String> conds = new List<String>();
		Integer seq = 0;
		for (String spec : specs) {
			List<String> part = spec.split('\\|', -1);
			seq++;
			vars.add('{"name":"' + part[0] + '","dataType":"' + part[3] + '","contextTag":"' + part[0].substringAfter('_') + '"}');
			conds.add(
				'{"variableName":"' + part[0] + '","operator":"' + part[1] + '","value":"' + part[2] + '","sequenceNumber":"' + seq + '"}'
			);
		}
		return '{"apiName":"DFO_src_RS","Rules":[{"apiName":"DFO_src_RS_Rule_1","Variables":[' +
			String.join(vars, ',') +
			'],"Criteria":[{"ConditionLogic":"' +
			logic +
			'","Conditions":[' +
			String.join(conds, ',') +
			']}]}]}';
	}

	static String one() {
		return cond('1', new List<String>{ 'STITags_A|Equals|true|boolean' });
	}

	static List<Map<String, Object>> rows(Map<String, Object> row) {
		return new List<Map<String, Object>>{ row };
	}

	static FakeStore install() {
		FakeStore fake = new FakeStore();
		WD_BreCompiler.store = fake;
		WD_BreCompiler.mockHostBre = true;
		return fake;
	}

	@IsTest
	static void rebuildRewritesTheSharedRuleGraph() {
		FakeStore fake = install();
		Id scenario = fid('a0S', 1);
		Id ruleset = fid('a0R', 1);
		Id ruleVersion = fid('a0W', 1);
		Id snap = fid('a0N', 1);
		fake.scenario(scenario, ruleset);
		fake.graph(ruleset, fid('a0V', 1), ruleVersion, null, ONE_VD, '', true);
		fake.answer('WHERE RuleVersionId = \'' + ruleVersion, rows(new Map<String, Object>{ 'Id' => snap }));
		fake.answer(
			'FROM RuleReferenceVariable',
			new List<Map<String, Object>>{
				new Map<String, Object>{ 'Id' => fid('a0X', 1), 'Name' => 'isExecuteStep' },
				new Map<String, Object>{ 'Id' => fid('a0X', 2), 'Name' => 'nodeRef', 'ContextTagName' => 'LineItem' },
				new Map<String, Object>{ 'Id' => fid('a0X', 3), 'Name' => 'STITags_old', 'ContextTagName' => 'old' }
			}
		);
		fake.answer('FROM RuleFilterCriteria', rows(new Map<String, Object>{ 'Id' => fid('a0F', 1) }));
		fake.answer(
			'FROM RuleCondition',
			new List<Map<String, Object>>{
				new Map<String, Object>{ 'Id' => fid('a0C', 1) },
				new Map<String, Object>{ 'Id' => fid('a0C', 2) }
			}
		);
		fake.answer('FROM RuleValue', rows(new Map<String, Object>{ 'Id' => fid('a0L', 1), 'UsageReferenceId' => fid('a0C', 1) }));
		String raw = cond(
			'(1 OR 2) AND 3',
			new List<String>{
				'STITags_A|Equals|true|boolean',
				'STITags_B|Not Equals|x|string',
				'STITags_C|Like|y|string',
				'STITags_D|StartsWith|z|string',
				'STITags_E|GreaterThan|1|number',
				'STITags_F|Greater Or Equal|2|numeric',
				'STITags_G|LessThan|3|integer',
				'STITags_H|LessOrEqual|4|number',
				'STITags_I|IsNull||string',
				'STITags_J|Whatever|5|'
			}
		);

		Test.startTest();
		String outcome = WD_BreCompiler.syncScenario(new HostPort(), String.valueOf(scenario), raw);
		Test.stopTest();

		System.assertEquals('synced', outcome);
		System.assertEquals(1, fake.count('update RuleReferenceVariable'));
		System.assertEquals(9, fake.count('insert RuleReferenceVariable'));
		System.assertEquals(1, fake.count('update RuleFilterCriteria'));
		System.assertEquals(2, fake.count('update RuleCondition'));
		System.assertEquals(8, fake.count('insert RuleCondition'));
		System.assertEquals(1, fake.count('update RuleValue'));
		System.assertEquals(9, fake.count('insert RuleValue'));
		System.assertEquals(0, fake.count('delete'));
		String detail = (String) fake.lastUpdate.get('RuleVersion').get('VersionDetail');
		System.assertEquals(true, detail.contains('FulfillmentAssetContextExt'), detail);
		System.assertEquals(true, detail.contains('"conditionLogicType":2'), detail);
		System.assertEquals(detail, fake.lastUpdate.get('RuleVersionSnapshot').get('RuleVersionDetail'));
		String stamped = (String) fake.lastUpdate.get('ProductFulfillmentScenario').get('ConditionData');
		System.assertEquals(true, stamped.contains('DFO_r1_RS_Rule_1'), stamped);
	}

	@IsTest
	static void directEditRefusesMultiRuleScenarios() {
		System.runAs(new User(Id = UserInfo.getUserId())) {
			FakeStore fake = install();
			Id scenario = fid('a0S', 7);
			Id ruleset = fid('a0R', 7);
			Id version = fid('a0V', 7);
			fake.scenario(scenario, ruleset);
			fake.answer(
				'FROM RuleVersion WHERE RulesetVersionId = \'' + version + '\' LIMIT 2',
				new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => fid('a0W', 7) }, new Map<String, Object>{ 'Id' => fid('a0W', 8) } }
			);
			fake.graph(ruleset, version, fid('a0W', 7), fid('a0N', 7), ONE_VD, 'DFO_r7_RS', true);
			String rule = one().substringAfter('"Rules":[').removeEnd(']}');
			String twoRules = '{"apiName":"DFO_src_RS","Rules":[' + rule + ',' + rule.replace('Rule_1', 'Rule_2') + ']}';

			Test.startTest();
			String targetHasTwo = WD_BreCompiler.syncScenario(new HostPort(), String.valueOf(scenario), one());
			String sourceHasTwo = WD_BreCompiler.syncScenario(new HostPort(), String.valueOf(scenario), twoRules);
			Test.stopTest();

			System.assert(targetHasTwo.startsWith('compile-error') && targetHasTwo.contains('source has 1, target has 2'), targetHasTwo);
			System.assert(sourceHasTwo.contains('source has 2'), sourceHasTwo);
			System.assertEquals(0, fake.count('update'));
		}
	}

	@IsTest
	static void rebuildCreatesCriteriaAndDropsExtras() {
		FakeStore fake = install();
		Id scenario = fid('a0S', 2);
		Id ruleset = fid('a0R', 2);
		fake.scenario(scenario, ruleset);
		fake.libraryContext = 'ConsumerSalesContextExt';
		fake.graph(ruleset, fid('a0V', 2), fid('a0W', 2), fid('a0N', 2), null, 'DFO_r2_RS', false);
		fake.answer(
			'FROM RuleReferenceVariable',
			new List<Map<String, Object>>{
				new Map<String, Object>{ 'Id' => fid('a0X', 1), 'Name' => 'STITags_a', 'ContextTagName' => 'a' },
				new Map<String, Object>{ 'Id' => fid('a0X', 2), 'Name' => 'STITags_b', 'ContextTagName' => 'b' }
			}
		);

		Test.startTest();
		String outcome = WD_BreCompiler.syncScenario(new HostPort(), String.valueOf(scenario), one());
		Test.stopTest();

		System.assertEquals('synced', outcome);
		System.assertEquals(1, fake.count('insert RuleFilterCriteria'));
		System.assertEquals(1, fake.count('insert RuleCondition'));
		System.assertEquals(1, fake.count('insert RuleValue'));
		System.assertEquals(1, fake.count('delete ' + fid('a0X', 2)));
		String detail = (String) fake.lastUpdate.get('RuleVersion').get('VersionDetail');
		System.assertEquals(true, detail.contains('"contextDefinitionId":"ConsumerSalesContextExt"'), detail);
	}

	@IsTest
	static void rebuildDeletesExtraConditionsAndTheirValues() {
		FakeStore fake = install();
		Id scenario = fid('a0S', 3);
		Id ruleset = fid('a0R', 3);
		fake.scenario(scenario, ruleset);
		fake.libraryContext = 'ConsumerSalesContextExt';
		fake.graph(ruleset, fid('a0V', 3), fid('a0W', 3), fid('a0N', 3), ONE_VD.replace('"true"', '"false"'), 'DFO_r3_RS', true);
		fake.answer('FROM RuleFilterCriteria', rows(new Map<String, Object>{ 'Id' => fid('a0F', 3) }));
		fake.answer(
			'FROM RuleCondition',
			new List<Map<String, Object>>{
				new Map<String, Object>{ 'Id' => fid('a0C', 1) },
				new Map<String, Object>{ 'Id' => fid('a0C', 2) }
			}
		);
		fake.answer(
			'FROM RuleValue',
			new List<Map<String, Object>>{
				new Map<String, Object>{ 'Id' => fid('a0L', 1), 'UsageReferenceId' => fid('a0C', 1) },
				new Map<String, Object>{ 'Id' => fid('a0L', 2), 'UsageReferenceId' => fid('a0C', 2) }
			}
		);

		Test.startTest();
		String outcome = WD_BreCompiler.syncScenario(new HostPort(), String.valueOf(scenario), one());
		Test.stopTest();

		System.assertEquals('synced', outcome);
		System.assertEquals(1, fake.count('delete ' + fid('a0L', 2)));
		System.assertEquals(1, fake.count('delete ' + fid('a0C', 2)));
		System.assertEquals(1, fake.count('update RuleValue'));
		String detail = (String) fake.lastUpdate.get('RuleVersion').get('VersionDetail');
		System.assertEquals(true, detail.contains('"contextDefinitionId":"ConsumerSalesContextExt"'), 'library beats stored: ' + detail);
	}

	@IsTest
	static void ruleWithNoContextAnywhereIsNotCompiled() {
		FakeStore fake = install();
		Id scenario = fid('a0S', 16);
		Id ruleset = fid('a0R', 16);
		fake.scenario(scenario, ruleset);
		fake.graph(ruleset, fid('a0V', 16), fid('a0W', 16), fid('a0N', 16), null, 'DFO_r16_RS', true);

		String message;
		System.runAs(new User(Id = UserInfo.getUserId())) {
			Test.startTest();
			try {
				WD_BreCompiler.syncScenario(new HostPort(), String.valueOf(scenario), one());
			} catch (WD_Types.AppException ex) {
				message = ex.getMessage();
			}
			Test.stopTest();
		}

		System.assertEquals('no context definition on the rule library of DFO_r16_RS', message);
		System.assertEquals(0, fake.count('update'));
		System.assertEquals(0, fake.count('insert'));
	}

	@IsTest
	static void sameLogicReusesAnotherRuleset() {
		FakeStore fake = install();
		Id scenario = fid('a0S', 4);
		Id reuse = fid('a0R', 9);
		fake.scenario(scenario, fid('a0R', 4));
		fake.answer(
			'SELECT ScenarioRuleId, ConditionData',
			new List<Map<String, Object>>{
				new Map<String, Object>{ 'ScenarioRuleId' => fid('a0R', 8), 'ConditionData' => '' },
				new Map<String, Object>{ 'ScenarioRuleId' => reuse, 'ConditionData' => one() }
			}
		);
		fake.graph(reuse, fid('a0V', 9), fid('a0W', 9), fid('a0N', 9), ONE_VD, 'DFO_r9_RS', true);

		Test.startTest();
		String outcome = WD_BreCompiler.syncScenario(new HostPort(), String.valueOf(scenario), one());
		Test.stopTest();

		System.assertEquals('reused', outcome);
		System.assertEquals(2, fake.count('update ProductFulfillmentScenario'));
		String stamped = (String) fake.lastUpdate.get('ProductFulfillmentScenario').get('ConditionData');
		System.assertEquals(true, stamped.contains('DFO_r9_RS'), stamped);
	}

	@IsTest
	static void stepOwnedRuleSplitsOntoAnUnusedShell() {
		FakeStore fake = install();
		Id scenario = fid('a0S', 5);
		Id owned = fid('a0R', 1);
		Id shell = fid('a0R', 6);
		fake.scenario(scenario, owned);
		fake.answer('WHERE ExecuteOnRuleId = \'' + owned, rows(new Map<String, Object>{ 'Id' => fid('a0T', 1) }));
		fake.answer('SELECT ScenarioRuleId FROM', rows(new Map<String, Object>{ 'ScenarioRuleId' => owned }));
		fake.answer(
			'ExecuteOnRuleId != null',
			rows(new Map<String, Object>{ 'ExecuteOnRuleId' => owned, 'ResumeOnRuleId' => fid('a0R', 2) })
		);
		fake.answer(
			'LIKE',
			new List<Map<String, Object>>{
				new Map<String, Object>{ 'RulesetId' => owned, 'Ruleset.ApiName' => 'DFO_r1_RS' },
				new Map<String, Object>{ 'RulesetId' => null },
				new Map<String, Object>{ 'RulesetId' => fid('a0R', 3), 'Ruleset.ApiName' => 'DFO_0qD_RS' },
				new Map<String, Object>{ 'RulesetId' => fid('a0R', 4), 'Ruleset.ApiName' => 'DFO_x_ROR' },
				new Map<String, Object>{ 'RulesetId' => fid('a0R', 5), 'Ruleset.ApiName' => 'DFO_r5_RS' },
				new Map<String, Object>{ 'RulesetId' => fid('a0R', 5), 'Ruleset.ApiName' => 'DFO_r5_RS' },
				new Map<String, Object>{ 'RulesetId' => shell, 'Ruleset.ApiName' => 'DFO_r6_RS' }
			}
		);
		fake.libraryContext = 'ConsumerSalesContextExt';
		fake.graph(shell, fid('a0V', 6), fid('a0W', 6), fid('a0N', 6), null, 'DFO_r6_RS', true);

		Test.startTest();
		String outcome = WD_BreCompiler.syncScenario(new HostPort(), String.valueOf(scenario), one(), 'gk-1');
		Test.stopTest();

		System.assertEquals('split-synced', outcome);
		System.assertEquals(shell, fake.firstUpdate.get('ProductFulfillmentScenario').get('ScenarioRuleId'));
		System.assertEquals(1, fake.count('insert RuleCondition'));
	}

	@IsTest
	static void splitWithoutShellKeepsAMatchingRule() {
		FakeStore fake = install();
		Id scenario = fid('a0S', 7);
		Id ruleset = fid('a0R', 7);
		fake.scenario(scenario, ruleset);
		fake.answer(
			'WHERE ScenarioRuleId = \'' + ruleset,
			rows(new Map<String, Object>{ 'Id' => fid('a0S', 8), 'ConditionData' => cond('1', new List<String>{ 'STITags_Z|Equals|1|string' }) })
		);
		fake.graph(ruleset, fid('a0V', 7), fid('a0W', 7), fid('a0N', 7), ONE_VD, 'DFO_r7_RS', true);

		Test.startTest();
		String outcome = WD_BreCompiler.syncScenario(new HostPort(), String.valueOf(scenario), one());
		Test.stopTest();

		System.assertEquals('already-matches', outcome);
		System.assertEquals(0, fake.count('update'));
	}

	@IsTest
	static void hostOutcomesWhenNothingCanBeCompiled() {
		FakeStore fake = install();
		HostPort port = new HostPort();
		Id noRule = fid('a0S', 10);
		Id noGraph = fid('a0S', 11);
		Id noSnap = fid('a0S', 12);
		Id reserved = fid('a0S', 13);
		Id matches = fid('a0S', 14);
		fake.scenario(noRule, null);
		fake.scenario(noGraph, fid('a0R', 11));
		fake.scenario(noSnap, fid('a0R', 12));
		fake.graph(fid('a0R', 12), fid('a0V', 12), fid('a0W', 12), null, null, 'DFO_r12_RS', true);
		fake.scenario(reserved, fid('a0R', 13));
		fake.graph(fid('a0R', 13), fid('a0V', 13), fid('a0W', 13), fid('a0N', 13), null, 'DFO_0qD13_RS', true);
		fake.scenario(matches, fid('a0R', 14));
		fake.graph(fid('a0R', 14), fid('a0V', 14), fid('a0W', 14), fid('a0N', 14), ONE_VD, 'DFO_r14_RS', true);
		Id noRuleVersion = fid('a0S', 15);
		fake.scenario(noRuleVersion, fid('a0R', 15));
		fake.answer('WHERE RulesetId = \'' + fid('a0R', 15) + '\' AND Status', rows(new Map<String, Object>{ 'Id' => fid('a0V', 15) }));

		Test.startTest();
		String versionOnly = WD_BreCompiler.syncScenario(port, String.valueOf(noRuleVersion), one());
		String missingScenario = WD_BreCompiler.syncScenario(port, String.valueOf(fid('a0S', 99)), one());
		String noShell = WD_BreCompiler.syncScenario(port, String.valueOf(noRule), one());
		String graphless = WD_BreCompiler.syncScenario(port, String.valueOf(noGraph), one());
		String snapless = WD_BreCompiler.syncScenario(port, String.valueOf(noSnap), one());
		String reservedRule = WD_BreCompiler.syncScenario(port, String.valueOf(reserved), one());
		String matched = WD_BreCompiler.syncScenario(port, String.valueOf(matches), one());
		Test.stopTest();

		System.assertEquals('missing-graph', versionOnly);
		System.assertEquals('need-scenario', missingScenario);
		System.assertEquals('skip-no-shell', noShell);
		System.assertEquals('missing-graph', graphless);
		System.assertEquals('missing-graph', snapless);
		System.assertEquals('missing-graph', reservedRule);
		System.assertEquals('already-matches', matched);
		System.assertEquals('skip-compile', WD_BreCompiler.syncScenario(null, 'x', one()));
		System.assertEquals('need-scenario', WD_BreCompiler.syncScenario(port, '', one()));
	}

	@IsTest
	static void markStaleRulesComparesCompiledDetail() {
		FakeStore fake = install();
		Id good = fid('a0R', 1);
		Id stale = fid('a0R', 2);
		fake.answer(
			'RulesetId IN',
			new List<Map<String, Object>>{
				new Map<String, Object>{ 'Id' => fid('a0V', 1), 'RulesetId' => good },
				new Map<String, Object>{ 'Id' => fid('a0V', 2), 'RulesetId' => stale }
			}
		);
		fake.answer(
			'RulesetVersionId IN',
			new List<Map<String, Object>>{
				new Map<String, Object>{ 'RulesetVersionId' => fid('a0V', 1), 'VersionDetail' => ONE_VD },
				new Map<String, Object>{ 'RulesetVersionId' => fid('a0V', 2), 'VersionDetail' => ONE_VD.replace('"true"', '"false"') }
			}
		);
		Map<String, Object> empty = new Map<String, Object>{ 'ConditionData' => '' };
		Map<String, Object> unbound = new Map<String, Object>{ 'ConditionData' => one() };
		Map<String, Object> matching = new Map<String, Object>{ 'ConditionData' => one(), 'ScenarioRuleId' => good };
		Map<String, Object> drifted = new Map<String, Object>{ 'ConditionData' => one(), 'ScenarioRuleId' => stale };

		Test.startTest();
		WD_BreCompiler.markStaleRules(new HostPort(), new List<Map<String, Object>>{ empty, unbound, matching, drifted });
		FakeStore none = install();
		Map<String, Object> versionless = new Map<String, Object>{ 'ConditionData' => one(), 'ScenarioRuleId' => good };
		WD_BreCompiler.markStaleRules(new HostPort(), new List<Map<String, Object>>{ versionless });
		Test.stopTest();

		System.assertEquals(null, empty.get('_breMismatch'));
		System.assertEquals(true, unbound.get('_breMismatch'));
		System.assertEquals(null, matching.get('_breMismatch'));
		System.assertEquals(true, drifted.get('_breMismatch'));
		System.assertEquals(true, versionless.get('_breMismatch'), 'a rule with no version has nothing compiled');
		System.assertEquals(0, none.count('update'));
	}

	@IsTest
	static void compiledKeysDecodeEveryOperator() {
		List<String> conds = new List<String>();
		for (Integer code = 0; code <= 8; code++) {
			conds.add('{"ruleVariable":1,"operator":' + code + ',"value":"v","sequenceNumber":' + code + '}');
		}
		String detail =
			'{"variables":[{"id":1,"name":"STITags_A"}],"criteria":[{"conditionLogicType":1,"conditions":[' +
			String.join(conds, ',') +
			']}]}';
		List<String> keys = WD_BreCompiler.compiledKeys(detail);
		System.assertEquals(9, keys.size());
		System.assertEquals('STITags_A|Equals|v', keys[0]);
		System.assertEquals('STITags_A|NotEquals|v', keys[1]);
		System.assertEquals('STITags_A|Contains|v', keys[2]);
		System.assertEquals('STITags_A|StartsWith|v', keys[3]);
		System.assertEquals('STITags_A|GreaterThan|v', keys[4]);
		System.assertEquals('STITags_A|GreaterThanOrEqual|v', keys[5]);
		System.assertEquals('STITags_A|LessThan|v', keys[6]);
		System.assertEquals('STITags_A|LessThanOrEqual|v', keys[7]);
		System.assertEquals('STITags_A|IsNull|v', keys[8]);
		System.assertEquals('1OR2OR3OR4OR5OR6OR7OR8OR9', WD_BreCompiler.compiledLogic(detail));
		System.assertEquals('', WD_BreCompiler.compiledLogic('{"criteria":[]}'));
		System.assertEquals(0, WD_BreCompiler.compiledKeys('{"variables":[]}').size());
		System.assertEquals(0, WD_BreCompiler.parseDesired('{"Rules":[{"Criteria":null}]}').size());
		System.assertEquals(0, WD_BreCompiler.desiredKeys('[1]').size());
		System.assertEquals(0, WD_BreCompiler.logicKeys('{}').size());
		System.assertEquals(0, WD_BreCompiler.categoryKeys('{}').size());
	}

	@IsTest
	static void hostHasBreHonoursTheTestSwitch() {
		WD_BreCompiler.mockHostBre = false;
		System.assertEquals(false, WD_BreCompiler.hostHasBre());
		WD_BreCompiler.mockHostBre = true;
		System.assertEquals(true, WD_BreCompiler.hostHasBre());
		WD_BreCompiler.mockHostBre = null;
		System.assertEquals(Schema.getGlobalDescribe().containsKey('RulesetVersion'), WD_BreCompiler.hostHasBre());
	}

	@IsTest
	static void dbStoreRunsQueriesAndDml() {
		WD_BreCompiler.DbStore db = new WD_BreCompiler.DbStore();
		Test.startTest();
		Id configId = db.insertRow(
			'WD_Deployer_Config__c',
			new Map<String, Object>{ 'SetupOwnerId' => UserInfo.getOrganizationId(), 'OAuth_Consumer_Key__c' => 'ONE' }
		);
		db.updateRow('WD_Deployer_Config__c', configId, new Map<String, Object>{ 'OAuth_Consumer_Key__c' => 'TWO' });
		List<Map<String, Object>> found = db.query('SELECT Id, OAuth_Consumer_Key__c FROM WD_Deployer_Config__c');
		db.deleteRow(configId);
		Test.stopTest();
		System.assertEquals(1, found.size());
		System.assertEquals('TWO', found[0].get('OAuth_Consumer_Key__c'));
		System.assertEquals(0, db.query('SELECT Id FROM WD_Deployer_Config__c').size());
		Boolean threw = false;
		try {
			db.insertRow('WD_No_Such_Object__c', new Map<String, Object>());
		} catch (WD_Types.AppException ex) {
			threw = true;
		}
		System.assertEquals(true, threw);
	}

	class FakeStore implements WD_BreCompiler.BreStore {
		List<String> fragments = new List<String>();
		Map<String, List<Map<String, Object>>> results = new Map<String, List<Map<String, Object>>>();
		List<String> log = new List<String>();
		Map<String, Map<String, Object>> firstUpdate = new Map<String, Map<String, Object>>();
		Map<String, Map<String, Object>> lastUpdate = new Map<String, Map<String, Object>>();
		String libraryContext;
		Integer seq = 0;

		void answer(String fragment, List<Map<String, Object>> found) {
			fragments.add(fragment);
			results.put(fragment, found);
		}

		void scenario(Id scenarioId, Id rulesetId) {
			answer(
				'FROM ProductFulfillmentScenario WHERE Id = \'' + scenarioId,
				rows(new Map<String, Object>{ 'Id' => scenarioId, 'ScenarioRuleId' => rulesetId })
			);
		}

		void graph(Id rulesetId, Id versionId, Id ruleVersionId, Id snapId, String detail, String api, Boolean active) {
			answer(
				'WHERE RulesetId = \'' + rulesetId + '\'' + (active ? ' AND Status' : ' LIMIT'),
				rows(new Map<String, Object>{ 'Id' => versionId })
			);
			answer(
				'WHERE RulesetVersionId = \'' + versionId,
				rows(
					new Map<String, Object>{
						'Id' => ruleVersionId,
						'VersionDetail' => detail,
						'LatestRuleVersionSnapshotId' => snapId,
						'RuleLibraryVersionSnapshot.RuleLibraryVersion.RuleLibrary.ContextDefinitionName' => libraryContext
					}
				)
			);
			answer(
				'FROM Ruleset WHERE Id = \'' + rulesetId,
				rows(new Map<String, Object>{ 'ApiName' => api, 'Name' => 'DFO_r' + String.valueOf(rulesetId).substring(13, 15).removeStart('0') + '_RS' })
			);
		}

		Integer count(String prefix) {
			Integer n = 0;
			for (String entry : log) {
				if (entry.startsWith(prefix)) {
					n++;
				}
			}
			return n;
		}

		public List<Map<String, Object>> query(String soql) {
			for (String fragment : fragments) {
				if (soql.contains(fragment)) {
					return results.get(fragment);
				}
			}
			return new List<Map<String, Object>>();
		}

		public Id insertRow(String objectApi, Map<String, Object> fields) {
			seq++;
			log.add('insert ' + objectApi);
			return fid('a0Z', seq);
		}

		public void updateRow(String objectApi, Id recordId, Map<String, Object> fields) {
			log.add('update ' + objectApi + ' ' + recordId);
			if (!firstUpdate.containsKey(objectApi)) {
				firstUpdate.put(objectApi, fields);
			}
			lastUpdate.put(objectApi, fields);
		}

		public void deleteRow(Id recordId) {
			log.add('delete ' + recordId);
		}
	}

	class HostPort implements WD_OrgPort {
		public List<Map<String, Object>> query(String soql) {
			return new List<Map<String, Object>>();
		}

		public String createRecord(String objectApi, Map<String, Object> fields) {
			return null;
		}

		public void updateRecord(String objectApi, String recordId, Map<String, Object> fields) {
			return;
		}

		public void deleteRecord(String objectApi, String recordId) {
			return;
		}

		public Boolean isHost() {
			return true;
		}

		public Set<String> fieldNames(String objectApi) {
			return new Set<String>();
		}

		public Set<String> writableFields(String objectApi, Boolean forCreate) {
			return new Set<String>();
		}
	}
}
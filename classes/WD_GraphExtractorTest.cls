/**
 * Tests for workspace graph extraction: name fallback, describe filtering, group names and catalog codes.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-06
 * @group P2O Team
 */
@IsTest
private class WD_GraphExtractorTest {
    static List<Map<String, Object>> rows(Map<String, Object> row) {
        return new List<Map<String, Object>>{ row };
    }

    static WD_RoutePort port() {
        WD_RoutePort port = new WD_RoutePort()
            .answer('FROM FulfillmentWorkspace WHERE Name', new List<Map<String, Object>>())
            .answer(
                'FROM FulfillmentWorkspaceItem WHERE FulfillmentWorkspaceId',
                rows(new Map<String, Object>{ 'Id' => 'I1', 'FulfillmentStepDefinitionGroupId' => 'G1', 'FulfillmentStepDefinitionGroup.Name' => 'Lane' })
            )
            .answer('FROM FulfillmentWorkspaceItem WHERE FulfillmentWorkspace.Name', new List<Map<String, Object>>())
            .answer('FROM FulfillmentWorkspace', rows(new Map<String, Object>{ 'Id' => 'W1', 'Name' => 'wml ' }))
            .answer('FROM FulfillmentStepDefinitionGroup WHERE Id IN', rows(new Map<String, Object>{ 'Id' => 'G1', 'Name' => 'Lane' }))
            .answer(
                'FROM FulfillmentStepDefinition WHERE StepDefinitionGroupId IN',
                new List<Map<String, Object>>{
                    new Map<String, Object>{ 'Id' => 'S1', 'StepDefinitionGroupId' => 'G1' },
                    new Map<String, Object>{ 'Id' => 'S2', 'StepDefinitionGroupId' => 'G9' }
                }
            )
            .answer('FROM FulfillmentStepDependencyDef', rows(new Map<String, Object>{ 'Id' => 'D1', 'FulfillmentStepDefinitionId' => 'S1' }))
            .answer(
                'FROM ProductFulfillmentScenario WHERE FulfillmentStepDefnGroupId IN',
                rows(
                    new Map<String, Object>{
                        'Id' => 'P1',
                        'FulfillmentStepDefnGroup.Name' => 'Lane',
                        'Product.ProductCode' => 'P-1',
                        'ProductClassification.Code' => 'C-1'
                    }
                )
            )
            .answer('FROM Product2 WHERE ProductCode IN', rows(new Map<String, Object>{ 'ProductCode' => 'P-1' }))
            .answer('FROM ProductClassification WHERE Code IN', rows(new Map<String, Object>{ 'Code' => '' }));
        port.fields.put('FulfillmentStepDefinition', new Set<String>{ 'id', 'name', 'stepdefinitiongroupid', 'scope' });
        return port;
    }

    @IsTest
    static void extractFallsBackToANameMatchAndStampsGroups() {
        WD_RoutePort port = port();
        Test.startTest();
        WD_GraphExtractor.Graph graph = WD_GraphExtractor.extract(port, 'WML');
        WD_GraphExtractor.Graph target = new WD_GraphExtractor.Graph();
        WD_GraphExtractor.loadCatalogCodes(port, graph, target);
        Test.stopTest();
        System.assertEquals('W1', graph.workspace.get('Id'));
        System.assertEquals(1, graph.items.size());
        System.assertEquals('Lane', graph.steps[0].get('_group'));
        System.assertEquals('', graph.steps[1].get('_group'));
        System.assertEquals('Lane', graph.scenarios[0].get('_group'));
        System.assertEquals(1, graph.dependencies.size());
        System.assertEquals(true, graph.missingStepFields.contains('ExecuteOnRuleId'));
        System.assertEquals(false, graph.missingStepFields.contains('StepDefinitionGroup.Name'));
        System.assertEquals(new Set<String>{ 'p-1' }, target.productCodes);
        System.assertEquals(0, target.classificationCodes.size());
    }

    @IsTest
    static void catalogLookupFailureLeavesCodesUnknown() {
        WD_RoutePort port = port();
        port.failing.add('FROM Product2');
        WD_GraphExtractor.Graph src = new WD_GraphExtractor.Graph();
        src.scenarios.add(new Map<String, Object>{ 'Product.ProductCode' => 'P-1' });
        WD_GraphExtractor.Graph target = new WD_GraphExtractor.Graph();
        target.productCodes = new Set<String>();
        WD_GraphExtractor.loadCatalogCodes(port, src, target);
        System.assertEquals(null, target.productCodes);
        System.assertEquals(null, target.classificationCodes);
    }

    @IsTest
    static void describeFilteringAndMissingWorkspaces() {
        WD_RoutePort port = new WD_RoutePort();
        port.fields.put('FulfillmentWorkspace', new Set<String>{ 'zzz' });
        String error;
        try {
            WD_GraphExtractor.extract(port, 'WML');
        } catch (WD_Types.AppException ex) {
            error = ex.getMessage();
        }
        System.assertEquals('No queryable fields on FulfillmentWorkspace', error);
        System.assertEquals(0, WD_GraphExtractor.workspaceNames(null).size());
        System.assertEquals(0, WD_GraphExtractor.keepFields(new Set<String>{ 'id' }, null).size());
        System.assertEquals(
            new List<String>{ 'Id', 'Owner.Name' },
            WD_GraphExtractor.keepFields(new Set<String>{ 'id', 'ownerid' }, new List<String>{ '', 'Id', 'Owner.Name', 'Parent.Name', 'Other' })
        );
        System.assertEquals(null, WD_GraphExtractor.extractOptional(new WD_RoutePort(), 'Nope').workspace);
    }
}
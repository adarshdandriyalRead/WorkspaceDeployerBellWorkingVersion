/**
 * Rule to context definition lookup: exact on a host with BRE, inferred elsewhere.
 *
 * @author Adarsh Dandriyal
 * @date 2026-11-27
 * @group P2O Team
 */
@IsTest
private class WD_RuleContextTest {
    static final String CSC = 'ConsumerSalesContextExt';
    static final String ARC = 'AssetRecoveryCtx';

    /** @description Host port with canned rule version rows. */
    class HostPort implements WD_OrgPort {
        List<Map<String, Object>> rulesetVersions = new List<Map<String, Object>>();
        List<Map<String, Object>> ruleVersions = new List<Map<String, Object>>();
        Boolean fail = false;

        public List<Map<String, Object>> query(String soql) {
            if (fail && soql.contains('FROM RulesetVersion')) {
                throw new WD_Types.AppException('RulesetVersion not readable');
            }
            if (soql.contains('FROM RulesetVersion')) {
                return rulesetVersions;
            }
            if (soql.contains('FROM RuleVersion')) {
                return ruleVersions;
            }
            return new List<Map<String, Object>>();
        }
        public String createRecord(String objectApi, Map<String, Object> values) {
            return null;
        }
        public void updateRecord(String objectApi, String recordId, Map<String, Object> values) {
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

        HostPort version(String versionId, String rulesetId, String status) {
            rulesetVersions.add(new Map<String, Object>{ 'Id' => versionId, 'RulesetId' => rulesetId, 'Status' => status });
            return this;
        }

        HostPort rule(String versionId, String field, String def) {
            ruleVersions.add(new Map<String, Object>{ 'RulesetVersionId' => versionId, field => def });
            return this;
        }
    }

    static Map<String, WD_RuleContext.Rule> rules() {
        return new Map<String, WD_RuleContext.Rule>{
            'stepA|Execution rule' => new WD_RuleContext.Rule('rsA', new Set<String>{ 'Suppress__c' }),
            'stepB|Execution rule' => new WD_RuleContext.Rule('rsB', null),
            'stepC|Execution rule' => new WD_RuleContext.Rule('rsC', new Set<String>{ 'Suppress__c' })
        };
    }

    /** @description The active rule version's library context wins over an inactive one, in any row order. */
    @IsTest
    static void hostReadsTheRuleVersion() {
        WD_BreCompiler.mockHostBre = true;
        String versionField = 'RuleLibraryVersionSnapshot.RuleLibraryVersion.ContextDefinitionName';
        String libraryField = 'RuleLibraryVersionSnapshot.RuleLibraryVersion.RuleLibrary.ContextDefinitionName';
        HostPort port = new HostPort()
            .version('v2', 'rsA', 'Active')
            .version('v1', 'rsA', 'Inactive')
            .version('v3', 'rsB', 'Draft')
            .rule('v2', versionField, CSC)
            .rule('v1', versionField, 'SalesTransactionContextExt')
            .rule('v3', libraryField, ARC);
        Test.startTest();
        Map<String, String> defs = WD_RuleContext.resolve(port, rules(), new Map<String, Set<String>>());
        Test.stopTest();
        System.assertEquals(CSC, defs.get('stepA|Execution rule'));
        System.assertEquals(ARC, defs.get('stepB|Execution rule'));
        System.assertEquals(false, defs.containsKey('stepC|Execution rule'), 'no rule version and no library read');
    }

    /** @description A host without readable rule versions leaves every rule to inference. */
    @IsTest
    static void unreadableRuleVersionsAreSkipped() {
        WD_BreCompiler.mockHostBre = true;
        HostPort port = new HostPort().version('v1', 'rsA', 'Active');
        port.fail = true;
        System.assert(WD_RuleContext.exactContexts(port, new Set<String>{ 'rsA' }).isEmpty());
        WD_BreCompiler.mockHostBre = false;
        System.assert(WD_RuleContext.exactContexts(new HostPort(), new Set<String>{ 'rsA' }).isEmpty());
        System.assert(WD_RuleContext.resolve(null, rules(), null).isEmpty());
    }

    /** @description REST dates, Apex dates, blanks and junk. */
    @IsTest
    static void datesParse() {
        System.assertEquals(
            Datetime.newInstanceGmt(2026, 11, 25, 9, 43, 36),
            WD_RuleContext.toDatetime('2026-11-25T09:43:36.000+0000')
        );
        Datetime now = Datetime.now();
        System.assertEquals(now, WD_RuleContext.toDatetime(now));
        System.assertEquals(null, WD_RuleContext.toDatetime(null));
        System.assertEquals(null, WD_RuleContext.toDatetime(''));
        System.assertEquals(null, WD_RuleContext.toDatetime('not a date'));
    }
}
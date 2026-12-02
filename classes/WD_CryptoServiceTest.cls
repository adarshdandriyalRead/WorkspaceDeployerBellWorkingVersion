/**
 * Tests for token encryption and record helpers.
 *
 * @author Adarsh Dandriyal
 * @date 2026-09-23
 * @group P2O Team
 */
@IsTest
private class WD_CryptoServiceTest {
    /**
     * @description Admin used by runAs.
     */
    @TestSetup
    static void setup() {
        TestDataFactory.createAndInsertTestUser(Constants.PROFILE_SYSTEM_ADMIN);
    }

    static User admin() {
        return [
            SELECT Id
            FROM User
            WHERE Profile.Name = :Constants.PROFILE_SYSTEM_ADMIN AND IsActive = true
            ORDER BY CreatedDate DESC
            LIMIT 1
        ];
    }

    /**
     * @description Encrypt then decrypt returns the original secret.
     */
    @IsTest
    static void encryptRoundTrip() {
        System.runAs(admin()) {
            String plain = 'session-token-value';
            String cipher = WD_OrgGateway.encrypt(plain);
            System.assertNotEquals(plain, cipher, 'cipher should not equal plaintext');
            System.assertEquals(plain, WD_OrgGateway.decrypt(cipher), 'round trip');
            System.assertEquals('', WD_OrgGateway.encrypt(''), 'blank encrypt');
            System.assertEquals('', WD_OrgGateway.decrypt(''), 'blank decrypt');
        }
    }

    /**
     * @description Record util quoting, fingerprints, and flatten.
     */
    @IsTest
    static void recordUtilHelpers() {
        System.runAs(admin()) {
            System.assert(WD_RecordUtil.soqlQuote('O\'Brien').startsWith('\''), 'quoted');
            System.assertEquals('rma workspace', WD_RecordUtil.normKey(' RMA Workspace '));
            System.assertEquals(true, WD_RecordUtil.valuesEqual(null, ''));
            System.assertEquals(true, WD_RecordUtil.valuesEqual(true, 'true'));
            System.assertEquals(false, WD_RecordUtil.valuesEqual('a', 'b'));
            String fp = WD_RecordUtil.conditionFingerprint('{"id":"001000000000001AAA","apiName":"DFO_abc"}');
            System.assert(fp.contains('<<SF_ID>>'), 'ids stripped');
            Map<String, Object> nested = new Map<String, Object>{
                'attributes' => new Map<String, Object>{ 'type' => 'Account' },
                'Id' => '001xx',
                'Group' => new Map<String, Object>{ 'Name' => 'Shipping', 'attributes' => 'x' },
                'FulfillmentStepDefinition' => new Map<String, Object>{
                    'Name' => 'Wait FOrder To Receive IT/D',
                    'StepDefinitionGroup' => new Map<String, Object>{
                        'attributes' => new Map<String, Object>{ 'type' => 'FulfillmentStepDefinitionGroup' },
                        'Name' => 'Recovery'
                    }
                }
            };
            Map<String, Object> flat = WD_RecordUtil.flatten(nested);
            System.assertEquals('Shipping', flat.get('Group.Name'));
            System.assertEquals('Recovery', flat.get('FulfillmentStepDefinition.StepDefinitionGroup.Name'));
            System.assertEquals(false, flat.containsKey('FulfillmentStepDefinition.StepDefinitionGroup'), 'nested map is flattened');
            List<String> ids = new List<String>();
            for (Integer i = 0; i < 101; i++) {
                ids.add('id' + i);
            }
            System.assertEquals(2, WD_RecordUtil.chunkIds(ids).size(), 'chunk');
            System.assert(WD_RecordUtil.inClause(new List<String>{ 'a' }).contains('a'));
        }
    }

    /**
     * @description Access helper throws on null type.
     */
    @IsTest
    static void accessRejectsNull() {
        System.runAs(admin()) {
            try {
                WD_RecordUtil.assertRead(null);
                System.assert(false, 'should throw');
            } catch (WD_Types.AppException ex) {
                System.assert(ex.getMessage().contains('No read'), ex.getMessage());
            }
        }
    }
}
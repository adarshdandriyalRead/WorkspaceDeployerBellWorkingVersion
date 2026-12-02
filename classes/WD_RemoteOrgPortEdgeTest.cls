/**
 * Error and edge paths of the remote-org REST port.
 *
 * @author Adarsh Dandriyal
 * @date 2026-10-06
 * @group P2O Team
 */
@IsTest
private class WD_RemoteOrgPortEdgeTest {
    static final String DESCRIBE =
        '{"fields":[{"name":"Id","updateable":true,"createable":false},{"name":"Name","createable":true,"updateable":true},' +
        '"skip",{"name":""},{"name":"ConditionData","createable":true,"updateable":true}]}';

    static WD_RemoteOrgPort port(WD_HttpRouteMock mock) {
        Test.setMock(HttpCalloutMock.class, mock);
        return new WD_RemoteOrgPort('WD_Target', 'tok', '67.0');
    }

    static String thrown(Callable action) {
        try {
            action.call('run', null);
        } catch (Exception ex) {
            return ex.getMessage();
        }
        return null;
    }

    @IsTest
    static void lightningActionsNeedAnInstanceUrl() {
        Test.setMock(HttpCalloutMock.class, new WD_HttpRouteMock());
        WD_RemoteOrgPort bare = new WD_RemoteOrgPort('WD_Target', 'tok', 'abc');
        System.assertEquals(null, bare.lightningRuleKeys(new List<String>{ 'x' }));
        System.assertEquals(true, thrown(new Act(bare, 'step')).contains('no Instance URL'));
        System.assertEquals(true, thrown(new Act(bare, 'mint')).contains('no Instance URL'));
        System.assertEquals(true, thrown(new Act(bare, 'sync')).contains('no Instance URL'));
    }

    @IsTest
    static void writeErrorsCarryTheRemoteMessage() {
        WD_HttpRouteMock mock = new WD_HttpRouteMock()
            .route('GET', '/describe', 200, DESCRIBE)
            .route('POST', '/sobjects/Account/', 400, '[{"message":"bad create"}]')
            .route('PATCH', '/sobjects/Account/001', 400, 'oops')
            .route('DELETE', '/sobjects/Account/001A', 204, '')
            .route('DELETE', '/sobjects/Account/001B', 400, '')
            .route('POST', '/sobjects/Contact/', 201, '[]');
        WD_RemoteOrgPort remote = port(mock);
        Test.startTest();
        String created = thrown(new Act(remote, 'create'));
        String updated = thrown(new Act(remote, 'update'));
        remote.deleteRecord('Account', '001A');
        String deleted = thrown(new Act(remote, 'delete'));
        String noId = remote.createRecord('Contact', new Map<String, Object>{ 'Name' => 'x' });
        Test.stopTest();
        System.assertEquals('create Account: bad create', created);
        System.assertEquals('update Account: oops', updated);
        System.assertEquals('Remote delete Account failed', deleted);
        System.assertEquals(null, noId);
        System.assertEquals(1, mock.count('DELETE callout:WD_Target/services/data/v67.0/sobjects/Account/001A'));
        System.assertEquals(true, remote.fieldNames('Account').contains('conditiondata'));
        System.assertEquals(false, remote.fieldNames('Account').contains(''));
    }

    @IsTest
    static void collectionsReportSessionAndHttpErrors() {
        WD_HttpRouteMock mock = new WD_HttpRouteMock()
            .route('GET', '/describe', 200, DESCRIBE)
            .route('POST', '/composite/sobjects', 401, '')
            .route('PATCH', '/composite/sobjects', 400, '[{"message":"bad patch"}]')
            .route('DELETE', '/composite/sobjects', 200, '[{"id":"001A","success":true},{"id":"001B","success":false,"errors":[{"message":"locked"}]}]');
        WD_RemoteOrgPort remote = port(mock);
        List<Map<String, Object>> rows = new List<Map<String, Object>>{ new Map<String, Object>{ 'Id' => '001A', 'Name' => 'x' } };
        Test.startTest();
        String expired = thrown(new Act(remote, 'saveCreate', rows));
        String patch = thrown(new Act(remote, 'saveUpdate', rows));
        List<Map<String, Object>> deleted = remote.deleteMany(new List<String>{ '001A', '001B' });
        Test.stopTest();
        System.assertEquals(true, expired.contains('session expired'), expired);
        System.assertEquals('update Account: bad patch', patch);
        System.assertEquals(2, deleted.size());
        System.assertEquals('locked', deleted[1].get('message'));
        System.assertEquals(0, remote.ingestMany('Account', 'update', null).size());
        System.assertEquals(0, remote.saveMany('Account', null, true).size());
        System.assertEquals(0, remote.deleteMany(null).size());
    }

    @IsTest
    static void describeAndQuerySessionErrors() {
        WD_HttpRouteMock mock = new WD_HttpRouteMock()
            .route('GET', '/describe', 401, '')
            .route('GET', 'FROM Broken', 500, '[{"message":"MALFORMED_QUERY"}]');
        WD_RemoteOrgPort remote = port(mock);
        Test.startTest();
        String describe = thrown(new Act(remote, 'describe'));
        String query = thrown(new Act(remote, 'query', 'SELECT Id FROM Broken'));
        Test.stopTest();
        System.assertEquals(true, describe.contains('session expired'), describe);
        System.assertEquals('query: MALFORMED_QUERY', query);
    }

    @IsTest
    static void queriesFollowNextRecordsUrl() {
        WD_HttpRouteMock mock = new WD_HttpRouteMock()
            .route('POST', '/composite/batch', 200,
                '{"results":[{"statusCode":200,"result":{"done":false,"records":[{"Id":"a1"}],' +
                '"nextRecordsUrl":"https://x.my.salesforce.com/services/data/v67.0/query/01g-2000"}}]}')
            .route('GET', '/query/01g-2000', 200, '{"done":true,"records":[{"Id":"a2"}]}')
            .route('GET', 'FROM Open', 200, '{"done":false}')
            .route('GET', 'FROM Empty', 200, '{"done":true}');
        WD_RemoteOrgPort remote = port(mock);
        Test.startTest();
        List<List<Map<String, Object>>> many = remote.queryMany(new List<String>{ 'SELECT Id FROM Paged' });
        List<Map<String, Object>> open = remote.query('SELECT Id FROM Open');
        List<Map<String, Object>> empty = remote.query('SELECT Id FROM Empty');
        Test.stopTest();
        System.assertEquals(2, many[0].size());
        System.assertEquals('a2', many[0][1].get('Id'));
        System.assertEquals(1, mock.count('GET callout:WD_Target/services/data/v67.0/query/01g-2000'));
        System.assertEquals(0, open.size());
        System.assertEquals(0, empty.size());
        System.assertEquals(0, remote.queryMany(null).size());
    }

    @IsTest
    static void batchFallbacksAndPrefetchSkips() {
        WD_HttpRouteMock mock = new WD_HttpRouteMock()
            .route('POST', '/composite/batch', 200, '{"results":["bad",{"statusCode":200,"result":' + DESCRIBE + '}]}')
            .andThen(200, 'not json')
            .andThen(401, '');
        WD_RemoteOrgPort remote = port(mock);
        Test.startTest();
        remote.prefetchDescribes(new List<String>{ 'Account', '', 'Account', 'Contact' });
        remote.prefetchDescribes(new List<String>{ 'Lead', 'Case' });
        remote.prefetchDescribes(new List<String>{ 'Opportunity' });
        String expired = thrown(new Act(remote, 'prefetch'));
        Test.stopTest();
        System.assertEquals(true, remote.fieldNames('Contact').contains('name'));
        System.assertEquals(true, expired.contains('session expired'), expired);
        System.assertEquals(3, mock.count('POST'));
    }

    @IsTest
    static void ingestStopsAtEachFailedStep() {
        List<String> messages = new List<String>();
        List<WD_HttpRouteMock> mocks = new List<WD_HttpRouteMock>{
            ingest(400, '[{"message":"no create"}]', 201, 204, '{}', ''),
            ingest(200, '{}', 201, 204, '{}', ''),
            ingest(200, '{"id":"750J"}', 400, 204, '{}', ''),
            ingest(200, '{"id":"750J"}', 201, 400, '{}', ''),
            ingest(200, '{"id":"750J"}', 201, 204, '{"state":"Failed","numberRecordsFailed":"2"}', 'sf__Error\nbad row'),
            ingest(200, '{"id":"750J"}', 201, 204, '{"state":"JobComplete","numberRecordsFailed":""}', '')
        };
        Test.startTest();
        for (WD_HttpRouteMock mock : mocks) {
            messages.add(thrown(new Act(port(mock), 'ingestInsert')));
        }
        WD_HttpRouteMock poll = new WD_HttpRouteMock()
            .route('GET', '/describe', 200, DESCRIBE)
            .route('POST', '/jobs/ingest', 200, '{"id":"750J"}')
            .route('PUT', '/batches', 201, '')
            .route('PATCH', '/jobs/ingest/750J', 204, '')
            .route('GET', '/jobs/ingest/750J', 500, '[{"message":"poll down"}]');
        messages.add(thrown(new Act(port(poll), 'ingestInsert')));
        Test.stopTest();
        System.assertEquals('ingest create Account: no create', messages[0]);
        System.assertEquals('ingest create Account returned no job id', messages[1]);
        System.assertEquals('Remote ingest upload Account failed', messages[2]);
        System.assertEquals('Remote ingest close Account failed', messages[3]);
        System.assertEquals('ingest Account Failed: sf__Error\nbad row', messages[4]);
        System.assertEquals('Remote ingest results Account failed', messages[5]);
        System.assertEquals('ingest poll: poll down', messages[6]);
    }

    @IsTest
    static void ingestReadsQuotedCsvIds() {
        WD_HttpRouteMock mock = ingest(
            200,
            '{"id":"750J"}',
            201,
            204,
            '{"state":"JobComplete","numberRecordsFailed":0.0}',
            '',
            200,
            '"Name","Note"\r\n"1axA","say ""hi"", ok"\r\n\r\n'
        );
        WD_HttpRouteMock none = ingest(200, '{"id":"750J"}', 201, 204, '{"state":"JobComplete"}', '', 200, '');
        Test.startTest();
        String first = port(mock).ingestInsert('Account', new Map<String, Object>{ 'Name' => 'a "q"' });
        String missing = thrown(new Act(port(none), 'ingestInsert'));
        Test.stopTest();
        System.assertEquals('1axA', first);
        System.assertEquals('ingest insert Account returned no Id', missing);
    }

    static WD_HttpRouteMock ingest(Integer createStatus, String createBody, Integer putStatus, Integer closeStatus, String job, String failed) {
        return ingest(createStatus, createBody, putStatus, closeStatus, job, failed, 500, '');
    }

    static WD_HttpRouteMock ingest(
        Integer createStatus,
        String createBody,
        Integer putStatus,
        Integer closeStatus,
        String job,
        String failed,
        Integer okStatus,
        String okBody
    ) {
        return new WD_HttpRouteMock()
            .route('GET', '/describe', 200, DESCRIBE)
            .route('POST', '/jobs/ingest', createStatus, createBody)
            .route('PUT', '/batches', putStatus, '')
            .route('PATCH', '/jobs/ingest/750J', closeStatus, '')
            .route('GET', 'failedResults', 200, failed)
            .route('GET', 'successfulResults', okStatus, okBody)
            .route('GET', '/jobs/ingest/750J', 200, job);
    }

    class Act implements Callable {
        final WD_RemoteOrgPort remote;
        final String what;
        final Object arg;

        Act(WD_RemoteOrgPort remote, String what) {
            this(remote, what, null);
        }

        Act(WD_RemoteOrgPort remote, String what, Object arg) {
            this.remote = remote;
            this.what = what;
            this.arg = arg;
        }

        public Object call(String action, Map<String, Object> args) {
            Map<String, Object> named = new Map<String, Object>{ 'Name' => 'x' };
            switch on what {
                when 'step' {
                    return remote.syncStepRule('x', '{}', false);
                }
                when 'mint' {
                    return remote.mintScenarioRule('x', '{}');
                }
                when 'sync' {
                    return remote.syncScenarioRule('x', '{}');
                }
                when 'create' {
                    return remote.createRecord('Account', named);
                }
                when 'update' {
                    remote.updateRecord('Account', '001', named);
                }
                when 'delete' {
                    remote.deleteRecord('Account', '001B');
                }
                when 'saveCreate' {
                    return remote.saveMany('Account', (List<Map<String, Object>>) arg, true);
                }
                when 'saveUpdate' {
                    return remote.saveMany('Account', (List<Map<String, Object>>) arg, false);
                }
                when 'describe' {
                    return remote.fieldNames('Account');
                }
                when 'query' {
                    return remote.query((String) arg);
                }
                when 'prefetch' {
                    remote.prefetchDescribes(new List<String>{ 'Task', 'Event' });
                }
                when else {
                    return remote.ingestInsert('Account', named);
                }
            }
            return null;
        }
    }
}
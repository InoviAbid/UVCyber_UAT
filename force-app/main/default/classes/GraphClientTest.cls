@IsTest
private class GraphClientTest {
    private static final String SHARE_LINK = 'https://uvcpoc.sharepoint.com/:x:/s/Bids/EaMockStateRfpLink';

    /** Real-mode client (Http + Test.setMock), so the real callout path is exercised. */
    private static GraphClient realClient() {
        Test.setMock(HttpCalloutMock.class, new GraphMock());
        return new GraphClient(null);
    }

    @IsTest
    static void encodesShareUrlLikeMicrosoftExample() {
        // Example from the Graph "Accessing shared driveItems" documentation.
        String url = 'https://onedrive.live.com/redir?resid=1231244193912!12&authKey=1201919!12921!1';
        Assert.areEqual('u!aHR0cHM6Ly9vbmVkcml2ZS5saXZlLmNvbS9yZWRpcj9yZXNpZD0xMjMxMjQ0MTkzOTEyITEyJmF1dGhLZXk9MTIwMTkxOSExMjkyMSEx',
            GraphClient.encodeShareUrl(url));
    }

    @IsTest
    static void encodesPathSegments() {
        Assert.areEqual('Vendor%20Response', GraphClient.enc('Vendor Response'));
        Assert.areEqual('b!MOCK', GraphClient.enc('b!MOCK'));
        Assert.areEqual('C5:C14', GraphClient.enc('C5:C14'));
    }

    @IsTest
    static void resolvesShareLinkToDriveItem() {
        GraphClient g = realClient();
        Test.startTest();
        GraphClient.DriveItem d = g.resolveShareLink(SHARE_LINK);
        GraphClient.DriveItem again = g.getItem(d.driveId, d.id);
        Test.stopTest();
        Assert.areEqual('01MOCKSTATERFPITEM', d.id);
        Assert.areEqual('b!MOCKBIDSDRIVE', d.driveId);
        Assert.areEqual('01MOCKSTATERFPFOLDER', d.parentId);
        Assert.areEqual('TU9DS1NUQVRFUkZQSEFTSDE=', d.quickXorHash);
        Assert.areEqual(48213L, d.size);
        Assert.isTrue(d.name.endsWith('.xlsx'));
        Assert.areEqual(d.quickXorHash, again.quickXorHash);
        Assert.isFalse(g.isMock());
    }

    @IsTest
    static void readsWorksheetsAndUsedRange() {
        GraphClient g = realClient();
        Test.startTest();
        List<String> sheets = g.listWorksheets('b!MOCKBIDSDRIVE', '01MOCKSTATERFPITEM');
        GraphClient.UsedRange r = g.usedRange('b!MOCKBIDSDRIVE', '01MOCKSTATERFPITEM', 'Vendor Response');
        Test.stopTest();

        Assert.areEqual(new List<String>{ 'Vendor Response', 'Pricing', 'Lists' }, sheets);
        Assert.areEqual(new List<String>{ 'Vendor Response', 'Pricing' }, g.listVisibleWorksheets('b!MOCKBIDSDRIVE', '01MOCKSTATERFPITEM'));
        Assert.areEqual('\'Vendor Response\'!A1:F19', r.address);
        Assert.areEqual(19, r.values.size());
        Assert.areEqual('Item #', r.values[3][0]);
        Assert.areEqual('1.2', r.values[6][0]);
    }

    @IsTest
    static void mockHasNoDataValidationRouteLikeRealGraph() {
        // Graph's workbookRange (v1.0 and beta) has no dataValidation property. The mock must not
        // pretend otherwise, or tests would hide the gap.
        GraphClient g = realClient();
        HttpRequest req = new HttpRequest();
        req.setMethod('GET');
        req.setEndpoint(GraphClient.BASE + '/drives/b!MOCKBIDSDRIVE/items/01MOCKSTATERFPITEM/workbook/worksheets/Vendor%20Response/range(address=\'C7\')/dataValidation');
        Assert.areEqual(404, new GraphMock().respond(req).getStatusCode());
    }

    @IsTest
    static void downloadsFileThroughRedirectAndReadsDropdowns() {
        GraphClient g = realClient();
        Test.startTest();
        GraphClient.DriveItem d = g.resolveShareLink(SHARE_LINK);
        Blob file = g.downloadContent(d.driveId, d.id, d.size);
        Test.stopTest();

        XlsxValidations.Result v = XlsxValidations.read(file);
        List<String> cpcnc = new List<String>{ 'C', 'PC', 'NC' };
        Assert.areEqual(cpcnc, v.allowedValues('Vendor Response', 'C7'), 'inline list');
        Assert.areEqual(cpcnc, v.allowedValues('Vendor Response', 'C10'), 'inline list');
        Assert.areEqual(cpcnc, v.allowedValues('Vendor Response', 'C14'), 'list on the hidden Lists sheet');
        Assert.isNull(v.allowedValues('Vendor Response', 'D7'));
        Assert.isNull(v.allowedValues('Pricing', 'C7'));
    }

    @IsTest
    static void downloadRefusesFilesOver12Mb() {
        GraphClient g = realClient();
        try {
            g.downloadContent('d', 'i', 13L * 1024 * 1024);
            Assert.fail('Expected TOO_LARGE');
        } catch (GraphClient.GraphException e) {
            Assert.areEqual('TOO_LARGE', e.code);
        }
    }

    @IsTest
    static void downloadHandlesDirectBodyAndMissingLocation() {
        HttpResponse direct = new HttpResponse();
        direct.setStatusCode(200);
        direct.setBodyAsBlob(Blob.valueOf('bytes'));
        Test.setMock(HttpCalloutMock.class, new FixedResponse(direct));
        Assert.areEqual('bytes', new GraphClient(null).downloadContent('d', 'i', null).toString());

        HttpResponse noLocation = new HttpResponse();
        noLocation.setStatusCode(302);
        GraphClient g = new GraphClient(new FixedResponse(noLocation));
        try {
            g.downloadContent('d', 'i', 10L);
            Assert.fail('Expected GRAPH_ERROR');
        } catch (GraphClient.GraphException e) {
            Assert.areEqual('GRAPH_ERROR', e.code);
        }
    }

    @IsTest
    static void copiesFileAndPollsMonitorUntilDone() {
        GraphClient g = realClient();
        GraphMock.copyPollsBeforeDone = 1;
        Test.startTest();
        String monitor = g.startCopy('b!MOCKBIDSDRIVE', '01MOCKSTATERFPITEM', '01MOCKSTATERFPFOLDER', 'Attachment C - UVC Response.xlsx');
        GraphClient.CopyStatus first = g.checkCopy(monitor);
        GraphClient.CopyStatus second = g.checkCopy(monitor);
        GraphClient.DriveItem copy = g.getItem('b!MOCKBIDSDRIVE', second.resourceId);
        Test.stopTest();

        Assert.isTrue(monitor.startsWith(GraphMock.MONITOR_PREFIX));
        Assert.areEqual('inProgress', first.status);
        Assert.isFalse(first.isDone());
        Assert.isFalse(first.isFailed());
        Assert.isTrue(second.isDone());
        Assert.areEqual('01MOCKUVCRESPONSEITEM', second.resourceId);
        Assert.areEqual('Attachment C - UVC Response.xlsx', copy.name);
    }

    @IsTest
    static void copyWithoutMonitorUrlFails() {
        HttpResponse noLocation = new HttpResponse();
        noLocation.setStatusCode(202);
        Test.setMock(HttpCalloutMock.class, new FixedResponse(noLocation));
        GraphClient g = new GraphClient(null);
        try {
            g.startCopy('d', 'i', 'p', 'x.xlsx');
            Assert.fail('Expected GRAPH_ERROR');
        } catch (GraphClient.GraphException e) {
            Assert.areEqual('GRAPH_ERROR', e.code);
        }
    }

    @IsTest
    static void writesCellsInSessionWithBatch() {
        GraphClient g = realClient();
        Test.startTest();
        String session = g.createSession('b!MOCKBIDSDRIVE', '01MOCKUVCRESPONSEITEM');
        List<GraphClient.BatchRequest> reqs = new List<GraphClient.BatchRequest>();
        for (Integer i = 0; i < GraphClient.MAX_BATCH; i++) {
            reqs.add(GraphClient.rangeWrite(String.valueOf(i), 'b!MOCKBIDSDRIVE', '01MOCKUVCRESPONSEITEM', session,
                'Vendor Response', 'D' + (6 + i), 'Answer ' + i));
        }
        List<GraphClient.BatchResponse> out = g.batch(reqs);
        g.closeSession('b!MOCKBIDSDRIVE', '01MOCKUVCRESPONSEITEM', session);
        Test.stopTest();

        Assert.areEqual(GraphMock.SESSION_ID, session);
        Assert.areEqual(20, out.size());
        for (GraphClient.BatchResponse b : out) {
            Assert.isTrue(b.isSuccess(), 'Sub-request ' + b.id + ' failed');
        }
        Assert.areEqual(20, GraphMock.batchLog.size());
        Map<String, Object> firstWrite = GraphMock.batchLog[0];
        Assert.areEqual('/drives/b!MOCKBIDSDRIVE/items/01MOCKUVCRESPONSEITEM/workbook/worksheets/Vendor%20Response/range(address=\'D6\')',
            firstWrite.get('url'));
        Assert.areEqual('{"values":[["Answer 0"]]}', JSON.serialize(firstWrite.get('body')));
    }

    @IsTest
    static void batchFlagsBadSubRequestsAndRejectsOversize() {
        GraphClient g = realClient();
        GraphClient.BatchRequest noSession = GraphClient.rangeWrite('1', 'd', 'i', 'wrong-session', 'Vendor Response', 'D6', 'x');
        Test.startTest();
        List<GraphClient.BatchResponse> out = g.batch(new List<GraphClient.BatchRequest>{ noSession });
        Assert.isFalse(out[0].isSuccess());
        Assert.areEqual(0, g.batch(new List<GraphClient.BatchRequest>()).size());

        List<GraphClient.BatchRequest> tooMany = new List<GraphClient.BatchRequest>();
        for (Integer i = 0; i < 21; i++) {
            tooMany.add(noSession);
        }
        try {
            g.batch(tooMany);
            Assert.fail('Expected BAD_REQUEST');
        } catch (GraphClient.GraphException e) {
            Assert.areEqual('BAD_REQUEST', e.code);
        }
        Test.stopTest();
    }

    @IsTest
    static void mapsHttpErrorsToCodes() {
        Map<Integer, String> expected = new Map<Integer, String>{
            423 => 'LOCKED', 404 => 'NOT_FOUND', 401 => 'ACCESS_DENIED', 403 => 'ACCESS_DENIED',
            409 => 'CONFLICT', 400 => 'BAD_REQUEST', 500 => 'GRAPH_ERROR', 503 => 'THROTTLED'
        };
        GraphClient g = realClient();
        Test.startTest();
        for (Integer status : expected.keySet()) {
            GraphMock.failNext(status, null);
            try {
                g.getItem('b!MOCKBIDSDRIVE', '01MOCKSTATERFPITEM');
                Assert.fail('Expected an error for ' + status);
            } catch (GraphClient.GraphException e) {
                Assert.areEqual(expected.get(status), e.code, 'HTTP ' + status);
                Assert.areEqual(status, e.statusCode);
                Assert.isTrue(e.getMessage().contains('Mock failure ' + status), e.getMessage());
            }
        }
        Test.stopTest();
    }

    @IsTest
    static void throttlingCarriesRetryAfter() {
        GraphClient g = realClient();
        GraphMock.failNext(429, '7');
        GraphMock.failNext(429, null);
        Test.startTest();
        GraphClient.GraphException first;
        GraphClient.GraphException second;
        try { g.listWorksheets('b!MOCKBIDSDRIVE', '01MOCKSTATERFPITEM'); } catch (GraphClient.GraphException e) { first = e; }
        try { g.listWorksheets('b!MOCKBIDSDRIVE', '01MOCKSTATERFPITEM'); } catch (GraphClient.GraphException e) { second = e; }
        Test.stopTest();
        Assert.isTrue(first.isRetryable());
        Assert.areEqual(7, first.retryAfterSeconds);
        Assert.areEqual(30, second.retryAfterSeconds);
    }

    @IsTest
    static void nonJsonErrorBodyKeepsGenericMessage() {
        HttpResponse html = new HttpResponse();
        html.setStatusCode(502);
        html.setBody('<html>Bad gateway</html>');
        GraphClient.GraphException e = GraphClient.toError(html);
        Assert.areEqual('GRAPH_ERROR', e.code);
        Assert.areEqual('Microsoft Graph returned HTTP 502.', e.getMessage());
    }

    @IsTest
    static void unknownItemIsNotFound() {
        GraphClient g = realClient();
        try {
            g.getItem('b!MOCKBIDSDRIVE', 'NOPE');
            Assert.fail('Expected NOT_FOUND');
        } catch (GraphClient.GraphException e) {
            Assert.areEqual('NOT_FOUND', e.code);
        }
    }

    @IsTest
    static void calloutFailureBecomesNotConfigured() {
        GraphClient g = new GraphClient(new ThrowingMock());
        try {
            g.getItem('d', 'i');
            Assert.fail('Expected NOT_CONFIGURED');
        } catch (GraphClient.GraphException e) {
            Assert.areEqual('NOT_CONFIGURED', e.code);
            Assert.isNull(e.statusCode);
        }
    }

    @IsTest
    static void mockModeNeedsNoCalloutMock() {
        RfxSettings.mockGraphOverride = true;
        GraphClient g = new GraphClient();
        GraphClient.DriveItem d = g.resolveShareLink(SHARE_LINK);
        Assert.isTrue(g.isMock());
        Assert.areEqual('01MOCKSTATERFPITEM', d.id);

        RfxSettings.mockGraphOverride = false;
        Assert.isFalse(new GraphClient().isMock());
    }

    @IsTest
    static void settingsDefaultToRealMode() {
        // The deployed Default record has Mock_Graph__c unchecked (real Graph).
        RfxSettings.mockGraphOverride = null;
        Assert.isFalse(RfxSettings.useMockGraph());
    }

    @IsTest
    static void mockResetClearsState() {
        GraphMock.copyPollsBeforeDone = 3;
        GraphMock.failNext(500, null);
        GraphMock.batchLog.add(new Map<String, Object>());
        GraphMock.reset();
        Assert.areEqual(0, GraphMock.copyPollsBeforeDone);
        Assert.areEqual(0, GraphMock.batchLog.size());
        GraphClient g = realClient();
        Assert.areEqual('01MOCKSTATERFPITEM', g.getItem('b!MOCKBIDSDRIVE', '01MOCKSTATERFPITEM').id);
    }

    @IsTest
    static void unknownRoutesAreNotFound() {
        GraphMock m = new GraphMock();
        HttpRequest other = new HttpRequest();
        other.setMethod('GET');
        other.setEndpoint('https://example.invalid/x');
        Assert.areEqual(404, m.respond(other).getStatusCode());

        HttpRequest badSheet = new HttpRequest();
        badSheet.setMethod('GET');
        badSheet.setEndpoint(GraphClient.BASE + '/drives/b!MOCKBIDSDRIVE/items/01MOCKSTATERFPITEM/workbook/worksheets/Nope/usedRange');
        Assert.areEqual(404, m.respond(badSheet).getStatusCode());

        HttpRequest badPath = new HttpRequest();
        badPath.setMethod('GET');
        badPath.setEndpoint(GraphClient.BASE + '/me');
        Assert.areEqual(404, m.respond(badPath).getStatusCode());

        HttpRequest unknownTail = new HttpRequest();
        unknownTail.setMethod('DELETE');
        unknownTail.setEndpoint(GraphClient.BASE + '/drives/b!MOCKBIDSDRIVE/items/01MOCKSTATERFPITEM/workbook/worksheets/Pricing/usedRange');
        Assert.areEqual(404, m.respond(unknownTail).getStatusCode());
    }

    private class FixedResponse implements HttpCalloutMock {
        private final HttpResponse res;
        FixedResponse(HttpResponse res) {
            this.res = res;
        }
        public HttpResponse respond(HttpRequest req) {
            return res;
        }
    }

    private class ThrowingMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            throw new CalloutException('Unable to find the named credential');
        }
    }

    // ---------- Task 3: bounded reads and fixture ----------

    private static GraphMock.Fixture fx(Integer rowCount) {
        GraphMock.Fixture f = new GraphMock.Fixture();
        f.fileName = 'Exemplar.xlsx';
        f.size = 1234L;
        f.hashes = new List<String>{ 'H1' };
        f.sheetNames = new List<String>{ 'S1' };
        List<List<Object>> rows = new List<List<Object>>();
        for (Integer i = 1; i <= rowCount; i++) {
            rows.add(new List<Object>{ 'q' + i, 'a' + i, 'c' + i });
        }
        f.sheets = new Map<String, List<List<Object>>>{ 'S1' => rows };
        return f;
    }

    private static final String D = 'b!MOCKBIDSDRIVE';
    private static final String I = '01MOCKSTATERFPITEM';

    @IsTest
    static void usedRangeAddressReturnsAddressOnly() {
        GraphClient g = realClient();
        GraphMock.setFixture(fx(10));
        Test.startTest();
        String addr = g.usedRangeAddress(D, I, 'S1');
        Test.stopTest();
        Assert.areEqual('\'S1\'!A1:C10', addr);
    }

    @IsTest
    static void usedRangeAddressRequestsValuesOnlyAndSelectsAddress() {
        GraphClient g = realClient();
        GraphMock.setFixture(fx(10));
        Test.startTest();
        g.usedRangeAddress(D, I, 'S1');
        Test.stopTest();
        String ep = GraphMock.lastEndpoint();
        Assert.isTrue(ep.contains('usedRange(valuesOnly=true)'), ep);
        Assert.isTrue(ep.contains('$select=address'), ep);
    }

    @IsTest
    static void usedRangeAddressCarriesNoValues() {
        GraphClient g = realClient();
        GraphMock.setFixture(fx(10));
        Test.startTest();
        HttpRequest req = new HttpRequest();
        req.setMethod('GET');
        req.setEndpoint(GraphClient.BASE + '/drives/' + D + '/items/' + I + '/workbook/worksheets/S1/usedRange?$select=address');
        HttpResponse res = new GraphMock().respond(req);
        Test.stopTest();
        Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        Assert.isTrue(body.containsKey('address'));
        Assert.isFalse(body.containsKey('values'));
    }

    @IsTest
    static void rangeAtReturnsOnlyRequestedRows() {
        GraphClient g = realClient();
        GraphMock.setFixture(fx(10));
        Test.startTest();
        GraphClient.UsedRange r = g.rangeAt(D, I, 'S1', 'A3:C5');
        Test.stopTest();
        Assert.areEqual(3, r.values.size());
        Assert.areEqual('q3', r.values[0][0]);
        Assert.areEqual('c5', r.values[2][2]);
    }

    @IsTest
    static void fixtureHashSequenceChangesBetweenItemCalls() {
        GraphClient g = realClient();
        GraphMock.Fixture f = fx(2);
        f.hashes = new List<String>{ 'H1', 'H2' };
        GraphMock.setFixture(f);
        Test.startTest();
        String a = g.getItem(D, I).quickXorHash;
        String b = g.getItem(D, I).quickXorHash;
        String c = g.getItem(D, I).quickXorHash;
        Test.stopTest();
        Assert.areEqual('H1', a);
        Assert.areEqual('H2', b);
        Assert.areEqual('H2', c);
        Assert.areEqual('Exemplar.xlsx', g.getItem(D, I).name);
        Assert.areEqual(1234L, g.getItem(D, I).size);
    }

    @IsTest
    static void fixtureBlankHashGivesNullQuickXorHash() {
        GraphClient g = realClient();
        GraphMock.Fixture f = fx(2);
        f.hashes = new List<String>{ '' };
        GraphMock.setFixture(f);
        Test.startTest();
        GraphClient.DriveItem d = g.getItem(D, I);
        Test.stopTest();
        Assert.isNull(d.quickXorHash);
    }

    @IsTest
    static void fixtureFirstRowOffsetsAddress() {
        GraphClient g = realClient();
        GraphMock.Fixture f = fx(4);
        f.firstRow = 5;
        GraphMock.setFixture(f);
        Test.startTest();
        String addr = g.usedRangeAddress(D, I, 'S1');
        GraphClient.UsedRange r = g.rangeAt(D, I, 'S1', 'A6:C7');
        Test.stopTest();
        Assert.areEqual('\'S1\'!A5:C8', addr);
        Assert.areEqual('q2', r.values[0][0]);
    }

    @IsTest
    static void failRequestFailsOnlyTheNthRequest() {
        GraphClient g = realClient();
        GraphMock.setFixture(fx(3));
        GraphMock.failRequest(2, 429, '7');
        Test.startTest();
        g.usedRangeAddress(D, I, 'S1');
        GraphClient.GraphException caught;
        try {
            g.usedRangeAddress(D, I, 'S1');
        } catch (GraphClient.GraphException e) {
            caught = e;
        }
        String third = g.usedRangeAddress(D, I, 'S1');
        Test.stopTest();
        Assert.isNotNull(caught);
        Assert.isTrue(caught.isRetryable());
        Assert.areEqual(7, caught.retryAfterSeconds);
        Assert.isNotNull(third);
    }

    @IsTest
    static void failRouteMatchesPath() {
        GraphClient g = realClient();
        GraphMock.setFixture(fx(3));
        GraphMock.failRoute('/usedRange', 503, null);
        Test.startTest();
        g.getItem(D, I);
        GraphClient.GraphException caught;
        try {
            g.usedRangeAddress(D, I, 'S1');
        } catch (GraphClient.GraphException e) {
            caught = e;
        }
        String again = g.usedRangeAddress(D, I, 'S1');
        Test.stopTest();
        Assert.isNotNull(caught);
        Assert.areEqual(503, caught.statusCode);
        Assert.isNotNull(again);
    }

    @IsTest
    static void dmlAtCallRecordsCountPerRequest() {
        // Salesforce forbids a callout after DML, so the second request goes straight to the mock.
        GraphClient g = realClient();
        GraphMock.setFixture(fx(3));
        Test.startTest();
        g.getItem(D, I);
        insert new Account(Name = 'dml probe');
        HttpRequest req = new HttpRequest();
        req.setMethod('GET');
        req.setEndpoint(GraphClient.BASE + '/drives/' + D + '/items/' + I);
        new GraphMock().respond(req);
        Test.stopTest();
        Assert.areEqual(2, GraphMock.dmlAtCall.size());
        Assert.areEqual(0, GraphMock.dmlAtCall[0]);
        Assert.isTrue(GraphMock.dmlAtCall[1] >= 1);
    }
}

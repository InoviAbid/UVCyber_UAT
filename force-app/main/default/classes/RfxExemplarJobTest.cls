/**
 * Tests for RfxExemplarJob (read step, chunk steps, end of run).
 * Graph runs in mock mode with a GraphMock.Fixture; the model is RfxPrompts.stub (Echo, below), which answers
 * one entry per input row of Sheet_Data. Step-level tests run one step inline with execute(null); chain tests
 * drain RfxJobs.heldInTest inline in one transaction (they prove logic, not cross-transaction behavior).
 * Cell text drives the stub: first cell 'HDR...' = header row (not_a_qa_row), blank first or second cell =
 * blank, 'LEAKQ' / 'LEAKC' = leaked digit in question / category, 'LONGCAT' = category over 255 characters,
 * third cell 'ODDSHAPE' = shape outside the list.
 */
@IsTest
private class RfxExemplarJobTest {
    private static final String DRIVE = 'b!MOCKBIDSDRIVE';
    private static final String ITEM = '01MOCKSTATERFPITEM';
    private static final String HASH = 'H1';
    private static final String HASH_MESSAGE = 'The file has no version hash or changed while it was being read; run the sync again.';
    private static final String INCOMPLETE_MESSAGE = 'Some rows could not be processed; nothing was deleted.';

    private class BoomException extends Exception {
    }

    /** Model stub: scripted modes per call (default 'echo'). */
    private class Echo implements RfxPrompts.Generator {
        List<String> script = new List<String>();
        Integer calls = 0;
        List<Integer> dmlAtCall = new List<Integer>();
        String templateSeen;
        Set<String> inputKeys;
        Boolean npe = false;

        public String generate(String templateDevName, Map<String, String> inputs) {
            dmlAtCall.add(Limits.getDmlStatements());
            templateSeen = templateDevName;
            inputKeys = inputs.keySet();
            Integer i = calls++;
            if (npe) {
                NullPointerException e = new NullPointerException();
                e.setMessage('SECRET model crash');
                throw e;
            }
            String mode = i < script.size() ? script[i] : 'echo';
            if (mode == 'empty') {
                return '';
            }
            if (mode == 'callout') {
                throw new CalloutException('SECRET callout text');
            }
            if (mode == 'throw') {
                throw new RfxPrompts.PromptException('SECRET text');
            }
            if (mode == 'garbage') {
                return 'not json at all SECRET text';
            }
            List<Object> entries = echo(inputs.get('Sheet_Data'));
            if (mode == 'missing') {
                entries.remove(entries.size() - 1);
            } else if (mode == 'invented') {
                entries.add(new Map<String, Object>{ 'row' => 9999, 'status' => 'blank' });
            } else if (mode == 'duplicate') {
                entries.add(entries[entries.size() - 1]);
            } else if (mode == 'malformed') {
                ((Map<String, Object>) entries[entries.size() - 1]).put('status', 'maybe');
            } else if (mode == 'fenced') {
                return '```json\n' + JSON.serialize(entries) + '\n```';
            }
            return JSON.serialize(entries);
        }
    }

    private static List<Object> echo(String sheetData) {
        Map<String, Object> chunk = (Map<String, Object>) JSON.deserializeUntyped(sheetData);
        List<Object> out = new List<Object>();
        for (Object o : (List<Object>) chunk.get('rows')) {
            Map<String, Object> r = (Map<String, Object>) o;
            List<Object> cells = (List<Object>) r.get('cells');
            String c0 = cells.size() > 0 ? (String) cells[0] : '';
            String c1 = cells.size() > 1 ? (String) cells[1] : '';
            String c2 = cells.size() > 2 ? (String) cells[2] : '';
            Map<String, Object> e = new Map<String, Object>{ 'row' => r.get('row') };
            if (c0.startsWith('HDR')) {
                e.put('status', 'not_a_qa_row');
            } else if (String.isBlank(c0) || String.isBlank(c1)) {
                e.put('status', 'blank');
            } else {
                e.put('status', 'ok');
                e.put('question', c0 == 'LEAKQ' ? 'Does [CLIENT] need it by 2027?' : 'Does [CLIENT] require this control?');
                e.put('answer', 'Yes. [UVC] provides it through [SERVICE].');
                e.put('category', c0 == 'LEAKC' ? 'Region 5' : (c0 == 'LONGCAT' ? 'x'.repeat(300) : 'General'));
                e.put('shape', c2 == 'ODDSHAPE' ? 'essay' : 'narrative');
            }
            out.add(e);
        }
        return out;
    }

    private class Run {
        Id logId;
        String token;
    }

    // ---------- helpers ----------

    private static User me() {
        return new User(Id = UserInfo.getUserId());
    }

    private static void init(GraphMock.Fixture f, Echo stub, Integer rowsPerChunk, Integer contextRows) {
        RfxSettings.mockGraphOverride = true;
        RfxSettings.exemplarFileUrlOverride = 'https://example.test/sites/x/SME_Response.xlsx';
        RfxSettings.chunkSizeCache = new List<Integer>{ rowsPerChunk, contextRows };
        GraphMock.reset();
        GraphMock.setFixture(f);
        RfxPrompts.stub = stub;
    }

    private static GraphMock.Fixture book(Map<String, List<List<Object>>> sheets, List<String> order) {
        GraphMock.Fixture f = new GraphMock.Fixture();
        f.fileName = 'SME_Response.xlsx';
        f.size = 50000L;
        f.hashes = new List<String>{ HASH };
        f.sheetNames = order;
        f.sheets = sheets;
        return f;
    }

    private static GraphMock.Fixture oneSheet(String name, List<List<Object>> rows) {
        return book(new Map<String, List<List<Object>>>{ name => rows }, new List<String>{ name });
    }

    private static List<Object> row(String a, String b, String c) {
        return new List<Object>{ a, b, c };
    }

    private static List<Object> header() {
        return row('HDR Requested Information / Questions', 'HDR Vendor Response / Answer', 'HDR Category');
    }

    /** Header + n plain data rows. */
    private static List<List<Object>> qaRows(Integer n) {
        List<List<Object>> rows = new List<List<Object>>{ header() };
        for (Integer i = 0; i < n; i++) {
            rows.add(row('Question text', 'Answer text', 'Cat'));
        }
        return rows;
    }

    private static Run newRun() {
        List<RFx_Exemplar_Sync__c> locks = [SELECT Id FROM RFx_Exemplar_Sync__c WHERE Run_Key__c = 'LOCK'];
        for (RFx_Exemplar_Sync__c l : locks) {
            l.Lock_Owner__c = null;
            l.Lock_Expires__c = null;
        }
        update locks;
        Run r = new Run();
        r.logId = RfxExemplarSync.runNow();
        RfxJobs.heldInTest.clear();
        r.token = [SELECT Lock_Owner__c FROM RFx_Exemplar_Sync__c WHERE Id = :r.logId].Lock_Owner__c;
        return r;
    }

    private static void drain() {
        Integer guard = 0;
        while (!RfxJobs.heldInTest.isEmpty() && guard++ < 150) {
            Queueable q = RfxJobs.heldInTest.remove(0);
            q.execute(null);
        }
    }

    private static RFx_Exemplar_Sync__c log(Id logId) {
        return [SELECT Id, Status__c, Message__c, File_Name__c, Item_Hash__c, Rows_Read__c, Stored__c, Dropped_Blank__c,
                       Skipped__c, Rejected_Leak__c, Shape_Blank__c, Deleted__c, Chunks_Done__c, Chunks_Total__c,
                       Chunks_Incomplete__c, Finished__c, Lock_Owner__c
                FROM RFx_Exemplar_Sync__c WHERE Id = :logId];
    }

    private static RFx_Exemplar_Sync__c lockRow() {
        return [SELECT Id, Lock_Owner__c, Lock_Expires__c FROM RFx_Exemplar_Sync__c WHERE Run_Key__c = 'LOCK'];
    }

    private static Decimal n(Decimal d) {
        return d == null ? 0 : d;
    }

    private static String addr(String sheet, Integer firstRow, Integer rows, String lastCol) {
        return '\'' + sheet + '\'!A' + firstRow + ':' + lastCol + (firstRow + rows - 1);
    }

    private static RfxExemplarJob.ChunkRef ref(String sheet, String address, Integer index) {
        RfxExemplarJob.ChunkRef r = new RfxExemplarJob.ChunkRef();
        r.sheet = sheet;
        r.address = address;
        r.index = index;
        return r;
    }

    private static RfxExemplarJob.State state(List<RfxExemplarJob.ChunkRef> refs, Integer position, Integer rowsPerChunk, Integer contextRows) {
        RfxExemplarJob.State s = new RfxExemplarJob.State();
        s.driveId = DRIVE;
        s.itemId = ITEM;
        s.itemHash = HASH;
        s.fileName = 'SME_Response.xlsx';
        s.refs = refs;
        s.position = position;
        s.rowsPerChunk = rowsPerChunk;
        s.contextRows = contextRows;
        return s;
    }

    /** One-chunk state over sheet S with the given rows (header row 1), rowsPerChunk large enough for all rows. */
    private static RfxExemplarJob.State single(List<List<Object>> rows) {
        return state(new List<RfxExemplarJob.ChunkRef>{ ref('S', addr('S', 1, rows.size(), 'C'), 0) }, 0, 50, 1);
    }

    private static RFx_Exemplar__c staleRow(String key, String token) {
        return new RFx_Exemplar__c(Key__c = key, Source_File_Id__c = ITEM, Run_Token__c = token, Sheet__c = 'S',
            Question__c = 'Old question', Answer__c = 'Old answer');
    }

    private static Integer exemplarCount() {
        return [SELECT COUNT() FROM RFx_Exemplar__c];
    }

    private static Boolean anyFieldContains(RFx_Exemplar_Sync__c l, String text) {
        return JSON.serialize(l).contains(text);
    }

    /** Standard User plus a test permission set: full access to the log object, chosen access to exemplars. */
    private static User restrictedUser(Boolean exemplarRead, Boolean exemplarDelete) {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        String uniq = String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        User u = new User(Alias = 'rfxex', Email = 'rfxex' + uniq + '@example.test', EmailEncodingKey = 'UTF-8',
            LastName = 'Exemplar', LanguageLocaleKey = 'en_US', LocaleSidKey = 'en_US', ProfileId = p.Id,
            TimeZoneSidKey = 'America/New_York', Username = 'rfxex' + uniq + '@example.test');
        System.runAs(me()) {
            insert u;
            PermissionSet ps = new PermissionSet(Name = 'RfxExTest' + uniq.left(10), Label = 'RfxExTest' + uniq.left(10));
            insert ps;
            List<ObjectPermissions> ops = new List<ObjectPermissions>{
                new ObjectPermissions(ParentId = ps.Id, SobjectType = 'RFx_Exemplar_Sync__c', PermissionsRead = true,
                    PermissionsCreate = true, PermissionsEdit = true, PermissionsDelete = true,
                    PermissionsViewAllRecords = true, PermissionsModifyAllRecords = true)
            };
            if (exemplarRead) {
                ops.add(new ObjectPermissions(ParentId = ps.Id, SobjectType = 'RFx_Exemplar__c', PermissionsRead = true,
                    PermissionsCreate = true, PermissionsEdit = true, PermissionsDelete = exemplarDelete));
            }
            insert ops;
            List<FieldPermissions> fps = new List<FieldPermissions>();
            for (String f : new List<String>{ 'Chunks_Done__c', 'Chunks_Incomplete__c', 'Chunks_Total__c', 'Deleted__c',
                    'Dropped_Blank__c', 'File_Name__c', 'Finished__c', 'Item_Hash__c', 'Lock_Expires__c', 'Lock_Owner__c',
                    'Message__c', 'Rejected_Leak__c', 'Rows_Read__c', 'Run_Key__c', 'Shape_Blank__c', 'Skipped__c',
                    'Started__c', 'Status__c', 'Stored__c' }) {
                fps.add(new FieldPermissions(ParentId = ps.Id, SobjectType = 'RFx_Exemplar_Sync__c',
                    Field = 'RFx_Exemplar_Sync__c.' + f, PermissionsRead = true, PermissionsEdit = true));
            }
            if (exemplarRead) {
                for (String f : new List<String>{ 'Answer__c', 'Category__c', 'Key__c', 'Question__c', 'Row__c',
                        'Run_Token__c', 'Shape__c', 'Sheet__c', 'Source_File_Id__c', 'Source_File_Name__c' }) {
                    fps.add(new FieldPermissions(ParentId = ps.Id, SobjectType = 'RFx_Exemplar__c',
                        Field = 'RFx_Exemplar__c.' + f, PermissionsRead = true, PermissionsEdit = true));
                }
            }
            insert fps;
            insert new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps.Id);
        }
        return u;
    }

    // ---------- step level ----------

    @IsTest
    static void chunkStepCallsGraphAndModelBeforeAnyDml() {
        List<List<Object>> rows = qaRows(3);
        Echo stub = new Echo();
        init(oneSheet('S', rows), stub, 50, 1);
        Run r = newRun();
        Test.startTest();
        Integer before = Limits.getDmlStatements();
        new RfxExemplarJob(r.logId, r.token, single(rows)).execute(null);
        Integer after = Limits.getDmlStatements();
        Test.stopTest();
        Assert.areEqual(5, GraphMock.dmlAtCall.size(), 'hash, header, chunk, hash, final hash');
        for (Integer d : GraphMock.dmlAtCall) {
            Assert.areEqual(before, d, 'no DML before a Graph call');
        }
        Assert.areEqual(1, stub.dmlAtCall.size());
        Assert.areEqual(before, stub.dmlAtCall[0], 'no DML before the model call');
        Assert.areEqual(RfxExemplarJob.TEMPLATE, stub.templateSeen);
        Assert.areEqual(new Set<String>{ 'Sheet_Data' }, stub.inputKeys);
        Assert.isTrue(after > before, 'the write phase ran');
        Assert.areEqual('Success', log(r.logId).Status__c, log(r.logId).Message__c);
    }

    @IsTest
    static void readStepBuildsRefsWithoutCellText() {
        List<List<Object>> rows = new List<List<Object>>{ header() };
        for (Integer i = 0; i < 7; i++) {
            rows.add(row('CELLTEXT question', 'CELLTEXT answer', 'CELLTEXT cat'));
        }
        init(oneSheet('Answers', rows), new Echo(), 3, 1);
        Run r = newRun();
        Test.startTest();
        new RfxExemplarJob(r.logId, r.token).execute(null);
        Test.stopTest();
        Assert.areEqual(1, RfxJobs.heldInTest.size());
        String serialized = JSON.serialize(RfxJobs.heldInTest[0]);
        Assert.isFalse(serialized.contains('CELLTEXT'), serialized);
        RfxExemplarJob.State s = ((RfxExemplarJob) RfxJobs.heldInTest[0]).state;
        Assert.areEqual(3, s.refs.size(), '8 rows / 3 per chunk');
        Assert.areEqual(0, s.position);
        Assert.areEqual(HASH, s.itemHash);
        Assert.areEqual('\'Answers\'!A1:C8', s.refs[2].address);
        Assert.areEqual(2, s.refs[2].index);
        RFx_Exemplar_Sync__c l = log(r.logId);
        Assert.areEqual('Running', l.Status__c);
        Assert.areEqual(3, l.Chunks_Total__c);
        Assert.areEqual('SME_Response.xlsx', l.File_Name__c);
        Assert.areEqual(HASH, l.Item_Hash__c);
        Assert.isFalse(anyFieldContains(l, 'CELLTEXT'));
        Assert.areEqual(0, stubCalls());
    }

    private static Integer stubCalls() {
        return ((Echo) RfxPrompts.stub).calls;
    }

    @IsTest
    static void leaseCheckIsReadOnlyThenRenewedInWritePhase() {
        List<List<Object>> rows = qaRows(2);
        init(oneSheet('S', rows), new Echo(), 50, 1);
        Run r = newRun();
        RFx_Exemplar_Sync__c lock = lockRow();
        lock.Lock_Expires__c = Datetime.now().addMinutes(5);
        update lock;
        Test.startTest();
        Integer before = Limits.getDmlStatements();
        new RfxExemplarJob(r.logId, r.token, state(new List<RfxExemplarJob.ChunkRef>{
            ref('S', addr('S', 1, 3, 'C'), 0), ref('S', addr('S', 1, 3, 'C'), 1) }, 0, 2, 1)).execute(null);
        Test.stopTest();
        Assert.areEqual(before, GraphMock.dmlAtCall[0], 'no DML before the first callout');
        Assert.isTrue(lockRow().Lock_Expires__c > Datetime.now().addMinutes(20), 'lease renewed');
        Assert.areEqual(1, RfxJobs.heldInTest.size(), 'next chunk enqueued');
    }

    @IsTest
    static void lostLeaseAtStartWritesAndEnqueuesNothingButSupersedesOwnLog() {
        List<List<Object>> rows = qaRows(2);
        Echo stub = new Echo();
        init(oneSheet('S', rows), stub, 50, 1);
        Run r = newRun();
        RFx_Exemplar_Sync__c lockBefore = lockRow();
        RfxExemplarSync.simulatedLostLeases.add(r.token);
        Test.startTest();
        new RfxExemplarJob(r.logId, r.token, single(rows)).execute(null);
        Test.stopTest();
        Assert.areEqual(0, GraphMock.dmlAtCall.size(), 'no Graph call');
        Assert.areEqual(0, stub.calls, 'no model call');
        Assert.areEqual(0, RfxJobs.heldInTest.size());
        Assert.areEqual(0, exemplarCount());
        RFx_Exemplar_Sync__c l = log(r.logId);
        Assert.areEqual('Failed', l.Status__c);
        Assert.areEqual(RfxExemplarSync.SUPERSEDED_MESSAGE, l.Message__c);
        Assert.areEqual(lockBefore.Lock_Owner__c, lockRow().Lock_Owner__c);
        Assert.areEqual(lockBefore.Lock_Expires__c, lockRow().Lock_Expires__c);
    }

    @IsTest
    static void lostLeaseAtWriteWritesNothing() {
        List<List<Object>> rows = qaRows(2);
        Echo stub = new Echo();
        init(oneSheet('S', rows), stub, 50, 1);
        Run r = newRun();
        insert staleRow(ITEM + '|S|99', 'OLD');
        RFx_Exemplar_Sync__c lockBefore = lockRow();
        RfxExemplarSync.simulatedLostAtWrite.add(r.token);
        Test.startTest();
        new RfxExemplarJob(r.logId, r.token, single(rows)).execute(null);
        Test.stopTest();
        Assert.isTrue(GraphMock.dmlAtCall.size() > 0, 'callouts ran');
        Assert.areEqual(1, stub.calls);
        Assert.areEqual(1, exemplarCount(), 'only the old row; nothing stored or deleted');
        Assert.areEqual(0, RfxJobs.heldInTest.size());
        RFx_Exemplar_Sync__c l = log(r.logId);
        Assert.areEqual('Failed', l.Status__c);
        Assert.areEqual(RfxExemplarSync.SUPERSEDED_MESSAGE, l.Message__c);
        Assert.isNull(l.Rows_Read__c);
        Assert.areEqual(lockBefore.Lock_Owner__c, lockRow().Lock_Owner__c, 'lock row untouched');
        Assert.areEqual(lockBefore.Lock_Expires__c, lockRow().Lock_Expires__c, 'lock row untouched');
    }

    @IsTest
    static void hashChangedBeforeOrAfterRangeReadFailsRun() {
        List<List<Object>> rows = qaRows(2);
        GraphMock.Fixture f = oneSheet('S', rows);
        f.hashes = new List<String>{ 'H2' };
        init(f, new Echo(), 50, 1);
        Run before = newRun();
        Test.startTest();
        new RfxExemplarJob(before.logId, before.token, single(rows)).execute(null);
        Assert.areEqual(1, GraphMock.dmlAtCall.size(), 'stopped before the range reads');
        f.hashes = new List<String>{ HASH, 'H2' };
        GraphMock.reset();
        GraphMock.setFixture(f);
        Run after = newRun();
        new RfxExemplarJob(after.logId, after.token, single(rows)).execute(null);
        Test.stopTest();
        Assert.areEqual(4, GraphMock.dmlAtCall.size(), 'stopped after the range reads');
        for (Run r : new List<Run>{ before, after }) {
            RFx_Exemplar_Sync__c l = log(r.logId);
            Assert.areEqual('Failed', l.Status__c);
            Assert.areEqual(HASH_MESSAGE, l.Message__c);
        }
        Assert.isNull(lockRow().Lock_Owner__c, 'lock released');
        Assert.areEqual(0, exemplarCount());
        Assert.areEqual(0, stubCalls(), 'no model call');
    }

    @IsTest
    static void hashChangedDuringDiscoveryFailsRun() {
        GraphMock.Fixture f = oneSheet('S', qaRows(3));
        f.hashes = new List<String>{ HASH, 'H2' };
        init(f, new Echo(), 3, 1);
        Run r = newRun();
        Test.startTest();
        new RfxExemplarJob(r.logId, r.token).execute(null);
        Test.stopTest();
        RFx_Exemplar_Sync__c l = log(r.logId);
        Assert.areEqual('Failed', l.Status__c);
        Assert.areEqual(HASH_MESSAGE, l.Message__c);
        Assert.areEqual(0, RfxJobs.heldInTest.size());
        Assert.isNull(lockRow().Lock_Owner__c);
    }

    @IsTest
    static void blankHashFailsRun() {
        List<List<Object>> rows = qaRows(3);
        GraphMock.Fixture f = oneSheet('S', rows);
        f.hashes = new List<String>{ '' };
        init(f, new Echo(), 3, 1);
        Run readRun = newRun();
        Test.startTest();
        new RfxExemplarJob(readRun.logId, readRun.token).execute(null);
        Run chunkRun = newRun();
        new RfxExemplarJob(chunkRun.logId, chunkRun.token, single(rows)).execute(null);
        Test.stopTest();
        for (Run r : new List<Run>{ readRun, chunkRun }) {
            Assert.areEqual('Failed', log(r.logId).Status__c);
            Assert.areEqual(HASH_MESSAGE, log(r.logId).Message__c);
        }
        Assert.areEqual(0, RfxJobs.heldInTest.size());
    }

    @IsTest
    static void hashChangedBeforeFinalDeleteDeletesNothing() {
        List<List<Object>> rows = qaRows(2);
        GraphMock.Fixture f = oneSheet('S', rows);
        f.hashes = new List<String>{ HASH, HASH, 'H2' };
        Echo stub = new Echo();
        init(f, stub, 50, 1);
        Run r = newRun();
        insert staleRow(ITEM + '|S|99', 'OLD');
        Test.startTest();
        new RfxExemplarJob(r.logId, r.token, single(rows)).execute(null);
        Test.stopTest();
        Assert.areEqual(1, stub.calls, 'model ran before the final check');
        Assert.areEqual(5, GraphMock.dmlAtCall.size());
        RFx_Exemplar_Sync__c l = log(r.logId);
        Assert.areEqual('Failed', l.Status__c);
        Assert.areEqual(HASH_MESSAGE, l.Message__c);
        Assert.areEqual(1, exemplarCount(), 'old row kept, nothing stored');
        Assert.isNull(lockRow().Lock_Owner__c);
    }

    @IsTest
    static void throttleBeforeRangeReadReenqueuesSameStep() {
        List<List<Object>> rows = qaRows(2);
        Echo stub = new Echo();
        init(oneSheet('S', rows), stub, 50, 1);
        Run r = newRun();
        GraphMock.failRequest(1, 429, '1');
        Test.startTest();
        new RfxExemplarJob(r.logId, r.token, single(rows)).execute(null);
        Assert.areEqual(1, RfxJobs.heldInTest.size());
        RfxExemplarJob.State s = ((RfxExemplarJob) RfxJobs.heldInTest[0]).state;
        Assert.areEqual(0, s.position, 'same step');
        Assert.areEqual(1, s.throttleAttempt);
        Assert.areEqual(0, s.rowsRead);
        Assert.areEqual(0, s.chunksDone);
        Assert.areEqual(0, stub.calls);
        RFx_Exemplar_Sync__c mid = log(r.logId);
        Assert.areEqual('Running', mid.Status__c);
        Assert.isNull(mid.Rows_Read__c, 'counters unchanged');
        Assert.isNull(mid.Chunks_Done__c, 'counters unchanged');

        // attempt limit reached: the next throttle fails the run
        RfxJobs.heldInTest.clear();
        RfxExemplarJob.State atLimit = single(rows);
        atLimit.throttleAttempt = RfxJobs.MAX_THROTTLE_RETRIES;
        GraphMock.failRequest(GraphMock.dmlAtCall.size() + 1, 429, '1');
        new RfxExemplarJob(r.logId, r.token, atLimit).execute(null);
        Test.stopTest();
        Assert.areEqual(0, RfxJobs.heldInTest.size());
        RFx_Exemplar_Sync__c l = log(r.logId);
        Assert.areEqual('Failed', l.Status__c);
        Assert.areEqual('Graph returned an error while reading the file.', l.Message__c);
        Assert.isNull(lockRow().Lock_Owner__c);
    }

    @IsTest
    static void throttleAfterRangeReadReenqueuesSameStepWithoutRecordingChunkTwice() {
        List<List<Object>> rows = qaRows(2);
        Echo stub = new Echo();
        init(oneSheet('S', rows), stub, 50, 1);
        Run r = newRun();
        GraphMock.failRequest(4, 503, '1'); // after both range reads, before the model call
        Test.startTest();
        new RfxExemplarJob(r.logId, r.token, single(rows)).execute(null);
        Assert.areEqual(1, RfxJobs.heldInTest.size());
        RfxExemplarJob.State s = ((RfxExemplarJob) RfxJobs.heldInTest[0]).state;
        Assert.areEqual(0, s.position);
        Assert.areEqual(1, s.throttleAttempt);
        Assert.areEqual(0, s.rowsRead, 'chunk not recorded');
        Assert.isNull(log(r.logId).Rows_Read__c);
        drain();
        Test.stopTest();
        RFx_Exemplar_Sync__c l = log(r.logId);
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        Assert.areEqual(3, l.Rows_Read__c, 'counted once');
        Assert.areEqual(1, l.Chunks_Done__c, 'counted once');
        Assert.areEqual(2, l.Stored__c);
        Assert.areEqual(1, stub.calls);

        // attempt limit: a further throttle after the range reads fails the run
        Run r2 = newRun();
        RfxExemplarJob.State atLimit = single(rows);
        atLimit.throttleAttempt = RfxJobs.MAX_THROTTLE_RETRIES;
        GraphMock.failRequest(GraphMock.dmlAtCall.size() + 4, 503, '1');
        new RfxExemplarJob(r2.logId, r2.token, atLimit).execute(null);
        Assert.areEqual('Failed', log(r2.logId).Status__c);
        Assert.areEqual('Graph returned an error while reading the file.', log(r2.logId).Message__c);
    }

    // ---------- chain level ----------

    private static List<List<Object>> mixedRows() {
        return new List<List<Object>>{
            header(),
            row('Question one', 'Answer one', 'Cat'),
            row('Question two', 'Answer two', 'Cat'),
            row('Question three', '', 'Cat'),
            row('Question four', 'Answer four', 'ODDSHAPE'),
            row('Question five', 'Answer five', 'Cat'),
            row('Question six', 'Answer six', 'Cat')
        };
    }

    private static Run fullRun() {
        Run r = newRun();
        RfxJobs.heldInTest.add(new RfxExemplarJob(r.logId, r.token));
        drain();
        return r;
    }

    @IsTest
    static void fullRunStoresSanitizedRowsAndFinishesSuccess() {
        init(oneSheet('Answers', mixedRows()), new Echo(), 3, 1);
        Test.startTest();
        Run r = fullRun();
        Test.stopTest();
        RFx_Exemplar_Sync__c l = log(r.logId);
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        Assert.areEqual(3, l.Chunks_Total__c);
        Assert.areEqual(l.Chunks_Total__c, l.Chunks_Done__c);
        Assert.areEqual(0, n(l.Chunks_Incomplete__c));
        Assert.areEqual(7, l.Rows_Read__c);
        Assert.areEqual(5, l.Stored__c);
        Assert.areEqual(1, l.Dropped_Blank__c);
        Assert.areEqual(1, l.Skipped__c, 'header row');
        Assert.areEqual(1, l.Shape_Blank__c);
        Assert.areEqual(0, n(l.Rejected_Leak__c));
        Assert.areEqual(0, n(l.Deleted__c));
        Assert.isNotNull(l.Finished__c);
        Assert.isNull(lockRow().Lock_Owner__c, 'lock released');
        List<RFx_Exemplar__c> ex = [SELECT Key__c, Sheet__c, Row__c, Question__c, Answer__c, Category__c, Shape__c,
                                           Source_File_Id__c, Source_File_Name__c, Run_Token__c
                                    FROM RFx_Exemplar__c ORDER BY Row__c];
        Assert.areEqual(5, ex.size());
        Assert.areEqual(ITEM + '|Answers|2', ex[0].Key__c);
        Assert.areEqual(2, ex[0].Row__c);
        Assert.areEqual('Answers', ex[0].Sheet__c);
        Assert.areEqual(ITEM, ex[0].Source_File_Id__c);
        Assert.areEqual('SME_Response.xlsx', ex[0].Source_File_Name__c);
        Assert.areEqual(r.token, ex[0].Run_Token__c);
        Assert.areEqual('Does [CLIENT] require this control?', ex[0].Question__c);
        Assert.areEqual('narrative', ex[0].Shape__c);
        Assert.areEqual(ITEM + '|Answers|5', ex[2].Key__c);
        Assert.isNull(ex[2].Shape__c, 'shape outside the list stored blank');
        Assert.isFalse(anyFieldContains(l, 'Question one'));
    }

    @IsTest
    static void rerunUpdatesInsteadOfDuplicating() {
        init(oneSheet('Answers', mixedRows()), new Echo(), 3, 1);
        Test.startTest();
        fullRun();
        GraphMock.setFixture(oneSheet('Answers', mixedRows()));
        Run second = fullRun();
        Test.stopTest();
        Assert.areEqual('Success', log(second.logId).Status__c);
        Assert.areEqual(5, exemplarCount());
        Assert.areEqual(5, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Run_Token__c = :second.token]);
        Assert.areEqual(0, n(log(second.logId).Deleted__c));
    }

    @IsTest
    static void rowGoneFromFileIsDeletedOnSuccess() {
        init(oneSheet('Answers', mixedRows()), new Echo(), 3, 1);
        Test.startTest();
        fullRun();
        List<List<Object>> fewer = mixedRows();
        fewer.remove(fewer.size() - 1);
        GraphMock.setFixture(oneSheet('Answers', fewer));
        Run second = fullRun();
        Test.stopTest();
        RFx_Exemplar_Sync__c l = log(second.logId);
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        Assert.areEqual(1, l.Deleted__c);
        Assert.areEqual(4, exemplarCount());
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Key__c = :ITEM + '|Answers|7']);
    }

    @IsTest
    static void nullTokenStaleRowIsDeleted() {
        init(oneSheet('Answers', mixedRows()), new Echo(), 3, 1);
        insert staleRow(ITEM + '|Answers|99', null);
        RFx_Exemplar__c otherFile = staleRow('OTHERITEM|Answers|2', null);
        otherFile.Source_File_Id__c = 'OTHERITEM';
        insert otherFile;
        Test.startTest();
        Run r = fullRun();
        Test.stopTest();
        RFx_Exemplar_Sync__c l = log(r.logId);
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        Assert.areEqual(1, l.Deleted__c);
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Key__c = :ITEM + '|Answers|99']);
        Assert.areEqual(1, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Source_File_Id__c = 'OTHERITEM'], 'other file untouched');
    }

    @IsTest
    static void sameRowNumberOnTwoSheetsGivesTwoKeys() {
        init(book(new Map<String, List<List<Object>>>{ 'A' => qaRows(2), 'B' => qaRows(2) }, new List<String>{ 'A', 'B' }),
            new Echo(), 3, 1);
        Test.startTest();
        Run r = fullRun();
        Test.stopTest();
        Assert.areEqual('Success', log(r.logId).Status__c, log(r.logId).Message__c);
        Assert.areEqual(4, exemplarCount());
        Assert.areEqual(1, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Key__c = :ITEM + '|A|2']);
        Assert.areEqual(1, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Key__c = :ITEM + '|B|2']);
    }

    @IsTest
    static void sheetNameWithPipeIsKeySafe() {
        init(oneSheet('Sec|One', qaRows(2)), new Echo(), 3, 1);
        Test.startTest();
        Run r = fullRun();
        Test.stopTest();
        Assert.areEqual('Success', log(r.logId).Status__c, log(r.logId).Message__c);
        RFx_Exemplar__c e = [SELECT Key__c, Sheet__c FROM RFx_Exemplar__c WHERE Row__c = 2];
        Assert.areEqual(ITEM + '|Sec/One|2', e.Key__c);
        Assert.areEqual('Sec|One', e.Sheet__c);
    }

    @IsTest
    static void headerOnlySheetGivesNoChunks() {
        init(book(new Map<String, List<List<Object>>>{
                'Only' => new List<List<Object>>{ header() }, 'Main' => qaRows(2) }, new List<String>{ 'Only', 'Main' }),
            new Echo(), 3, 1);
        Test.startTest();
        Run r = fullRun();
        GraphMock.setFixture(oneSheet('Only', new List<List<Object>>{ header() }));
        Run empty = fullRun();
        Test.stopTest();
        RFx_Exemplar_Sync__c l = log(r.logId);
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        Assert.areEqual(1, l.Chunks_Total__c, 'only Main has a chunk');
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Sheet__c = 'Only']);
        RFx_Exemplar_Sync__c e = log(empty.logId);
        Assert.areEqual('Failed', e.Status__c);
        Assert.areEqual('The workbook has no visible worksheet with content.', e.Message__c);
    }

    @IsTest
    static void multiRowHeaderRowsAreNotStored() {
        List<List<Object>> rows = qaRows(4);
        rows.add(1, row('HDR Section: general', 'HDR', 'HDR'));
        init(oneSheet('S', rows), new Echo(), 3, 2);
        Test.startTest();
        Run r = fullRun();
        Test.stopTest();
        RFx_Exemplar_Sync__c l = log(r.logId);
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        Assert.areEqual(4, l.Stored__c);
        Assert.areEqual(2, l.Skipped__c);
        Assert.areEqual(6, l.Rows_Read__c, 'header context rows are not counted twice');
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Row__c IN (1, 2)]);
    }

    @IsTest
    static void rangeStartingBelowRowOneUsesRealRowNumbers() {
        GraphMock.Fixture f = oneSheet('S', qaRows(4));
        f.firstRow = 5;
        init(f, new Echo(), 3, 1);
        Test.startTest();
        Run r = fullRun();
        Test.stopTest();
        Assert.areEqual('Success', log(r.logId).Status__c, log(r.logId).Message__c);
        List<RFx_Exemplar__c> ex = [SELECT Key__c, Row__c FROM RFx_Exemplar__c ORDER BY Row__c];
        Assert.areEqual(4, ex.size());
        Assert.areEqual(6, ex[0].Row__c);
        Assert.areEqual(9, ex[3].Row__c);
        Assert.areEqual(ITEM + '|S|6', ex[0].Key__c);
    }

    // ---------- validation and failure ----------

    /** Runs one single-chunk (last) step with an old-token row seeded; returns the log. */
    private static RFx_Exemplar_Sync__c singleStep(List<List<Object>> rows, Echo stub) {
        RfxPrompts.stub = stub;
        GraphMock.setFixture(oneSheet('S', rows));
        Run r = newRun();
        new RfxExemplarJob(r.logId, r.token, single(rows)).execute(null);
        return log(r.logId);
    }

    private static Echo scripted(List<String> modes) {
        Echo e = new Echo();
        e.script = modes;
        return e;
    }

    @IsTest
    static void emptyReplyThenValidRetrySucceeds() {
        List<List<Object>> rows = qaRows(3);
        init(oneSheet('S', rows), new Echo(), 50, 1);
        Echo stub = scripted(new List<String>{ 'empty', 'echo' });
        Test.startTest();
        RFx_Exemplar_Sync__c l = singleStep(rows, stub);
        Test.stopTest();
        Assert.areEqual(2, stub.calls);
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        Assert.areEqual(3, l.Stored__c);
        Assert.areEqual(0, n(l.Chunks_Incomplete__c));
    }

    @IsTest
    static void fencedReplyIsAccepted() {
        List<List<Object>> rows = qaRows(2);
        init(oneSheet('S', rows), new Echo(), 50, 1);
        Echo stub = scripted(new List<String>{ 'fenced' });
        Test.startTest();
        RFx_Exemplar_Sync__c l = singleStep(rows, stub);
        Test.stopTest();
        Assert.areEqual(1, stub.calls);
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        Assert.areEqual(2, l.Stored__c);
    }

    @IsTest
    static void emptyReplyTwiceMakesRunPartialAndDeletesNothing() {
        List<List<Object>> rows = qaRows(3);
        init(oneSheet('S', rows), new Echo(), 50, 1);
        insert staleRow(ITEM + '|S|99', 'OLD');
        Test.startTest();
        RFx_Exemplar_Sync__c l = singleStep(rows, scripted(new List<String>{ 'empty', 'empty' }));
        Test.stopTest();
        Assert.areEqual('Partial', l.Status__c);
        Assert.areEqual(INCOMPLETE_MESSAGE, l.Message__c);
        Assert.areEqual(1, l.Chunks_Incomplete__c);
        Assert.areEqual(1, l.Chunks_Done__c);
        Assert.areEqual(4, l.Rows_Read__c);
        Assert.areEqual(0, n(l.Stored__c));
        Assert.areEqual(0, n(l.Deleted__c));
        Assert.areEqual(1, exemplarCount(), 'old row kept');
        Assert.isNull(lockRow().Lock_Owner__c);
    }

    @IsTest
    static void bothAttemptsThrowStillCountsRowsRead() {
        List<List<Object>> rows = qaRows(3);
        init(oneSheet('S', rows), new Echo(), 50, 1);
        Test.startTest();
        RFx_Exemplar_Sync__c l = singleStep(rows, scripted(new List<String>{ 'throw', 'throw' }));
        Test.stopTest();
        Assert.areEqual('Partial', l.Status__c);
        Assert.areEqual(4, l.Rows_Read__c);
        Assert.areEqual(0, n(l.Stored__c));
        Assert.areEqual(0, n(l.Dropped_Blank__c));
        Assert.areEqual(0, n(l.Skipped__c));
        Assert.areEqual(0, n(l.Rejected_Leak__c));
        Assert.areEqual(0, n(l.Shape_Blank__c));
        Assert.areEqual(1, l.Chunks_Incomplete__c);
    }

    @IsTest
    static void calloutExceptionOnBothAttemptsIsPartialWithNoTextAndNothingDeleted() {
        List<List<Object>> rows = qaRows(3);
        init(oneSheet('S', rows), new Echo(), 50, 1);
        insert staleRow(ITEM + '|S|99', 'OLD');
        Test.startTest();
        RFx_Exemplar_Sync__c l = singleStep(rows, scripted(new List<String>{ 'callout', 'callout' }));
        Test.stopTest();
        Assert.areEqual('Partial', l.Status__c);
        Assert.areEqual(INCOMPLETE_MESSAGE, l.Message__c);
        Assert.areEqual(1, l.Chunks_Incomplete__c);
        Assert.areEqual(0, n(l.Stored__c));
        Assert.areEqual(0, n(l.Deleted__c));
        Assert.areEqual(1, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Key__c = :ITEM + '|S|99'], 'nothing deleted');
        Assert.isFalse(anyFieldContains(l, 'SECRET'), JSON.serialize(l));
        Assert.isFalse(anyFieldContains(l, 'CalloutException'), JSON.serialize(l));
    }

    @IsTest
    static void calloutExceptionOnFirstAttemptRetrySucceeds() {
        List<List<Object>> rows = qaRows(3);
        init(oneSheet('S', rows), new Echo(), 50, 1);
        Echo stub = scripted(new List<String>{ 'callout', 'echo' });
        Test.startTest();
        RFx_Exemplar_Sync__c l = singleStep(rows, stub);
        Test.stopTest();
        Assert.areEqual(2, stub.calls);
        Assert.areEqual('Success', l.Status__c);
        Assert.areEqual(3, l.Stored__c);
        Assert.isFalse(anyFieldContains(l, 'SECRET'));
    }

    @IsTest
    static void retryResultUsedWhenFirstYieldsNothingAndRetryIsIncomplete() {
        List<List<Object>> rows = qaRows(3);
        init(oneSheet('S', rows), new Echo(), 50, 1);
        insert staleRow(ITEM + '|S|99', 'OLD');
        Test.startTest();
        RFx_Exemplar_Sync__c l = singleStep(rows, scripted(new List<String>{ 'callout', 'missing' }));
        Test.stopTest();
        Assert.areEqual('Partial', l.Status__c);
        Assert.areEqual(1, l.Chunks_Incomplete__c);
        Assert.areEqual(2, l.Stored__c, 'rows 2 and 3 from the retry; row 4 missing');
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Key__c = :ITEM + '|S|4']);
        Assert.areEqual(0, n(l.Deleted__c));
        Assert.areEqual(1, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Key__c = :ITEM + '|S|99'], 'nothing deleted');
    }

    @IsTest
    static void missingInventedDuplicateAndMalformedRowsMakeRunPartialAndDeleteNothing() {
        List<List<Object>> rows = qaRows(3);
        init(oneSheet('S', rows), new Echo(), 50, 1);
        insert staleRow(ITEM + '|S|99', 'OLD');
        Test.startTest();
        for (String mode : new List<String>{ 'missing', 'invented', 'duplicate', 'malformed' }) {
            RFx_Exemplar_Sync__c l = singleStep(rows, scripted(new List<String>{ mode, mode }));
            Assert.areEqual('Partial', l.Status__c, mode);
            Assert.areEqual(INCOMPLETE_MESSAGE, l.Message__c, mode);
            Assert.areEqual(1, l.Chunks_Incomplete__c, mode);
            Assert.areEqual(0, n(l.Deleted__c), mode);
            Assert.areEqual(1, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Key__c = :ITEM + '|S|99'], mode + ': old row survives');
        }
        Test.stopTest();
    }

    @IsTest
    static void firstAttemptKeptWhenRetryThrows() {
        List<List<Object>> rows = qaRows(3);
        init(oneSheet('S', rows), new Echo(), 50, 1);
        Test.startTest();
        RFx_Exemplar_Sync__c l = singleStep(rows, scripted(new List<String>{ 'missing', 'throw' }));
        Test.stopTest();
        Assert.areEqual('Partial', l.Status__c);
        Assert.areEqual(2, l.Stored__c, 'rows 2 and 3 from the first attempt; row 4 missing');
        Assert.areEqual(1, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Key__c = :ITEM + '|S|3']);
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Key__c = :ITEM + '|S|4']);
    }

    @IsTest
    static void leakInQuestionOrCategoryIsNotStoredAndRunIsPartial() {
        List<List<Object>> rows = new List<List<Object>>{
            header(), row('Plain', 'Answer', 'Cat'), row('LEAKQ', 'Answer', 'Cat'), row('LEAKC', 'Answer', 'Cat')
        };
        init(oneSheet('S', rows), new Echo(), 50, 1);
        insert staleRow(ITEM + '|S|99', 'OLD');
        Test.startTest();
        RFx_Exemplar_Sync__c l = singleStep(rows, new Echo());
        Test.stopTest();
        Assert.areEqual('Partial', l.Status__c);
        Assert.areEqual(INCOMPLETE_MESSAGE, l.Message__c);
        Assert.areEqual(2, l.Rejected_Leak__c);
        Assert.areEqual(1, l.Stored__c);
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Row__c IN (3, 4)]);
        Assert.areEqual(1, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Key__c = :ITEM + '|S|99'], 'nothing deleted');
    }

    @IsTest
    static void malformedReplyMessageNeverReachesTheLog() {
        List<List<Object>> rows = qaRows(2);
        init(oneSheet('S', rows), new Echo(), 50, 1);
        Test.startTest();
        RFx_Exemplar_Sync__c l = singleStep(rows, scripted(new List<String>{ 'throw', 'garbage' }));
        Test.stopTest();
        Assert.areEqual('Partial', l.Status__c);
        Assert.isFalse(anyFieldContains(l, 'SECRET'), JSON.serialize(l));
    }

    @IsTest
    static void graphErrorMessagesAreFixedTexts() {
        init(oneSheet('S', qaRows(2)), new Echo(), 3, 1);
        Map<Integer, String> expected = new Map<Integer, String>{
            403 => 'Graph refused access to the file.',
            404 => 'The file was not found.',
            500 => 'Graph returned an error while reading the file.'
        };
        Test.startTest();
        for (Integer code : expected.keySet()) {
            GraphMock.reset();
            GraphMock.setFixture(oneSheet('S', qaRows(2)));
            GraphMock.failureText = 'SECRET graph detail';
            GraphMock.failRoute('/workbook/worksheets', code, null);
            Run r = newRun();
            new RfxExemplarJob(r.logId, r.token).execute(null);
            RFx_Exemplar_Sync__c l = log(r.logId);
            Assert.areEqual('Failed', l.Status__c, String.valueOf(code));
            Assert.areEqual(expected.get(code), l.Message__c);
            Assert.isFalse(anyFieldContains(l, 'SECRET'));
        }
        Test.stopTest();
    }

    // ---------- bounds (boundary passes, boundary + 1 fails) ----------

    /** Runs the read step against the fixture; returns the log. */
    private static RFx_Exemplar_Sync__c readWith(GraphMock.Fixture f) {
        GraphMock.reset();
        GraphMock.setFixture(f);
        RfxJobs.heldInTest.clear();
        Run r = newRun();
        new RfxExemplarJob(r.logId, r.token).execute(null);
        return log(r.logId);
    }

    private static void assertReadPasses(RFx_Exemplar_Sync__c l) {
        Assert.areEqual('Running', l.Status__c, 'message: ' + l.Message__c);
        Assert.isTrue(l.Chunks_Total__c > 0);
        Assert.areEqual(1, RfxJobs.heldInTest.size());
    }

    private static void assertReadFails(RFx_Exemplar_Sync__c l, String message) {
        Assert.areEqual('Failed', l.Status__c);
        Assert.areEqual(message, l.Message__c);
        Assert.areEqual(0, RfxJobs.heldInTest.size());
        Assert.isNull(lockRow().Lock_Owner__c, 'lock released');
    }

    @IsTest
    static void oversizedFileFailsRun() {
        init(oneSheet('S', qaRows(2)), new Echo(), 3, 1);
        Test.startTest();
        GraphMock.Fixture ok = oneSheet('S', qaRows(2));
        ok.size = GraphClient.MAX_DOWNLOAD_BYTES;
        assertReadPasses(readWith(ok));
        GraphMock.Fixture big = oneSheet('S', qaRows(2));
        big.size = GraphClient.MAX_DOWNLOAD_BYTES + 1;
        assertReadFails(readWith(big), RfxExemplarJob.TOO_LARGE_MESSAGE);
        Test.stopTest();
    }

    @IsTest
    static void tooManySheetsFailsRun() {
        init(oneSheet('S', qaRows(2)), new Echo(), 3, 1);
        Test.startTest();
        for (Integer count : new List<Integer>{ RfxExemplarJob.MAX_SHEETS, RfxExemplarJob.MAX_SHEETS + 1 }) {
            Map<String, List<List<Object>>> sheets = new Map<String, List<List<Object>>>();
            List<String> names = new List<String>();
            for (Integer i = 0; i < count; i++) {
                names.add('S' + i);
                sheets.put('S' + i, qaRows(1));
            }
            RFx_Exemplar_Sync__c l = readWith(book(sheets, names));
            if (count == RfxExemplarJob.MAX_SHEETS) {
                assertReadPasses(l);
            } else {
                assertReadFails(l, RfxExemplarJob.TOO_MANY_SHEETS_MESSAGE);
            }
        }
        Test.stopTest();
    }

    @IsTest
    static void readMeSheetIsExcluded() {
        Map<String, List<List<Object>>> sheets = new Map<String, List<List<Object>>>{
            'ReadMe' => qaRows(2), 'Answers' => qaRows(2) };
        init(book(sheets, new List<String>{ 'ReadMe', 'Answers' }), new Echo(), 3, 1);
        Test.startTest();
        Run r = fullRun();
        Test.stopTest();
        Assert.areEqual('Success', log(r.logId).Status__c, log(r.logId).Message__c);
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Sheet__c = 'ReadMe']);
        Assert.isTrue([SELECT COUNT() FROM RFx_Exemplar__c WHERE Sheet__c = 'Answers'] > 0);
    }

    @IsTest
    static void excludedNameMatchIsCaseInsensitiveAndTrimmed() {
        Map<String, List<List<Object>>> sheets = new Map<String, List<List<Object>>>{
            ' README ' => qaRows(2), 'Answers' => qaRows(2) };
        init(book(sheets, new List<String>{ ' README ', 'Answers' }), new Echo(), 3, 1);
        Test.startTest();
        Run r = fullRun();
        Test.stopTest();
        Assert.areEqual('Success', log(r.logId).Status__c, log(r.logId).Message__c);
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Sheet__c != 'Answers']);
        Assert.isTrue([SELECT COUNT() FROM RFx_Exemplar__c WHERE Sheet__c = 'Answers'] > 0);
    }

    @IsTest
    static void workbookWithOnlyReadMeFailsWithNoContent() {
        init(oneSheet('ReadMe', qaRows(2)), new Echo(), 3, 1);
        Test.startTest();
        assertReadFails(readWith(oneSheet('ReadMe', qaRows(2))), RfxExemplarJob.NO_CONTENT_MESSAGE);
        Test.stopTest();
    }

    @IsTest
    static void maxSheetsCountsOnlyNonExcludedSheets() {
        init(oneSheet('S', qaRows(2)), new Echo(), 3, 1);
        Test.startTest();
        Map<String, List<List<Object>>> sheets = new Map<String, List<List<Object>>>{ 'ReadMe' => qaRows(1) };
        List<String> names = new List<String>{ 'ReadMe' };
        for (Integer i = 0; i < RfxExemplarJob.MAX_SHEETS; i++) {
            names.add('S' + i);
            sheets.put('S' + i, qaRows(1));
        }
        assertReadPasses(readWith(book(sheets, names)));
        Test.stopTest();
    }

    private static List<List<Object>> narrowRows(Integer count) {
        List<List<Object>> rows = new List<List<Object>>();
        for (Integer i = 0; i < count; i++) {
            rows.add(new List<Object>{ 'q' });
        }
        return rows;
    }

    @IsTest
    static void tooManyRowsFailsRun() {
        init(oneSheet('S', qaRows(2)), new Echo(), 20, 1);
        Test.startTest();
        // Chunks are capped at 8 rows, so MAX_CHUNKS (100) is reached at 800 rows, before the row cap.
        Integer maxChunkRows = RfxExemplarJob.MAX_CHUNKS * RfxExemplarJob.EXEMPLAR_MAX_ROWS_PER_CHUNK;
        assertReadPasses(readWith(oneSheet('S', narrowRows(maxChunkRows))));
        assertReadFails(readWith(oneSheet('S', narrowRows(maxChunkRows + 1))), RfxExemplarJob.TOO_MANY_CHUNKS_MESSAGE);
        assertReadFails(readWith(oneSheet('S', narrowRows(RfxExemplarJob.MAX_ROWS_PER_SHEET))), RfxExemplarJob.TOO_MANY_CHUNKS_MESSAGE);
        assertReadFails(readWith(oneSheet('S', narrowRows(RfxExemplarJob.MAX_ROWS_PER_SHEET + 1))), RfxExemplarJob.TOO_MANY_ROWS_MESSAGE);
        Test.stopTest();
    }

    private static List<List<Object>> wideRows(Integer cols) {
        List<Object> r = new List<Object>();
        for (Integer i = 0; i < cols; i++) {
            r.add('c');
        }
        return new List<List<Object>>{ r, r.clone() };
    }

    @IsTest
    static void tooManyColumnsFailsRun() {
        init(oneSheet('S', qaRows(2)), new Echo(), 3, 1);
        Test.startTest();
        assertReadPasses(readWith(oneSheet('S', wideRows(RfxExemplarJob.MAX_COLUMNS))));
        assertReadFails(readWith(oneSheet('S', wideRows(RfxExemplarJob.MAX_COLUMNS + 1))), RfxExemplarJob.TOO_MANY_COLUMNS_MESSAGE);
        Test.stopTest();
    }

    @IsTest
    static void tooManyChunksFailsRun() {
        init(oneSheet('S', qaRows(2)), new Echo(), 2, 1);
        Test.startTest();
        RFx_Exemplar_Sync__c ok = readWith(oneSheet('S', narrowRows(RfxExemplarJob.MAX_CHUNKS * 2)));
        assertReadPasses(ok);
        Assert.areEqual(RfxExemplarJob.MAX_CHUNKS, ok.Chunks_Total__c);
        assertReadFails(readWith(oneSheet('S', narrowRows(RfxExemplarJob.MAX_CHUNKS * 2 + 1))), RfxExemplarJob.TOO_MANY_CHUNKS_MESSAGE);
        Test.stopTest();
    }

    /** 3 rows x 30 columns; chunk 0 (rows 1-2, header row 1) is padded so its JSON is exactly `target` characters. */
    private static List<List<Object>> rowsForChunkJson(Integer target) {
        List<List<Object>> rows = new List<List<Object>>();
        for (Integer r = 0; r < 3; r++) {
            List<Object> cells = new List<Object>();
            for (Integer c = 0; c < 30; c++) {
                cells.add('x'.repeat(650));
            }
            rows.add(cells);
        }
        Integer base = chunkJsonOf(rows).length();
        rows[1][0] = 'x'.repeat(650 + target - base);
        Assert.areEqual(target, chunkJsonOf(rows).length(), 'test setup');
        return rows;
    }

    private static String chunkJsonOf(List<List<Object>> rows) {
        GraphClient.UsedRange h = new GraphClient.UsedRange();
        h.address = '\'S\'!A1:AD1';
        h.values = new List<List<Object>>{ rows[0] };
        GraphClient.UsedRange b = new GraphClient.UsedRange();
        b.address = '\'S\'!A1:AD2';
        b.values = new List<List<Object>>{ rows[0], rows[1] };
        return RfxExemplarSanitizer.chunkJson('S', h, b, RfxExemplarJob.MAX_CELL_CHARS);
    }

    @IsTest
    static void oversizedChunkJsonFailsRun() {
        init(oneSheet('S', qaRows(2)), new Echo(), 2, 1);
        Test.startTest();
        Map<Integer, String> expected = new Map<Integer, String>{
            RfxExemplarJob.MAX_CHUNK_JSON_CHARS => 'Success',
            RfxExemplarJob.MAX_CHUNK_JSON_CHARS + 1 => 'Failed'
        };
        for (Integer target : expected.keySet()) {
            List<List<Object>> rows = rowsForChunkJson(target);
            GraphMock.reset();
            GraphMock.setFixture(oneSheet('S', rows));
            Run r = newRun();
            new RfxExemplarJob(r.logId, r.token, state(new List<RfxExemplarJob.ChunkRef>{
                ref('S', addr('S', 1, 3, 'AD'), 0) }, 0, 2, 1)).execute(null);
            RFx_Exemplar_Sync__c l = log(r.logId);
            Assert.areEqual(expected.get(target), l.Status__c, l.Message__c);
            if (expected.get(target) == 'Failed') {
                Assert.areEqual(RfxExemplarJob.CHUNK_TOO_LARGE_MESSAGE, l.Message__c);
            }
        }
        Test.stopTest();
    }

    @IsTest
    static void longItemIdFailsRun() {
        init(oneSheet('S', qaRows(2)), new Echo(), 3, 1);
        Test.startTest();
        GraphMock.Fixture ok = oneSheet('S', qaRows(2));
        ok.itemId = 'I'.repeat(100);
        assertReadPasses(readWith(ok));
        GraphMock.Fixture tooLong = oneSheet('S', qaRows(2));
        tooLong.itemId = 'I'.repeat(101);
        assertReadFails(readWith(tooLong), RfxExemplarJob.LONG_ID_MESSAGE);
        Test.stopTest();
    }

    @IsTest
    static void nonXlsxLinkFailsRun() {
        init(oneSheet('S', qaRows(2)), new Echo(), 3, 1);
        Test.startTest();
        GraphMock.Fixture ok = oneSheet('S', qaRows(2));
        ok.fileName = 'Answers.XLSX';
        assertReadPasses(readWith(ok));
        GraphMock.Fixture xlsm = oneSheet('S', qaRows(2));
        xlsm.fileName = 'Answers.xlsm';
        assertReadFails(readWith(xlsm), RfxExemplarJob.NOT_XLSX_MESSAGE);
        Test.stopTest();
    }

    // ---------- delete scope ----------

    @IsTest
    static void staleRowsOverCapAreNotDeleted() {
        List<List<Object>> rows = qaRows(2);
        init(oneSheet('S', rows), new Echo(), 50, 1);
        List<RFx_Exemplar__c> stale = new List<RFx_Exemplar__c>();
        for (Integer i = 0; i < RfxExemplarJob.MAX_STALE_DELETE + 1; i++) {
            stale.add(new RFx_Exemplar__c(Key__c = ITEM + '|Old|' + (1000 + i), Source_File_Id__c = ITEM, Run_Token__c = 'OLD'));
        }
        insert stale;
        Test.startTest();
        RFx_Exemplar_Sync__c l = singleStep(rows, new Echo());
        Test.stopTest();
        Assert.areEqual('Partial', l.Status__c);
        Assert.areEqual('Too many old exemplars to remove automatically.', l.Message__c);
        Assert.areEqual(RfxExemplarJob.MAX_STALE_DELETE + 1, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Run_Token__c = 'OLD']);
        Assert.areEqual(0, n(l.Deleted__c));
    }

    @IsTest
    static void deleteFailureIsAllOrNoneAndPartial() {
        List<List<Object>> rows = qaRows(2);
        init(oneSheet('S', rows), new Echo(), 50, 1);
        User u = restrictedUser(true, false);
        insert new List<RFx_Exemplar__c>{ staleRow(ITEM + '|S|98', 'OLD'), staleRow(ITEM + '|S|99', null) };
        Run r = newRun();
        Test.startTest();
        System.runAs(u) {
            new RfxExemplarJob(r.logId, r.token, single(rows)).execute(null);
        }
        Test.stopTest();
        RFx_Exemplar_Sync__c l = log(r.logId);
        Assert.areEqual('Partial', l.Status__c);
        Assert.areEqual('Old exemplars could not be removed.', l.Message__c);
        Assert.areEqual(2, l.Stored__c);
        Assert.areEqual(0, n(l.Deleted__c));
        Assert.areEqual(2, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Row__c = null OR Key__c LIKE '%|9_'], 'no stale row deleted');
        Assert.isNull(lockRow().Lock_Owner__c);
    }

    @IsTest
    static void staleQueryAccessFailureIsPartial() {
        // Only a header and a blank row: nothing to upsert, so the stale query is the first exemplar access.
        List<List<Object>> rows = new List<List<Object>>{ header(), row('Question only', '', '') };
        init(oneSheet('S', rows), new Echo(), 50, 1);
        User u = restrictedUser(false, false);
        insert staleRow(ITEM + '|S|99', 'OLD');
        Run r = newRun();
        Test.startTest();
        System.runAs(u) {
            new RfxExemplarJob(r.logId, r.token, single(rows)).execute(null);
        }
        Test.stopTest();
        RFx_Exemplar_Sync__c l = log(r.logId);
        Assert.areEqual('Partial', l.Status__c);
        Assert.areEqual('Old exemplars could not be read.', l.Message__c);
        Assert.areEqual(1, exemplarCount(), 'nothing deleted');
    }

    @IsTest
    static void upsertRowFailureIsPartialAndSuppressesDelete() {
        List<List<Object>> rows = new List<List<Object>>{
            header(), row('Plain', 'Answer', 'Cat'), row('LONGCAT', 'Answer', 'Cat'), row('Other', 'Answer', 'Cat')
        };
        init(oneSheet('S', rows), new Echo(), 50, 1);
        insert staleRow(ITEM + '|S|99', 'OLD');
        Test.startTest();
        RFx_Exemplar_Sync__c l = singleStep(rows, new Echo());
        Test.stopTest();
        Assert.areEqual('Partial', l.Status__c);
        Assert.areEqual('Some exemplars could not be saved; nothing was deleted.', l.Message__c);
        Assert.areEqual(2, l.Stored__c, 'the other rows saved');
        Assert.areEqual(2, l.Skipped__c, 'header row + failed row');
        Assert.areEqual(1, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Key__c = :ITEM + '|S|2']);
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Key__c = :ITEM + '|S|3']);
        Assert.areEqual(1, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Key__c = :ITEM + '|S|99'], 'old row survives');
    }

    @IsTest
    static void incompleteChunkSuppressesDelete() {
        init(oneSheet('Answers', mixedRows()), scripted(new List<String>{ 'echo', 'echo', 'missing', 'missing' }), 3, 1);
        insert staleRow(ITEM + '|Answers|99', 'OLD');
        Test.startTest();
        Run r = fullRun();
        Test.stopTest();
        RFx_Exemplar_Sync__c l = log(r.logId);
        Assert.areEqual('Partial', l.Status__c);
        Assert.areEqual(INCOMPLETE_MESSAGE, l.Message__c);
        Assert.areEqual(3, l.Chunks_Done__c);
        Assert.areEqual(1, l.Chunks_Incomplete__c);
        Assert.areEqual(1, [SELECT COUNT() FROM RFx_Exemplar__c WHERE Key__c = :ITEM + '|Answers|99'], 'old row survives');
    }

    // ---------- real finalizer ----------

    @IsTest
    static void unhandledExceptionInChunkStepFailsRunViaRealFinalizer() {
        List<List<Object>> rows = qaRows(2);
        init(oneSheet('S', rows), new Echo(), 50, 1);
        RfxExemplarJob.simulatedChunkCrash = new NullPointerException();
        Run r = newRun();
        Test.startTest();
        System.enqueueJob(new RfxExemplarJob(r.logId, r.token, single(rows)));
        try {
            Test.stopTest();
        } catch (Exception e) {
            // The platform may surface the job's unhandled exception here; the finalizer still runs.
            Assert.isTrue(e instanceof NullPointerException, e.getTypeName());
        }
        RFx_Exemplar_Sync__c l = log(r.logId);
        Assert.areEqual('Failed', l.Status__c);
        Assert.isTrue(l.Message__c.startsWith('The sync stopped on an unexpected error ('), l.Message__c);
        Assert.isFalse(anyFieldContains(l, 'SECRET'));
        Assert.isNull(lockRow().Lock_Owner__c, 'lock released');
        Assert.areEqual(0, exemplarCount());
    }

    @IsTest
    static void unhandledExceptionInReadStepFailsRunViaRealFinalizer() {
        init(oneSheet('S', qaRows(2)), new Echo(), 3, 1);
        RfxExemplarJob.simulatedCrash = new BoomException('SECRET read crash');
        Run r = newRun();
        Test.startTest();
        System.enqueueJob(new RfxExemplarJob(r.logId, r.token));
        try {
            Test.stopTest();
        } catch (Exception e) {
            Assert.isTrue(e.getMessage().contains('SECRET'), e.getMessage());
        }
        RFx_Exemplar_Sync__c l = log(r.logId);
        Assert.areEqual('Failed', l.Status__c);
        Assert.isTrue(l.Message__c.startsWith('The sync stopped on an unexpected error ('), l.Message__c);
        Assert.isFalse(anyFieldContains(l, 'SECRET'));
        Assert.isNull(lockRow().Lock_Owner__c, 'lock released');
    }
}

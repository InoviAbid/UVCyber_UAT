/**
 * The exemplar sync job: one Queueable per step. The read step sizes the workbook (used-range addresses only, no
 * cell values) and builds chunk references; each chunk step re-reads its own cell range, sanitizes it with the
 * UVC_Exemplar_Extract prompt template, stores the result, and the last chunk deletes stale exemplars of the file.
 *
 * Every step runs in this order (Salesforce forbids a callout after DML in the same transaction):
 *  1. attach RfxExemplarSync.RunFinalizer (only as a real Queueable);
 *  2. read-only lease check; lost -> supersede own log row (the step's only write) and stop;
 *  3. all callouts (Graph reads, hash checks, model calls);
 *  4. write phase: renew the lease under the row lock (lost -> supersede and stop), then log/exemplar DML,
 *     the stale delete, and the next enqueue or finishRun.
 *
 * No workbook text is kept in queued state or written to the log: state holds ids, the item hash, counts and
 * (sheet, used-range address, index) references. Every log message is a fixed text plus counts.
 */
public with sharing class RfxExemplarJob implements Queueable, Database.AllowsCallouts {
    public static final String TEMPLATE = 'UVC_Exemplar_Extract';
    public static final Integer MAX_SHEETS = 10;
    /** Non-answer sheets (lower-case, trimmed) the sync never reads. */
    public static final Set<String> EXCLUDED_SHEETS = new Set<String>{ 'readme' };
    public static final Integer MAX_ROWS_PER_SHEET = 2000;
    public static final Integer MAX_COLUMNS = 30;
    public static final Integer MAX_CHUNKS = 100;
    /** Real SME answers are long: cap rows per model call regardless of the shared setting. */
    public static final Integer EXEMPLAR_MAX_ROWS_PER_CHUNK = 8;
    public static final Integer MAX_CELL_CHARS = 2000;
    public static final Integer MAX_CHUNK_JSON_CHARS = 60000;
    public static final Integer MAX_STALE_DELETE = 2000;
    public static final Integer MAX_ITEM_ID_CHARS = 100;

    public static final String HASH_MESSAGE = 'The file has no version hash or changed while it was being read; run the sync again.';
    public static final String NOT_XLSX_MESSAGE = 'The linked file is not an .xlsx workbook; only .xlsx files are read.';
    public static final String TOO_LARGE_MESSAGE = 'The file is larger than 12 MB, the most the sync reads.';
    public static final String LONG_ID_MESSAGE = 'The file id is longer than 100 characters, the most the sync supports.';
    public static final String TOO_MANY_SHEETS_MESSAGE = 'The workbook has more than 10 visible worksheets, the most the sync reads.';
    public static final String TOO_MANY_ROWS_MESSAGE = 'A worksheet has more than 2000 rows, the most the sync reads.';
    public static final String TOO_MANY_COLUMNS_MESSAGE = 'A worksheet has more than 30 columns, the most the sync reads.';
    public static final String TOO_MANY_CHUNKS_MESSAGE = 'The workbook needs more than 100 chunks, the most the sync runs.';
    public static final String CHUNK_TOO_LARGE_MESSAGE = 'A chunk of rows is larger than 60000 characters, the most the sync sends to the model.';
    public static final String NO_CONTENT_MESSAGE = 'The workbook has no visible worksheet with content.';
    public static final String LAYOUT_MESSAGE = 'A worksheet range could not be read.';
    public static final String ACCESS_MESSAGE = 'Graph refused access to the file.';
    public static final String NOT_FOUND_MESSAGE = 'The file was not found.';
    public static final String GRAPH_MESSAGE = 'Graph returned an error while reading the file.';
    public static final String INCOMPLETE_MESSAGE = 'Some rows could not be processed; nothing was deleted.';
    public static final String SAVE_FAILED_MESSAGE = 'Some exemplars could not be saved; nothing was deleted.';
    public static final String STALE_READ_MESSAGE = 'Old exemplars could not be read.';
    public static final String STALE_CAP_MESSAGE = 'Too many old exemplars to remove automatically.';
    public static final String STALE_DELETE_MESSAGE = 'Old exemplars could not be removed.';

    /** Test seam: thrown in the read step's callout phase to exercise the real finalizer. */
    @TestVisible
    static Exception simulatedCrash;

    /** Test seam: thrown in the chunk step's callout phase (outside the model attempt). */
    @TestVisible
    static Exception simulatedChunkCrash;

    /** One chunk: the sheet, its used-range address (no cell text) and the chunk index within the sheet. */
    public class ChunkRef {
        public String sheet;
        public String address;
        public Integer index;
    }

    /** Queued state of a chunk step: ids, hash, references and counters only. */
    public class State {
        public String driveId;
        public String itemId;
        public String itemHash;
        public String fileName;
        public List<ChunkRef> refs = new List<ChunkRef>();
        public Integer position = 0;
        public Integer rowsPerChunk;
        public Integer contextRows;
        public Integer rowsRead = 0;
        public Integer stored = 0;
        public Integer droppedBlank = 0;
        public Integer skipped = 0;
        public Integer rejectedLeak = 0;
        public Integer shapeBlank = 0;
        public Integer chunksDone = 0;
        public Integer chunksIncomplete = 0;
        public Integer deleted = 0;
        public Boolean clean = true;
        public String finalReason;
        public Integer throttleAttempt = 0;
    }

    private final Id logId;
    private final String token;
    private final Integer readAttempt;
    @TestVisible
    private final State state;

    /** Read step. */
    public RfxExemplarJob(Id logId, String token) {
        this(logId, token, 0);
    }

    private RfxExemplarJob(Id logId, String token, Integer readAttempt) {
        this.logId = logId;
        this.token = token;
        this.readAttempt = readAttempt;
    }

    /** Chunk step at state.position. */
    public RfxExemplarJob(Id logId, String token, State state) {
        this.logId = logId;
        this.token = token;
        this.readAttempt = 0;
        this.state = state;
    }

    public void execute(QueueableContext ctx) {
        if (ctx != null) {
            System.attachFinalizer(new RfxExemplarSync.RunFinalizer(logId, token));
        }
        if (!RfxExemplarSync.leaseValid(token)) {
            RfxExemplarSync.supersede(logId);
            return;
        }
        if (state == null) {
            readStep();
        } else {
            chunkStep();
        }
    }

    // ---------- read step ----------

    private void readStep() {
        String failMessage;
        Integer retryDelay;
        State next;
        // Callout phase: no DML.
        try {
            if (simulatedCrash != null) {
                throw simulatedCrash;
            }
            String url = RfxSettings.exemplarFileUrl();
            if (url == null) {
                failMessage = RfxExemplarSync.NO_LINK_MESSAGE;
            } else {
                GraphClient g = new GraphClient();
                GraphClient.DriveItem file = g.resolveShareLink(url);
                failMessage = checkFile(file);
                if (failMessage == null) {
                    List<String> sheets = new List<String>();
                    for (String name : g.listVisibleWorksheets(file.driveId, file.id)) {
                        if (name == null || !EXCLUDED_SHEETS.contains(name.trim().toLowerCase())) {
                            sheets.add(name);
                        }
                    }
                    if (sheets.size() > MAX_SHEETS) {
                        failMessage = TOO_MANY_SHEETS_MESSAGE;
                    } else {
                        List<String> addresses = new List<String>();
                        for (String sheet : sheets) {
                            addresses.add(g.usedRangeAddress(file.driveId, file.id, sheet));
                        }
                        GraphClient.DriveItem again = g.getItem(file.driveId, file.id);
                        if (!sameHash(file.quickXorHash, again)) {
                            failMessage = HASH_MESSAGE;
                        } else {
                            next = newState(file);
                            failMessage = buildRefs(next, sheets, addresses);
                        }
                    }
                }
            }
        } catch (GraphClient.GraphException e) {
            if (e.isRetryable() && readAttempt < RfxJobs.MAX_THROTTLE_RETRIES) {
                retryDelay = RfxJobs.delayFor(e);
            } else {
                failMessage = graphMessage(e);
            }
        } catch (RfxExemplarSanitizer.SanitizeException e) {
            failMessage = LAYOUT_MESSAGE;
        }

        // Write phase.
        if (!RfxExemplarSync.renewLock(token)) {
            RfxExemplarSync.supersede(logId);
            return;
        }
        if (retryDelay != null) {
            RfxJobs.enqueue(new RfxExemplarJob(logId, token, readAttempt + 1), retryDelay);
            return;
        }
        if (failMessage != null) {
            RfxExemplarSync.failRun(logId, token, failMessage);
            return;
        }
        Database.update(new RFx_Exemplar_Sync__c(Id = logId, Chunks_Total__c = next.refs.size(),
            File_Name__c = next.fileName, Item_Hash__c = next.itemHash.left(255)), AccessLevel.USER_MODE);
        RfxJobs.enqueue(new RfxExemplarJob(logId, token, next), null);
    }

    private static String checkFile(GraphClient.DriveItem file) {
        if (file == null || String.isBlank(file.id) || String.isBlank(file.driveId)) {
            return GRAPH_MESSAGE;
        }
        if (file.name == null || !file.name.toLowerCase().endsWith('.xlsx')) {
            return NOT_XLSX_MESSAGE;
        }
        if (file.size != null && file.size > GraphClient.MAX_DOWNLOAD_BYTES) {
            return TOO_LARGE_MESSAGE;
        }
        if (file.id.length() > MAX_ITEM_ID_CHARS) {
            return LONG_ID_MESSAGE;
        }
        if (String.isBlank(file.quickXorHash)) {
            return HASH_MESSAGE;
        }
        return null;
    }

    private static State newState(GraphClient.DriveItem file) {
        State s = new State();
        s.driveId = file.driveId;
        s.itemId = file.id;
        s.itemHash = file.quickXorHash;
        s.fileName = file.name.left(255);
        s.rowsPerChunk = Math.min(RfxSettings.rowsPerChunk(), EXEMPLAR_MAX_ROWS_PER_CHUNK);
        s.contextRows = RfxSettings.contextRows();
        return s;
    }

    /** Fills s.refs; returns a fixed failure message or null. */
    private static String buildRefs(State s, List<String> sheets, List<String> addresses) {
        for (Integer i = 0; i < sheets.size(); i++) {
            String address = addresses[i];
            if (RfxExemplarSanitizer.rowCount(address) > MAX_ROWS_PER_SHEET) {
                return TOO_MANY_ROWS_MESSAGE;
            }
            if (RfxExemplarSanitizer.columnCount(address) > MAX_COLUMNS) {
                return TOO_MANY_COLUMNS_MESSAGE;
            }
            Integer chunks = RfxExemplarSanitizer.chunkCount(address, s.rowsPerChunk);
            if (s.refs.size() + chunks > MAX_CHUNKS) {
                return TOO_MANY_CHUNKS_MESSAGE;
            }
            for (Integer k = 0; k < chunks; k++) {
                ChunkRef r = new ChunkRef();
                r.sheet = sheets[i];
                r.address = address;
                r.index = k;
                s.refs.add(r);
            }
        }
        return s.refs.isEmpty() ? NO_CONTENT_MESSAGE : null;
    }

    // ---------- chunk step ----------

    private void chunkStep() {
        ChunkRef ref = state.refs[state.position];
        Boolean last = state.position == state.refs.size() - 1;
        String failMessage;
        Integer retryDelay;
        Integer rowsRead = 0;
        RfxExemplarSanitizer.Result chosen;
        Boolean incomplete = false;

        // Callout phase: no DML.
        try {
            if (simulatedChunkCrash != null) {
                throw simulatedChunkCrash;
            }
            GraphClient g = new GraphClient();
            if (!sameHash(state.itemHash, g.getItem(state.driveId, state.itemId))) {
                failMessage = HASH_MESSAGE;
            } else {
                GraphClient.UsedRange header = g.rangeAt(state.driveId, state.itemId, ref.sheet,
                    RfxExemplarSanitizer.headerAddress(ref.address, state.contextRows));
                GraphClient.UsedRange body = g.rangeAt(state.driveId, state.itemId, ref.sheet,
                    RfxExemplarSanitizer.chunkAddress(ref.address, state.rowsPerChunk, ref.index));
                if (!sameHash(state.itemHash, g.getItem(state.driveId, state.itemId))) {
                    failMessage = HASH_MESSAGE;
                } else {
                    String chunk = RfxExemplarSanitizer.chunkJson(ref.sheet, header, body, MAX_CELL_CHARS);
                    header = null;
                    body = null;
                    if (chunk.length() > MAX_CHUNK_JSON_CHARS) {
                        failMessage = CHUNK_TOO_LARGE_MESSAGE;
                    } else {
                        rowsRead = RfxExemplarSanitizer.rowsInChunk(chunk);
                        RfxExemplarSanitizer.Result first = attempt(chunk);
                        if (first != null && first.complete) {
                            chosen = first;
                        } else {
                            RfxExemplarSanitizer.Result retry = attempt(chunk);
                            if (retry != null && retry.complete) {
                                chosen = retry;
                            } else {
                                chosen = first != null ? first : retry;
                                incomplete = true;
                            }
                        }
                        chunk = null;
                        if (last && !sameHash(state.itemHash, g.getItem(state.driveId, state.itemId))) {
                            failMessage = HASH_MESSAGE;
                        }
                    }
                }
            }
        } catch (GraphClient.GraphException e) {
            if (e.isRetryable() && state.throttleAttempt < RfxJobs.MAX_THROTTLE_RETRIES) {
                retryDelay = RfxJobs.delayFor(e);
            } else {
                failMessage = graphMessage(e);
            }
        } catch (RfxExemplarSanitizer.SanitizeException e) {
            failMessage = LAYOUT_MESSAGE;
        }

        // Write phase.
        if (!RfxExemplarSync.renewLock(token)) {
            RfxExemplarSync.supersede(logId);
            return;
        }
        if (retryDelay != null) {
            state.throttleAttempt++;
            RfxJobs.enqueue(new RfxExemplarJob(logId, token, state), retryDelay);
            return;
        }
        if (failMessage != null) {
            RfxExemplarSync.failRun(logId, token, failMessage);
            return;
        }

        state.throttleAttempt = 0;
        state.rowsRead += rowsRead;
        state.chunksDone++;
        if (chosen != null) {
            state.droppedBlank += chosen.droppedBlank;
            state.skipped += chosen.skipped;
            state.rejectedLeak += chosen.rejectedLeak;
            state.shapeBlank += chosen.shapeBlank;
        }
        if (incomplete) {
            state.chunksIncomplete++;
            markNotClean(INCOMPLETE_MESSAGE);
        }
        if (chosen != null && !chosen.rows.isEmpty()) {
            store(chosen.rows);
        }

        if (!last) {
            state.position++;
            Database.update(counters(), AccessLevel.USER_MODE);
            RfxJobs.enqueue(new RfxExemplarJob(logId, token, state), null);
            return;
        }

        if (state.clean) {
            deleteStale();
        }
        Database.update(counters(), AccessLevel.USER_MODE);
        RfxExemplarSync.finishRun(logId, token, state.clean ? 'Success' : 'Partial',
            state.finalReason != null ? state.finalReason : summary());
    }

    /** One model call and strict parse; null when the call fails or the reply cannot be read. */
    private static RfxExemplarSanitizer.Result attempt(String chunk) {
        String reply;
        try {
            reply = RfxPrompts.generate(TEMPLATE, new Map<String, String>{ 'Sheet_Data' => chunk });
        } catch (Exception e) {
            return null; // any failure is a failed attempt; no exception text is kept
        }
        try {
            return RfxExemplarSanitizer.parse(reply, chunk);
        } catch (RfxExemplarSanitizer.SanitizeException e) {
            return null;
        }
    }

    private void store(List<RfxExemplarSanitizer.Row> rows) {
        List<RFx_Exemplar__c> records = new List<RFx_Exemplar__c>();
        for (RfxExemplarSanitizer.Row r : rows) {
            records.add(new RFx_Exemplar__c(
                Key__c = state.itemId + '|' + r.sheet.replace('|', '/') + '|' + r.row,
                Question__c = r.question,
                Answer__c = r.answer,
                Category__c = r.category,
                Shape__c = r.shape,
                Sheet__c = r.sheet.left(255),
                Row__c = r.row,
                Source_File_Id__c = state.itemId,
                Source_File_Name__c = state.fileName == null ? null : state.fileName.left(255),
                Run_Token__c = token));
        }
        Integer failed = 0;
        for (Database.UpsertResult ur : Database.upsert(records, RFx_Exemplar__c.Key__c, false, AccessLevel.USER_MODE)) {
            if (ur.isSuccess()) {
                state.stored++;
            } else {
                failed++;
            }
        }
        if (failed > 0) {
            state.skipped += failed;
            markNotClean(SAVE_FAILED_MESSAGE);
        }
    }

    /** End of a clean run: removes this file's exemplars not written by this run, all or none. */
    private void deleteStale() {
        String itemId = state.itemId;
        List<RFx_Exemplar__c> stale;
        // A user without object read access gets a SecurityException in user mode (not a QueryException).
        if (!Schema.SObjectType.RFx_Exemplar__c.isAccessible()) {
            markNotClean(STALE_READ_MESSAGE);
            return;
        }
        try {
            Integer count = [SELECT COUNT() FROM RFx_Exemplar__c
                             WHERE Source_File_Id__c = :itemId AND (Run_Token__c = null OR Run_Token__c != :token)
                             WITH USER_MODE];
            if (count > MAX_STALE_DELETE) {
                markNotClean(STALE_CAP_MESSAGE);
                return;
            }
            stale = [SELECT Id FROM RFx_Exemplar__c
                     WHERE Source_File_Id__c = :itemId AND (Run_Token__c = null OR Run_Token__c != :token)
                     WITH USER_MODE LIMIT :MAX_STALE_DELETE];
        } catch (QueryException e) {
            markNotClean(STALE_READ_MESSAGE);
            return;
        } catch (SecurityException e) {
            markNotClean(STALE_READ_MESSAGE);
            return;
        }
        if (stale.isEmpty()) {
            return;
        }
        // Without Delete permission, user-mode delete throws a TypeException before any row is touched; check first.
        if (!Schema.SObjectType.RFx_Exemplar__c.isDeletable()) {
            markNotClean(STALE_DELETE_MESSAGE);
            return;
        }
        try {
            Database.delete(stale, true, AccessLevel.USER_MODE);
            state.deleted += stale.size();
        } catch (DmlException e) {
            markNotClean(STALE_DELETE_MESSAGE);
        } catch (SecurityException e) {
            markNotClean(STALE_DELETE_MESSAGE);
        }
    }

    private void markNotClean(String reason) {
        state.clean = false;
        if (state.finalReason == null) {
            state.finalReason = reason;
        }
    }

    private RFx_Exemplar_Sync__c counters() {
        return new RFx_Exemplar_Sync__c(Id = logId,
            Rows_Read__c = state.rowsRead, Stored__c = state.stored, Dropped_Blank__c = state.droppedBlank,
            Skipped__c = state.skipped, Rejected_Leak__c = state.rejectedLeak, Shape_Blank__c = state.shapeBlank,
            Deleted__c = state.deleted, Chunks_Done__c = state.chunksDone, Chunks_Incomplete__c = state.chunksIncomplete);
    }

    private String summary() {
        return 'Sync finished: ' + state.chunksDone + ' chunks, ' + state.rowsRead + ' rows read, ' + state.stored
            + ' exemplars stored, ' + state.deleted + ' old exemplars removed.';
    }

    // ---------- helpers ----------

    private static Boolean sameHash(String expected, GraphClient.DriveItem item) {
        return String.isNotBlank(expected) && item != null && String.isNotBlank(item.quickXorHash)
            && expected.equals(item.quickXorHash);
    }

    /** Fixed text for a Graph error; never the exception message or anything Graph returned. */
    @TestVisible
    private static String graphMessage(GraphClient.GraphException e) {
        if (e.code == 'ACCESS_DENIED' || e.statusCode == 401 || e.statusCode == 403) {
            return ACCESS_MESSAGE;
        }
        if (e.code == 'NOT_FOUND' || e.statusCode == 404) {
            return NOT_FOUND_MESSAGE;
        }
        return GRAPH_MESSAGE;
    }
}

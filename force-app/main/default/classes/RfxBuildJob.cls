/**
 * Build File: writes the approved responses into a copy of the agency Excel in SharePoint.
 *
 *  1. Copy the original into its own folder as "<name> - UVC Response.xlsx" (conflictBehavior=replace,
 *     so re-running overwrites the same copy). The original is never written to.
 *  2. Poll the copy monitor a few times; if the copy is still running, re-enqueue after a minute.
 *  3. Open a workbook session on the copy and write, for each Approved RFx Question, its Approved
 *     Response, Choice and Evidence into the cells named by Answer Location, with Graph $batch
 *     (20 writes per call). Values are written as plain text: control characters removed, a leading
 *     apostrophe when Excel would read the value as a formula, cut to 32,767 characters (Excel's limit).
 *  4. Check the original's hash against the one saved at Read, save the copy's id and link on the
 *     Opportunity and set RFx Status to Built. Cells that failed are listed in RFx Last Error.
 *
 * Risks is never written: it holds internal reviewer notes (missing facts, placeholders) and is not
 * part of what the Proposal Manager approves. The agency's "risks" cell is left as it was.
 *
 * Throttling re-enqueues the job after Retry-After (up to 5 times). All callouts happen before DML.
 * Large questionnaires continue in a chained job after MAX_BATCHES_PER_JOB batches.
 */
public with sharing class RfxBuildJob implements Queueable, Database.AllowsCallouts {
    public static final String SUFFIX = ' - UVC Response.xlsx';
    public static final Integer EXCEL_CELL_MAX = 32767;
    public static final Integer POLLS_PER_JOB = 5;
    public static final Integer MAX_COPY_WAITS = 10;
    public static final Integer MAX_BATCHES_PER_JOB = 40;
    private static final String CUT_NOTE = ' [cut to fit the Excel cell limit]';

    /** Progress carried between chained runs. */
    public class State {
        public Id opportunityId;
        public String monitorUrl;
        public String outputItemId;
        public Integer offset = 0;        // writes already sent
        public Integer copyWaits = 0;     // re-enqueues while the copy runs
        public Integer throttled = 0;     // re-enqueues after throttling
        public List<String> failures = new List<String>();
        public Integer written = 0;
    }

    /** One cell to write, with the item it belongs to (for error messages). */
    public class CellWrite {
        public String itemRef;
        public String sheet;
        public String address;
        public String value;
        public String part;  // answer, choice, evidence
    }

    private final State s;

    public RfxBuildJob(Id opportunityId) {
        this.s = new State();
        this.s.opportunityId = opportunityId;
    }

    @TestVisible
    private RfxBuildJob(State s) {
        this.s = s;
    }

    public void execute(QueueableContext ctx) {
        RfxJobs.attachFinalizer(ctx, s.opportunityId, 'Building the response file');
        Opportunity o = [SELECT Id, RFx_Drive_Id__c, RFx_Item_Id__c, RFx_Original_Hash__c FROM Opportunity WHERE Id = :s.opportunityId];
        GraphClient g = new GraphClient();
        String outputUrl;
        String hashWarning;
        Boolean finished = false;
        try {
            // 1-2. Copy and wait for it.
            if (s.outputItemId == null) {
                if (s.monitorUrl == null) {
                    GraphClient.DriveItem original = g.getItem(o.RFx_Drive_Id__c, o.RFx_Item_Id__c);
                    s.monitorUrl = g.startCopy(original.driveId != null ? original.driveId : o.RFx_Drive_Id__c,
                        original.id, original.parentId, outputName(original.name));
                }
                for (Integer i = 0; i < POLLS_PER_JOB && s.outputItemId == null; i++) {
                    GraphClient.CopyStatus cs = g.checkCopy(s.monitorUrl);
                    if (cs.isFailed()) {
                        RfxJobs.fail(o.Id, 'SharePoint could not copy the RFP file. Check that the folder is writable and try Build File again.');
                        return;
                    }
                    if (cs.isDone()) {
                        s.outputItemId = cs.resourceId;
                    }
                }
                if (s.outputItemId == null) {
                    if (s.copyWaits >= MAX_COPY_WAITS) {
                        RfxJobs.fail(o.Id, 'SharePoint did not finish copying the RFP file after ' + MAX_COPY_WAITS + ' minutes. Try Build File again.');
                        return;
                    }
                    s.copyWaits++;
                    RfxJobs.enqueue(new RfxBuildJob(s), 1);
                    return;
                }
            }

            // 3. Write approved cells in a workbook session.
            List<CellWrite> cells = cellsToWrite(o.Id, s.failures);
            Integer last = Math.min(cells.size(), s.offset + MAX_BATCHES_PER_JOB * GraphClient.MAX_BATCH);
            if (s.offset < last) {
                String session = g.createSession(o.RFx_Drive_Id__c, s.outputItemId);
                try {
                    for (Integer i = s.offset; i < last; i += GraphClient.MAX_BATCH) {
                        Integer stop = Math.min(last, i + GraphClient.MAX_BATCH);
                        List<GraphClient.BatchRequest> reqs = new List<GraphClient.BatchRequest>();
                        for (Integer j = i; j < stop; j++) {
                            CellWrite c = cells[j];
                            reqs.add(GraphClient.rangeWrite(String.valueOf(j), o.RFx_Drive_Id__c, s.outputItemId, session, c.sheet, c.address, c.value));
                        }
                        for (GraphClient.BatchResponse r : g.batch(reqs)) {
                            if (r.isSuccess()) {
                                s.written++;
                            } else {
                                CellWrite c = cells[Integer.valueOf(r.id)];
                                s.failures.add('Item ' + c.itemRef + ' ' + c.part + ' (' + c.sheet + '!' + c.address + '): HTTP ' + r.status);
                            }
                        }
                        s.offset = stop;
                    }
                } finally {
                    g.closeSession(o.RFx_Drive_Id__c, s.outputItemId, session);
                }
            }
            if (s.offset < cells.size()) {
                RfxJobs.enqueue(new RfxBuildJob(s), 0);
                return;
            }

            // 4. Link to the copy and check the original was not changed.
            outputUrl = g.getItem(o.RFx_Drive_Id__c, s.outputItemId).webUrl;
            GraphClient.DriveItem original = g.getItem(o.RFx_Drive_Id__c, o.RFx_Item_Id__c);
            if (String.isNotBlank(o.RFx_Original_Hash__c) && original.quickXorHash != o.RFx_Original_Hash__c) {
                hashWarning = 'The original RFP file has changed since it was read (someone edited it in SharePoint). Check that the answers are still in the right cells.';
            }
            finished = true;
        } catch (GraphClient.GraphException e) {
            if (e.isRetryable() && s.throttled < RfxJobs.MAX_THROTTLE_RETRIES) {
                s.throttled++;
                RfxJobs.enqueue(new RfxBuildJob(s), RfxJobs.delayFor(e));
                return;
            }
            RfxJobs.fail(o.Id, 'Building the response file failed (' + e.code + '): ' + e.getMessage());
            return;
        }

        if (finished) {
            List<String> notes = new List<String>();
            if (hashWarning != null) {
                notes.add(hashWarning);
            }
            if (!s.failures.isEmpty()) {
                notes.add(s.failures.size() + ' cell(s) were not written: ' + String.join(s.failures, '; '));
            }
            Boolean nothingWritten = s.written == 0 && !s.failures.isEmpty();
            update new Opportunity(
                Id = o.Id,
                RFx_Output_Item_Id__c = s.outputItemId,
                RFx_Output_URL__c = outputUrl,
                RFx_Status__c = nothingWritten ? 'Error' : 'Built',
                RFx_Last_Error__c = notes.isEmpty() ? null : String.join(notes, ' ').abbreviate(5000)
            );
        }
    }

    /** "Attachment C.xlsx" becomes "Attachment C - UVC Response.xlsx". */
    public static String outputName(String originalName) {
        String base = originalName == null ? 'RFP' : originalName.trim();
        if (base.toLowerCase().endsWith('.xlsx')) {
            base = base.left(base.length() - 5);
        }
        return base.removeEnd(SUFFIX.removeEnd('.xlsx')) + SUFFIX;
    }

    /**
     * Cells for every Approved item, in a stable order (Item Ref, then Id). Items with a missing or
     * unreadable Answer Location are added to failures and skipped.
     */
    @TestVisible
    private static List<CellWrite> cellsToWrite(Id opportunityId, List<String> failures) {
        List<CellWrite> out = new List<CellWrite>();
        Set<String> seenBad = new Set<String>(failures);
        for (RFx_Question__c q : [
            SELECT Id, Item_Ref__c, Approved_Response__c, Choice__c, Evidence__c, Answer_Location__c
            FROM RFx_Question__c
            WHERE Opportunity__c = :opportunityId AND Status__c = 'Approved'
            ORDER BY Item_Ref__c, Id
        ]) {
            Map<String, Object> loc;
            try {
                loc = String.isBlank(q.Answer_Location__c) ? null : (Map<String, Object>) JSON.deserializeUntyped(q.Answer_Location__c);
            } catch (Exception e) {
                loc = null;
            }
            String sheet = loc == null ? null : (String) loc.get('sheet');
            if (String.isBlank(sheet) || loc.get('answer') == null) {
                String msg = 'Item ' + q.Item_Ref__c + ': Answer Location is missing or not valid JSON';
                if (!seenBad.contains(msg)) {
                    failures.add(msg);
                    seenBad.add(msg);
                }
                continue;
            }
            add(out, q.Item_Ref__c, sheet, loc, 'answer', q.Approved_Response__c);
            add(out, q.Item_Ref__c, sheet, loc, 'choice', q.Choice__c);
            add(out, q.Item_Ref__c, sheet, loc, 'evidence', q.Evidence__c);
        }
        return out;
    }

    private static void add(List<CellWrite> out, String itemRef, String sheet, Map<String, Object> loc, String part, String value) {
        String address = (String) loc.get(part);
        if (String.isBlank(address) || String.isBlank(value)) {
            return;
        }
        CellWrite c = new CellWrite();
        c.itemRef = itemRef;
        c.sheet = sheet;
        c.address = address.trim().toUpperCase();
        c.value = plainText(value);
        c.part = part;
        out.add(c);
    }

    /**
     * Makes a value safe to write as cell text: CRLF to LF, control characters (other than tab and
     * line feed) removed, a leading apostrophe when Excel would treat it as a formula (= + - @), and cut
     * to Excel's 32,767-character cell limit.
     */
    @TestVisible
    private static String plainText(String value) {
        String v = value.replace('\r\n', '\n').replace('\r', '\n').replaceAll('[\\x00-\\x08\\x0B\\x0C\\x0E-\\x1F\\x7F]', '');
        if (v.length() > 0 && '=+-@'.contains(v.left(1))) {
            v = '\'' + v;
        }
        if (v.length() > EXCEL_CELL_MAX) {
            v = v.left(EXCEL_CELL_MAX - CUT_NOTE.length()) + CUT_NOTE;
        }
        return v;
    }
}
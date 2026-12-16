/**
 * Step 1 of Read RFP: reads the agency Excel through Graph (or the mock kit) and hands worksheet chunks to
 * RfxExtractJob.
 *
 *  1. Resolve the Opportunity's file link to drive id, item id, hash (only .xlsx is supported).
 *  2. Read each visible worksheet's used range (cell values).
 *  3. Download the file and read its dropdown lists with XlsxValidations, because Graph's workbook API
 *     can't read data validation. If that fails (file over 12 MB, unreadable), reading continues without
 *     dropdowns and a warning is kept in RFx Last Error.
 *  4. Build JSON chunks (20 rows each by default (RFx_Settings__mdt), plus the first rows of the sheet as context) and enqueue
 *     RfxExtractJob. All callouts happen before any DML.
 *
 * Throttling (429/503) re-enqueues this job after Retry-After, up to 5 times. Other Graph errors set RFx
 * Status to Error with a readable message.
 */
public with sharing class RfxReadJob implements Queueable, Database.AllowsCallouts {
    /** Fallback values; the live ones come from RFx_Settings__mdt through RfxSettings. */
    public static final Integer ROWS_PER_CHUNK = 20;
    public static final Integer CONTEXT_ROWS = 5;

    private final Id opportunityId;
    private final Integer attempt;

    public RfxReadJob(Id opportunityId, Integer attempt) {
        this.opportunityId = opportunityId;
        this.attempt = attempt == null ? 0 : attempt;
    }

    public void execute(QueueableContext ctx) {
        RfxJobs.attachFinalizer(ctx, opportunityId, 'Reading the RFP file');
        Opportunity o = [SELECT Id, RFx_File_URL__c FROM Opportunity WHERE Id = :opportunityId];
        GraphClient g = new GraphClient();
        RfxExtractJob.Plan plan;
        GraphClient.DriveItem file;
        String warning;
        try {
            file = g.resolveShareLink(o.RFx_File_URL__c);
            if (file.name == null || !file.name.toLowerCase().endsWith('.xlsx')) {
                RfxJobs.fail(o.Id, 'The linked file "' + file.name + '" is not an .xlsx workbook. Only Excel (.xlsx) questionnaires are supported.');
                return;
            }
            plan = new RfxExtractJob.Plan();
            plan.opportunityId = o.Id;
            plan.fileName = file.name;

            Map<String, GraphClient.UsedRange> ranges = new Map<String, GraphClient.UsedRange>();
            for (String sheet : g.listVisibleWorksheets(file.driveId, file.id)) {
                ranges.put(sheet, g.usedRange(file.driveId, file.id, sheet));
            }

            XlsxValidations.Result dropdowns;
            try {
                dropdowns = XlsxValidations.read(g.downloadContent(file.driveId, file.id, file.size));
            } catch (GraphClient.GraphException e) {
                if (e.code != 'TOO_LARGE') {
                    throw e;
                }
                warning = 'Dropdown lists were not read: ' + e.getMessage() + ' Allowed values come from the sheet text.';
            } catch (XlsxValidations.XlsxException e) {
                warning = 'Dropdown lists were not read: ' + e.getMessage() + ' Allowed values come from the sheet text.';
            }

            for (String sheet : ranges.keySet()) {
                addChunks(plan, sheet, ranges.get(sheet), dropdowns);
            }
        } catch (GraphClient.GraphException e) {
            if (e.isRetryable() && attempt < RfxJobs.MAX_THROTTLE_RETRIES) {
                RfxJobs.enqueue(new RfxReadJob(opportunityId, attempt + 1), RfxJobs.delayFor(e));
                return;
            }
            RfxJobs.fail(o.Id, 'Reading the RFP file failed (' + e.code + '): ' + e.getMessage());
            return;
        }

        if (plan.chunks.isEmpty()) {
            RfxJobs.fail(o.Id, 'The workbook "' + file.name + '" has no visible worksheet with content.');
            return;
        }
        update new Opportunity(
            Id = o.Id,
            RFx_Drive_Id__c = file.driveId,
            RFx_Item_Id__c = file.id,
            RFx_Original_Hash__c = file.quickXorHash,
            RFx_Last_Error__c = warning,
            RFx_Progress__c = RfxJobs.progressText(0, plan.chunks.size(), 'chunks')
        );
        RfxJobs.enqueue(new RfxExtractJob(plan, 0), 0);
    }

    /** Turns one worksheet into JSON chunks for the extract prompt. */
    @TestVisible
    private static void addChunks(RfxExtractJob.Plan plan, String sheet, GraphClient.UsedRange range, XlsxValidations.Result dropdowns) {
        if (range == null || range.values == null || range.values.isEmpty()) {
            return;
        }
        // usedRange address looks like 'Vendor Response'!A1:F19 or Pricing!B2:D9
        String area = range.address.contains('!') ? range.address.substringAfterLast('!') : range.address;
        Integer[] start = XlsxValidations.cellToRowCol(area.substringBefore(':'));
        Integer firstRow = start[0];
        Integer firstCol = start[1];
        Integer width = 0;
        for (List<Object> r : range.values) {
            width = Math.max(width, r.size());
        }
        List<String> columns = new List<String>();
        for (Integer c = 0; c < width; c++) {
            columns.add(XlsxValidations.colLetters(firstCol + c));
        }
        plan.sheets.put(sheet, new List<Integer>{ firstRow, firstRow + range.values.size() - 1, firstCol, firstCol + width - 1 });

        // Every row as {row, cells:{address:text}}; empty rows dropped.
        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        Map<String, Object> sheetDropdowns = new Map<String, Object>();
        for (Integer i = 0; i < range.values.size(); i++) {
            Integer rowNum = firstRow + i;
            Map<String, Object> cells = new Map<String, Object>();
            List<Object> values = range.values[i];
            for (Integer c = 0; c < values.size(); c++) {
                String address = columns[c] + rowNum;
                Object v = values[c];
                if (v != null && String.isNotBlank(String.valueOf(v))) {
                    cells.put(address, String.valueOf(v).trim());
                }
                List<String> allowed = dropdowns == null ? null : dropdowns.allowedValues(sheet, address);
                if (allowed != null && !allowed.isEmpty()) {
                    sheetDropdowns.put(address, allowed);
                    plan.dropdowns.put(sheet + '!' + address, allowed);
                }
            }
            if (!cells.isEmpty()) {
                rows.add(new Map<String, Object>{ 'row' => rowNum, 'cells' => cells });
            }
        }

        Integer rowsPerChunk = RfxSettings.rowsPerChunk();
        Integer contextRowCount = RfxSettings.contextRows();
        List<Map<String, Object>> context = new List<Map<String, Object>>();
        for (Map<String, Object> r : rows) {
            if ((Integer) r.get('row') < firstRow + contextRowCount) {
                context.add(r);
            }
        }
        for (Integer i = 0; i < rows.size(); i += rowsPerChunk) {
            List<Map<String, Object>> part = new List<Map<String, Object>>();
            List<Integer> contextRows = new List<Integer>();
            if (i > 0) {
                for (Map<String, Object> c : context) {
                    part.add(c);
                    contextRows.add((Integer) c.get('row'));
                }
            }
            for (Integer j = i; j < Math.min(i + rowsPerChunk, rows.size()); j++) {
                part.add(rows[j]);
            }
            Map<String, Object> chunkDropdowns = new Map<String, Object>();
            for (Map<String, Object> r : part) {
                String rowSuffix = String.valueOf(r.get('row'));
                for (String address : sheetDropdowns.keySet()) {
                    if (address.removeStart(address.replaceAll('[0-9]', '')) == rowSuffix) {
                        chunkDropdowns.put(address, sheetDropdowns.get(address));
                    }
                }
            }
            plan.chunks.add(JSON.serialize(new Map<String, Object>{
                'file' => plan.fileName,
                'sheet' => sheet,
                'usedRange' => area,
                'columns' => columns,
                'contextRows' => contextRows,
                'rows' => part,
                'dropdowns' => chunkDropdowns
            }));
            plan.chunkSheets.add(sheet);
        }
    }
}
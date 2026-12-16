/**
 * Step 2 of Read RFP: sends one worksheet chunk to the UVC_Extract_RFx_Questions prompt template, checks
 * the reply, and creates RFx Question records. Chains itself for the next chunk; the last chunk sets
 * RFx Status to "Items ready".
 *
 * Apex, not the model, has the last word on:
 *  - cells: the answer, choice, evidence and risk cells must be real addresses inside the sheet's used
 *    range and on the item's row; items without a valid answer cell are skipped;
 *  - allowed values: a dropdown read from the file overrides what the model proposed;
 *  - length limits: "(Maximum 250 words)" in the question text fills Max Length when the model left it out;
 *  - routing: the matched offering's Owner User is the SME for any topic; without one, Topic -> SME from
 *    RFx_Topic_SME__mdt. Pricing items are Skipped.
 * Completeness: a chunk row with no returned item pointing at its answer row is asked again (only the missing
 * rows plus the context rows, at most 2 extra rounds). Rows still missing are kept in the Plan and listed in the
 * final note (RFx Last Error), which turns the completion toast into a warning. A failed retry never fails the run.
 * Chunk 0 first deletes the Opportunity's New and Skipped questions, so re-reading replaces them.
 */
public with sharing class RfxExtractJob implements Queueable, Database.AllowsCallouts {
    public static final String TEMPLATE = 'UVC_Extract_RFx_Questions';
    public static final Integer MAX_RETRY_ROUNDS = 2;
    /** Retry only while elapsed + 2 x the slowest call so far fits in this budget (the platform allows 120 s of callouts per execute). */
    private static final Long CALLOUT_BUDGET_MS = 100000L;
    private static final Integer MAX_STORED_RANGES = 60;
    private static final Integer MAX_SHOWN_RANGES = 15;
    @TestVisible
    private static Long elapsedMsOverride;
    private static final Pattern CELL = Pattern.compile('^[A-Z]{1,3}[1-9][0-9]{0,6}$');
    private static final Pattern LIMIT_TEXT = Pattern.compile('(?i)max(?:imum)?\\.?\\s*(?:of\\s*)?([0-9][0-9,]*)\\s*(words?|characters?|chars?)');

    /** Everything the extract chunks need, built by RfxReadJob. */
    public class Plan {
        public Id opportunityId;
        public String fileName;
        public List<String> chunks = new List<String>();
        public List<String> chunkSheets = new List<String>();
        /** sheet -> [firstRow, lastRow, firstCol, lastCol] of the used range */
        public Map<String, List<Integer>> sheets = new Map<String, List<Integer>>();
        /** 'Sheet!C7' -> allowed values read from the file */
        public Map<String, List<String>> dropdowns = new Map<String, List<String>>();
        /** answer cells already used ('Sheet!D7'), to drop duplicates across chunks */
        public Set<String> seen = new Set<String>();
        public Integer created = 0;
        public Integer skipped = 0;
        /** 1-based chunk numbers where offering tagging (step 2) fell back for at least one question */
        public List<Integer> offeringFallbackChunks = new List<Integer>();
        public Integer offeringFallbackItems = 0;
        /** rows no extraction round returned an item for, as ranges 'Sheet!60-80' (capped), and their total count */
        public List<String> missingRanges = new List<String>();
        public Integer missingCount = 0;
    }

    @TestVisible
    private final Plan plan;
    @TestVisible
    private final Integer index;
    /** Active offering helpers, created once per execute. */
    private RfxOfferingTagger tagger;
    /** Keyword fallback index over tagger.activeList, built on first use (Search Text tokenized once per execute). */
    private RfxCatalog.KeywordIndex keywordIndex;
    /** Rows of this chunk's sheet that a returned item points at (accepted, or a duplicate of an answer cell already used). */
    private Set<Integer> coveredRows = new Set<Integer>();

    public RfxExtractJob(Plan plan, Integer index) {
        this.plan = plan;
        this.index = index;
    }

    public void execute(QueueableContext ctx) {
        RfxJobs.attachFinalizer(ctx, plan.opportunityId, 'Extracting RFx Questions');
        String sheet = plan.chunkSheets[index];
        tagger = new RfxOfferingTagger();
        keywordIndex = null;
        coveredRows = new Set<Integer>();
        Long started = System.currentTimeMillis();
        Long slowestCall = 0;
        List<Object> items;
        try {
            String reply = ask(plan.chunks[index]);
            slowestCall = System.currentTimeMillis() - started;
            items = RfxPrompts.jsonArray(reply);
        } catch (RfxPrompts.PromptException e) {
            RfxJobs.fail(plan.opportunityId, 'Extracting questions from "' + sheet + '" failed: ' + e.getMessage());
            return;
        }

        List<RFx_Question__c> questions = new List<RFx_Question__c>();
        for (Object o : items) {
            RFx_Question__c q = toQuestion(sheet, o);
            if (q == null) {
                plan.skipped++;
            } else {
                questions.add(q);
            }
        }

        // Completeness: ask again for rows the model skipped (callouts, so before any DML). Best effort.
        List<Integer> missing = missingRows();
        for (Integer round = 0; round < MAX_RETRY_ROUNDS && !missing.isEmpty(); round++) {
            Long elapsed = elapsedMsOverride != null ? elapsedMsOverride : System.currentTimeMillis() - started;
            if (elapsed + 2 * slowestCall > CALLOUT_BUDGET_MS) {
                break;
            }
            try {
                Long t = System.currentTimeMillis();
                List<Object> more = RfxPrompts.jsonArray(ask(retryPayload(missing)));
                slowestCall = Math.max(slowestCall, System.currentTimeMillis() - t);
                for (Object o : more) {
                    RFx_Question__c q = toQuestion(sheet, o);
                    if (q != null) {
                        questions.add(q);
                    }
                }
            } catch (Exception e) {
                break;
            }
            missing = missingRows();
        }
        addMissing(plan, sheet, missing);

        tagOfferings(questions); // callouts: must stay before any DML
        tagger.assignSmes(questions);

        if (index == 0) {
            delete [SELECT Id FROM RFx_Question__c WHERE Opportunity__c = :plan.opportunityId AND Status__c IN ('New', 'Skipped')];
        }
        insert questions;
        plan.created += questions.size();

        if (index + 1 < plan.chunks.size()) {
            RfxJobs.setProgress(plan.opportunityId, RfxJobs.progressText(index + 1, plan.chunks.size(), 'chunks'));
            RfxJobs.enqueue(new RfxExtractJob(plan, index + 1), 0);
            return;
        }
        String note = plan.skipped > 0 ? plan.skipped + ' proposed item(s) were dropped because their answer cell was missing, outside the sheet or a duplicate.' : null;
        note = joinNotes(note, missingNote(plan));
        if (plan.offeringFallbackItems > 0) {
            List<String> nums = new List<String>();
            for (Integer c : plan.offeringFallbackChunks) {
                nums.add(String.valueOf(c));
            }
            note = joinNotes(note, 'Offering tagging fell back for ' + plan.offeringFallbackItems + ' question(s) (chunk ' + String.join(nums, ',')
                + '). Filter RFx Questions by Offering Source = Fallback, or click Retag Offerings.');
        }
        String warning = [SELECT RFx_Last_Error__c FROM Opportunity WHERE Id = :plan.opportunityId].RFx_Last_Error__c;
        RfxJobs.setStatus(plan.opportunityId, 'Items ready', joinNotes(warning, note));
    }

    private String ask(String sheetData) {
        return RfxPrompts.generate(TEMPLATE, new Map<String, String>{
            'Sheet_Data' => sheetData,
            'Topic_List' => String.join(topics(), ', '),
            'Offering_List' => tagger.offeringList()
        });
    }

    /** Rows of this chunk (context rows repeated from the sheet top excluded) that no returned item points at, in sheet order. */
    private List<Integer> missingRows() {
        Map<String, Object> chunk = (Map<String, Object>) JSON.deserializeUntyped(plan.chunks[index]);
        Set<Integer> context = new Set<Integer>();
        for (Object c : (List<Object>) chunk.get('contextRows')) {
            context.add((Integer) c);
        }
        List<Integer> out = new List<Integer>();
        for (Object r : (List<Object>) chunk.get('rows')) {
            Integer n = (Integer) ((Map<String, Object>) r).get('row');
            if (!context.contains(n) && !coveredRows.contains(n)) {
                out.add(n);
            }
        }
        return out;
    }

    /** The chunk JSON cut down to the missing rows plus context rows (chunk 0 has none, so its first other rows serve). */
    private String retryPayload(List<Integer> missing) {
        Map<String, Object> chunk = (Map<String, Object>) JSON.deserializeUntyped(plan.chunks[index]);
        Set<Integer> want = new Set<Integer>(missing);
        List<Object> all = (List<Object>) chunk.get('rows');
        List<Integer> contextRows = new List<Integer>();
        for (Object c : (List<Object>) chunk.get('contextRows')) {
            contextRows.add((Integer) c);
        }
        List<Object> rows = new List<Object>();
        if (index == 0) {
            for (Object r : all) {
                Integer n = (Integer) ((Map<String, Object>) r).get('row');
                if (contextRows.size() < RfxSettings.contextRows() && !want.contains(n)) {
                    contextRows.add(n);
                    rows.add(r);
                }
            }
        } else {
            Set<Integer> context = new Set<Integer>(contextRows);
            for (Object r : all) {
                if (context.contains((Integer) ((Map<String, Object>) r).get('row'))) {
                    rows.add(r);
                }
            }
        }
        for (Object r : all) {
            if (want.contains((Integer) ((Map<String, Object>) r).get('row'))) {
                rows.add(r);
            }
        }
        chunk.put('rows', rows);
        chunk.put('contextRows', contextRows);
        return JSON.serialize(chunk);
    }

    /** Adds rows (ascending) to the plan's missing list as 'Sheet!a-b' ranges; stops storing at a cap but keeps counting. */
    @TestVisible
    private static void addMissing(Plan plan, String sheet, List<Integer> rows) {
        for (Integer n : rows) {
            plan.missingCount++;
            Integer last = plan.missingRanges.size() - 1;
            if (last >= 0 && plan.missingRanges[last].startsWith(sheet + '!')) {
                String span = plan.missingRanges[last].substring(sheet.length() + 1);
                Integer first = Integer.valueOf(span.substringBefore('-'));
                Integer to = Integer.valueOf(span.contains('-') ? span.substringAfter('-') : span);
                if (n == to + 1) {
                    plan.missingRanges[last] = sheet + '!' + first + '-' + n;
                    continue;
                }
            }
            if (plan.missingRanges.size() < MAX_STORED_RANGES) {
                plan.missingRanges.add(sheet + '!' + n);
            }
        }
    }

    /** The final warning for rows nobody extracted, or null when there are none. */
    @TestVisible
    private static String missingNote(Plan plan) {
        if (plan.missingCount == 0) {
            return null;
        }
        Boolean severalSheets = plan.sheets.size() > 1;
        List<String> shown = new List<String>();
        for (Integer i = 0; i < Math.min(MAX_SHOWN_RANGES, plan.missingRanges.size()); i++) {
            String r = plan.missingRanges[i];
            shown.add(severalSheets ? r : r.substring(r.lastIndexOf('!') + 1));
        }
        String shownText = String.join(shown, ', ');
        if (plan.missingRanges.size() > MAX_SHOWN_RANGES || plan.missingRanges.size() >= MAX_STORED_RANGES) {
            shownText += ', and more';
        }
        return plan.missingCount + ' row(s) were not extracted (rows ' + shownText + '; they may be headings or instructions). '
            + 'Check the Excel rows listed or run Read RFP again.';
    }

    /**
     * Step 2: one extra model call for the chunk's non-pricing questions. Never fails the extraction: a failed call,
     * a missing item or an invalid-only reply keeps what toQuestion set and marks the question Fallback.
     */
    private void tagOfferings(List<RFx_Question__c> questions) {
        List<RFx_Question__c> toTag = new List<RFx_Question__c>();
        List<String> texts = new List<String>();
        for (RFx_Question__c q : questions) {
            if (q.Answer_Type__c != 'Pricing') {
                toTag.add(q);
                texts.add(q.Question_Text__c);
            }
        }
        if (toTag.isEmpty()) {
            return;
        }
        Map<Integer, List<String>> tags;
        try {
            tags = tagger.tag(texts);
        } catch (Exception e) {
            tags = null;
        }
        for (Integer i = 0; i < toTag.size(); i++) {
            RFx_Question__c q = toTag[i];
            List<String> raw = tags == null ? null : tags.get(i + 1);
            List<Id> valid = raw == null ? new List<Id>() : tagger.validIds(raw);
            if (raw != null && (raw.isEmpty() || !valid.isEmpty())) {
                tagger.apply(q, valid);
                q.Offering_Source__c = 'AI';
            } else {
                q.Offering_Source__c = 'Fallback';
                plan.offeringFallbackItems++;
                if (!plan.offeringFallbackChunks.contains(index + 1)) {
                    plan.offeringFallbackChunks.add(index + 1);
                }
            }
        }
    }

    @TestVisible
    private RFx_Question__c toQuestion(String sheet, Object raw) {
        if (!(raw instanceof Map<String, Object>)) {
            return null;
        }
        Map<String, Object> m = (Map<String, Object>) raw;
        Map<String, Object> loc = m.get('answerLocation') instanceof Map<String, Object> ? (Map<String, Object>) m.get('answerLocation') : new Map<String, Object>();
        String answer = cell(loc.get('answer'));
        if (answer == null || !inSheet(sheet, answer)) {
            return null;
        }
        String row = answer.replaceAll('[A-Z]', '');
        if (plan.seen.contains(sheet + '!' + answer)) {
            coveredRows.add(Integer.valueOf(row)); // a duplicate of a cell already extracted: the row is not lost
            return null;
        }
        String choice = sameRow(cell(loc.get('choice')), row, sheet);
        String evidence = sameRow(cell(loc.get('evidence')), row, sheet);
        String risks = sameRow(cell(loc.get('risks')), row, sheet);
        String questionText = str(m.get('questionText'));
        if (String.isBlank(questionText)) {
            return null;
        }
        plan.seen.add(sheet + '!' + answer);
        coveredRows.add(Integer.valueOf(row));

        String answerType = str(m.get('answerType'));
        if (answerType != 'Fixed choice' && answerType != 'Pricing') {
            answerType = 'Free text';
        }
        // A dropdown in the file beats the model: on the choice cell, or on the answer cell itself.
        List<String> allowed = toStrings(m.get('allowedValues'));
        List<String> fileChoice = choice == null ? null : plan.dropdowns.get(sheet + '!' + choice);
        List<String> fileAnswer = plan.dropdowns.get(sheet + '!' + answer);
        if (fileChoice != null) {
            allowed = fileChoice;
        } else if (fileAnswer != null) {
            allowed = fileAnswer;
            if (answerType == 'Free text') {
                answerType = 'Fixed choice';
            }
        }
        if (answerType == 'Fixed choice' && choice != null && fileAnswer == null) {
            answerType = 'Free text'; // a separate choice cell means the answer cell is narrative
        }

        Integer maxLength = toInteger(m.get('maxLength'));
        String unit = str(m.get('lengthUnit'));
        Matcher lm = LIMIT_TEXT.matcher(questionText);
        if (maxLength == null && lm.find()) {
            maxLength = Integer.valueOf(lm.group(1).replace(',', ''));
            unit = lm.group(2).toLowerCase().startsWith('w') ? 'Words' : 'Characters';
        }
        if (unit != 'Words') {
            unit = 'Characters';
        }

        Map<String, Object> location = new Map<String, Object>{ 'sheet' => sheet, 'answer' => answer };
        if (choice != null) location.put('choice', choice);
        if (evidence != null) location.put('evidence', evidence);
        if (risks != null) location.put('risks', risks);

        Boolean pricing = answerType == 'Pricing';
        List<Id> tagged = pricing ? new List<Id>() : offeringIdsFor(m.get('offeringIds'), questionText);

        RFx_Question__c q = new RFx_Question__c(
            Opportunity__c = plan.opportunityId,
            Question_Text__c = questionText.abbreviate(32768),
            Item_Ref__c = str(m.get('itemRef')) == null ? null : str(m.get('itemRef')).abbreviate(80),
            Answer_Location__c = JSON.serialize(location),
            Answer_Type__c = answerType,
            Allowed_Values__c = allowed.isEmpty() ? null : String.join(allowed, ';').abbreviate(255),
            Max_Length__c = maxLength,
            Length_Unit__c = maxLength == null ? null : unit,
            Topic__c = topicOrOther(str(m.get('topic'))),
            Status__c = pricing ? 'Skipped' : 'New'
        );
        tagger.apply(q, tagged);
        return q;
    }

    /**
     * Valid active offering ids from the reply (max 2). The keyword fallback runs only when the reply item carries
     * no offeringIds list (key missing, null or not a list) and no valid id; an explicit list, even [] or one with
     * only unknown ids, is the model's answer and is never second-guessed.
     */
    private List<Id> offeringIdsFor(Object raw, String questionText) {
        List<Id> out = tagger.validIds(toStrings(raw));
        if (out.isEmpty() && !(raw instanceof List<Object>) && !tagger.activeList.isEmpty()) {
            if (keywordIndex == null) {
                keywordIndex = new RfxCatalog.KeywordIndex(tagger.activeList);
            }
            out.addAll(keywordIndex.match(questionText));
        }
        return out;
    }

    // ---------- Helpers ----------

    private Boolean inSheet(String sheet, String address) {
        List<Integer> b = plan.sheets.get(sheet);
        if (b == null) {
            return false;
        }
        Integer[] rc = XlsxValidations.cellToRowCol(address);
        return rc[0] >= b[0] && rc[0] <= b[1] && rc[1] >= b[2] && rc[1] <= b[3];
    }

    private String sameRow(String address, String row, String sheet) {
        return address != null && address.replaceAll('[A-Z]', '') == row && inSheet(sheet, address) ? address : null;
    }

    private static String cell(Object v) {
        String s = str(v);
        if (s == null) {
            return null;
        }
        s = s.replace('$', '').toUpperCase();
        if (s.contains('!')) {
            s = s.substringAfterLast('!');
        }
        return CELL.matcher(s).matches() ? s : null;
    }

    private static String str(Object v) {
        if (v == null) {
            return null;
        }
        String s = String.valueOf(v).trim();
        return String.isBlank(s) || s == 'null' ? null : s;
    }

    private static Integer toInteger(Object v) {
        String s = str(v);
        if (s == null) {
            return null;
        }
        s = s.replace(',', '');
        return s.isNumeric() && Integer.valueOf(s) > 0 ? Integer.valueOf(s) : null;
    }

    private static List<String> toStrings(Object v) {
        List<String> out = new List<String>();
        if (v instanceof List<Object>) {
            for (Object o : (List<Object>) v) {
                if (str(o) != null) {
                    out.add(str(o));
                }
            }
        } else if (str(v) != null) {
            for (String part : str(v).split('[;,/]')) {
                if (String.isNotBlank(part)) {
                    out.add(part.trim());
                }
            }
        }
        return out;
    }

    @TestVisible
    private static List<String> topics() {
        List<String> out = new List<String>();
        for (Schema.PicklistEntry e : RFx_Question__c.Topic__c.getDescribe().getPicklistValues()) {
            if (e.isActive()) {
                out.add(e.getValue());
            }
        }
        return out;
    }

    private static String topicOrOther(String topic) {
        return topic != null && topics().contains(topic) ? topic : 'Other';
    }

    private static String joinNotes(String a, String b) {
        if (String.isBlank(a)) return b;
        if (String.isBlank(b)) return a;
        return a + '\n' + b;
    }
}
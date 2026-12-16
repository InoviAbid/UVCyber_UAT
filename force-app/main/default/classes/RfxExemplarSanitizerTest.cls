@IsTest
private class RfxExemplarSanitizerTest {
    private static final String CHUNK = '{"sheet":"S","header":[{"row":5,"cells":["Q","A"]}],"rows":[{"row":6,"cells":["q","a"]},{"row":7,"cells":["q2","a2"]}]}';

    private static String entry(Integer row, String status) {
        return '{"row":' + row + ',"status":"' + status + '"}';
    }

    private static String okEntry(Integer row, String q, String a, String cat, String shape) {
        return JSON.serialize(new Map<String, Object>{
            'row' => row, 'status' => 'ok', 'question' => q, 'answer' => a, 'category' => cat, 'shape' => shape
        });
    }

    private static String chunkOf(List<Integer> rowNums) {
        List<Object> rows = new List<Object>();
        for (Integer n : rowNums) {
            rows.add(new Map<String, Object>{ 'row' => n, 'cells' => new List<Object>{ 'q', 'a' } });
        }
        return JSON.serialize(new Map<String, Object>{ 'sheet' => 'S', 'header' => new List<Object>(), 'rows' => rows });
    }

    @IsTest
    static void rowAndColumnCountsFromAddress() {
        System.assertEquals(20, RfxExemplarSanitizer.rowCount('\'Q&A\'!B5:F24'));
        System.assertEquals(5, RfxExemplarSanitizer.columnCount('\'Q&A\'!B5:F24'));
        System.assertEquals(1, RfxExemplarSanitizer.rowCount('Sheet1!C3'));
        System.assertEquals(1, RfxExemplarSanitizer.columnCount('Sheet1!C3'));
        System.assertEquals(27, RfxExemplarSanitizer.columnCount('Sheet1!A1:AA2'));
    }

    @IsTest
    static void chunkCountIsZeroForEmptyOrSingleRow() {
        System.assertEquals(0, RfxExemplarSanitizer.chunkCount('Sheet1!A1:C1', 20));
        System.assertEquals(0, RfxExemplarSanitizer.chunkCount('Sheet1!A1', 20));
    }

    @IsTest
    static void chunkCountCeilsByRowsPerChunk() {
        System.assertEquals(3, RfxExemplarSanitizer.chunkCount('Sheet1!B5:F49', 20));
        System.assertEquals(1, RfxExemplarSanitizer.chunkCount('Sheet1!B5:F24', 20));
    }

    @IsTest
    static void headerAndChunkAddressesUseRealRowNumbers() {
        String a = '\'Sheet1\'!B5:F49';
        System.assertEquals('B5:F6', RfxExemplarSanitizer.headerAddress(a, 2));
        System.assertEquals('B5:F24', RfxExemplarSanitizer.chunkAddress(a, 20, 0));
        System.assertEquals('B25:F44', RfxExemplarSanitizer.chunkAddress(a, 20, 1));
        System.assertEquals('B45:F49', RfxExemplarSanitizer.chunkAddress(a, 20, 2));
    }

    @IsTest
    static void chunkJsonStringifiesNumbersNullsAndCutsLongCells() {
        GraphClient.UsedRange h = new GraphClient.UsedRange();
        h.address = 'S!B5:C5';
        h.values = new List<List<Object>>{ new List<Object>{ 'Question', 'Answer' } };
        GraphClient.UsedRange b = new GraphClient.UsedRange();
        b.address = 'S!B6:C7';
        b.values = new List<List<Object>>{
            new List<Object>{ 42, null },
            new List<Object>{ 'abcdefghij', 1.5 }
        };
        String js = RfxExemplarSanitizer.chunkJson('S', h, b, 4);
        Map<String, Object> m = (Map<String, Object>) JSON.deserializeUntyped(js);
        System.assertEquals('S', m.get('sheet'));
        List<Object> header = (List<Object>) m.get('header');
        System.assertEquals(1, header.size());
        System.assertEquals(5, (Integer) ((Map<String, Object>) header[0]).get('row'));
        List<Object> rows = (List<Object>) m.get('rows');
        System.assertEquals(2, rows.size());
        Map<String, Object> r0 = (Map<String, Object>) rows[0];
        System.assertEquals(6, (Integer) r0.get('row'));
        List<Object> c0 = (List<Object>) r0.get('cells');
        System.assertEquals('42', c0[0]);
        System.assertEquals('', c0[1]);
        Map<String, Object> r1 = (Map<String, Object>) rows[1];
        System.assertEquals(7, (Integer) r1.get('row'));
        List<Object> c1 = (List<Object>) r1.get('cells');
        System.assertEquals('abcd', c1[0]);
        System.assertEquals('1.5', c1[1]);
    }

    @IsTest
    static void rowsInChunkCountsRows() {
        System.assertEquals(2, RfxExemplarSanitizer.rowsInChunk(CHUNK));
    }

    @IsTest
    static void parseKeepsValidRows() {
        String reply = '[' + okEntry(6, 'Q [CLIENT]', 'A [DATE]', 'Sec', 'narrative') + ',' + entry(7, 'blank') + ']';
        RfxExemplarSanitizer.Result r = RfxExemplarSanitizer.parse(reply, CHUNK);
        System.assertEquals(1, r.rows.size());
        System.assertEquals('S', r.rows[0].sheet);
        System.assertEquals(6, r.rows[0].row);
        System.assertEquals('Q [CLIENT]', r.rows[0].question);
        System.assertEquals('A [DATE]', r.rows[0].answer);
        System.assertEquals('Sec', r.rows[0].category);
        System.assertEquals('narrative', r.rows[0].shape);
        System.assertEquals(2, r.rowsSeen);
        System.assertEquals(true, r.complete);
    }

    @IsTest
    static void parseAcceptsFencedJsonAndProseAroundJson() {
        String body = '[' + okEntry(6, 'Q', 'A', null, 'list') + ',' + entry(7, 'not_a_qa_row') + ']';
        RfxExemplarSanitizer.Result r = RfxExemplarSanitizer.parse('Here you go:\n```json\n' + body + '\n```\nDone.', CHUNK);
        System.assertEquals(1, r.rows.size());
        System.assertEquals(true, r.complete);
    }

    @IsTest
    static void parseEmptyArrayIsIncomplete() {
        RfxExemplarSanitizer.Result r = RfxExemplarSanitizer.parse('[]', CHUNK);
        System.assertEquals(false, r.complete);
        System.assertEquals(0, r.rows.size());
    }

    @IsTest
    static void parseMissingRowEntryIsIncomplete() {
        RfxExemplarSanitizer.Result r = RfxExemplarSanitizer.parse('[' + okEntry(6, 'Q', 'A', 'C', 'table') + ']', CHUNK);
        System.assertEquals(1, r.rows.size());
        System.assertEquals(false, r.complete);
    }

    @IsTest
    static void parseMalformedEntriesAreIncomplete() {
        String good7 = entry(7, 'blank');
        List<String> bad6 = new List<String>{
            '"just a string"',
            '{"row":"6","status":"blank"}',
            '{"row":6,"status":"weird"}',
            '{"row":6,"status":"ok","question":"Q","answer":5,"category":"C","shape":"list"}',
            '{"row":6,"status":"ok","question":"Q","answer":"A","category":"C"}',
            '{"row":6}'
        };
        for (String b : bad6) {
            RfxExemplarSanitizer.Result r = RfxExemplarSanitizer.parse('[' + b + ',' + good7 + ']', CHUNK);
            System.assertEquals(false, r.complete, b);
            System.assertEquals(0, r.rows.size(), b);
        }
        // a malformed entry does not cover its row; a later valid one is kept, but the reply stays incomplete
        RfxExemplarSanitizer.Result r2 = RfxExemplarSanitizer.parse(
            '[{"row":6,"status":"weird"},' + okEntry(6, 'Q', 'A', 'C', 'list') + ',' + good7 + ']', CHUNK);
        System.assertEquals(false, r2.complete);
        System.assertEquals(1, r2.rows.size());
    }

    @IsTest
    static void parseDuplicateAndInventedEntriesAreSkippedAndIncomplete() {
        String reply = '[' + okEntry(6, 'Qone', 'Aone', 'C', 'list') + ',' + okEntry(6, 'Qtwo', 'Atwo', 'C', 'list') + ','
            + entry(7, 'blank') + ',' + entry(999, 'blank') + ']';
        RfxExemplarSanitizer.Result r = RfxExemplarSanitizer.parse(reply, CHUNK);
        System.assertEquals(2, r.skipped);
        System.assertEquals(false, r.complete);
        System.assertEquals(1, r.rows.size());
        System.assertEquals('Qone', r.rows[0].question);
    }

    @IsTest
    static void parseCountsBlankAndNotQaRows() {
        String chunk = chunkOf(new List<Integer>{ 6, 7, 8, 9 });
        String reply = '[' + entry(6, 'blank') + ',' + entry(7, 'not_a_qa_row') + ','
            + okEntry(8, '', 'A', 'C', 'list') + ',' + okEntry(9, 'Q', 'A', 'C', 'list') + ']';
        RfxExemplarSanitizer.Result r = RfxExemplarSanitizer.parse(reply, chunk);
        System.assertEquals(4, r.rowsSeen);
        System.assertEquals(2, r.droppedBlank);
        System.assertEquals(1, r.skipped);
        System.assertEquals(1, r.rows.size());
        System.assertEquals(true, r.complete);
    }

    @IsTest
    static void parseBlanksUnknownShapeAndCounts() {
        String reply = '[' + okEntry(6, 'Q', 'A', 'C', 'haiku') + ',' + okEntry(7, 'Q', 'A', 'C', 'table') + ']';
        RfxExemplarSanitizer.Result r = RfxExemplarSanitizer.parse(reply, CHUNK);
        System.assertEquals(2, r.rows.size());
        System.assertEquals(null, r.rows[0].shape);
        System.assertEquals('table', r.rows[1].shape);
        System.assertEquals(1, r.shapeBlank);
        System.assertEquals(true, r.complete);
    }

    @IsTest
    static void parseRejectsLeakInQuestionAnswerAndCategory() {
        String chunk = chunkOf(new List<Integer>{ 6, 7, 8 });
        String reply = '[' + okEntry(6, 'Q', 'mail a@b.com', 'C', 'list') + ',' + okEntry(7, 'Q3 plan', 'A', 'C', 'list') + ','
            + okEntry(8, 'Q', 'A', 'https://x.com', 'list') + ']';
        RfxExemplarSanitizer.Result r = RfxExemplarSanitizer.parse(reply, chunk);
        System.assertEquals(3, r.rejectedLeak);
        System.assertEquals(0, r.rows.size());
        System.assertEquals(false, r.complete);
    }

    @IsTest
    static void looksLeakyAllowsPlaceholdersOnly() {
        System.assertEquals(false, RfxExemplarSanitizer.looksLeaky('We serve [CLIENT] since [DATE] for [AMOUNT]'));
        System.assertEquals(true, RfxExemplarSanitizer.looksLeaky('x@y.org'));
        System.assertEquals(true, RfxExemplarSanitizer.looksLeaky('call +1 555-123-4567'));
        System.assertEquals(true, RfxExemplarSanitizer.looksLeaky('see www.thing'));
        System.assertEquals(true, RfxExemplarSanitizer.looksLeaky('acme.io rocks'));
        System.assertEquals(true, RfxExemplarSanitizer.looksLeaky('ISO 27001 [CERTIFICATION]'));
        System.assertEquals(false, RfxExemplarSanitizer.looksLeaky(null));
        System.assertEquals(true, RfxExemplarSanitizer.looksLeaky('see [Acme 123] please'));
        System.assertEquals(true, RfxExemplarSanitizer.looksLeaky('see [Acme Corp 2024] please'));
        System.assertEquals(false, RfxExemplarSanitizer.looksLeaky('[CLIENT] [UVC] [PERSON] [EMAIL] [PHONE] [DATE] [AMOUNT] [NUMBER] [CERTIFICATION] [SERVICE] [LOCATION] [OTHER_FACT]'));
    }

    @IsTest
    static void parseGarbageThrowsSafeSanitizeException() {
        String garbage = 'SECRET-CLIENT-TEXT no array here';
        try {
            RfxExemplarSanitizer.parse(garbage, CHUNK);
            System.assert(false, 'expected exception');
        } catch (RfxExemplarSanitizer.SanitizeException e) {
            System.assertEquals('The model reply was not valid JSON.', e.getMessage());
            System.assert(!e.getMessage().contains('SECRET'));
        }
    }
}

/**
 * Pure helpers for the RFx exemplar sync: used-range address math, chunk JSON, and strict parsing of the
 * model's per-row reply. No callouts, no DML. Error messages are fixed text: raw workbook or model text
 * is never put into an exception.
 *
 * looksLeaky is a backstop only. It cannot prove that personal names are gone; the real control is the
 * hand check in Task 6 step 7.
 */
public with sharing class RfxExemplarSanitizer {
    public static final String KEEP = 'ok';
    public static final String BLANK = 'blank';
    public static final String NOT_QA = 'not_a_qa_row';
    public static final List<String> SHAPES = new List<String>{
        'yes_no_with_explanation', 'narrative', 'list', 'table', 'short_fact', 'policy_statement'
    };

    public class SanitizeException extends Exception {
    }

    public class Row {
        public String sheet;
        public Integer row;
        public String question;
        public String answer;
        public String category;
        public String shape;
    }

    public class Result {
        public List<Row> rows = new List<Row>();
        public Integer rowsSeen = 0;
        public Integer droppedBlank = 0;
        public Integer skipped = 0;
        public Integer rejectedLeak = 0;
        public Integer shapeBlank = 0;
        public Boolean complete = false;
    }

    private static final Pattern EMAIL = Pattern.compile('[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+');
    private static final Pattern PHONE = Pattern.compile('\\+?\\d[\\d\\s().\\-]{5,}\\d');
    private static final Pattern URL_LIKE = Pattern.compile('(?i)(https?:|www\\.|\\b\\w+\\.(com|net|org|io|gov|edu)\\b)');
    private static final Pattern PLACEHOLDER = Pattern.compile(
        '\\[(CLIENT|UVC|PERSON|EMAIL|PHONE|DATE|AMOUNT|NUMBER|CERTIFICATION|SERVICE|LOCATION|OTHER_FACT)\\]');
    private static final Pattern ANY_DIGIT = Pattern.compile('\\d');
    private static final Pattern RANGE = Pattern.compile('^([A-Za-z]+)(\\d+)(?::([A-Za-z]+)(\\d+))?$');

    // ---------- address helpers ----------

    private class Addr {
        Integer c1;
        Integer r1;
        Integer c2;
        Integer r2;
    }

    private static Addr parseAddress(String address) {
        if (String.isBlank(address)) {
            throw new SanitizeException('The range address could not be read.');
        }
        String a = address.substringAfterLast('!').replace('$', '').trim();
        Matcher m = RANGE.matcher(a);
        if (!m.matches()) {
            throw new SanitizeException('The range address could not be read.');
        }
        Addr r = new Addr();
        r.c1 = colNumber(m.group(1));
        r.r1 = Integer.valueOf(m.group(2));
        r.c2 = m.group(3) == null ? r.c1 : colNumber(m.group(3));
        r.r2 = m.group(4) == null ? r.r1 : Integer.valueOf(m.group(4));
        return r;
    }

    private static Integer colNumber(String letters) {
        Integer n = 0;
        for (Integer ch : letters.toUpperCase().getChars()) {
            n = n * 26 + (ch - 64);
        }
        return n;
    }

    private static String colLetters(Integer n) {
        String s = '';
        Integer k = n;
        while (k > 0) {
            Integer rem = Math.mod(k - 1, 26);
            s = String.fromCharArray(new List<Integer>{ 65 + rem }) + s;
            k = (k - 1) / 26;
        }
        return s;
    }

    private static String a1(Addr a, Integer fromRow, Integer toRow) {
        return colLetters(a.c1) + fromRow + ':' + colLetters(a.c2) + toRow;
    }

    public static Integer rowCount(String address) {
        Addr a = parseAddress(address);
        return a.r2 - a.r1 + 1;
    }

    public static Integer columnCount(String address) {
        Addr a = parseAddress(address);
        return a.c2 - a.c1 + 1;
    }

    public static Integer chunkCount(String address, Integer rowsPerChunk) {
        Integer rows = rowCount(address);
        if (rows <= 1) {
            return 0;
        }
        return (Integer) Math.ceil(rows / (Decimal) rowsPerChunk);
    }

    public static String headerAddress(String address, Integer contextRows) {
        Addr a = parseAddress(address);
        Integer last = Math.min(a.r2, a.r1 + contextRows - 1);
        return a1(a, a.r1, last);
    }

    public static String chunkAddress(String address, Integer rowsPerChunk, Integer index) {
        Addr a = parseAddress(address);
        Integer fromRow = a.r1 + index * rowsPerChunk;
        Integer toRow = Math.min(a.r2, fromRow + rowsPerChunk - 1);
        return a1(a, fromRow, toRow);
    }

    // ---------- chunk JSON ----------

    private static List<Object> rowEntries(GraphClient.UsedRange range, Integer maxCellChars) {
        List<Object> out = new List<Object>();
        if (range == null || range.values == null) {
            return out;
        }
        Integer start = parseAddress(range.address).r1;
        Integer i = 0;
        for (List<Object> vals : range.values) {
            List<String> cells = new List<String>();
            for (Object v : vals) {
                String s = v == null ? '' : String.valueOf(v);
                cells.add(s.left(maxCellChars));
            }
            out.add(new Map<String, Object>{ 'row' => start + i, 'cells' => cells });
            i++;
        }
        return out;
    }

    public static String chunkJson(String sheet, GraphClient.UsedRange header, GraphClient.UsedRange body, Integer maxCellChars) {
        Map<String, Object> m = new Map<String, Object>();
        m.put('sheet', sheet);
        m.put('header', rowEntries(header, maxCellChars));
        m.put('rows', rowEntries(body, maxCellChars));
        return JSON.serialize(m);
    }

    private static Map<String, Object> chunkMap(String chunkJson) {
        try {
            return (Map<String, Object>) JSON.deserializeUntyped(chunkJson);
        } catch (Exception e) {
            throw new SanitizeException('The chunk JSON could not be read.');
        }
    }

    public static Integer rowsInChunk(String chunkJson) {
        List<Object> rows = (List<Object>) chunkMap(chunkJson).get('rows');
        return rows == null ? 0 : rows.size();
    }

    // ---------- leak backstop ----------

    public static Boolean looksLeaky(String text) {
        if (String.isBlank(text)) {
            return false;
        }
        if (EMAIL.matcher(text).find() || URL_LIKE.matcher(text).find() || PHONE.matcher(text).find()) {
            return true;
        }
        String stripped = PLACEHOLDER.matcher(text).replaceAll(' ');
        return ANY_DIGIT.matcher(stripped).find();
    }

    // ---------- model reply ----------

    private static Integer asInt(Object o) {
        if (o instanceof Integer) {
            return (Integer) o;
        }
        if (o instanceof Long) {
            return Integer.valueOf((Long) o);
        }
        if (o instanceof Decimal) {
            Decimal d = (Decimal) o;
            if (d == d.setScale(0)) {
                return d.intValue();
            }
        }
        return null;
    }

    public static Result parse(String reply, String chunkJson) {
        List<Object> entries;
        try {
            entries = RfxPrompts.jsonArray(reply);
        } catch (Exception e) {
            throw new SanitizeException('The model reply was not valid JSON.');
        }
        Map<String, Object> chunk = chunkMap(chunkJson);
        String sheet = (String) chunk.get('sheet');
        Set<Integer> expected = new Set<Integer>();
        for (Object o : (List<Object>) chunk.get('rows')) {
            expected.add(asInt(((Map<String, Object>) o).get('row')));
        }

        Result res = new Result();
        res.rowsSeen = expected.size();
        Boolean ok = !entries.isEmpty();
        Set<Integer> covered = new Set<Integer>();

        for (Object o : entries) {
            if (!(o instanceof Map<String, Object>)) {
                ok = false;
                continue;
            }
            Map<String, Object> e = (Map<String, Object>) o;
            Integer rowNo = asInt(e.get('row'));
            Object st = e.get('status');
            if (rowNo == null || !(st instanceof String)
                || ((String) st != KEEP && (String) st != BLANK && (String) st != NOT_QA)) {
                ok = false;
                continue;
            }
            String status = (String) st;
            Object q = e.get('question');
            Object ans = e.get('answer');
            Object shp = e.get('shape');
            Object cat = e.get('category');
            if (status == KEEP && (!(q instanceof String) || !(ans instanceof String) || !(shp instanceof String)
                || (cat != null && !(cat instanceof String)))) {
                ok = false;
                continue;
            }
            if (!expected.contains(rowNo) || covered.contains(rowNo)) {
                res.skipped++;
                ok = false;
                continue;
            }
            covered.add(rowNo);

            if (status == BLANK) {
                res.droppedBlank++;
            } else if (status == NOT_QA) {
                res.skipped++;
            } else {
                String question = ((String) q).trim();
                String answer = ((String) ans).trim();
                String category = cat == null ? null : ((String) cat).trim();
                if (String.isBlank(question) || String.isBlank(answer)) {
                    res.droppedBlank++;
                } else if (looksLeaky(question) || looksLeaky(answer) || looksLeaky(category)) {
                    res.rejectedLeak++;
                    ok = false;
                } else {
                    Row r = new Row();
                    r.sheet = sheet;
                    r.row = rowNo;
                    r.question = question;
                    r.answer = answer;
                    r.category = category;
                    if (SHAPES.contains((String) shp)) {
                        r.shape = (String) shp;
                    } else {
                        r.shape = null;
                        res.shapeBlank++;
                    }
                    res.rows.add(r);
                }
            }
        }
        res.complete = ok && covered.size() == expected.size();
        return res;
    }
}

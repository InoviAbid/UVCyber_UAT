/**
 * Reads dropdown lists (Excel data validation of type "list") straight from an .xlsx file.
 *
 * Why: the Microsoft Graph workbook API has no data validation property on ranges (v1.0 or beta), so
 * the allowed values of a Fixed choice item can only be read from the file itself. GraphClient
 * downloads the file; this class unzips it and reads each worksheet's validation rules:
 *  - standard rules:  <dataValidations><dataValidation type="list" sqref="C7 C10"><formula1>"C,PC,NC"</formula1>
 *  - Excel 2010+ rules (used for lists on another sheet):
 *       <x14:dataValidations><x14:dataValidation type="list"><x14:formula1><xm:f>Lists!$A$1:$A$3</xm:f>...<xm:sqref>C14</xm:sqref>
 * A list is either inline ("C,PC,NC"), a cell range (Lists!$A$1:$A$3, same sheet if no sheet name),
 * or a defined name that points at a range. Ranges are resolved from the file's cells (shared strings,
 * inline strings, numbers).
 *
 * Only the <dataValidations> blocks are parsed with Dom, and full sheet XML is parsed only for sheets a
 * list points at, to keep heap use low on large questionnaires.
 */
public with sharing class XlsxValidations {
    private static final String NS_MAIN = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
    private static final String NS_REL = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
    private static final String NS_PKG_REL = 'http://schemas.openxmlformats.org/package/2006/relationships';
    private static final String NS_X14 = 'http://schemas.microsoft.com/office/spreadsheetml/2009/9/main';
    private static final String NS_XM = 'http://schemas.microsoft.com/office/excel/2006/main';

    public class XlsxException extends Exception {
    }

    /** One dropdown rule: the cells it covers and its allowed values. */
    public class Rule {
        public String sheet;
        public List<String> ranges = new List<String>(); // e.g. C7, C10, D5:D40
        public List<String> values = new List<String>();
        public String source;                            // the list formula as written, e.g. "C,PC,NC" or Lists!$A$1:$A$3
    }

    public class Result {
        public List<Rule> rules = new List<Rule>();

        /** Allowed values for a cell (e.g. 'C7'), or null when the cell has no dropdown. */
        public List<String> allowedValues(String sheet, String cell) {
            Integer[] target = cellToRowCol(cell);
            for (Rule r : rules) {
                if (r.sheet != sheet) {
                    continue;
                }
                for (String range : r.ranges) {
                    if (contains(range, target)) {
                        return r.values;
                    }
                }
            }
            return null;
        }
    }

    // ---------- Entry point ----------

    public static Result read(Blob xlsx) {
        Compression.ZipReader zip;
        try {
            zip = new Compression.ZipReader(xlsx);
        } catch (Exception e) {
            throw new XlsxException('The file is not a valid .xlsx workbook: ' + e.getMessage());
        }
        Workbook wb = new Workbook(zip);
        Result out = new Result();
        for (String sheet : wb.sheetPaths.keySet()) {
            String xml = wb.text(wb.sheetPaths.get(sheet));
            if (xml == null) {
                continue;
            }
            for (Rule r : standardRules(xml)) {
                r.sheet = sheet;
                out.rules.add(r);
            }
            for (Rule r : x14Rules(xml)) {
                r.sheet = sheet;
                out.rules.add(r);
            }
        }
        for (Rule r : out.rules) {
            r.values = wb.listValues(r.source, r.sheet);
        }
        return out;
    }

    // ---------- Rule blocks ----------

    private static List<Rule> standardRules(String sheetXml) {
        List<Rule> rules = new List<Rule>();
        String block = between(sheetXml, '<dataValidations', '</dataValidations>');
        if (block == null) {
            return rules;
        }
        Dom.Document doc = new Dom.Document();
        doc.load(block.replaceFirst('<dataValidations', '<dataValidations xmlns="' + NS_MAIN + '"'));
        for (Dom.XmlNode dv : doc.getRootElement().getChildElements()) {
            if (dv.getName() != 'dataValidation' || dv.getAttribute('type', null) != 'list') {
                continue;
            }
            Dom.XmlNode f = dv.getChildElement('formula1', NS_MAIN);
            Rule r = new Rule();
            r.ranges = splitSqref(dv.getAttribute('sqref', null));
            r.source = f == null ? null : f.getText().trim();
            rules.add(r);
        }
        return rules;
    }

    private static List<Rule> x14Rules(String sheetXml) {
        List<Rule> rules = new List<Rule>();
        String block = between(sheetXml, '<x14:dataValidations', '</x14:dataValidations>');
        if (block == null) {
            return rules;
        }
        Dom.Document doc = new Dom.Document();
        doc.load('<root xmlns:x14="' + NS_X14 + '" xmlns:xm="' + NS_XM + '">' + block + '</root>');
        Dom.XmlNode container = doc.getRootElement().getChildElement('dataValidations', NS_X14);
        for (Dom.XmlNode dv : container.getChildElements()) {
            if (dv.getName() != 'dataValidation' || dv.getAttribute('type', null) != 'list') {
                continue;
            }
            Dom.XmlNode f1 = dv.getChildElement('formula1', NS_X14);
            Dom.XmlNode f = f1 == null ? null : f1.getChildElement('f', NS_XM);
            Dom.XmlNode sqref = dv.getChildElement('sqref', NS_XM);
            Rule r = new Rule();
            r.ranges = splitSqref(sqref == null ? null : sqref.getText());
            r.source = f == null ? null : f.getText().trim();
            rules.add(r);
        }
        return rules;
    }

    // ---------- Workbook parts ----------

    private class Workbook {
        final Compression.ZipReader zip;
        final Map<String, String> sheetPaths = new Map<String, String>();   // sheet name -> zip path, in workbook order
        final Map<String, String> definedNames = new Map<String, String>(); // name -> formula
        List<String> sharedStrings;
        final Map<String, Map<String, String>> cellCache = new Map<String, Map<String, String>>();

        Workbook(Compression.ZipReader zip) {
            this.zip = zip;
            Map<String, String> relTargets = new Map<String, String>();
            String rels = text('xl/_rels/workbook.xml.rels');
            if (rels != null) {
                Dom.Document relDoc = new Dom.Document();
                relDoc.load(rels);
                for (Dom.XmlNode n : relDoc.getRootElement().getChildElements()) {
                    relTargets.put(n.getAttribute('Id', null), normalisePath(n.getAttribute('Target', null)));
                }
            }
            String wbXml = text('xl/workbook.xml');
            if (wbXml == null) {
                throw new XlsxException('The file has no xl/workbook.xml, so it is not an .xlsx workbook.');
            }
            Dom.Document doc = new Dom.Document();
            doc.load(wbXml);
            Dom.XmlNode root = doc.getRootElement();
            Dom.XmlNode sheets = root.getChildElement('sheets', NS_MAIN);
            if (sheets != null) {
                for (Dom.XmlNode s : sheets.getChildElements()) {
                    String path = relTargets.get(s.getAttribute('id', NS_REL));
                    if (path != null) {
                        sheetPaths.put(s.getAttribute('name', null), path);
                    }
                }
            }
            Dom.XmlNode names = root.getChildElement('definedNames', NS_MAIN);
            if (names != null) {
                for (Dom.XmlNode n : names.getChildElements()) {
                    definedNames.put(n.getAttribute('name', null), n.getText().trim());
                }
            }
        }

        String text(String path) {
            Compression.ZipEntry e = zip.getEntry(path);
            return e == null ? null : zip.extract(e).toString();
        }

        /** Values for a list formula: inline "a,b,c", a range, or a defined name pointing at a range. */
        List<String> listValues(String formula, String ownSheet) {
            List<String> values = new List<String>();
            if (String.isBlank(formula)) {
                return values;
            }
            String f = formula.removeStart('=').trim();
            if (f.startsWith('"') && f.endsWith('"') && f.length() >= 2) {
                for (String v : f.substring(1, f.length() - 1).split(',')) {
                    if (String.isNotBlank(v)) {
                        values.add(v.trim());
                    }
                }
                return values;
            }
            if (definedNames.containsKey(f)) {
                f = definedNames.get(f).removeStart('=').trim();
            }
            String sheet = ownSheet;
            String range = f;
            if (f.contains('!')) {
                sheet = f.substringBeforeLast('!').removeStart('\'').removeEnd('\'').replace('\'\'', '\'');
                range = f.substringAfterLast('!');
            }
            range = range.replace('$', '');
            Map<String, String> cells = cells(sheet);
            if (cells == null) {
                return values;
            }
            Integer[] a = cellToRowCol(range.substringBefore(':'));
            Integer[] b = range.contains(':') ? cellToRowCol(range.substringAfter(':')) : a;
            for (Integer row = Math.min(a[0], b[0]); row <= Math.max(a[0], b[0]); row++) {
                for (Integer col = Math.min(a[1], b[1]); col <= Math.max(a[1], b[1]); col++) {
                    String v = cells.get(colLetters(col) + row);
                    if (String.isNotBlank(v)) {
                        values.add(v.trim());
                    }
                }
            }
            return values;
        }

        /** All cell values of a sheet as address -> text. Parsed once per sheet, only when a list points at it. */
        Map<String, String> cells(String sheet) {
            if (cellCache.containsKey(sheet)) {
                return cellCache.get(sheet);
            }
            String path = sheetPaths.get(sheet);
            String xml = path == null ? null : text(path);
            if (xml == null) {
                cellCache.put(sheet, null);
                return null;
            }
            Map<String, String> out = new Map<String, String>();
            Dom.Document doc = new Dom.Document();
            doc.load(xml);
            Dom.XmlNode data = doc.getRootElement().getChildElement('sheetData', NS_MAIN);
            if (data != null) {
                for (Dom.XmlNode row : data.getChildElements()) {
                    for (Dom.XmlNode c : row.getChildElements()) {
                        out.put(c.getAttribute('r', null), cellText(c));
                    }
                }
            }
            cellCache.put(sheet, out);
            return out;
        }

        String cellText(Dom.XmlNode c) {
            String t = c.getAttribute('t', null);
            if (t == 'inlineStr') {
                Dom.XmlNode isNode = c.getChildElement('is', NS_MAIN);
                return isNode == null ? null : richText(isNode);
            }
            Dom.XmlNode v = c.getChildElement('v', NS_MAIN);
            if (v == null) {
                return null;
            }
            if (t == 's') {
                return shared().get(Integer.valueOf(v.getText()));
            }
            return v.getText();
        }

        List<String> shared() {
            if (sharedStrings == null) {
                sharedStrings = new List<String>();
                String xml = text('xl/sharedStrings.xml');
                if (xml != null) {
                    Dom.Document doc = new Dom.Document();
                    doc.load(xml);
                    for (Dom.XmlNode si : doc.getRootElement().getChildElements()) {
                        sharedStrings.add(richText(si));
                    }
                }
            }
            return sharedStrings;
        }
    }

    /** Text of an <si> or <is> node: a plain <t>, or the <t> of each rich-text run <r>. */
    private static String richText(Dom.XmlNode n) {
        Dom.XmlNode t = n.getChildElement('t', NS_MAIN);
        if (t != null) {
            return t.getText();
        }
        String s = '';
        for (Dom.XmlNode r : n.getChildElements()) {
            Dom.XmlNode rt = r.getChildElement('t', NS_MAIN);
            if (rt != null) {
                s += rt.getText();
            }
        }
        return s;
    }

    // ---------- Cell addresses ----------

    private static List<String> splitSqref(String sqref) {
        List<String> out = new List<String>();
        if (String.isNotBlank(sqref)) {
            for (String part : sqref.trim().split('\\s+')) {
                out.add(part.replace('$', ''));
            }
        }
        return out;
    }

    private static Boolean contains(String range, Integer[] cell) {
        Integer[] a = cellToRowCol(range.substringBefore(':'));
        Integer[] b = range.contains(':') ? cellToRowCol(range.substringAfter(':')) : a;
        return cell[0] >= Math.min(a[0], b[0]) && cell[0] <= Math.max(a[0], b[0])
            && cell[1] >= Math.min(a[1], b[1]) && cell[1] <= Math.max(a[1], b[1]);
    }

    /** 'C14' -> [14, 3]. */
    public static Integer[] cellToRowCol(String cell) {
        String ref = cell.replace('$', '').toUpperCase();
        Integer col = 0;
        Integer i = 0;
        while (i < ref.length() && ref.charAt(i) >= 65 && ref.charAt(i) <= 90) {
            col = col * 26 + (ref.charAt(i) - 64);
            i++;
        }
        return new Integer[]{ Integer.valueOf(ref.substring(i)), col };
    }

    /** 3 -> 'C', 28 -> 'AB'. */
    public static String colLetters(Integer col) {
        String s = '';
        Integer n = col;
        while (n > 0) {
            Integer r = Math.mod(n - 1, 26);
            s = String.fromCharArray(new Integer[]{ 65 + r }) + s;
            n = (n - 1) / 26;
        }
        return s;
    }

    private static String normalisePath(String target) {
        if (target == null) {
            return null;
        }
        return target.startsWith('/') ? target.substring(1) : 'xl/' + target;
    }

    private static String between(String s, String startTag, String endTag) {
        Integer a = s.indexOf(startTag);
        if (a < 0) {
            return null;
        }
        Integer b = s.indexOf(endTag, a);
        return b < 0 ? null : s.substring(a, b + endTag.length());
    }
}
/**
 * UVC knowledge passed to the UVC_Draft_Answer template for one RFx Question.
 *
 * The text starts with the UVC Catalog block (RfxCatalog) of the offerings matched to the question, then the
 * Sales Kit passages. Retrieves the best matching passages from the Data 360 search index SalesKit_Docs (hybrid keyword + vector
 * search over UVC's SharePoint files) and returns them as text. Each catalog section and passage starts with a
 * "Source: ..." line so the model can tell them apart. Attribution does not come from the model: Result carries
 * the catalog entries and Sales Kit file names Apex supplied, and RfxDraftJob records those (not the template's
 * "sources" output) in Sources__c and Match Level.
 *
 * Rules:
 * - Files whose name contains "pric" (price books, pricing templates) are never returned: pricing is never drafted.
 * - Files whose name has price wording (RfxCatalogParser.wouldScrub, e.g. "Rates $500.pdf") are never returned, so
 *   the name never reaches the template text, the source list or the passage count.
 * - Passages scoring below MIN_SCORE are dropped, so weak matches do not ground a draft.
 * - If no Sales Kit passage is usable, or Data 360 cannot be reached (Result.searchFailed, which RfxDraftJob
 *   writes to Risks so reviewers can tell a failed search from an empty one), only the Sales Kit part is lost: the catalog
 *   block is still returned, and with neither the result is RfxDraftJob.NO_KNOWLEDGE (the draft falls back to
 *   placeholders). A Data 360 failure never stops a draft job; the catalog queries are not caught, so a catalog
 *   read failure (for example missing access to the catalog objects) fails that draft job like any other error.
 * - ConnectApi cannot run in Apex tests, so tests set RfxKnowledge.stub.
 *
 * The search index has no Segment field yet, so this does not filter Federal / Commercial content.
 */
public with sharing class RfxKnowledge {
    /** Passages handed to the template. */
    public static final Integer MAX_PASSAGES = 5;
    /** Candidates asked from the index; some are dropped by the pricing and score filters. */
    public static final Integer CANDIDATES = 12;
    /** Hybrid score below this is treated as not relevant. */
    public static final Decimal MIN_SCORE = 0.5;
    /** Longest passage text passed on, in characters. */
    public static final Integer MAX_PASSAGE_CHARS = 1500;
    /** Longest search text sent to the index, in characters. */
    public static final Integer MAX_QUERY_CHARS = 500;

    private static final String SEARCH_INDEX = 'SalesKit_Docs_index__dlm';
    private static final String CHUNK_TABLE = 'SalesKit_Docs_chunk__dlm';
    private static final String DOCUMENT_TABLE = 'SalesKit_Docs__dlm';
    private static final String PASSAGE_SEPARATOR = '\n\n---\n\n';

    /** One retrieved passage. */
    public class Passage {
        public String fileName;
        public String fileUrl;
        public String text;
        public Decimal score;

        public Passage(String fileName, String fileUrl, String text, Decimal score) {
            this.fileName = fileName;
            this.fileUrl = fileUrl;
            this.text = text;
            this.score = score;
        }
    }

    /** Runs the search. Replaced in tests. */
    public interface Retriever {
        List<Passage> search(String queryText, Integer candidates);
    }

    @TestVisible
    private static Retriever stub;

    /** What was supplied for one question: the text and where it came from. */
    public class Result {
        public String text;
        public List<String> catalogSources = new List<String>();
        /** Distinct Sales Kit file names. */
        public List<String> salesKitSources = new List<String>();
        /** One rich-text link (HTML anchor) per distinct Sales Kit file, in the same order as salesKitSources. */
        public List<String> salesKitLinks = new List<String>();
        /** Passages supplied, repeats counted. */
        public Integer salesKitPassages = 0;
        /** True when the Data 360 search was attempted and failed, so the Sales Kit part is missing for a technical reason. */
        public Boolean searchFailed = false;
    }

    /**
     * The knowledge text for one RFx Question, as RfxDraftJob.NO_KNOWLEDGE when there is none.
     *
     * @param q the RFx Question; Question_Text__c is the search text
     */
    public static String forQuestion(RFx_Question__c q) {
        return build(q).text;
    }

    /**
     * The knowledge for one RFx Question: the catalog block of its matched offerings (and company text for
     * Company Information), then the best Sales Kit passages. If the Data 360 search fails only the Sales Kit
     * part is lost.
     *
     * @param q the RFx Question; Question_Text__c is the search text. Lookup fields not queried are ignored.
     * @return the text (RfxDraftJob.NO_KNOWLEDGE when empty) and the sources supplied
     */
    public static Result build(RFx_Question__c q) {
        Result result = new Result();
        result.text = RfxDraftJob.NO_KNOWLEDGE;
        if (q == null || String.isBlank(q.Question_Text__c)) {
            return result;
        }
        Map<String, Object> populated = q.getPopulatedFieldsAsMap();
        List<Id> offeringIds = new List<Id>();
        for (String field : new List<String>{ 'Offering__c', 'Offering_2__c' }) {
            if (populated.containsKey(field) && populated.get(field) != null) {
                offeringIds.add((Id) populated.get(field));
            }
        }
        String topic = populated.containsKey('Topic__c') ? (String) populated.get('Topic__c') : null;
        RfxCatalog.Block catalog = RfxCatalog.catalogBlock(offeringIds, topic);
        result.catalogSources = catalog.sources;

        List<Passage> kept = new List<Passage>();
        if (stub != null || !Test.isRunningTest()) {
            try {
                Retriever retriever = stub == null ? new Data360Retriever() : stub;
                kept = usable(retriever.search(searchText(q), CANDIDATES));
            } catch (Exception e) {
                kept = new List<Passage>();
                result.searchFailed = true;
            }
        }
        Set<String> files = new Set<String>();
        for (Passage p : kept) {
            if (files.add(p.fileName)) {
                result.salesKitSources.add(p.fileName);
                result.salesKitLinks.add(link(p.fileName, p.fileUrl));
            }
        }
        result.salesKitPassages = kept.size();

        List<String> sections = new List<String>();
        if (catalog.text != null) {
            sections.add(catalog.text);
        }
        if (!kept.isEmpty()) {
            sections.add(toText(kept));
        }
        if (!sections.isEmpty()) {
            result.text = String.join(sections, PASSAGE_SEPARATOR);
        }
        return result;
    }

    /**
     * Turns passages into the text the template receives: best first, no pricing files, no weak or duplicate
     * passages, price wording scrubbed, at most MAX_PASSAGES.
     *
     * @param passages passages in any order; may be null
     * @return the formatted text, or RfxDraftJob.NO_KNOWLEDGE when nothing is left
     */
    @TestVisible
    private static String format(List<Passage> passages) {
        List<Passage> kept = usable(passages);
        return kept.isEmpty() ? RfxDraftJob.NO_KNOWLEDGE : toText(kept);
    }

    /** The passages that pass the filters, best first, with scrubbed and shortened text. */
    private static List<Passage> usable(List<Passage> passages) {
        List<Passage> kept = new List<Passage>();
        if (passages == null || passages.isEmpty()) {
            return kept;
        }
        List<Passage> ranked = passages.clone();
        ranked.sort(new ByScoreDescending());
        Set<String> seen = new Set<String>();
        for (Passage p : ranked) {
            if (kept.size() >= MAX_PASSAGES) {
                break;
            }
            if (p == null || String.isBlank(p.text) || String.isBlank(p.fileName) || isPricingFile(p.fileName)
                || RfxCatalogParser.wouldScrub(p.fileName) || p.score == null || p.score < MIN_SCORE) {
                continue;
            }
            String clean = RfxCatalogParser.scrub(p.text);
            if (clean == null) {
                continue;
            }
            String body = clean.abbreviate(MAX_PASSAGE_CHARS);
            if (!seen.add(p.fileName + '|' + body)) {
                continue;
            }
            kept.add(new Passage(p.fileName, p.fileUrl, body, p.score));
        }
        return kept;
    }

    private static String toText(List<Passage> passages) {
        List<String> blocks = new List<String>();
        for (Passage p : passages) {
            blocks.add('Source: ' + p.fileName + '\n' + p.text);
        }
        return String.join(blocks, PASSAGE_SEPARATOR);
    }

    /**
     * One rich-text link for a Sales Kit file: the file name, clickable when the index gave an http(s) URL,
     * otherwise the plain (escaped) name. Name and URL are HTML-escaped; other schemes such as javascript: are
     * never linked.
     */
    @TestVisible
    private static String link(String fileName, String fileUrl) {
        String name = fileName.escapeHtml4();
        String url = fileUrl == null ? '' : fileUrl.trim();
        if (!url.toLowerCase().startsWith('https://') && !url.toLowerCase().startsWith('http://')) {
            return name;
        }
        return '<a href="' + url.escapeHtml4() + '" target="_blank" rel="noopener noreferrer">' + name + '</a>';
    }

    /** True for price books and pricing templates, which are never used for drafting. */
    @TestVisible
    private static Boolean isPricingFile(String fileName) {
        return fileName != null && fileName.toLowerCase().contains('pric');
    }

    /** The search text for a question: its text, on one line, within MAX_QUERY_CHARS. */
    @TestVisible
    private static String searchText(RFx_Question__c q) {
        String text = q.Question_Text__c.replaceAll('\\s+', ' ').trim();
        return text.abbreviate(MAX_QUERY_CHARS);
    }

    /**
     * The Data 360 SQL for one search. The search text is a SQL string literal, so single quotes are doubled
     * and control characters removed; the text never reaches the SQL as anything but data.
     *
     * @param queryText the search text
     * @param candidates how many index hits to ask for
     * @return the SQL statement
     */
    @TestVisible
    private static String buildSql(String queryText, Integer candidates) {
        String literal = queryText.replaceAll('[\\x00-\\x1F]', ' ').replace('\\', ' ').replace('\'', '\'\'');
        return 'SELECT d.FileName__c, d.FileUrl__c, c.Chunk__c, v.hybrid_score__c'
            + ' FROM hybrid_search(TABLE(' + SEARCH_INDEX + '), \'' + literal + '\', \'\', ' + candidates + ') v'
            + ' JOIN ' + CHUNK_TABLE + ' c ON c.RecordId__c = v.RecordId__c'
            + ' JOIN ' + DOCUMENT_TABLE + ' d ON d.id__c = c.SourceRecordId__c'
            + ' ORDER BY v.hybrid_score__c DESC';
    }

    /** Searches the SalesKit_Docs index through the Data 360 SQL API. */
    private class Data360Retriever implements Retriever {
        public List<Passage> search(String queryText, Integer candidates) {
            ConnectApi.CdpQueryInput input = new ConnectApi.CdpQueryInput();
            input.sql = buildSql(queryText, candidates);
            ConnectApi.CdpQueryOutputV2 output = ConnectApi.CdpQuery.queryAnsiSqlV2(input);
            List<List<Object>> rows = new List<List<Object>>();
            if (output != null && output.data != null) {
                for (ConnectApi.CdpQueryV2Row row : output.data) {
                    rows.add(row.rowData);
                }
            }
            return toPassages(rows);
        }
    }

    /**
     * Turns SQL result rows into passages. Cells are read by position, in the order of the SELECT list in
     * buildSql: file name, file URL, passage text, hybrid score. Short or empty rows are skipped.
     *
     * @param rows result rows; may be null
     * @return the passages, in row order
     */
    @TestVisible
    private static List<Passage> toPassages(List<List<Object>> rows) {
        List<Passage> passages = new List<Passage>();
        if (rows == null) {
            return passages;
        }
        for (List<Object> cells : rows) {
            if (cells == null || cells.size() < 4) {
                continue;
            }
            passages.add(new Passage(
                asText(cells[0]),
                asText(cells[1]),
                asText(cells[2]),
                cells[3] == null ? null : Decimal.valueOf(String.valueOf(cells[3]))
            ));
        }
        return passages;
    }

    private static String asText(Object value) {
        return value == null ? null : String.valueOf(value);
    }

    private class ByScoreDescending implements System.Comparator<Passage> {
        public Integer compare(Passage a, Passage b) {
            Decimal left = a?.score ?? -1;
            Decimal right = b?.score ?? -1;
            return left == right ? 0 : (left < right ? 1 : -1);
        }
    }
}
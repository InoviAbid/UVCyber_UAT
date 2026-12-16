/**
 * Read side of the offerings catalog (RFx_Offering__c, RFx_Catalog_Text__c).
 *
 * Supplies the active offering list for the match prompt, a keyword fallback match, and the catalog text block
 * that RfxKnowledge puts ahead of the Sales Kit passages. Every query runs in user mode. Text is scrubbed of
 * price wording again on the way out (RfxCatalogParser.scrub), whatever the sync stored.
 */
public with sharing class RfxCatalog {
    /** Longest catalog block, in characters. */
    public static final Integer MAX_CATALOG_CHARS = 4000;
    /** Keyword score (shared / question tokens) below this is not a match. */
    public static final Decimal MIN_FALLBACK_SCORE = 0.3;
    /** Fewest shared non-stopword tokens for a keyword match. */
    public static final Integer MIN_SHARED_TOKENS = 2;

    public static final String COMPANY_TOPIC = 'Company Information';
    private static final String SOURCE_PREFIX = 'UVC Catalog – ';
    public static final String COMPANY_SOURCE = SOURCE_PREFIX + 'Company text';
    private static final String SECTION_SEPARATOR = '\n\n---\n\n';
    /** Company text keys that come first; the remaining keys follow in key order. */
    private static final List<String> COMPANY_FIRST = new List<String>{ 'marketing.company_description', 'marketing.mission' };
    private static final Pattern TOKEN = Pattern.compile('[a-z]{3,}');
    /**
     * Generic RFP and filler words that say nothing about which offering a question is about. Tuned on the real
     * catalog (40 active offerings) so that questions such as "Describe your parking policy." or "Does your firm
     * have any pending litigation?" match nothing.
     */
    private static final Set<String> STOPWORDS = new Set<String>{
        'ability', 'able', 'about', 'across', 'after', 'all', 'also', 'and', 'any', 'approach', 'are', 'based',
        'been', 'before', 'business', 'but', 'can', 'client', 'clients', 'company', 'condition', 'contact',
        'contract', 'could', 'coverage', 'customer', 'customers', 'cyber', 'describe', 'detail', 'details', 'did',
        'does', 'each', 'ensure', 'etc', 'experience', 'explain', 'firm', 'for', 'from', 'get', 'got', 'had', 'has',
        'have', 'her', 'hereafter', 'him', 'his', 'how', 'inc', 'include', 'including', 'information', 'insurance',
        'into', 'its', 'let', 'limit', 'list', 'may', 'more', 'must', 'need', 'needs', 'new', 'not', 'now', 'off',
        'offer', 'offering', 'one', 'organization', 'other', 'our', 'out', 'overview', 'own', 'participation', 'per',
        'perform', 'performed', 'performing', 'personnel', 'plan', 'please', 'policies', 'policy', 'process',
        'processes', 'program', 'provide', 'provided', 'providing', 'put', 'quality', 'reference', 'referred',
        'require', 'required', 'requirement', 'requirements', 'see', 'service', 'services', 'set', 'she', 'should',
        'staff', 'standard', 'state', 'such', 'support', 'term', 'than', 'that', 'the', 'their', 'them', 'there',
        'these', 'they', 'this', 'those', 'too', 'two', 'ultraviolet', 'use', 'used', 'using', 'via', 'was', 'way',
        'were', 'what', 'when', 'where', 'which', 'who', 'why', 'will', 'with', 'within', 'would', 'year', 'yes',
        'you', 'your'
    };

    /** The catalog text for a question and the source names it came from. */
    public class Block {
        public String text;
        public List<String> sources = new List<String>();
    }

    /** Active offerings, ordered by name. */
    public static List<RFx_Offering__c> activeOfferings() {
        return [SELECT Id, Name, Offering_Id__c, Owner_User__c, Escalate_When__c, Search_Text__c FROM RFx_Offering__c WHERE Active__c = true WITH USER_MODE ORDER BY Name];
    }

    /** One line per active offering: 'Offering_Id__c: name' (offerings without a key are left out). */
    public static String offeringListForPrompt() {
        List<String> lines = new List<String>();
        for (RFx_Offering__c o : activeOfferings()) {
            if (String.isNotBlank(o.Offering_Id__c)) {
                lines.add(o.Offering_Id__c + ': ' + o.Name);
            }
        }
        return String.join(lines, '\n');
    }

    /**
     * Keyword fallback over all active offerings (see KeywordIndex).
     *
     * @return a list of at most one offering Id
     */
    public static List<Id> matchByKeywords(String questionText) {
        return new KeywordIndex(activeOfferings()).match(questionText);
    }

    /** As above, over the given candidates (need Id, Name and Search_Text__c). */
    public static List<Id> matchByKeywords(String questionText, List<RFx_Offering__c> candidates) {
        return new KeywordIndex(candidates).match(questionText);
    }

    /**
     * Keyword fallback index: candidate Search Text is tokenized once, then match() can be called per question.
     *
     * Tokens are lower-case letter runs of 3+ characters, a trailing plural 's' dropped, stopwords removed.
     * The best offering shares at least MIN_SHARED_TOKENS tokens with the question and shared / question tokens
     * reaches MIN_FALLBACK_SCORE; a tie goes to the offering whose name shares more tokens, then to the first.
     */
    public class KeywordIndex {
        private final List<RFx_Offering__c> candidates = new List<RFx_Offering__c>();
        private final Map<Id, Set<String>> searchTokensById = new Map<Id, Set<String>>();
        private final Map<Id, Set<String>> nameTokensById = new Map<Id, Set<String>>();

        /** @param candidates offerings with Id, Name and Search_Text__c; null is treated as none */
        public KeywordIndex(List<RFx_Offering__c> candidates) {
            for (RFx_Offering__c o : candidates == null ? new List<RFx_Offering__c>() : candidates) {
                this.candidates.add(o);
                searchTokensById.put(o.Id, tokens(o.Search_Text__c));
                nameTokensById.put(o.Id, tokens(o.Name));
            }
        }

        /** @return a list of at most one offering Id; empty when nothing matches well enough */
        public List<Id> match(String questionText) {
            List<Id> result = new List<Id>();
            Set<String> questionTokens = tokens(questionText);
            if (questionTokens.isEmpty()) {
                return result;
            }
            Decimal best = 0;
            Integer bestNameHits = -1;
            Id bestId;
            for (RFx_Offering__c o : candidates) {
                Set<String> shared = new Set<String>(searchTokensById.get(o.Id));
                shared.retainAll(questionTokens);
                if (shared.size() < MIN_SHARED_TOKENS) {
                    continue;
                }
                Decimal score = Decimal.valueOf(shared.size()) / questionTokens.size();
                Set<String> nameHits = new Set<String>(nameTokensById.get(o.Id));
                nameHits.retainAll(questionTokens);
                if (score >= MIN_FALLBACK_SCORE && (score > best || (score == best && nameHits.size() > bestNameHits))) {
                    best = score;
                    bestNameHits = nameHits.size();
                    bestId = o.Id;
                }
            }
            if (bestId != null) {
                result.add(bestId);
            }
            return result;
        }
    }

    /**
     * The catalog text for the given offerings (retired ones are skipped) and, for topic Company Information,
     * the company texts, even when no offering is given. At most MAX_CATALOG_CHARS; scrubbed again.
     *
     * @return the block; text is null when there is nothing to add
     */
    public static Block catalogBlock(List<Id> offeringIds, String topic) {
        Block block = new Block();
        List<String> sections = new List<String>();
        Integer used = 0;

        Map<Id, RFx_Offering__c> byId = new Map<Id, RFx_Offering__c>();
        if (offeringIds != null && !offeringIds.isEmpty()) {
            byId = new Map<Id, RFx_Offering__c>([
                SELECT Id, Name, Description__c, Service_Concept__c, Methodology__c, Deliverables__c, Scope__c, SLA__c,
                       Customer_Responsibilities__c, Frameworks__c, KPIs__c
                FROM RFx_Offering__c WHERE Id IN :offeringIds AND Active__c = true WITH USER_MODE
            ]);
        }
        Set<Id> done = new Set<Id>();
        for (Id oid : offeringIds == null ? new List<Id>() : offeringIds) {
            RFx_Offering__c o = byId.get(oid);
            // Belt and braces: the sync never stores a price-bearing name, but never pass one on either.
            if (o == null || RfxCatalogParser.wouldScrub(o.Name) || !done.add(oid)) {
                continue;
            }
            Integer room = MAX_CATALOG_CHARS - used - (sections.isEmpty() ? 0 : SECTION_SEPARATOR.length());
            if (room < 4) {
                break;
            }
            String section = offeringSection(o).abbreviate(room);
            used += section.length() + (sections.isEmpty() ? 0 : SECTION_SEPARATOR.length());
            sections.add(section);
            block.sources.add(SOURCE_PREFIX + o.Name);
        }

        if (topic == COMPANY_TOPIC) {
            String company = companySection();
            Integer room = MAX_CATALOG_CHARS - used - (sections.isEmpty() ? 0 : SECTION_SEPARATOR.length());
            if (company != null && room >= 4) {
                sections.add(company.abbreviate(room));
                block.sources.add(COMPANY_SOURCE);
            }
        }
        block.text = sections.isEmpty() ? null : String.join(sections, SECTION_SEPARATOR);
        return block;
    }

    private static String offeringSection(RFx_Offering__c o) {
        List<String> parts = new List<String>{ 'Source: ' + SOURCE_PREFIX + o.Name };
        addPart(parts, 'Description', o.Description__c);
        addPart(parts, 'Service concept', o.Service_Concept__c);
        addPart(parts, 'Methodology', o.Methodology__c);
        addPart(parts, 'Deliverables', o.Deliverables__c);
        addPart(parts, 'Scope', o.Scope__c);
        addPart(parts, 'SLA', o.SLA__c);
        addPart(parts, 'Customer responsibilities', o.Customer_Responsibilities__c);
        addPart(parts, 'Frameworks', o.Frameworks__c);
        addPart(parts, 'KPIs', o.KPIs__c);
        return String.join(parts, '\n');
    }

    private static void addPart(List<String> parts, String label, String value) {
        String clean = RfxCatalogParser.scrub(value);
        if (clean != null) {
            parts.add(label + ': ' + clean);
        }
    }

    /** All company texts, company description and mission first, then by key; null when there are none. */
    private static String companySection() {
        List<RFx_Catalog_Text__c> rows = [SELECT Key__c, Text__c FROM RFx_Catalog_Text__c WITH USER_MODE ORDER BY Key__c];
        Map<String, String> byKey = new Map<String, String>();
        for (RFx_Catalog_Text__c r : rows) {
            byKey.put(r.Key__c, r.Text__c);
        }
        List<String> keys = new List<String>(COMPANY_FIRST);
        for (RFx_Catalog_Text__c r : rows) {
            if (!COMPANY_FIRST.contains(r.Key__c)) {
                keys.add(r.Key__c);
            }
        }
        List<String> parts = new List<String>{ 'Source: ' + COMPANY_SOURCE };
        for (String key : keys) {
            String clean = RfxCatalogParser.scrub(byKey.get(key));
            if (clean != null) {
                parts.add(clean);
            }
        }
        return parts.size() == 1 ? null : String.join(parts, '\n');
    }

    /** Keyword tokens: 3+ letter runs, lower case, plural 's' dropped, stopwords (either form) removed. */
    @TestVisible
    private static Set<String> tokens(String text) {
        Set<String> result = new Set<String>();
        if (text != null) {
            Matcher m = TOKEN.matcher(text.toLowerCase());
            while (m.find()) {
                String word = m.group();
                String stem = word.length() > 4 && word.endsWith('s') && !word.endsWith('ss') ? word.left(word.length() - 1) : word;
                if (!STOPWORDS.contains(word) && !STOPWORDS.contains(stem)) {
                    result.add(stem);
                }
            }
        }
        return result;
    }
}
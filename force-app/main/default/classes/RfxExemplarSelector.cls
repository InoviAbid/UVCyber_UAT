/**
 * Picks the past approved answers (RFx_Exemplar__c, sanitized: facts replaced by placeholders) that best match an
 * RFx Question and formats them for the UVC_Draft_Answer template input "Exemplars". The model uses them only as a
 * guide to structure, length and tone.
 *
 * Selection: a bounded user-mode query (Question/Answer are long text and cannot be filtered in SOQL), then ranking
 * in Apex. Eligible only when the Category matches (case-insensitive) or the exemplar question shares at least
 * MIN_SHARED_KEYWORDS keywords with the question (lowercase words over 3 characters, stopwords - including generic
 * domain words such as security or service - and [PLACEHOLDER] tokens removed). Eligible exemplars are ranked by
 * same Category +CATEGORY_WEIGHT, same Shape +SHAPE_WEIGHT (a boost only, never eligibility), +1 per shared keyword.
 *
 * Never fails a draft: no records, no access or any error gives ''. Exemplar text is never logged or put in a message.
 */
public with sharing class RfxExemplarSelector {
    public static final Integer DEFAULT_EXEMPLARS = 2;
    public static final Integer MAX_EXEMPLARS = 3;
    public static final Integer CATEGORY_WEIGHT = 3;
    public static final Integer SHAPE_WEIGHT = 2;
    /** Without a Category match, an exemplar needs this many shared keywords to be eligible. */
    public static final Integer MIN_SHARED_KEYWORDS = 2;
    /** Rows read per query; two queries at most (matching Category first, then the rest). */
    public static final Integer MAX_CANDIDATES = 200;
    public static final Integer MAX_QUESTION_CHARS = 500;
    public static final Integer MAX_ANSWER_CHARS = 1500;
    public static final Integer MAX_BLOCK_CHARS = 4000;

    private static final Pattern PLACEHOLDER = Pattern.compile('\\[[A-Za-z_]+\\]');
    private static final Pattern YES_NO_START = Pattern.compile(
        '(?i)^\\s*(do|does|did|is|are|was|were|has|have|had|can|could|will|would|shall|should|may|must)\\b');
    private static final Pattern LIST_START = Pattern.compile('(?i)^\\s*(list|enumerate|identify|name\\s+(all|each|the))\\b');
    private static final Pattern NARRATIVE_START = Pattern.compile('(?i)^\\s*(describe|explain|outline|discuss|detail|how)\\b');
    private static final Set<String> STOPWORDS = new Set<String>{
        'about', 'above', 'after', 'again', 'also', 'among', 'answer', 'apply', 'applicable', 'been', 'before', 'being',
        'below', 'between', 'both', 'cannot', 'could', 'describe', 'detail', 'details', 'does', 'doing', 'each', 'either',
        'explain', 'following', 'from', 'have', 'having', 'here', 'into', 'include', 'includes', 'including', 'itself',
        'just', 'like', 'maximum', 'more', 'most', 'must', 'only', 'other', 'please', 'provide', 'question', 'response',
        'same', 'shall', 'should', 'some', 'such', 'than', 'that', 'their', 'them', 'then', 'there', 'these', 'they',
        'this', 'those', 'through', 'under', 'until', 'upon', 'very', 'were', 'what', 'when', 'where', 'whether', 'which',
        'while', 'will', 'with', 'within', 'without', 'words', 'would', 'your', 'yours', 'characters',
        // Generic domain words: shared by almost every RFP question, so they say nothing about relevance.
        'security', 'service', 'services', 'cyber', 'company', 'organization', 'support', 'data', 'information',
        'provider', 'solution', 'solutions', 'customer', 'customers'
    };

    /**
     * Exemplars for an RFx Question: Topic__c is the category, the shape is inferred from the question.
     * Fixed choice items (the response is one allowed value) get none.
     */
    public static String forQuestion(RFx_Question__c q) {
        try {
            if (q == null || q.Answer_Type__c == 'Fixed choice' || String.isBlank(q.Question_Text__c)) {
                return '';
            }
            return forQuestion(q.Question_Text__c, q.Topic__c, shapeOf(q));
        } catch (Exception e) {
            // Same rule as below: never fail a draft, never keep the message.
            return '';
        }
    }

    /**
     * Up to DEFAULT_EXEMPLARS matching exemplars as a text block, or '' when none match, there is no access, or
     * anything goes wrong.
     */
    public static String forQuestion(String question, String category, String shape) {
        try {
            return format(rank(question, category, shape, candidates(category), DEFAULT_EXEMPLARS));
        } catch (Exception e) {
            // Drafting must never fail because exemplars are missing; the message is not kept (it may quote data).
            return '';
        }
    }

    /** Same-Category rows first, then other rows, each query bounded by MAX_CANDIDATES. */
    private static List<RFx_Exemplar__c> candidates(String category) {
        String cat = String.isBlank(category) ? null : category.trim();
        List<RFx_Exemplar__c> preferred = new List<RFx_Exemplar__c>();
        if (cat != null) {
            preferred = [
                SELECT Id, Question__c, Answer__c, Category__c, Shape__c
                FROM RFx_Exemplar__c
                WHERE Category__c = :cat
                WITH USER_MODE
                ORDER BY Id
                LIMIT :MAX_CANDIDATES
            ];
        }
        Set<Id> seen = new Map<Id, RFx_Exemplar__c>(preferred).keySet();
        List<RFx_Exemplar__c> all = new List<RFx_Exemplar__c>(preferred);
        all.addAll([
            SELECT Id, Question__c, Answer__c, Category__c, Shape__c
            FROM RFx_Exemplar__c
            WHERE Id NOT IN :seen
            WITH USER_MODE
            ORDER BY Id
            LIMIT :MAX_CANDIDATES
        ]);
        return all;
    }

    /** Lowercase words longer than 3 characters, minus stopwords and placeholder tokens such as [CLIENT]. */
    @TestVisible
    private static Set<String> keywords(String text) {
        Set<String> out = new Set<String>();
        if (String.isBlank(text)) {
            return out;
        }
        String cleaned = PLACEHOLDER.matcher(text).replaceAll(' ').toLowerCase();
        for (String w : cleaned.split('[^a-z0-9]+')) {
            if (w.length() > 3 && !STOPWORDS.contains(w)) {
                out.add(w);
            }
        }
        return out;
    }

    /** CATEGORY_WEIGHT for the same category (case-insensitive), SHAPE_WEIGHT for the same shape, +1 per shared keyword. */
    @TestVisible
    private static Integer score(Set<String> questionWords, String category, String shape, RFx_Exemplar__c e) {
        Integer s = shared(questionWords, e);
        if (sameCategory(category, e)) {
            s += CATEGORY_WEIGHT;
        }
        if (String.isNotBlank(shape) && String.isNotBlank(e.Shape__c) && shape.trim().equalsIgnoreCase(e.Shape__c.trim())) {
            s += SHAPE_WEIGHT;
        }
        return s;
    }

    /** Eligible: same Category, or at least MIN_SHARED_KEYWORDS shared keywords. Shape never makes one eligible. */
    @TestVisible
    private static Boolean eligible(Set<String> questionWords, String category, RFx_Exemplar__c e) {
        if (String.isBlank(e.Question__c) || String.isBlank(e.Answer__c)) {
            return false;
        }
        return sameCategory(category, e) || shared(questionWords, e) >= MIN_SHARED_KEYWORDS;
    }

    private static Boolean sameCategory(String category, RFx_Exemplar__c e) {
        return String.isNotBlank(category) && String.isNotBlank(e.Category__c) && category.trim().equalsIgnoreCase(e.Category__c.trim());
    }

    private static Integer shared(Set<String> questionWords, RFx_Exemplar__c e) {
        Integer n = 0;
        if (questionWords != null && !questionWords.isEmpty()) {
            for (String w : keywords(e.Question__c)) {
                if (questionWords.contains(w)) {
                    n++;
                }
            }
        }
        return n;
    }

    /** The top n (capped at MAX_EXEMPLARS) eligible exemplars by score; ties keep input order. */
    @TestVisible
    private static List<RFx_Exemplar__c> rank(String question, String category, String shape, List<RFx_Exemplar__c> pool, Integer n) {
        List<RFx_Exemplar__c> out = new List<RFx_Exemplar__c>();
        Integer limitN = Math.min(Math.max(n == null ? DEFAULT_EXEMPLARS : n, 0), MAX_EXEMPLARS);
        if (pool == null || pool.isEmpty() || limitN == 0) {
            return out;
        }
        Set<String> words = keywords(question);
        List<Integer> scores = new List<Integer>();
        for (RFx_Exemplar__c e : pool) {
            // -1 marks an ineligible exemplar; eligible ones always score at least 2.
            scores.add(eligible(words, category, e) ? score(words, category, shape, e) : -1);
        }
        Set<Integer> taken = new Set<Integer>();
        while (out.size() < limitN) {
            Integer best = -1;
            for (Integer i = 0; i < pool.size(); i++) {
                if (!taken.contains(i) && scores[i] >= 0 && (best < 0 || scores[i] > scores[best])) {
                    best = i;
                }
            }
            if (best < 0) {
                break;
            }
            taken.add(best);
            out.add(pool[best]);
        }
        return out;
    }

    /**
     * "Example 1\nQuestion: ...\nAnswer: ..." blocks separated by a blank line. Price sentences are removed; an
     * exemplar left blank is dropped. Each question and answer is capped; an exemplar that would push the block past
     * MAX_BLOCK_CHARS is left out. '' when nothing is left.
     */
    @TestVisible
    private static String format(List<RFx_Exemplar__c> picked) {
        if (picked == null || picked.isEmpty()) {
            return '';
        }
        List<String> parts = new List<String>();
        Integer total = 0;
        for (RFx_Exemplar__c e : picked) {
            String question = RfxCatalogParser.scrub(e.Question__c);
            String answer = RfxCatalogParser.scrub(e.Answer__c);
            if (String.isBlank(question) || String.isBlank(answer)) {
                continue;
            }
            String part = 'Example ' + (parts.size() + 1) + '\nQuestion: ' + question.abbreviate(MAX_QUESTION_CHARS)
                + '\nAnswer: ' + answer.abbreviate(MAX_ANSWER_CHARS);
            Integer added = part.length() + (parts.isEmpty() ? 0 : 2);
            if (total + added > MAX_BLOCK_CHARS) {
                break;
            }
            parts.add(part);
            total += added;
        }
        return String.join(parts, '\n\n');
    }

    /**
     * The exemplar shape a question most likely wants: a choice cell or a yes/no opening -> yes_no_with_explanation;
     * "List/Identify..." -> list; "Describe/Explain/How..." -> narrative; otherwise null (shape not scored).
     */
    @TestVisible
    private static String shapeOf(RFx_Question__c q) {
        if (q == null) {
            return null;
        }
        Boolean choiceCell = false;
        try {
            choiceCell = RfxAnswerRules.hasChoiceCell(q);
        } catch (Exception e) {
            choiceCell = false;
        }
        String text = q.Question_Text__c;
        if (choiceCell || (text != null && YES_NO_START.matcher(text).lookingAt())) {
            return 'yes_no_with_explanation';
        }
        if (String.isBlank(text)) {
            return null;
        }
        if (LIST_START.matcher(text).lookingAt()) {
            return 'list';
        }
        if (NARRATIVE_START.matcher(text).lookingAt()) {
            return 'narrative';
        }
        return null;
    }
}

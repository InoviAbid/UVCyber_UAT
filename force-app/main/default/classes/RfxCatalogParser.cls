/**
 * Pure parser for the offerings catalog file (uvc_services.json, schema 4.x). No DML, no callouts.
 *
 * Walks the file with a streaming JSONParser (no readValueAs, no whole-file deserialize): it reads
 * schema_version, company, offerings and offering_lifecycle_events and skips everything else
 * (skus, pricing_tiers, field_definitions, ...) with skipChildren, so pricing data is never built in memory.
 *
 * Pricing is never copied (fail closed): only whitelisted offering keys are read, every stored text goes
 * through scrub(), and identity strings (key, name, short name, aliases, owner, version, status) are
 * checked with wouldScrub() instead of being rewritten.
 */
public with sharing class RfxCatalogParser {

    public class Offering {
        public String id;
        public String lifecycleStatus;
        public Map<String, String> fields = new Map<String, String>(); // key = RFx_Offering__c API name
        public Boolean priceTextRemoved = false;
        public String owner;
        public String version;
        public String recordStatus;
        public Date updated;
    }

    public class Catalog {
        public String schemaVersion;
        public List<Offering> offerings = new List<Offering>();
        public Map<String, String> companyTexts = new Map<String, String>();
        public Set<String> retiredEventIds = new Set<String>();
        public Integer priceRemoved = 0;
        public List<String> rejected = new List<String>(); // offering keys skipped for a price-bearing key or name
    }

    public class CatalogException extends Exception {}

    /**
     * Version of the parse, field allow-list and scrub rules. Stored with the file hash on each sync log row, so a change
     * here re-applies an unchanged file. Bump it whenever OFFERING_FIELDS, COMPANY_KEYS or PRICE change.
     * 3: trailing currency symbol ("100 \u20AC", "5,000$") scrubbed.
     */
    public static final String PARSER_VERSION = '3';

    // JSON key -> RFx_Offering__c API name (spec 5.1 whitelist).
    public static final Map<String, String> OFFERING_FIELDS = new Map<String, String>{
        'nm' => 'Name',
        'short_nm' => 'Short_Name__c',
        'aliases' => 'Aliases__c',
        'cat' => 'Category__c',
        'sub' => 'Sub_Practice__c',
        'offering_role' => 'Offering_Role__c',
        'service_line_ids' => 'Service_Lines__c',
        'desc' => 'Description__c',
        'short_desc' => 'Short_Description__c',
        'detailed_desc' => 'Detailed_Description__c',
        'service_concept' => 'Service_Concept__c',
        'meth' => 'Methodology__c',
        'del' => 'Deliverables__c',
        'dur' => 'Duration__c',
        'scope' => 'Scope__c',
        'scope_in' => 'Scope_In__c',
        'scope_out' => 'Scope_Out__c',
        'sla' => 'SLA__c',
        'onboarding' => 'Onboarding__c',
        'cust_resp' => 'Customer_Responsibilities__c',
        'customer_inputs' => 'Customer_Inputs__c',
        'prereqs' => 'Prerequisites__c',
        'assumptions' => 'Assumptions__c',
        'limitations' => 'Limitations__c',
        'frameworks' => 'Frameworks__c',
        'regulations' => 'Regulations__c',
        'tech' => 'Technologies__c',
        'technical_requirements' => 'Technical_Requirements__c',
        'cert' => 'Certifications__c',
        'kpis' => 'KPIs__c',
        'proof_points' => 'Proof_Points__c',
        'staffing' => 'Staffing__c',
        'escalate_when' => 'Escalate_When__c',
        'status' => 'Record_Status__c'
    };

    public static final List<String> COMPANY_KEYS = new List<String>{
        'proposal_disclaimer', 'deliverables_report_boilerplate', 'deliverables_acceptance_boilerplate',
        'deliverables_revalidation_boilerplate', 'scheduling_standard_boilerplate', 'scheduling_legal_boilerplate',
        'loc_and_travel_remote_only', 'loc_and_travel_remote_first', 'loc_and_travel_onsite_first',
        'staffing_standard_boilerplate', 'delivery_sla_risk_boilerplate',
        'service_description_detailed_operating_model_intro',
        'marketing.mission', 'marketing.company_description'
    };

    // Identity strings: checked with wouldScrub, never rewritten.
    private static final Set<String> IDENTITY_KEYS = new Set<String>{ 'nm', 'short_nm', 'aliases', 'status' };
    private static final Set<String> SENTINELS = new Set<String>{ '~BLANK~', '~NOT_APPLICABLE~', '~NONE_DOC~' };

    // Price patterns (Global Constraints), case-insensitive, one alternation.
    private static final Pattern PRICE = Pattern.compile('(?i)'
        + '[$\\u20AC\\u00A3\\u00A5]\\s{0,3}\\d'
        + '|\\d[\\d,.]*\\s{0,3}[$\\u20AC\\u00A3\\u00A5]'
        + '|\\b(US|USD|EUR|GBP|CAD)\\s{0,3}\\$?\\s{0,3}\\d'
        + '|\\d[\\d,.]*\\s{0,3}(dollars?|euros?|USD|EUR|GBP)\\b'
        + '|\\bdiscount\\w*\\s+(of\\s+)?[$\\u20AC\\u00A3]?\\d'
        + '|\\d\\s{0,3}%\\s{0,3}(off|discount)'
        + '|\\bper (hour|seat|user|endpoint|license)'
        + '|\\bsku_[a-z0-9_]+'
        + '|\\bTier\\s?[0-9]');

    // Sentences removed by the most recent scrub() call (read by parse to count and flag).
    private static Integer lastRemoved = 0;

    public static Catalog parse(String body) {
        if (String.isBlank(body)) {
            throw new CatalogException('The catalog file is empty.');
        }
        Catalog cat = new Catalog();
        Boolean sawOfferings = false;
        try {
            JSONParser p = JSON.createParser(body);
            if (p.nextToken() != JSONToken.START_OBJECT) {
                throw new CatalogException('The catalog file is not a JSON object.');
            }
            JSONToken t;
            while ((t = p.nextToken()) != null && t != JSONToken.END_OBJECT) {
                String key = p.getText();
                JSONToken v = p.nextToken();
                if (key == 'schema_version') {
                    cat.schemaVersion = clean(readValue(p));
                } else if (key == 'company' && v == JSONToken.START_OBJECT) {
                    readCompany(p, cat);
                } else if (key == 'offerings') {
                    if (v != JSONToken.START_OBJECT) {
                        throw new CatalogException('"offerings" is not an object.');
                    }
                    sawOfferings = true;
                    readOfferings(p, cat);
                } else if (key == 'offering_lifecycle_events' && v == JSONToken.START_OBJECT) {
                    readEvents(p, cat);
                } else {
                    p.skipChildren(); // skus, pricing_tiers, field_definitions, catalog_policies, portfolio, metadata, ...
                }
            }
        } catch (JSONException e) {
            throw new CatalogException('The catalog file is not valid JSON: ' + e.getMessage());
        }
        if (!sawOfferings || (cat.offerings.isEmpty() && cat.rejected.isEmpty())) {
            throw new CatalogException('The catalog has no offerings.');
        }
        return cat;
    }

    // ---- token walk ----

    // Current token: START_OBJECT of "offerings". Leaves the parser on its END_OBJECT.
    private static void readOfferings(JSONParser p, Catalog cat) {
        JSONToken t;
        while ((t = p.nextToken()) != null && t != JSONToken.END_OBJECT) {
            String key = p.getText();
            JSONToken v = p.nextToken();
            if (v != JSONToken.START_OBJECT) {
                p.skipChildren();
                continue;
            }
            Offering o = readOffering(p, key, cat);
            if (o != null) {
                cat.offerings.add(o);
            }
        }
    }

    // Current token: START_OBJECT of one offering. Returns null when the offering is rejected.
    private static Offering readOffering(JSONParser p, String key, Catalog cat) {
        Offering o = new Offering();
        o.id = key;
        Boolean reject = wouldScrub(key);
        JSONToken t;
        while ((t = p.nextToken()) != null && t != JSONToken.END_OBJECT) {
            String f = p.getText();
            p.nextToken();
            Boolean listed = OFFERING_FIELDS.containsKey(f);
            if (!listed && f != 'owner' && f != 'version' && f != 'updated_dt' && f != 'lifecycle_status') {
                p.skipChildren(); // everything not whitelisted: pricing, seller content, unknown fields
                continue;
            }
            String value = clean(readValue(p));
            if (value == null) {
                continue;
            }
            if (listed && !IDENTITY_KEYS.contains(f)) {
                lastRemoved = 0;
                String safe = scrub(value);
                if (lastRemoved > 0) {
                    o.priceTextRemoved = true;
                    cat.priceRemoved += lastRemoved;
                }
                if (safe != null) {
                    o.fields.put(OFFERING_FIELDS.get(f), safe);
                }
                continue;
            }
            // identity and bookkeeping strings: checked, never rewritten
            if (wouldScrub(value)) {
                if (f == 'nm') {
                    reject = true;
                }
                continue; // short_nm, aliases, status, owner, version, lifecycle_status: stored as null
            }
            if (listed) {
                o.fields.put(OFFERING_FIELDS.get(f), value);
            }
            if (f == 'owner') {
                o.owner = value;
            } else if (f == 'version') {
                o.version = value;
            } else if (f == 'status') {
                o.recordStatus = value;
            } else if (f == 'lifecycle_status') {
                o.lifecycleStatus = value;
            } else if (f == 'updated_dt') {
                o.updated = toDate(value);
            }
        }
        if (reject) {
            cat.rejected.add(key);
            return null;
        }
        return o;
    }

    // Current token: START_OBJECT of "company". Leaves the parser on its END_OBJECT.
    private static void readCompany(JSONParser p, Catalog cat) {
        JSONToken t;
        while ((t = p.nextToken()) != null && t != JSONToken.END_OBJECT) {
            String key = p.getText();
            JSONToken v = p.nextToken();
            if (key == 'marketing' && v == JSONToken.START_OBJECT) {
                while ((t = p.nextToken()) != null && t != JSONToken.END_OBJECT) {
                    String mk = 'marketing.' + p.getText();
                    p.nextToken();
                    if (COMPANY_KEYS.contains(mk)) {
                        addCompany(mk, readValue(p), cat);
                    } else {
                        p.skipChildren();
                    }
                }
            } else if (COMPANY_KEYS.contains(key)) {
                addCompany(key, readValue(p), cat);
            } else {
                p.skipChildren(); // invoicing_terms, oss_pricing_guidance, sales_currency, other marketing keys, ...
            }
        }
    }

    private static void addCompany(String key, Object raw, Catalog cat) {
        String value = clean(raw);
        if (value == null) {
            return;
        }
        lastRemoved = 0;
        String safe = scrub(value);
        cat.priceRemoved += lastRemoved;
        if (safe != null) {
            cat.companyTexts.put(key, safe);
        }
    }

    // Current token: START_OBJECT of "offering_lifecycle_events". Keeps offering ids of retired events.
    private static void readEvents(JSONParser p, Catalog cat) {
        JSONToken t;
        while ((t = p.nextToken()) != null && t != JSONToken.END_OBJECT) {
            p.nextToken();
            if (p.getCurrentToken() != JSONToken.START_OBJECT) {
                p.skipChildren();
                continue;
            }
            String offeringId;
            String eventType;
            while ((t = p.nextToken()) != null && t != JSONToken.END_OBJECT) {
                String f = p.getText();
                p.nextToken();
                if (f == 'offering_id') {
                    offeringId = clean(readValue(p));
                } else if (f == 'event_type') {
                    eventType = clean(readValue(p));
                } else {
                    p.skipChildren();
                }
            }
            if (offeringId != null && eventType != null && eventType.equalsIgnoreCase('retired') && !wouldScrub(offeringId)) {
                cat.retiredEventIds.add(offeringId);
            }
        }
    }

    // Current token is the value token. Returns a String, a List<Object> of scalars (as strings), or null
    // for null, an object, or an array holding objects/arrays. The parser ends on the value's last token.
    private static Object readValue(JSONParser p) {
        JSONToken t = p.getCurrentToken();
        if (t == JSONToken.START_OBJECT) {
            p.skipChildren();
            return null;
        }
        if (t == JSONToken.START_ARRAY) {
            List<Object> items = new List<Object>();
            Boolean nested = false;
            JSONToken e;
            while ((e = p.nextToken()) != null && e != JSONToken.END_ARRAY) {
                if (e == JSONToken.START_OBJECT || e == JSONToken.START_ARRAY) {
                    nested = true;
                    p.skipChildren();
                } else if (e != JSONToken.VALUE_NULL) {
                    items.add(p.getText());
                }
            }
            return nested ? null : items;
        }
        if (t == JSONToken.VALUE_NULL || t == JSONToken.FIELD_NAME || t == JSONToken.END_OBJECT || t == JSONToken.END_ARRAY) {
            return null;
        }
        return p.getText();
    }

    private static Date toDate(String s) {
        try {
            return Date.valueOf(s.length() > 10 ? s.substring(0, 10) : s);
        } catch (Exception e) {
            return null;
        }
    }

    // ---- value cleaning ----

    public static String clean(Object v) {
        if (v == null) {
            return null;
        }
        if (v instanceof String) {
            return cleanText((String) v);
        }
        if (v instanceof Decimal || v instanceof Integer || v instanceof Long || v instanceof Double || v instanceof Boolean) {
            return String.valueOf(v);
        }
        if (v instanceof List<Object>) {
            List<String> parts = new List<String>();
            for (Object item : (List<Object>) v) {
                if (item == null) {
                    continue;
                }
                if (item instanceof List<Object> || item instanceof Map<String, Object>) {
                    return null; // not a list of scalars
                }
                String s = clean(item);
                if (s != null) {
                    parts.add(s);
                }
            }
            return parts.isEmpty() ? null : String.join(parts, '\n');
        }
        return null;
    }

    private static String cleanText(String s) {
        String t = s.trim();
        if (t.length() == 0 || SENTINELS.contains(t)) {
            return null;
        }
        return t;
    }

    // ---- price scrub ----

    public static Boolean wouldScrub(String text) {
        return text != null && PRICE.matcher(text).find();
    }

    /**
     * Removes every sentence that matches a price pattern and returns the rest (null when blank).
     * Text without a price is returned trimmed and otherwise unchanged. Sets lastRemoved.
     * Sentences end at . ! ? followed by white space or the end of a line; lines are kept.
     */
    public static String scrub(String text) {
        lastRemoved = 0;
        if (text == null || text.trim().length() == 0) {
            return null;
        }
        String trimmed = text.trim();
        if (!wouldScrub(trimmed)) {
            return trimmed;
        }
        List<String> keptLines = new List<String>();
        for (String line : trimmed.split('\n')) {
            List<String> kept = new List<String>();
            for (String sentence : sentences(line)) {
                if (wouldScrub(sentence)) {
                    lastRemoved++;
                } else {
                    kept.add(sentence);
                }
            }
            if (!kept.isEmpty()) {
                keptLines.add(String.join(kept, ' '));
            }
        }
        String result = keptLines.isEmpty() ? null : String.join(keptLines, '\n');
        if (wouldScrub(result)) {
            // a price pattern spanning a line break: fail closed, drop everything
            lastRemoved++;
            return null;
        }
        if (lastRemoved == 0) {
            lastRemoved = 1; // matched only across sentences: counted as one removal
        }
        return result;
    }

    private static List<String> sentences(String line) {
        List<String> out = new List<String>();
        Integer n = line.length();
        Integer start = 0;
        for (Integer i = 0; i < n; i++) {
            Integer c = line.charAt(i);
            Boolean endMark = c == 46 || c == 33 || c == 63; // . ! ?
            if (endMark && (i == n - 1 || line.substring(i + 1, i + 2).isWhitespace())) {
                String s = line.substring(start, i + 1).trim();
                if (s.length() > 0) {
                    out.add(s);
                }
                start = i + 1;
            }
        }
        if (start < n) {
            String s = line.substring(start).trim();
            if (s.length() > 0) {
                out.add(s);
            }
        }
        return out;
    }
}
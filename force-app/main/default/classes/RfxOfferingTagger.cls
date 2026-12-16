/**
 * Offering helpers shared by RfxExtractJob and RfxRetagJob: id validation against the active catalog,
 * Escalate When text and SME assignment. Loads the active offerings once per instance.
 */
public with sharing class RfxOfferingTagger {
    /** Escalate_When__c on RFx Question is Long Text Area(4000). */
    private static final Integer ESCALATE_MAX = 4000;

    public static final Integer BATCH = 40;
    public static final Integer MAX_TEXT = 500;
    public static final Integer MAX_CALLS = 2;

    private static final String PROMPT_TAIL =
            'For EVERY question above, in the same order, return one JSON object with:\n' +
            '- itemRef: exactly as given.\n' +
            '- offeringIds: compare the meaning of the question with each offering\'s name in the list and return the 0 to 2 ids that best match it, most related first. Judge by meaning, not exact words (for example "iOS and Android app testing" matches the mobile penetration testing offering). If the question is about the company itself, insurance, staffing or key personnel, legal or contract terms, references, past performance, finances or compliance statements, rather than a security service UVC would deliver, return []. Do not force a match: return [] whenever no offering is closely related. Use only ids exactly as listed (the text before the colon); never invent ids.\n' +
            'Return exactly one object per question (do not skip any), as a JSON array only, with no markdown and no other text.';

    @TestVisible
    public static String buildPrompt(List<String> texts, String offeringList) {
        List<String> lines = new List<String>{ 'Questions, one per line as "itemRef | question":' };
        for (Integer i = 0; i < texts.size(); i++) {
            String t = (texts[i] == null ? '' : texts[i]).replaceAll('\\s+', ' ').replace('|', '/').trim();
            lines.add((i + 1) + ' | ' + t.left(MAX_TEXT));
        }
        lines.add('');
        lines.add('Offering list, one "id: name" per line:');
        lines.add(offeringList);
        lines.add('');
        lines.add(PROMPT_TAIL);
        return String.join(lines, '\n');
    }

    /**
     * One model call per batch of 40 (at most MAX_CALLS batches). Returns 1-based index over texts -> raw offering id strings
     * (an empty list is an explicit "no offering"). Indexes absent from the map were not returned. Throws PromptException on failure.
     */
    public Map<Integer, List<String>> tag(List<String> texts) {
        Map<Integer, List<String>> result = new Map<Integer, List<String>>();
        String offerings = offeringList();
        Integer calls = 0;
        for (Integer start = 0; start < texts.size() && calls < MAX_CALLS; start += BATCH) {
            Integer endIdx = Math.min(start + BATCH, texts.size());
            List<String> batch = new List<String>();
            for (Integer i = start; i < endIdx; i++) {
                batch.add(texts[i]);
            }
            calls++;
            List<Object> reply = RfxPrompts.jsonArray(RfxPrompts.generateRaw(buildPrompt(batch, offerings)));
            for (Object o : reply) {
                if (!(o instanceof Map<String, Object>)) {
                    continue;
                }
                Map<String, Object> item = (Map<String, Object>) o;
                Object ref = item.get('itemRef');
                Object ids = item.get('offeringIds');
                if (ref == null || !(ids instanceof List<Object>)) {
                    continue;
                }
                Integer n;
                try {
                    n = Integer.valueOf(String.valueOf(ref).trim());
                } catch (Exception e) {
                    continue;
                }
                if (n < 1 || n > batch.size()) {
                    continue;
                }
                List<String> out = new List<String>();
                for (Object id : (List<Object>) ids) {
                    if (id != null) {
                        out.add(String.valueOf(id));
                    }
                }
                result.put(start + n, out);
            }
        }
        return result;
    }
    /** Active offerings by record Id. */
    private Map<Id, RFx_Offering__c> activeById;
    /** Active offerings by Offering_Id__c (exact, case-sensitive), the ids the prompt lists. */
    private Map<String, RFx_Offering__c> activeByKey;
    public List<RFx_Offering__c> activeList { get; private set; }

    public RfxOfferingTagger() {
        activeList = RfxCatalog.activeOfferings();
        activeById = new Map<Id, RFx_Offering__c>(activeList);
        activeByKey = new Map<String, RFx_Offering__c>();
        for (RFx_Offering__c o : activeList) {
            if (String.isNotBlank(o.Offering_Id__c)) {
                activeByKey.put(o.Offering_Id__c, o);
            }
        }
    }

    public String offeringList() {
        String lines = RfxCatalog.offeringListForPrompt();
        return String.isBlank(lines) ? '(none)' : lines;
    }

    /** Active offering record Ids for the keys (exact match, deduplicated, max 2, in order). */
    public List<Id> validIds(List<String> keys) {
        List<Id> out = new List<Id>();
        for (String key : keys) {
            RFx_Offering__c o = activeByKey.get(key);
            if (o != null && !out.contains(o.Id) && out.size() < 2) {
                out.add(o.Id);
            }
        }
        return out;
    }

    public void apply(RFx_Question__c q, List<Id> ids) {
        q.Offering__c = ids.size() > 0 ? ids[0] : null;
        q.Offering_2__c = ids.size() > 1 ? ids[1] : null;
        q.Escalate_When__c = ids.isEmpty() ? null : escalateWhen(ids[0]);
    }

    private String escalateWhen(Id offeringId) {
        String v = activeById.get(offeringId).Escalate_When__c;
        return String.isBlank(v) ? null : v.left(ESCALATE_MAX);
    }

    public void assignSmes(List<RFx_Question__c> questions) {
        Map<String, String> topicToUsername = new Map<String, String>();
        for (RFx_Topic_SME__mdt row : RFx_Topic_SME__mdt.getAll().values()) {
            topicToUsername.put(row.Topic__c, row.SME_Username__c);
        }
        Map<String, Id> userIds = new Map<String, Id>();
        for (User u : [SELECT Id, Username FROM User WHERE Username IN :topicToUsername.values() AND IsActive = true]) {
            userIds.put(u.Username, u.Id);
        }
        for (RFx_Question__c q : questions) {
            if (q.Status__c != 'Skipped') {
                Id owner = q.Offering__c == null || activeById == null ? null : activeById.get(q.Offering__c)?.Owner_User__c;
                q.Assigned_SME__c = owner != null ? owner : userIds.get(topicToUsername.get(q.Topic__c));
            }
        }
    }
}
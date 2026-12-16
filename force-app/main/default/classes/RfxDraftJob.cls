/**
 * Drafts UVC's responses with the UVC_Draft_Answer prompt template, a few RFx Questions per job, and chains
 * itself until none are left. All model calls in a job happen before its DML.
 *
 * Draft all:   new RfxDraftJob(opportunityId, null, null)  -> every New item on the Opportunity; RFx Status
 *              Drafting -> In approval (or back to Items ready if nothing could be drafted).
 * Redraft one: new RfxDraftJob(opportunityId, questionId, note) -> that item only, with the reviewer's note.
 *
 * Per item: the model's JSON is parsed, values are matched to Allowed Values (so "pc" becomes "PC"), and
 * the Answer Rules are checked. If the draft breaks a rule, the model gets one retry with the problem as
 * a Revision Note; if it still breaks it, the draft is kept and the problem is written to Risks (the
 * approval entry criteria will block submission until a person fixes it). Items whose model call fails stay
 * New and are reported on the Opportunity.
 *
 * Exemplars (RfxExemplarSelector: up to 2 sanitized past answers, a style guide only) are picked once per item and
 * sent as the "Exemplars" input (NO_EXEMPLARS when none, never an empty value); this is SOQL only, so the
 * callout/DML order is unchanged.
 *
 * Knowledge (RfxKnowledge.build) is built once per item. Sources and Match Level come from what Apex supplied
 * (catalog entries and Sales Kit files), never from the model's "sources". Price wording is scrubbed from the
 * model's text before the Answer Rules checks, and every stored text field is scrubbed again just before DML.
 */
public with sharing class RfxDraftJob implements Queueable, Database.AllowsCallouts {
    public static final String TEMPLATE = 'UVC_Draft_Answer';
    public static final Integer ITEMS_PER_JOB = 2;
    /** Sent as the Exemplars input when no exemplar matches: an empty input value could make the model call fail. */
    public static final String NO_EXEMPLARS = '(none)';
    /** Until step B2 connects the Data Cloud retriever, drafts have no UVC knowledge to ground on. */
    public static final String NO_KNOWLEDGE = 'No UVC knowledge base is connected yet. Use only general, non-specific wording and placeholders in square brackets for every UVC fact.';
    /** Written to Risks when the Sales Kit search failed, so "No Match" is not mistaken for "nothing in the Sales Kit". */
    @TestVisible
    private static final String SEARCH_FAILED = 'SALES KIT SEARCH FAILED: this draft was written without Sales Kit passages. Redraft it, and check every UVC fact.';
    private static final String RULES_NOT_MET = 'ANSWER RULES NOT MET: ';
    /** Stands in for an Answer Rules problem whose text would repeat a price-bearing allowed value. */
    @TestVisible
    private static final String PRICE_RULE = 'The response or choice is not one of the Allowed Values (the list contains price wording and is not repeated here).';

    private final Id opportunityId;
    private final Id questionId;
    private final String reviewerNote;
    private final Set<Id> failed;
    private final List<String> failures;
    private final Integer drafted;

    public RfxDraftJob(Id opportunityId, Id questionId, String reviewerNote) {
        this(opportunityId, questionId, reviewerNote, new Set<Id>(), new List<String>(), 0);
    }

    private RfxDraftJob(Id opportunityId, Id questionId, String reviewerNote, Set<Id> failed, List<String> failures, Integer drafted) {
        this.opportunityId = opportunityId;
        this.questionId = questionId;
        this.reviewerNote = reviewerNote;
        this.failed = failed;
        this.failures = failures;
        this.drafted = drafted;
    }

    public void execute(QueueableContext ctx) {
        RfxJobs.attachFinalizer(ctx, opportunityId, 'Drafting responses');
        List<RFx_Question__c> batch = nextBatch();
        Opportunity o = [SELECT Name, Account.Name FROM Opportunity WHERE Id = :opportunityId];
        String bid = 'Agency: ' + (o.Account == null ? '' : o.Account.Name) + '. Opportunity: ' + o.Name + '.';

        List<RFx_Question__c> updates = new List<RFx_Question__c>();
        for (RFx_Question__c q : batch) {
            try {
                updates.add(draft(q, bid));
            } catch (RfxPrompts.PromptException e) {
                failed.add(q.Id);
                failures.add((q.Item_Ref__c == null ? String.valueOf(q.Id) : q.Item_Ref__c) + ': ' + e.getMessage().abbreviate(200));
            }
        }
        update updates;
        Integer total = drafted + updates.size();

        if (questionId == null && !batch.isEmpty()) {
            RfxJobs.enqueue(new RfxDraftJob(opportunityId, null, null, failed, failures, total), 0);
            return;
        }
        String note = failures.isEmpty() ? null : 'These items could not be drafted and are still New: ' + String.join(failures, ' | ');
        if (questionId != null) {
            if (note != null) {
                update new Opportunity(Id = opportunityId, RFx_Last_Error__c = note.abbreviate(5000));
            }
            return;
        }
        RfxJobs.setStatus(opportunityId, total > 0 ? 'In approval' : 'Items ready', note);
    }

    private List<RFx_Question__c> nextBatch() {
        if (questionId != null) {
            return [SELECT Id, Item_Ref__c, Question_Text__c, Topic__c, Answer_Type__c, Allowed_Values__c, Max_Length__c,
                           Length_Unit__c, Answer_Location__c, Status__c,
                           Offering__c, Offering_2__c, Escalate_When__c
                    FROM RFx_Question__c WHERE Id = :questionId AND Id NOT IN :failed];
        }
        return [SELECT Id, Item_Ref__c, Question_Text__c, Topic__c, Answer_Type__c, Allowed_Values__c, Max_Length__c,
                       Length_Unit__c, Answer_Location__c, Status__c,
                           Offering__c, Offering_2__c, Escalate_When__c
                FROM RFx_Question__c
                WHERE Opportunity__c = :opportunityId AND Status__c = 'New' AND Id NOT IN :failed
                ORDER BY Item_Ref__c NULLS LAST, Name LIMIT :ITEMS_PER_JOB];
    }

    @TestVisible
    private RFx_Question__c draft(RFx_Question__c q, String bid) {
        RfxKnowledge.Result knowledge = RfxKnowledge.build(q);
        // Past approved answers (sanitized) as a style guide only; '' when none match or they cannot be read.
        String exemplars = RfxExemplarSelector.forQuestion(q);
        Drafted d = new Drafted(q, ask(q, bid, String.isBlank(reviewerNote) ? '(none)' : reviewerNote, knowledge.text, exemplars));
        if (!d.problems.isEmpty()) {
            String retryNote = 'Your previous draft broke the Answer Rules: ' + String.join(d.problems, ' ') + ' Fix this.'
                + (String.isBlank(reviewerNote) ? '' : ' Reviewer note: ' + reviewerNote);
            d = new Drafted(q, ask(q, bid, retryNote, knowledge.text, exemplars));
        }

        String risks = d.risks;
        if (!d.problems.isEmpty()) {
            risks = rulesNote(d.problems) + (String.isBlank(risks) ? '' : '\n' + risks);
        }
        if (knowledge.searchFailed) {
            risks = SEARCH_FAILED + (String.isBlank(risks) ? '' : '\n' + risks);
        }
        List<String> sources = sourceLabels(knowledge);
        // Final scrub just before DML: an allowed value from the question can carry a price back in.
        return new RFx_Question__c(
            Id = q.Id,
            Draft_Response__c = scrubbed(d.response, 32768),
            Choice__c = RfxCatalogParser.scrub(d.choice),
            Evidence__c = scrubbed(d.evidence, 10000),
            Risks__c = scrubbed(risks, 10000),
            Sources__c = sources.isEmpty() ? null : String.join(sources, '\n').abbreviate(10000),
            Source_Links__c = knowledge.salesKitLinks.isEmpty() ? null : String.join(knowledge.salesKitLinks, '<br>').abbreviate(32768),
            Match_Level__c = matchLevel(knowledge.catalogSources.size(), knowledge.salesKitPassages),
            Status__c = 'Drafted'
        );
    }

    /**
     * One parsed model reply: every text value scrubbed of price wording first, then matched to Allowed Values
     * and checked against the Answer Rules.
     */
    private class Drafted {
        String response;
        String choice;
        String evidence;
        String risks;
        List<String> problems;

        Drafted(RFx_Question__c q, Map<String, Object> out) {
            response = RfxCatalogParser.scrub(text(out.get('response')));
            choice = RfxAnswerRules.canonical(q, RfxCatalogParser.scrub(text(out.get('choice'))));
            evidence = RfxCatalogParser.scrub(text(out.get('evidence')));
            risks = RfxCatalogParser.scrub(text(out.get('risks')));
            if (q.Answer_Type__c == 'Fixed choice' && RfxAnswerRules.canonical(q, response) != null) {
                response = RfxAnswerRules.canonical(q, response);
            }
            problems = RfxAnswerRules.problems(q, response, choice);
        }
    }

    /** The Risks note for broken Answer Rules; a problem that would repeat price text is replaced by PRICE_RULE. */
    private static String rulesNote(List<String> problems) {
        List<String> shown = new List<String>();
        Boolean withheld = false;
        for (String p : problems) {
            if (RfxCatalogParser.wouldScrub(p)) {
                withheld = true;
            } else {
                shown.add(p);
            }
        }
        if (withheld) {
            shown.add(PRICE_RULE);
        }
        return RULES_NOT_MET + String.join(shown, ' ');
    }

    /**
     * Sources__c: the catalog entries and distinct Sales Kit files Apex supplied, in that order. The model's own
     * "sources" are ignored. A label with price text is dropped.
     */
    private static List<String> sourceLabels(RfxKnowledge.Result knowledge) {
        List<String> all = new List<String>(knowledge.catalogSources);
        all.addAll(knowledge.salesKitSources);
        Set<String> seen = new Set<String>();
        List<String> labels = new List<String>();
        for (String label : all) {
            if (String.isNotBlank(label) && !RfxCatalogParser.wouldScrub(label) && seen.add(label.trim())) {
                labels.add(label.trim());
            }
        }
        return labels;
    }

    private Map<String, Object> ask(RFx_Question__c q, String bid, String note, String knowledge, String exemplars) {
        String reply = RfxPrompts.generate(TEMPLATE, new Map<String, String>{
            'Bid_Context' => bid,
            'Question' => JSON.serialize(new Map<String, Object>{
                'itemRef' => q.Item_Ref__c,
                'questionText' => q.Question_Text__c,
                'topic' => q.Topic__c,
                'answerType' => q.Answer_Type__c,
                'allowedValues' => RfxAnswerRules.allowed(q),
                'hasChoiceCell' => RfxAnswerRules.hasChoiceCell(q),
                'maxLength' => q.Max_Length__c,
                'lengthUnit' => q.Length_Unit__c
            }),
            'Knowledge' => knowledge,
            'Revision_Note' => note,
            'Exemplars' => String.isBlank(exemplars) ? NO_EXEMPLARS : exemplars
        });
        return RfxPrompts.jsonObject(reply);
    }

    /**
     * Match Level from what Apex supplied (ADR 0008): Offerings-based when only catalog text was supplied;
     * otherwise by the number of catalog entries plus Sales Kit passages (repeats counted).
     *
     * @param catalogCount catalog entries supplied
     * @param salesKitPassages Sales Kit passages supplied
     * @return the Match_Level__c value
     */
    @TestVisible
    private static String matchLevel(Integer catalogCount, Integer salesKitPassages) {
        Integer catalog = catalogCount ?? 0;
        Integer passages = salesKitPassages ?? 0;
        if (catalog > 0 && passages == 0) return 'Offerings-based';
        Integer count = catalog + passages;
        if (count >= 3) return 'Strong';
        if (count == 2) return 'Partial';
        if (count == 1) return 'Weak';
        return 'No Match';
    }

    private static String scrubbed(String s, Integer max) {
        String clean = RfxCatalogParser.scrub(s);
        return clean == null ? null : clean.abbreviate(max);
    }

    private static String text(Object v) {
        if (v == null) {
            return null;
        }
        String s = String.valueOf(v).trim();
        return String.isBlank(s) || s == 'null' ? null : s;
    }

}
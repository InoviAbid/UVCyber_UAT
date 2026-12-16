/**
 * Retag Offerings: re-runs the offering tagging call for the questions the extraction left on Fallback
 * (Status New, Offering Source Fallback), 40 per job, chaining until none are left. Mirrors step 2 of
 * RfxExtractJob: an explicit [] or at least one valid id is the model's answer (source AI); anything else
 * stays Fallback. Rows a user changed while the model call was in flight are left alone.
 */
public with sharing class RfxRetagJob implements Queueable, Database.AllowsCallouts {
    private final Id opportunityId;
    private final List<Id> pending;
    private final Integer retagged;
    private final Integer totalBatches;

    public RfxRetagJob(Id opportunityId, List<Id> pending, Integer retagged, Integer totalBatches) {
        this.opportunityId = opportunityId;
        this.pending = pending;
        this.retagged = retagged;
        this.totalBatches = totalBatches;
    }

    public void execute(QueueableContext ctx) {
        RfxJobs.attachFinalizer(ctx, opportunityId, 'Retagging offerings');
        List<Id> batch = new List<Id>();
        List<Id> rest = new List<Id>();
        for (Integer i = 0; i < pending.size(); i++) {
            (i < RfxOfferingTagger.BATCH ? batch : rest).add(pending[i]);
        }

        List<RFx_Question__c> rows = [
            SELECT Id, Question_Text__c, Status__c, Topic__c, Offering__c, Offering_2__c, Offering_Source__c, Assigned_SME__c, Escalate_When__c
            FROM RFx_Question__c
            WHERE Id IN :batch AND Status__c = 'New' AND Offering_Source__c = 'Fallback'
            ORDER BY CreatedDate, Id
        ];
        Map<Id, List<Object>> snapshots = new Map<Id, List<Object>>();
        List<String> texts = new List<String>();
        List<Id> order = new List<Id>();
        for (RFx_Question__c q : rows) {
            snapshots.put(q.Id, snapshot(q));
            texts.add(q.Question_Text__c);
            order.add(q.Id);
        }

        RfxOfferingTagger tagger = new RfxOfferingTagger();
        Map<Integer, List<String>> tags = new Map<Integer, List<String>>();
        if (!texts.isEmpty()) {
            try {
                tags = tagger.tag(texts); // callout: must stay before any DML
            } catch (Exception e) {
                tags = new Map<Integer, List<String>>();
            }
        }
        Map<Id, List<String>> rawById = new Map<Id, List<String>>();
        for (Integer i = 0; i < order.size(); i++) {
            if (tags.containsKey(i + 1)) {
                rawById.put(order[i], tags.get(i + 1));
            }
        }

        List<RFx_Question__c> toUpdate = new List<RFx_Question__c>();
        if (!snapshots.isEmpty()) {
            Set<Id> ids = snapshots.keySet();
            List<RFx_Question__c> locked = [
                SELECT Id, Question_Text__c, Status__c, Topic__c, Offering__c, Offering_2__c, Offering_Source__c, Assigned_SME__c, Escalate_When__c
                FROM RFx_Question__c
                WHERE Id IN :ids AND Status__c = 'New' AND Offering_Source__c = 'Fallback'
                FOR UPDATE
            ];
            for (RFx_Question__c q : locked) {
                List<String> raw = rawById.get(q.Id);
                if (raw == null || snapshots.get(q.Id) != snapshot(q)) {
                    continue;
                }
                List<Id> valid = tagger.validIds(raw);
                if (raw.isEmpty() || !valid.isEmpty()) {
                    tagger.apply(q, valid);
                    q.Offering_Source__c = 'AI';
                    toUpdate.add(q);
                }
            }
            if (!toUpdate.isEmpty()) {
                tagger.assignSmes(toUpdate);
                update toUpdate;
            }
        }
        Integer total = retagged + toUpdate.size();

        if (!rest.isEmpty()) {
            Integer batchesDone = totalBatches - (Integer) Math.ceil(rest.size() / (Decimal) RfxOfferingTagger.BATCH);
            RfxJobs.setProgress(opportunityId, RfxJobs.progressText(batchesDone, totalBatches, 'batches'));
            RfxJobs.enqueue(new RfxRetagJob(opportunityId, rest, total, totalBatches), 0);
            return;
        }
        Integer remaining = [SELECT COUNT() FROM RFx_Question__c WHERE Opportunity__c = :opportunityId AND Status__c = 'New' AND Offering_Source__c = 'Fallback'];
        RfxJobs.setStatus(opportunityId, 'Items ready', 'Retagged ' + total + ' question(s); ' + remaining + ' still on fallback.');
    }

    /** Every field the apply step reads or overwrites. */
    private static List<Object> snapshot(RFx_Question__c q) {
        return new List<Object>{ q.Status__c, q.Topic__c, q.Question_Text__c, q.Offering__c, q.Offering_2__c,
            q.Offering_Source__c, q.Assigned_SME__c, q.Escalate_When__c };
    }
}
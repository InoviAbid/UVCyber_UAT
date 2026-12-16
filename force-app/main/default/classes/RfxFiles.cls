/**
 * Entry point for the RFx file actions, called by Opportunity buttons (Flow) and by the RFP agent's
 * actions. Checks preconditions, sets RFx Status and starts the Queueable job, then returns at once.
 *
 * Actions: read (A5), draft and redraft (A6), build (A7), retag (offering tagging again for Fallback questions).
 *
 * Who may run them: the jobs run as the person who starts them, and read and build call SharePoint
 * through the Graph credential. read, draft, build and retag all need the RFx_Run_File_Jobs custom
 * permission (RFx File Runner permission set, which also holds the Graph principal); retag does not
 * call SharePoint but is gated the same way (RUNNER_ACTIONS). redraft only calls
 * the model and needs edit access to the item, so SMEs can use it on their own items.
 */
public with sharing class RfxFiles {
    public class Request {
        @InvocableVariable(required=true label='Opportunity Id')
        public Id opportunityId;

        @InvocableVariable(required=true label='Action' description='read, draft, redraft, build or retag')
        public String action;

        @InvocableVariable(label='RFx Question Id' description='For redraft: the item to draft again')
        public Id questionId;

        @InvocableVariable(label='Reviewer Note' description='For redraft: what to change, for example "shorter, mention StateRAMP"')
        public String note;
    }

    public class Result {
        @InvocableVariable(label='Success')
        public Boolean success;

        @InvocableVariable(label='Message')
        public String message;

        Result(Boolean success, String message) {
            this.success = success;
            this.message = message;
        }
    }

    public class RfxException extends Exception {
    }

    private static final Set<String> BUSY = new Set<String>{ 'Reading', 'Drafting', 'Building' };
    private static final Set<String> RUNNER_ACTIONS = new Set<String>{ 'read', 'draft', 'build', 'retag' };
    public static final String RUNNER_PERMISSION = 'RFx_Run_File_Jobs';

    @InvocableMethod(label='RFx File Action' description='read: turn the agency Excel questionnaire into RFx Questions. draft: draft every New item. redraft: draft one item again with an optional reviewer note. build: write the approved responses into a copy of the Excel file named "<file> - UVC Response.xlsx". retag: re-tag the offerings of Fallback questions; only when RFx Status is "Items ready".' category='RFx')
    public static List<Result> run(List<Request> requests) {
        List<Result> results = new List<Result>();
        for (Request r : requests) {
            try {
                String action = r.action == null ? '' : r.action.trim().toLowerCase();
                if (RUNNER_ACTIONS.contains(action) && !FeatureManagement.checkPermission(RUNNER_PERMISSION)) {
                    results.add(new Result(false, 'Only RFx file runners can ' + action + ' (permission set "RFx File Runner"). Ask the Proposal Manager or an admin.'));
                } else if (action == 'read') {
                    results.add(new Result(true, startRead(r.opportunityId)));
                } else if (action == 'draft') {
                    results.add(new Result(true, startDraft(r.opportunityId)));
                } else if (action == 'redraft') {
                    results.add(new Result(true, startRedraft(r.opportunityId, r.questionId, r.note)));
                } else if (action == 'build') {
                    results.add(new Result(true, startBuild(r.opportunityId)));
                } else if (action == 'retag') {
                    results.add(new Result(true, startRetag(r.opportunityId)));
                } else {
                    results.add(new Result(false, 'Unknown action "' + r.action + '". Use read, draft, redraft, build or retag.'));
                }
            } catch (RfxException e) {
                results.add(new Result(false, e.getMessage()));
            } catch (DmlException e) {
                results.add(new Result(false, 'The Opportunity could not be updated: ' + e.getDmlMessage(0)));
            }
        }
        return results;
    }

    /** Validates the Opportunity, marks it Reading and enqueues RfxReadJob. Returns the message for the user. */
    public static String startRead(Id opportunityId) {
        List<Opportunity> opps = [
            SELECT Id, RFx_File_URL__c, RFx_Status__c, Sector__c
            FROM Opportunity WHERE Id = :opportunityId WITH USER_MODE LIMIT 1
        ];
        if (opps.isEmpty()) {
            throw new RfxException('Opportunity not found, or you do not have access to it.');
        }
        Opportunity o = opps[0];
        if (o.Sector__c != 'SLED') {
            throw new RfxException('The proof of concept handles State and local (SLED) RFPs only.');
        }
        if (String.isBlank(o.RFx_File_URL__c)) {
            throw new RfxException('Paste the SharePoint link to the agency Excel file in "RFx File URL" first.');
        }
        if (BUSY.contains(o.RFx_Status__c)) {
            throw new RfxException('An RFx job is already running (' + o.RFx_Status__c + '). Wait for it to finish.');
        }
        Integer worked = [SELECT COUNT() FROM RFx_Question__c WHERE Opportunity__c = :o.Id AND Status__c != 'New' AND Status__c != 'Skipped'];
        if (worked > 0) {
            throw new RfxException(worked + ' RFx Questions are already drafted or in approval. Reading the file again would replace them, so it is blocked.');
        }
        RfxJobs.setStatus(o.Id, 'Reading', null);
        RfxJobs.enqueue(new RfxReadJob(o.Id, 0), 0);
        return 'Reading the RFP file. The RFx Questions appear on the Opportunity when RFx Status is "Items ready".';
    }

    /** Drafts every New RFx Question on the Opportunity. */
    public static String startDraft(Id opportunityId) {
        Opportunity o = accessibleOpportunity(opportunityId);
        if (BUSY.contains(o.RFx_Status__c)) {
            throw new RfxException('An RFx job is already running (' + o.RFx_Status__c + '). Wait for it to finish.');
        }
        Integer count = [SELECT COUNT() FROM RFx_Question__c WHERE Opportunity__c = :o.Id AND Status__c = 'New'];
        if (count == 0) {
            throw new RfxException('There are no New RFx Questions to draft. Read the RFP first, or use redraft for one item.');
        }
        RfxJobs.setStatus(o.Id, 'Drafting', null);
        RfxJobs.enqueue(new RfxDraftJob(o.Id, null, null), 0);
        return 'Drafting ' + count + ' response(s). Drafts appear on each RFx Question; RFx Status changes to "In approval" when all are done.';
    }

    /** Drafts one RFx Question again, with an optional reviewer note. Locked items (Submitted, Approved) and pricing are refused. */
    public static String startRedraft(Id opportunityId, Id questionId, String note) {
        accessibleOpportunity(opportunityId);
        if (questionId == null) {
            throw new RfxException('Say which RFx Question to redraft.');
        }
        List<RFx_Question__c> qs = [SELECT Id, Item_Ref__c, Status__c, Answer_Type__c FROM RFx_Question__c
                                    WHERE Id = :questionId AND Opportunity__c = :opportunityId WITH USER_MODE];
        if (qs.isEmpty()) {
            throw new RfxException('That RFx Question is not on this Opportunity, or you do not have access to it.');
        }
        RFx_Question__c q = qs[0];
        if (q.Status__c == 'Submitted' || q.Status__c == 'Approved') {
            throw new RfxException('Item ' + q.Item_Ref__c + ' is ' + q.Status__c + ' and locked. Recall or reject it before redrafting.');
        }
        if (q.Answer_Type__c == 'Pricing') {
            throw new RfxException('Item ' + q.Item_Ref__c + ' is a pricing item. UVC leadership answers it.');
        }
        RfxJobs.enqueue(new RfxDraftJob(opportunityId, q.Id, note), 0);
        return 'Redrafting item ' + q.Item_Ref__c + (String.isBlank(note) ? '.' : ' with your note.') + ' The new draft replaces the current one in a few seconds.';
    }

    /** Writes every Approved item into "<file> - UVC Response.xlsx" next to the original. Items not approved stay blank. */
    public static String startBuild(Id opportunityId) {
        List<Opportunity> opps = [SELECT Id, RFx_Status__c, RFx_Drive_Id__c, RFx_Item_Id__c
                                  FROM Opportunity WHERE Id = :opportunityId WITH USER_MODE LIMIT 1];
        if (opps.isEmpty()) {
            throw new RfxException('Opportunity not found, or you do not have access to it.');
        }
        Opportunity o = opps[0];
        if (BUSY.contains(o.RFx_Status__c)) {
            throw new RfxException('An RFx job is already running (' + o.RFx_Status__c + '). Wait for it to finish.');
        }
        if (String.isBlank(o.RFx_Drive_Id__c) || String.isBlank(o.RFx_Item_Id__c)) {
            throw new RfxException('Read the RFP file first, so the app knows which SharePoint file to copy.');
        }
        Integer approved = 0;
        Integer open = 0;
        for (AggregateResult ar : [SELECT Status__c s, COUNT(Id) n FROM RFx_Question__c WHERE Opportunity__c = :o.Id GROUP BY Status__c]) {
            String status = (String) ar.get('s');
            Integer n = (Integer) ar.get('n');
            if (status == 'Approved') {
                approved += n;
            } else if (status != 'Skipped') {
                open += n;
            }
        }
        if (approved == 0) {
            throw new RfxException('No RFx Question is approved yet. Only approved responses go into the file.');
        }
        RfxJobs.setStatus(o.Id, 'Building', null);
        RfxJobs.enqueue(new RfxBuildJob(o.Id), 0);
        return 'Building the response file with ' + approved + ' approved response(s)'
            + (open > 0 ? '; ' + open + ' item(s) not approved yet are left blank' : '')
            + '. The link appears in "RFx Output URL" when RFx Status is "Built".';
    }

    /** Re-runs offering tagging for the New questions that fell back to keywords. Only when RFx Status is "Items ready". */
    public static String startRetag(Id opportunityId) {
        Opportunity o = accessibleOpportunity(opportunityId);
        if (o.RFx_Status__c != 'Items ready') {
            throw new RfxException('Retag offerings only works when RFx Status is "Items ready" (before drafting starts).');
        }
        List<Id> ids = new List<Id>();
        for (RFx_Question__c q : [SELECT Id FROM RFx_Question__c WHERE Opportunity__c = :o.Id AND Status__c = 'New'
                                  AND Offering_Source__c = 'Fallback' WITH USER_MODE ORDER BY CreatedDate, Id]) {
            ids.add(q.Id);
        }
        if (ids.isEmpty()) {
            throw new RfxException('No RFx Question needs retagging.');
        }
        Integer totalBatches = (Integer) Math.ceil(ids.size() / (Decimal) RfxOfferingTagger.BATCH);
        RfxJobs.setStatus(o.Id, 'Reading', null);
        RfxJobs.setProgress(o.Id, RfxJobs.progressText(0, totalBatches, 'batches'));
        RfxJobs.enqueue(new RfxRetagJob(o.Id, ids, 0, totalBatches), 0);
        return 'Retagging ' + ids.size() + ' question(s). RFx Status returns to "Items ready" when finished.';
    }

    private static Opportunity accessibleOpportunity(Id opportunityId) {
        List<Opportunity> opps = [SELECT Id, RFx_Status__c FROM Opportunity WHERE Id = :opportunityId WITH USER_MODE LIMIT 1];
        if (opps.isEmpty()) {
            throw new RfxException('Opportunity not found, or you do not have access to it.');
        }
        return opps[0];
    }
}
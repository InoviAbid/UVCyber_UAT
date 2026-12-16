/**
 * "Submit for Approval" for one RFx Question, with a clear message when it can't be submitted.
 *
 * The standard button only says "No applicable approval process was found" when the approval entry
 * criteria fail. This action checks the same criteria first (RFx_Question_Approval) and says which rule
 * is not met, then submits through the approval process. Used by the RFx_Submit_For_Approval screen flow.
 */
public with sharing class RfxSubmit {
    public static final String PROCESS = 'RFx_Question_Approval';
    private static final Set<String> SUBMITTABLE = new Set<String>{ 'New', 'Drafted', 'Rejected' };

    public class Request {
        @InvocableVariable(required=true label='RFx Question Id')
        public Id questionId;

        @InvocableVariable(label='Comment' description='Optional comment for the Proposal Manager')
        public String comment;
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

    @InvocableMethod(label='Submit RFx Question for Approval' description='Checks the Answer Rules and submits the item to the Proposal Manager, or explains what to fix.' category='RFx')
    public static List<Result> submit(List<Request> requests) {
        List<Result> out = new List<Result>();
        for (Request r : requests) {
            out.add(submitOne(r));
        }
        return out;
    }

    private static Result submitOne(Request r) {
        List<RFx_Question__c> qs = [
            SELECT Id, Item_Ref__c, Status__c, Answer_Type__c, Draft_Response__c, Choice__c, Allowed_Values__c,
                   Max_Length__c, Length_Unit__c, Answer_Location__c
            FROM RFx_Question__c WHERE Id = :r.questionId WITH USER_MODE LIMIT 1
        ];
        if (qs.isEmpty()) {
            return new Result(false, 'RFx Question not found, or you do not have access to it.');
        }
        RFx_Question__c q = qs[0];
        List<String> problems = blockers(q);
        if (!problems.isEmpty()) {
            return new Result(false, 'Item ' + q.Item_Ref__c + ' can\'t be submitted yet: ' + String.join(problems, ' '));
        }
        // The Proposal Manager is found by Apex each time, so a changed or missing approver is caught here.
        Id approver = RfxApprover.find();
        if (approver == null) {
            return new Result(false, 'Item ' + q.Item_Ref__c + ' can\'t be submitted yet: no active user has the RFx Proposal Manager permission set. Ask an admin to assign it.');
        }
        update new RFx_Question__c(Id = q.Id, Approver__c = approver);
        Approval.ProcessSubmitRequest req = new Approval.ProcessSubmitRequest();
        req.setObjectId(q.Id);
        req.setProcessDefinitionNameOrId(PROCESS);
        req.setSkipEntryCriteria(false);
        if (String.isNotBlank(r.comment)) {
            req.setComments(r.comment.abbreviate(4000));
        }
        try {
            Approval.ProcessResult res = Approval.process(req);
            if (res.isSuccess()) {
                return new Result(true, 'Item ' + q.Item_Ref__c + ' was sent to the Proposal Manager for approval. It is locked until they approve or reject it.');
            }
            return new Result(false, 'Item ' + q.Item_Ref__c + ' was not submitted: ' + String.valueOf(res.getErrors()));
        } catch (DmlException e) {
            return new Result(false, 'Item ' + q.Item_Ref__c + ' was not submitted: ' + e.getDmlMessage(0));
        }
    }

    /**
     * The approval entry criteria as readable problems. Keep in step with the entry formula in
     * approvalProcesses/RFx_Question__c.RFx_Question_Approval: Allowed Values are matched exactly (the
     * formula is case-sensitive).
     */
    @TestVisible
    private static List<String> blockers(RFx_Question__c q) {
        List<String> out = new List<String>();
        if (q.Answer_Type__c == 'Pricing') {
            out.add('Pricing items are answered by UVC leadership; set the Status to Skipped instead.');
            return out;
        }
        if (q.Status__c == 'Submitted') {
            out.add('It is already waiting for approval.');
            return out;
        }
        if (q.Status__c == 'Approved') {
            out.add('It is already approved.');
            return out;
        }
        if (!SUBMITTABLE.contains(q.Status__c)) {
            out.add('Only New, Drafted or Rejected items can be submitted (this one is ' + q.Status__c + ').');
            return out;
        }
        if (String.isBlank(q.Draft_Response__c)) {
            out.add('The Draft Response is empty.');
            return out;
        }
        if (q.Max_Length__c != null) {
            Integer len = RfxAnswerRules.lengthOf(q, q.Draft_Response__c.trim());
            if (len > q.Max_Length__c) {
                String unit = q.Length_Unit__c == 'Words' ? 'words' : 'characters';
                out.add('The Draft Response has ' + len + ' ' + unit + '; the limit is ' + q.Max_Length__c.intValue() + ' ' + unit + '.');
            }
        }
        List<String> allowed = RfxAnswerRules.allowed(q);
        if (!allowed.isEmpty()) {
            String values = String.join(allowed, ', ');
            if (q.Answer_Type__c == 'Fixed choice' && !allowed.contains(q.Draft_Response__c.trim())) {
                out.add('The Draft Response must be exactly one of: ' + values + '.');
            }
            if (q.Answer_Type__c != 'Fixed choice' && (q.Choice__c == null || !allowed.contains(q.Choice__c.trim()))) {
                out.add('Set Choice to one of: ' + values + '.');
            }
        }
        return out;
    }
}
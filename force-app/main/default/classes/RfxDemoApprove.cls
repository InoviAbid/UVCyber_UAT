/**
 * DEMO ONLY. Approves every approvable RFx Question on one Opportunity in one click, so a demo does not need each
 * approver to log in. Behind the "Approve All (Demo)" button on the rfxPanel component.
 *
 * It does what the Approval Process would do at the end (copies Draft Response to Approved Response, sets Approved
 * Date; the RfxQuestionTrigger sets Approved By to the running user) and sets Demo_Approve__c to true for that one
 * update, which the Approve_Through_Approval_Process rule lets through. The flag is set back to false straight after.
 * All other rules still apply (length, allowed values, pricing), so an answer that breaks one is left as it was and
 * counted as not approved. Pricing questions are never touched.
 *
 * To remove the demo: delete this class, its test, the panel button and Demo_Approve__c, and restore the
 * Approve_Through_Approval_Process rule formula (drop the "&& NOT(Demo_Approve__c)" part).
 */
public with sharing class RfxDemoApprove {
    public class Result {
        @AuraEnabled public Boolean success;
        @AuraEnabled public Integer approved = 0;
        @AuraEnabled public Integer notApproved = 0;
        @AuraEnabled public String message;
    }

    /**
     * @param opportunityId the Opportunity whose questions to approve
     * @return how many were approved and how many could not be, with a message for the user
     */
    public static Result approveAll(Id opportunityId) {
        Result res = new Result();
        List<RFx_Question__c> toApprove = new List<RFx_Question__c>();
        for (RFx_Question__c q : [SELECT Id, Draft_Response__c FROM RFx_Question__c
                                  WHERE Opportunity__c = :opportunityId AND Status__c IN ('New', 'Drafted', 'Rejected')
                                    AND Answer_Type__c != 'Pricing'
                                  WITH USER_MODE]) {
            if (String.isNotBlank(q.Draft_Response__c)) {
                toApprove.add(new RFx_Question__c(
                    Id = q.Id,
                    Approved_Response__c = q.Draft_Response__c,
                    Status__c = 'Approved',
                    Approved_Date__c = Datetime.now(),
                    Demo_Approve__c = true
                ));
            }
        }
        List<RFx_Question__c> reset = new List<RFx_Question__c>();
        String firstError;
        if (!toApprove.isEmpty()) {
            List<Database.SaveResult> saved = Database.update(toApprove, false, AccessLevel.SYSTEM_MODE);
            for (Integer i = 0; i < saved.size(); i++) {
                if (saved[i].isSuccess()) {
                    res.approved++;
                    reset.add(new RFx_Question__c(Id = toApprove[i].Id, Demo_Approve__c = false));
                } else {
                    res.notApproved++;
                    if (firstError == null) {
                        firstError = saved[i].getErrors()[0].getMessage();
                    }
                }
            }
        }
        if (!reset.isEmpty()) {
            Database.update(reset, true, AccessLevel.SYSTEM_MODE);
        }
        res.success = res.notApproved == 0;
        if (res.approved == 0 && res.notApproved == 0) {
            res.message = 'Nothing to approve: there are no drafted questions on this Opportunity.';
        } else {
            res.message = res.approved + ' approved'
                + (res.notApproved > 0 ? '; ' + res.notApproved + ' could not be approved (' + firstError + ')' : '.');
        }
        return res;
    }
}
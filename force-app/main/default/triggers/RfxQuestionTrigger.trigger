trigger RfxQuestionTrigger on RFx_Question__c (before insert, before update) {
    RfxApprover.beforeSave(Trigger.new, Trigger.oldMap);
}
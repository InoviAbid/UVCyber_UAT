trigger OpportunityTrigger on Opportunity (
    after insert, 
    after update, 
    after delete, 
    after undelete
) {

    Set<Id> accountIds = new Set<Id>();

    // INSERT & UNDELETE → always include
    if (Trigger.isInsert || Trigger.isUndelete) {
        for (Opportunity o : Trigger.new) {
            if (o.AccountId != null) {
                accountIds.add(o.AccountId);
            }
        }
    }

    // UPDATE → only when relevant fields change
    if (Trigger.isUpdate) {
        for (Opportunity o : Trigger.new) {
            Opportunity oldOpp = Trigger.oldMap.get(o.Id);

            if (o.AccountId != null &&
                (
                    o.StageName != oldOpp.StageName ||
                    o.CloseDate != oldOpp.CloseDate ||
                    o.Start_Date__c != oldOpp.Start_Date__c ||
                    o.AccountId != oldOpp.AccountId
                )
            ) {
                accountIds.add(o.AccountId);

                // Handle Account change (old Account should also be recalculated)
                if (oldOpp.AccountId != null) {
                    accountIds.add(oldOpp.AccountId);
                }
            }
        }
    }

    // DELETE → include old account
    if (Trigger.isDelete) {
        for (Opportunity o : Trigger.old) {
            if (o.AccountId != null) {
                accountIds.add(o.AccountId);
            }
        }
    }

    // Call service only when needed
    if (!accountIds.isEmpty()) {
        AccountTypeService.updateAccountType(accountIds);
    }
}
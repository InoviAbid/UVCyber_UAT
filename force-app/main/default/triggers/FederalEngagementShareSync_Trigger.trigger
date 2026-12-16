/**
 * Shares Federal engagements to the Federal / Federal - Edit groups.
 * Is_Federal_Engagement__c is a FORMULA (Proposal Business Unit = "Federal"), so there is no
 * reliable old/new value - we reconcile against the current value: any engagement that is
 * currently Federal gets shared (idempotent; existing shares are skipped).
 * NOTE: because the formula is driven by the Proposal's Business Unit, a change made on the
 * Proposal does NOT fire this trigger - use the backfill / scheduled reconcile for that path.
 */
trigger FederalEngagementShareSync_Trigger on KimbleOne__DeliveryGroup__c (after insert, after update) {
    Set<Id> nowFederal = new Set<Id>();
    for (KimbleOne__DeliveryGroup__c dg : Trigger.new) {
        if (dg.Is_Federal_Engagement__c == true) nowFederal.add(dg.Id);
    }
    if (!nowFederal.isEmpty()) {
        FederalEngagementShareSync.syncShares(nowFederal, new Set<Id>());
    }
}
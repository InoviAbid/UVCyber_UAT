/**
 * Stamps Is_Federal_Flag__c (real checkbox, usable by criteria sharing rules) from the
 * engagement proposal's Business Unit - a materialized mirror of the Is_Federal_Engagement__c
 * formula, which criteria sharing rules cannot reference. Before-trigger so no extra DML.
 * A Business-Unit change made on the PROPOSAL does not fire this trigger; that drift is
 * repaired by FederalEngagementShareSync.backfill() (scheduled reconcile).
 */
trigger FederalFlagSync_Trigger on KimbleOne__DeliveryGroup__c (before insert, before update) {
    Set<Id> propIds = new Set<Id>();
    for (KimbleOne__DeliveryGroup__c dg : Trigger.new) {
        if (dg.KimbleOne__Proposal__c != null) propIds.add(dg.KimbleOne__Proposal__c);
    }
    Set<Id> federalProps = new Set<Id>();
    if (!propIds.isEmpty()) {
        for (KimbleOne__Proposal__c p : [SELECT Id FROM KimbleOne__Proposal__c
                                         WHERE Id IN :propIds AND KimbleOne__BusinessUnit__r.Name = 'Federal']) {
            federalProps.add(p.Id);
        }
    }
    for (KimbleOne__DeliveryGroup__c dg : Trigger.new) {
        dg.Is_Federal_Flag__c = dg.KimbleOne__Proposal__c != null && federalProps.contains(dg.KimbleOne__Proposal__c);
    }
}
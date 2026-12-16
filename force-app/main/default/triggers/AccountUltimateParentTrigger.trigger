trigger AccountUltimateParentTrigger on Account (after insert, after update) {

    Set<Id> accountIds = new Set<Id>();

    for (Account acc : Trigger.new) {

        // Run on insert OR parent change
        if (Trigger.isInsert || acc.ParentId != Trigger.oldMap.get(acc.Id).ParentId) {
            accountIds.add(acc.Id);
        }
    }

    if (!accountIds.isEmpty()) {
        UltimateParentService.updateUltimateParent(accountIds);
    }
}
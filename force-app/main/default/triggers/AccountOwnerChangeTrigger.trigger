trigger AccountOwnerChangeTrigger on Account (before update, after update) {
    if (Trigger.isBefore && Trigger.isUpdate) {
        AccountOwnerTransferHandler.cacheOriginalTeams(Trigger.newMap, Trigger.oldMap);
    }
    
    if (Trigger.isAfter && Trigger.isUpdate) {
        AccountOwnerTransferHandler.restoreTeams();
    }
}
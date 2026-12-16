/**
 * Syncs the "Federal" (view), "Federal - Edit" and "Commercial Users" groups when User records change.
 *   Federal_Access__c      -> Federal group; when FALSE (and active) -> Commercial Users group
 *   Federal_Edit_Access__c -> Federal - Edit group
 * Add on insert-with-true or false->true; remove on true->false. Commercial membership is the
 * inverse of Federal_Access__c, so the same flip drives both directions; (re)activation of a
 * non-federal user also adds them to Commercial Users, deactivation removes them.
 */
trigger UserFederalAccessSync on User (after insert, after update) {
    Set<Id> addView = new Set<Id>();
    Set<Id> removeView = new Set<Id>();
    Set<Id> addEdit = new Set<Id>();
    Set<Id> removeEdit = new Set<Id>();
    Set<Id> addCommercial = new Set<Id>();
    Set<Id> removeCommercial = new Set<Id>();

    for (User u : Trigger.new) {
        // System users (Platform Integration, Automated Process, guests) can't be group members.
        if (u.UserType != 'Standard') continue;
        User oldU = Trigger.isUpdate ? Trigger.oldMap.get(u.Id) : null;

        Boolean newView = u.Federal_Access__c == true;
        Boolean oldView = oldU != null && oldU.Federal_Access__c == true;
        Boolean newEdit = u.Federal_Edit_Access__c == true;
        Boolean oldEdit = oldU != null && oldU.Federal_Edit_Access__c == true;

        if (Trigger.isInsert) {
            if (newView) addView.add(u.Id);
            if (newEdit) addEdit.add(u.Id);
            if (!newView && u.IsActive) addCommercial.add(u.Id);
        } else {
            if (newView && !oldView) { addView.add(u.Id); removeCommercial.add(u.Id); }
            else if (!newView && oldView) { removeView.add(u.Id); if (u.IsActive) addCommercial.add(u.Id); }
            if (newEdit && !oldEdit) addEdit.add(u.Id);
            else if (!newEdit && oldEdit) removeEdit.add(u.Id);

            if (u.IsActive && !oldU.IsActive && !newView) addCommercial.add(u.Id);
            else if (!u.IsActive && oldU.IsActive) removeCommercial.add(u.Id);
        }
    }

    if (!addView.isEmpty() || !removeView.isEmpty() || !addEdit.isEmpty() || !removeEdit.isEmpty()
            || !addCommercial.isEmpty() || !removeCommercial.isEmpty()) {
        FederalAccessGroupSync.syncMembership(addView, removeView, addEdit, removeEdit, addCommercial, removeCommercial);
    }
}
/**
 * Keeps three public groups in sync with User checkboxes:
 *   Federal_Access__c       = true  -> member of "Federal"          (view-only access to Federal engagements)
 *   Federal_Edit_Access__c  = true  -> member of "Federal - Edit"   (view+edit access to Federal engagements)
 *   Federal_Access__c       = false -> member of "Commercial Users" (criteria sharing rule grants Read on all
 *                                      commercial engagements - the UVC decision that every commercial user
 *                                      sees every commercial engagement)
 * The engagement-side sharing (FederalEngagementShareSync) shares each Federal engagement to the Federal groups
 * (Read to Federal, Edit to Federal - Edit); commercial visibility comes from the criteria sharing rules on
 * Is_Federal_Flag__c. Runs @future to avoid MIXED_DML between User and GroupMember.
 */
public without sharing class FederalAccessGroupSync {

    private static final String VIEW_GROUP = 'Federal';
    private static final String EDIT_GROUP = 'Federal_Edit';
    private static final String COMMERCIAL_GROUP = 'Commercial_Users';
    private static final String EDIT_PERMSET = 'Federal_Edit_Engagement';

    @future
    public static void syncMembership(Set<Id> addView, Set<Id> removeView, Set<Id> addEdit, Set<Id> removeEdit,
                                      Set<Id> addCommercial, Set<Id> removeCommercial) {
        syncGroup(VIEW_GROUP, addView, removeView);
        syncGroup(EDIT_GROUP, addEdit, removeEdit);
        syncGroup(COMMERCIAL_GROUP, addCommercial, removeCommercial);
        syncEditPermSet(addEdit, removeEdit);   // edit tier also needs object-level Edit CRUD
    }

    private static void syncEditPermSet(Set<Id> addUserIds, Set<Id> removeUserIds) {
        List<PermissionSet> ps = [SELECT Id FROM PermissionSet WHERE Name = :EDIT_PERMSET LIMIT 1];
        if (ps.isEmpty()) return;
        Id psId = ps[0].Id;
        if (removeUserIds != null && !removeUserIds.isEmpty()) {
            delete [SELECT Id FROM PermissionSetAssignment WHERE PermissionSetId = :psId AND AssigneeId IN :removeUserIds];
        }
        if (addUserIds != null && !addUserIds.isEmpty()) {
            Set<Id> existing = new Set<Id>();
            for (PermissionSetAssignment psa : [SELECT AssigneeId FROM PermissionSetAssignment WHERE PermissionSetId = :psId AND AssigneeId IN :addUserIds]) existing.add(psa.AssigneeId);
            List<PermissionSetAssignment> toAdd = new List<PermissionSetAssignment>();
            for (Id uid : addUserIds) if (!existing.contains(uid)) toAdd.add(new PermissionSetAssignment(PermissionSetId = psId, AssigneeId = uid));
            if (!toAdd.isEmpty()) insert toAdd;
        }
    }

    private static void syncGroup(String devName, Set<Id> addUserIds, Set<Id> removeUserIds) {
        List<Group> grps = [SELECT Id FROM Group WHERE DeveloperName = :devName AND Type = 'Regular' LIMIT 1];
        if (grps.isEmpty()) return;
        Id grpId = grps[0].Id;

        if (removeUserIds != null && !removeUserIds.isEmpty()) {
            delete [SELECT Id FROM GroupMember WHERE GroupId = :grpId AND UserOrGroupId IN :removeUserIds];
        }
        if (addUserIds != null && !addUserIds.isEmpty()) {
            Set<Id> existing = new Set<Id>();
            for (GroupMember gm : [SELECT UserOrGroupId FROM GroupMember WHERE GroupId = :grpId AND UserOrGroupId IN :addUserIds]) {
                existing.add(gm.UserOrGroupId);
            }
            List<GroupMember> toAdd = new List<GroupMember>();
            for (Id uid : addUserIds) if (!existing.contains(uid)) toAdd.add(new GroupMember(GroupId = grpId, UserOrGroupId = uid));
            if (!toAdd.isEmpty()) insert toAdd;
        }
    }

    /** Backfill/reconcile: make all three groups + the edit permission set match active users' checkboxes. */
    public static void backfill(Boolean removeStale) {
        backfillGroup(VIEW_GROUP, 'Federal_Access__c', true, removeStale);
        backfillGroup(EDIT_GROUP, 'Federal_Edit_Access__c', true, removeStale);
        backfillGroup(COMMERCIAL_GROUP, 'Federal_Access__c', false, removeStale);   // commercial = NOT federal
        backfillEditPermSet(removeStale);
    }

    private static void backfillEditPermSet(Boolean removeStale) {
        List<PermissionSet> ps = [SELECT Id FROM PermissionSet WHERE Name = :EDIT_PERMSET LIMIT 1];
        if (ps.isEmpty()) return;
        Id psId = ps[0].Id;

        Set<Id> flagged = new Set<Id>();
        for (User u : [SELECT Id FROM User WHERE Federal_Edit_Access__c = true AND IsActive = true]) flagged.add(u.Id);

        Set<Id> current = new Set<Id>();
        for (PermissionSetAssignment psa : [SELECT AssigneeId FROM PermissionSetAssignment WHERE PermissionSetId = :psId]) current.add(psa.AssigneeId);

        List<PermissionSetAssignment> toAdd = new List<PermissionSetAssignment>();
        for (Id uid : flagged) if (!current.contains(uid)) toAdd.add(new PermissionSetAssignment(PermissionSetId = psId, AssigneeId = uid));
        if (!toAdd.isEmpty()) insert toAdd;

        if (removeStale) {
            Set<Id> stale = new Set<Id>();
            for (Id uid : current) if (!flagged.contains(uid)) stale.add(uid);
            if (!stale.isEmpty()) delete [SELECT Id FROM PermissionSetAssignment WHERE PermissionSetId = :psId AND AssigneeId IN :stale];
        }
    }

    private static void backfillGroup(String devName, String fieldApi, Boolean memberWhenTrue, Boolean removeStale) {
        List<Group> grps = [SELECT Id FROM Group WHERE DeveloperName = :devName AND Type = 'Regular' LIMIT 1];
        if (grps.isEmpty()) return;
        Id grpId = grps[0].Id;

        Set<Id> flagged = new Set<Id>();
        String want = memberWhenTrue ? 'true' : 'false';
        // Standard users only: system users (Platform Integration, Automated Process, guests)
        // cannot be public-group members - GroupMember insert throws FIELD_INTEGRITY_EXCEPTION.
        for (User u : Database.query('SELECT Id FROM User WHERE ' + fieldApi + ' = ' + want +
                ' AND IsActive = true AND UserType = \'Standard\'')) flagged.add(u.Id);

        Set<Id> currentMembers = new Set<Id>();
        for (GroupMember gm : [SELECT UserOrGroupId FROM GroupMember WHERE GroupId = :grpId]) currentMembers.add(gm.UserOrGroupId);

        List<GroupMember> toAdd = new List<GroupMember>();
        for (Id uid : flagged) if (!currentMembers.contains(uid)) toAdd.add(new GroupMember(GroupId = grpId, UserOrGroupId = uid));
        if (!toAdd.isEmpty()) insert toAdd;

        if (removeStale) {
            Set<Id> staleUsers = new Set<Id>();
            for (Id mid : currentMembers) if (String.valueOf(mid).startsWith('005') && !flagged.contains(mid)) staleUsers.add(mid);
            if (!staleUsers.isEmpty()) delete [SELECT Id FROM GroupMember WHERE GroupId = :grpId AND UserOrGroupId IN :staleUsers];
        }
    }
}
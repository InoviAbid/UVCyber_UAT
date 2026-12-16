/**
 * Finds the Proposal Manager for RFx Questions with Apex, so no user is hardcoded in the approval process.
 *
 * The approver is the active user who holds the RFx_Proposal_Manager custom permission (through the "RFx
 * Proposal Manager" permission set). With several, the first by name is used, so the choice is the same every
 * time. The approval process reads Approver__c as a related user field.
 *
 * Approved By is the user who actually approved: when Status becomes Approved, Approved_By__c is set to the
 * running user (the approver acting in the approval, or whoever used the override permission).
 *
 * Runs without sharing: permission assignments are setup data the submitting user may not be able to read.
 */
public without sharing class RfxApprover {
    public static final String PERMISSION = 'RFx_Proposal_Manager';

    /** Test hook: the approver to return instead of searching. */
    @TestVisible
    private static Id approverOverride;

    /**
     * The Proposal Manager to route approvals to, or null when no active user holds the permission.
     *
     * @return the User Id, or null
     */
    public static Id find() {
        if (approverOverride != null) {
            return approverOverride;
        }
        List<CustomPermission> perms = [SELECT Id FROM CustomPermission WHERE DeveloperName = :PERMISSION LIMIT 1];
        if (perms.isEmpty()) {
            return null;
        }
        List<PermissionSetAssignment> assigned = [
            SELECT AssigneeId FROM PermissionSetAssignment
            WHERE Assignee.IsActive = true
              AND PermissionSetId IN (SELECT ParentId FROM SetupEntityAccess WHERE SetupEntityId = :perms[0].Id)
            ORDER BY Assignee.Name, AssigneeId
            LIMIT 1
        ];
        return assigned.isEmpty() ? null : assigned[0].AssigneeId;
    }

    /**
     * Trigger logic for RFx Question (before insert and before update): fills a blank Approver, and records who
     * approved when Status becomes Approved.
     *
     * @param records the new versions
     * @param oldMap the old versions by Id; null on insert
     */
    public static void beforeSave(List<RFx_Question__c> records, Map<Id, RFx_Question__c> oldMap) {
        Id approver;
        Boolean searched = false;
        for (RFx_Question__c q : records) {
            if (q.Approver__c == null && q.Answer_Type__c != 'Pricing') {
                if (!searched) {
                    approver = find();
                    searched = true;
                }
                q.Approver__c = approver;
            }
            RFx_Question__c old = oldMap == null ? null : oldMap.get(q.Id);
            if (q.Status__c == 'Approved' && (old == null || old.Status__c != 'Approved')) {
                q.Approved_By__c = UserInfo.getUserId();
            }
        }
    }
}
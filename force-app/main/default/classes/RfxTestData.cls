@IsTest
public class RfxTestData {
    /** Makes the running user the Proposal Manager, so submitted RFx Questions have an approver. */
    public static void grantProposalManager() {
        Id ps = [SELECT Id FROM PermissionSet WHERE Name = 'RFx_Proposal_Manager'].Id;
        Id me = UserInfo.getUserId();
        if ([SELECT COUNT() FROM PermissionSetAssignment WHERE AssigneeId = :me AND PermissionSetId = :ps] == 0) {
            System.runAs(new User(Id = me)) {
                insert new PermissionSetAssignment(AssigneeId = me, PermissionSetId = ps);
            }
        }
    }

    /** Gives the running user the RFx File Runner permission set (run as self to avoid mixed DML). */
    public static void grantRunner() {
        Id ps = [SELECT Id FROM PermissionSet WHERE Name = 'RFx_File_Runner'].Id;
        Id me = UserInfo.getUserId();
        if ([SELECT COUNT() FROM PermissionSetAssignment WHERE AssigneeId = :me AND PermissionSetId = :ps] == 0) {
            System.runAs(new User(Id = me)) {
                insert new PermissionSetAssignment(AssigneeId = me, PermissionSetId = ps);
            }
        }
    }
}
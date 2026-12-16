@isTest(SeeAllData=true)
private class FederalAccessGroupSyncTest {

    private static User makeUser(Boolean viewAccess, Boolean editAccess) {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        String uniq = 'fedtest' + Datetime.now().getTime() + Math.round(Math.random() * 100000);
        return new User(
            FirstName = 'Fed', LastName = 'Test', Alias = 'ftst',
            Email = 'fedtest@example.com', Username = uniq + '@uvc-fedtest.example.com',
            TimeZoneSidKey = 'America/New_York', LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US',
            ProfileId = p.Id, IsActive = true,
            Federal_Access__c = viewAccess, Federal_Edit_Access__c = editAccess
        );
    }

    @isTest static void testAddViewOnInsert() {
        Group g = [SELECT Id FROM Group WHERE DeveloperName = 'Federal' AND Type = 'Regular' LIMIT 1];
        User u = makeUser(true, false);
        Test.startTest(); insert u; Test.stopTest();
        System.assertEquals(1, [SELECT COUNT() FROM GroupMember WHERE GroupId = :g.Id AND UserOrGroupId = :u.Id],
            'Federal_Access=true should add to Federal group');
    }

    @isTest static void testAddEditOnInsert() {
        Group g = [SELECT Id FROM Group WHERE DeveloperName = 'Federal_Edit' AND Type = 'Regular' LIMIT 1];
        User u = makeUser(false, true);
        Test.startTest(); insert u; Test.stopTest();
        System.assertEquals(1, [SELECT COUNT() FROM GroupMember WHERE GroupId = :g.Id AND UserOrGroupId = :u.Id],
            'Federal_Edit_Access=true should add to Federal - Edit group');
        System.assertEquals(1, [SELECT COUNT() FROM PermissionSetAssignment WHERE AssigneeId = :u.Id AND PermissionSet.Name = 'Federal_Edit_Engagement'],
            'Federal_Edit_Access=true should also assign the object-Edit permission set');
    }

    @isTest static void testRemoveBranches() {
        Group gv = [SELECT Id FROM Group WHERE DeveloperName = 'Federal' AND Type = 'Regular' LIMIT 1];
        Group ge = [SELECT Id FROM Group WHERE DeveloperName = 'Federal_Edit' AND Type = 'Regular' LIMIT 1];
        PermissionSet eps = [SELECT Id FROM PermissionSet WHERE Name = 'Federal_Edit_Engagement' LIMIT 1];
        User u = makeUser(false, false);
        insert u;
        insert new GroupMember(GroupId = gv.Id, UserOrGroupId = u.Id);
        insert new GroupMember(GroupId = ge.Id, UserOrGroupId = u.Id);
        insert new PermissionSetAssignment(PermissionSetId = eps.Id, AssigneeId = u.Id);
        Test.startTest();
        FederalAccessGroupSync.syncMembership(new Set<Id>(), new Set<Id>{ u.Id }, new Set<Id>(), new Set<Id>{ u.Id },
                                              new Set<Id>(), new Set<Id>{ u.Id });
        Test.stopTest();
        System.assertEquals(0, [SELECT COUNT() FROM GroupMember WHERE GroupId IN (:gv.Id, :ge.Id) AND UserOrGroupId = :u.Id],
            'User should be removed from both groups');
        System.assertEquals(0, [SELECT COUNT() FROM PermissionSetAssignment WHERE AssigneeId = :u.Id AND PermissionSet.Name = 'Federal_Edit_Engagement'],
            'Edit permission set should be removed');
    }

    @isTest static void testCommercialOnInsert() {
        Group g = [SELECT Id FROM Group WHERE DeveloperName = 'Commercial_Users' AND Type = 'Regular' LIMIT 1];
        User u = makeUser(false, false);
        Test.startTest(); insert u; Test.stopTest();
        System.assertEquals(1, [SELECT COUNT() FROM GroupMember WHERE GroupId = :g.Id AND UserOrGroupId = :u.Id],
            'Active non-federal user should be added to Commercial Users group');
    }

    @isTest static void testFederalFlipMovesGroups() {
        Group gc = [SELECT Id FROM Group WHERE DeveloperName = 'Commercial_Users' AND Type = 'Regular' LIMIT 1];
        Group gv = [SELECT Id FROM Group WHERE DeveloperName = 'Federal' AND Type = 'Regular' LIMIT 1];
        User u = makeUser(false, false);
        insert u;
        Test.startTest();
        u.Federal_Access__c = true;
        update u;   // commercial -> federal: should leave Commercial Users, join Federal
        Test.stopTest();
        System.assertEquals(0, [SELECT COUNT() FROM GroupMember WHERE GroupId = :gc.Id AND UserOrGroupId = :u.Id],
            'Checking Federal_Access should remove the user from Commercial Users');
        System.assertEquals(1, [SELECT COUNT() FROM GroupMember WHERE GroupId = :gv.Id AND UserOrGroupId = :u.Id],
            'Checking Federal_Access should add the user to Federal');
    }

    @isTest static void testBackfill() {
        Test.startTest(); FederalAccessGroupSync.backfill(false); Test.stopTest();
    }
}
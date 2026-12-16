@IsTest
private class RfxApproverTest {
    private static User newUser(String alias, Boolean active) {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'System Administrator' LIMIT 1];
        return new User(Alias = alias, Email = alias + '@example.invalid', Username = alias + '.rfx@example.invalid.test',
            LastName = 'Approver ' + alias, ProfileId = p.Id, TimeZoneSidKey = 'America/New_York', LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US', IsActive = active);
    }

    private static void assign(User u) {
        Id ps = [SELECT Id FROM PermissionSet WHERE Name = 'RFx_Proposal_Manager'].Id;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps);
        }
    }

    @IsTest
    static void findReturnsNull_WhenNobodyHoldsThePermission() {
        Assert.isNull(RfxApprover.find());
    }

    @IsTest
    static void findReturnsTheActiveUserWithThePermission() {
        User pm = newUser('rfxpm1', true);
        insert pm;
        assign(pm);
        Assert.areEqual(pm.Id, RfxApprover.find());
    }

    @IsTest
    static void findPicksTheFirstByName_WhenSeveralHoldIt() {
        User b = newUser('rfxpmb', true);
        b.LastName = 'Bravo';
        User a = newUser('rfxpma', true);
        a.LastName = 'Alpha';
        insert new List<User>{ b, a };
        assign(b);
        assign(a);
        Assert.areEqual(a.Id, RfxApprover.find());
    }

    @IsTest
    static void beforeSaveFillsApprover_ButNotForPricing() {
        RfxApprover.approverOverride = UserInfo.getUserId();
        RFx_Question__c free = new RFx_Question__c(Answer_Type__c = 'Free text');
        RFx_Question__c price = new RFx_Question__c(Answer_Type__c = 'Pricing');
        RFx_Question__c kept = new RFx_Question__c(Answer_Type__c = 'Free text', Approver__c = '005000000000000AAA');
        RfxApprover.beforeSave(new List<RFx_Question__c>{ free, price, kept }, null);
        Assert.areEqual(UserInfo.getUserId(), free.Approver__c);
        Assert.isNull(price.Approver__c, 'Pricing items are never approved');
        Assert.areEqual('005000000000000AAA', kept.Approver__c, 'An existing approver is kept');
    }

    @IsTest
    static void beforeSaveRecordsTheApprovingUser_WhenStatusBecomesApproved() {
        RFx_Question__c oldQ = new RFx_Question__c(Id = RfxApproverTest.fakeId(), Status__c = 'Submitted');
        RFx_Question__c newQ = new RFx_Question__c(Id = oldQ.Id, Status__c = 'Approved', Approver__c = UserInfo.getUserId());
        RfxApprover.beforeSave(new List<RFx_Question__c>{ newQ }, new Map<Id, RFx_Question__c>{ oldQ.Id => oldQ });
        Assert.areEqual(UserInfo.getUserId(), newQ.Approved_By__c);

        RFx_Question__c still = new RFx_Question__c(Id = oldQ.Id, Status__c = 'Approved', Approver__c = UserInfo.getUserId());
        RFx_Question__c wasApproved = new RFx_Question__c(Id = oldQ.Id, Status__c = 'Approved');
        RfxApprover.beforeSave(new List<RFx_Question__c>{ still }, new Map<Id, RFx_Question__c>{ oldQ.Id => wasApproved });
        Assert.isNull(still.Approved_By__c, 'Only the change to Approved records the approver');
    }

    private static Id fakeId() {
        return Id.valueOf(RFx_Question__c.SObjectType.getDescribe().getKeyPrefix() + '000000000001');
    }

    @IsTest
    static void submitIsRefused_WhenThereIsNoProposalManager() {
        Account a = new Account(Name = 'RFx approver test');
        insert a;
        Opportunity o = new Opportunity(Name = 'RFP approver', AccountId = a.Id, StageName = 'Lead/Qualification',
            CloseDate = Date.today().addDays(30), Sector__c = 'SLED');
        insert o;
        RFx_Question__c q = new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = '1.1', Question_Text__c = 'Q', Answer_Type__c = 'Free text',
            Status__c = 'Drafted', Draft_Response__c = 'An answer.', Answer_Location__c = '{"sheet":"S","answer":"D1"}');
        insert q;
        RfxSubmit.Request r = new RfxSubmit.Request();
        r.questionId = q.Id;
        RfxSubmit.Result res = RfxSubmit.submit(new List<RfxSubmit.Request>{ r })[0];
        Assert.isFalse(res.success);
        Assert.isTrue(res.message.contains('Proposal Manager permission set'), res.message);
        Assert.areEqual('Drafted', [SELECT Status__c FROM RFx_Question__c WHERE Id = :q.Id].Status__c);
    }
}
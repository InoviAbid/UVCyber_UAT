@IsTest
private class RfxDemoApproveTest {
    @TestSetup
    static void setup() {
        RfxTestData.grantProposalManager();
        Account a = new Account(Name = 'RFx demo approve test');
        insert a;
        Opportunity o = new Opportunity(Name = 'Demo approve opp', AccountId = a.Id, StageName = 'Lead/Qualification',
            CloseDate = Date.today().addDays(30), Sector__c = 'SLED');
        insert o;
        String loc = '{"sheet":"Vendor Response","answer":"D6"}';
        insert new List<RFx_Question__c>{
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = 'ok1', Question_Text__c = 'Q', Answer_Type__c = 'Free text',
                Status__c = 'Drafted', Draft_Response__c = 'A fine answer.', Answer_Location__c = loc),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = 'ok2', Question_Text__c = 'Q', Answer_Type__c = 'Free text',
                Status__c = 'Rejected', Draft_Response__c = 'Another answer.', Answer_Location__c = loc),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = 'long', Question_Text__c = 'Q', Answer_Type__c = 'Free text',
                Status__c = 'Drafted', Draft_Response__c = 'one two three four', Max_Length__c = 3, Length_Unit__c = 'Words', Answer_Location__c = loc),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = 'empty', Question_Text__c = 'Q', Answer_Type__c = 'Free text',
                Status__c = 'New', Answer_Location__c = loc),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = 'price', Question_Text__c = 'Q', Answer_Type__c = 'Pricing',
                Status__c = 'Skipped', Answer_Location__c = loc)
        };
    }

    private static String status(String ref) {
        return [SELECT Status__c FROM RFx_Question__c WHERE Item_Ref__c = :ref].Status__c;
    }

    @IsTest
    static void normalUpdateStillBlocked() {
        RFx_Question__c q = [SELECT Id FROM RFx_Question__c WHERE Item_Ref__c = 'ok1' WITH SYSTEM_MODE];
        q.Status__c = 'Approved';
        q.Approved_Response__c = 'x';
        Database.SaveResult r = Database.update(q, false);
        Assert.isFalse(r.isSuccess(), 'direct approval must still be blocked');
        Assert.isTrue(r.getErrors()[0].getMessage().contains('Use Submit for Approval'), r.getErrors()[0].getMessage());
    }

    @IsTest
    static void approvesDraftedAndRejectedOnly() {
        Id oppId = [SELECT Id FROM Opportunity LIMIT 1].Id;
        RfxDemoApprove.Result res = RfxDemoApprove.approveAll(oppId);
        Assert.areEqual(2, res.approved, res.message);
        Assert.areEqual(1, res.notApproved, 'the over-length answer still breaks its rule');
        Assert.isFalse(res.success);
        Assert.areEqual('Approved', status('ok1'));
        Assert.areEqual('Approved', status('ok2'));
        Assert.areEqual('Drafted', status('long'));
        Assert.areEqual('New', status('empty'));
        Assert.areEqual('Skipped', status('price'));
        RFx_Question__c q = [SELECT Approved_Response__c, Approved_By__c, Approved_Date__c, Demo_Approve__c
                             FROM RFx_Question__c WHERE Item_Ref__c = 'ok1' WITH SYSTEM_MODE];
        Assert.areEqual('A fine answer.', q.Approved_Response__c);
        Assert.areEqual(UserInfo.getUserId(), q.Approved_By__c);
        Assert.isNotNull(q.Approved_Date__c);
        Assert.isFalse(q.Demo_Approve__c, 'flag is reset after the update');
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Question__c WHERE Demo_Approve__c = true WITH SYSTEM_MODE]);
    }

    @IsTest
    static void secondRunOnlyRetriesTheBlockedOne() {
        Opportunity o = [SELECT Id FROM Opportunity LIMIT 1];
        RfxDemoApprove.approveAll(o.Id);
        RfxDemoApprove.Result again = RfxDemoApprove.approveAll(o.Id);
        Assert.areEqual(0, again.approved);
        Assert.areEqual(1, again.notApproved, 'only the over-length one is still eligible');
    }

    @IsTest
    static void panelMethodDelegates() {
        Id oppId = [SELECT Id FROM Opportunity LIMIT 1].Id;
        RfxDemoApprove.Result res = RfxPanelController.approveAllDemo(oppId);
        Assert.areEqual(2, res.approved, res.message);
    }
}
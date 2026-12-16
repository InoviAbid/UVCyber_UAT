@IsTest
private class RfxAgentContextTest {
    @TestSetup
    static void setup() {
        Account a = new Account(Name = 'Agent context test');
        insert a;
        List<Opportunity> opps = new List<Opportunity>{
            new Opportunity(Name = 'State of Example RFP 2027-114', AccountId = a.Id, StageName = 'Lead/Qualification',
                CloseDate = Date.today().addDays(30), Sector__c = 'SLED', RFx_File_URL__c = 'https://example.invalid/a.xlsx', RFx_Status__c = 'Built',
                RFx_Output_URL__c = 'https://example.invalid/out.xlsx', RFx_Last_Error__c = '1 cell(s) were not written'),
            new Opportunity(Name = 'State of Example RFP 2027-200', AccountId = a.Id, StageName = 'Lead/Qualification',
                CloseDate = Date.today().addDays(30), Sector__c = 'SLED', RFx_File_URL__c = 'https://example.invalid/b.xlsx'),
            new Opportunity(Name = 'Not an RFx deal', AccountId = a.Id, StageName = 'Lead/Qualification',
                CloseDate = Date.today().addDays(30), Sector__c = 'SLED')
        };
        insert opps;
        insert new List<RFx_Question__c>{
            new RFx_Question__c(Opportunity__c = opps[0].Id, Item_Ref__c = '2.1', Question_Text__c = 'Q', Answer_Type__c = 'Free text', Status__c = 'Drafted'),
            new RFx_Question__c(Opportunity__c = opps[0].Id, Item_Ref__c = '5.1', Question_Text__c = 'P', Answer_Type__c = 'Pricing', Status__c = 'Skipped')
        };
    }

    private static RfxAgentContext.Result call(String opp, String item) {
        RfxAgentContext.Request r = new RfxAgentContext.Request();
        r.opportunity = opp;
        r.itemRef = item;
        return RfxAgentContext.lookup(new List<RfxAgentContext.Request>{ r })[0];
    }

    @IsTest
    static void findsByExactNameWithItem() {
        RfxAgentContext.Result r = call('State of Example RFP 2027-114', '2.1');
        Assert.isTrue(r.found, r.summary);
        Assert.isTrue(r.summary.contains('RFx Status is Built'), r.summary);
        Assert.isTrue(r.summary.contains('1 Drafted, 1 Skipped'), r.summary);
        Assert.isTrue(r.summary.contains('out.xlsx'), r.summary);
        Assert.isTrue(r.summary.contains('Last message'), r.summary);
        Assert.isTrue(r.summary.contains('Item 2.1 is Drafted'), r.summary);
        Assert.areEqual([SELECT Id FROM RFx_Question__c WHERE Item_Ref__c = '2.1'].Id, r.questionId);
    }

    @IsTest
    static void findsByIdAndReportsMissingItem() {
        Id oppId = [SELECT Id FROM Opportunity WHERE Name = 'State of Example RFP 2027-200'].Id;
        RfxAgentContext.Result r = call(oppId, '9.9');
        Assert.isTrue(r.found, r.summary);
        Assert.areEqual(String.valueOf(oppId), r.opportunityId);
        Assert.isTrue(r.summary.contains('No RFx Questions yet'), r.summary);
        Assert.isTrue(r.summary.contains('was not found'), r.summary);
        Assert.areEqual('', r.questionId);
    }

    @IsTest
    static void ambiguousMissingAndBlank() {
        RfxAgentContext.Result many = call('State of Example', null);
        Assert.isFalse(many.found);
        Assert.isTrue(many.summary.contains('2 RFx Opportunities match'), many.summary);

        RfxAgentContext.Result none = call('Not an RFx deal', null);
        Assert.isFalse(none.found);
        Assert.isTrue(none.summary.contains('No RFx Opportunity matches'), none.summary);

        Assert.isTrue(call('  ', null).summary.contains('Say which Opportunity'));
        Assert.isFalse(call('006000000000000AAA', null).found, 'unknown id falls back to name search');
    }
}
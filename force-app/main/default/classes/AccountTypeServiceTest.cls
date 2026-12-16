@IsTest
public class AccountTypeServiceTest {

    private static Account createAccount() {
        return new Account(
            Name = 'Test Account Type',
            Website = 'https://test.com'
        );
    }

    private static Contact createContact(Id accId) {
        Contact c = new Contact(
            FirstName = 'Test',
            LastName = 'Contact',
            AccountId = accId
        );
        insert c;
        return c;
    }

    private static Opportunity createOpp(Id accId, String stage, String forecastCat, Date closeDate, Date startDate) {
        return new Opportunity(
            Name = 'Test Opp',
            AccountId = accId,
            StageName = stage,
            CloseDate = closeDate,
            Amount = 100,
            LeadSource = 'Sales',
            Start_Date__c = startDate,
            End_Date__c = closeDate.addDays(30),
            Forecast_category_Update__c = forecastCat
        );
    }

    private static void addContactRole(Id oppId, Id contactId) {
        insert new OpportunityContactRole(
            OpportunityId = oppId,
            ContactId = contactId,
            IsPrimary = true
        );
    }

    @IsTest
    static void testCustomer() {
        Account acc = createAccount();
        insert acc;

        Contact con = createContact(acc.Id);

        Opportunity opp = createOpp(acc.Id, 'Closed Won', 'Closed', Date.today(), Date.today());
        insert opp;
        addContactRole(opp.Id, con.Id);

        Test.startTest();
        opp.StageName = 'Closed Won';
        opp.Forecast_category_Update__c = 'Closed';
        update opp;
        Test.stopTest();

        Account updated = [SELECT Type FROM Account WHERE Id = :acc.Id];
        System.assertEquals('Customer', updated.Type);
    }

    @IsTest
    static void testInactive() {
        Account acc = createAccount();
        insert acc;

        Contact con = createContact(acc.Id);

        Date oldDate = Date.today().addYears(-2);
        Opportunity opp = createOpp(acc.Id, 'Closed Won', 'Closed', oldDate, oldDate);
        insert opp;
        addContactRole(opp.Id, con.Id);

        Test.startTest();
        opp.Forecast_category_Update__c = 'Closed';
        update opp;
        Test.stopTest();

        Account updated = [SELECT Type FROM Account WHERE Id = :acc.Id];
        System.assertEquals('Inactive', updated.Type);
    }

    @IsTest
    static void testDisqualified() {
        Account acc = createAccount();
        insert acc;

        Contact con = createContact(acc.Id);

        Opportunity opp = createOpp(acc.Id, 'Closed Lost', 'Omitted', Date.today(), Date.today());
        opp.Loss_Reason__c = 'No Decision'; 
        insert opp;
        addContactRole(opp.Id, con.Id);

        Test.startTest();
        opp.StageName = 'Closed Lost';
        opp.Forecast_category_Update__c = 'Omitted';
        opp.Loss_Reason__c = 'No Decision';
        update opp;
        Test.stopTest();

        Account updated = [SELECT Type FROM Account WHERE Id = :acc.Id];
        System.assertEquals('Disqualified', updated.Type);
    }

    @IsTest
    static void testProspect() {
        Account acc = createAccount();
        insert acc;

        Contact con = createContact(acc.Id);

        Opportunity opp = createOpp(acc.Id, 'Discovery', 'Pipeline', Date.today(), Date.today());
        insert opp;
        addContactRole(opp.Id, con.Id);

        Test.startTest();
        opp.StageName = 'Discovery';
        opp.Forecast_category_Update__c = 'Pipeline';
        update opp;
        Test.stopTest();

        Account updated = [SELECT Type FROM Account WHERE Id = :acc.Id];
        System.assertEquals('Prospect', updated.Type);
    }

    @IsTest
    static void testLapsedCustomerProspect() {
        Account acc = createAccount();
        insert acc;

        Contact con = createContact(acc.Id);

        Date oldDate = Date.today().addYears(-2);
        Opportunity oldOpp = createOpp(acc.Id, 'Closed Won', 'Closed', oldDate, oldDate);
        insert oldOpp;
        addContactRole(oldOpp.Id, con.Id);

        Opportunity newOpp = createOpp(acc.Id, 'Discovery', 'Pipeline', Date.today(), Date.today());
        insert newOpp;
        addContactRole(newOpp.Id, con.Id);

        Test.startTest();
        newOpp.StageName = 'Prospecting';
        update newOpp;
        Test.stopTest();

        Account updated = [SELECT Type FROM Account WHERE Id = :acc.Id];
        System.assertEquals('Lapsed Customer - Prospect', updated.Type);
    }
}
@isTest
private class AccountOwnerChangeTriggerTest {

    @isTest
    static void testOwnerChangePreservesTeams() {
        // 1. Create unique test users
        Profile p = [SELECT Id FROM Profile WHERE Name='System Administrator' LIMIT 1];
        
        User originalOwner = new User(
            Alias = 'origOwn', Email='originalowner@testorg.com', 
            EmailEncodingKey='UTF-8', LastName='Original', LanguageLocaleKey='en_US', 
            LocaleSidKey='en_US', ProfileId = p.Id, 
            TimeZoneSidKey='America/Los_Angeles', UserName='originalowner_' + DateTime.now().getTime() + '@test.com'
        );
        
        User newOwner = new User(
            Alias = 'newOwn', Email='newowner@testorg.com', 
            EmailEncodingKey='UTF-8', LastName='New', LanguageLocaleKey='en_US', 
            LocaleSidKey='en_US', ProfileId = p.Id, 
            TimeZoneSidKey='America/Los_Angeles', UserName='newowner_' + DateTime.now().getTime() + '@test.com'
        );
        
        User teamMember = new User(
            Alias = 'tmMem', Email='teammember@testorg.com', 
            EmailEncodingKey='UTF-8', LastName='Member', LanguageLocaleKey='en_US', 
            LocaleSidKey='en_US', ProfileId = p.Id, 
            TimeZoneSidKey='America/Los_Angeles', UserName='teammember_' + DateTime.now().getTime() + '@test.com'
        );
        
        insert new List<User>{ originalOwner, newOwner, teamMember };

        // 2. Create base records as System
        Account acc = new Account(
            Name = 'Trigger Test Account',
            Website = 'https://www.example.com',
            OwnerId = originalOwner.Id
        );
        insert acc;

        Opportunity opp = new Opportunity(
            Name = 'Test Opp',
            AccountId = acc.Id,
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(30),
            LeadSource = 'Web',
            OwnerId = originalOwner.Id
        );
        insert opp;

        // 3. Setup Team Memberships as System
        AccountTeamMember atm = new AccountTeamMember(
            AccountId = acc.Id,
            UserId = teamMember.Id,
            TeamMemberRole = 'Account Manager',
            AccountAccessLevel = 'Edit',
            OpportunityAccessLevel = 'Edit',
            CaseAccessLevel = 'Edit'
        );
        insert atm;

        OpportunityTeamMember otm = new OpportunityTeamMember(
            OpportunityId = opp.Id,
            UserId = teamMember.Id,
            TeamMemberRole = 'Sales Rep',
            OpportunityAccessLevel = 'Edit'
        );
        insert otm;

        // 4. Run the actual change action as the user to test real trigger behavior
        System.runAs(originalOwner) {
            Test.startTest();
            acc.OwnerId = newOwner.Id;
            acc.Flow_Bypass__c = true; // Bypasses the validation rule restriction in the test
            update acc;
            Test.stopTest();
        }

        // 5. ASSERTIONS
        List<AccountTeamMember> postUpdateAccountTeams = [
            SELECT Id, UserId FROM AccountTeamMember WHERE AccountId = :acc.Id AND UserId = :teamMember.Id
        ];
        System.assertEquals(1, postUpdateAccountTeams.size(), 'The Account Team Member should have been preserved.');

        List<OpportunityTeamMember> postUpdateOppTeams = [
            SELECT Id, UserId FROM OpportunityTeamMember WHERE OpportunityId = :opp.Id AND UserId = :teamMember.Id
        ];
        System.assertEquals(1, postUpdateOppTeams.size(), 'The Opportunity Team Member should have been preserved.');
    }
}
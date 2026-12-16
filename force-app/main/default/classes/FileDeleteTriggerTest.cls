@isTest
public class FileDeleteTriggerTest {

    @isTest
    static void testBlockOpportunityFileDelete_Blocked() {
        // Create a test user with a profile that will be BLOCKED by the trigger
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User u = new User(
            Alias = 'tuser',
            Email = 'testuser@testorg.com',
            EmailEncodingKey = 'UTF-8',
            LastName = 'Testing',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            ProfileId = p.Id,
            TimeZoneSidKey = 'America/Los_Angeles',
            Username = 'testuser' + DateTime.now().getTime() + '@testorg.com'
        );
        insert u;

        // Create Opportunity as Admin first
        Opportunity opp = new Opportunity(
            Name = 'Test Opp',
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(10)
        );
        insert opp;

        // Share the Opportunity with the Standard User
        OpportunityShare oppShare = new OpportunityShare(
            OpportunityId = opp.Id,
            UserOrGroupId = u.Id,
            OpportunityAccessLevel = 'Edit',
            RowCause = Schema.OpportunityShare.RowCause.Manual
        );
        insert oppShare;

        // Insert ContentVersion and link INSIDE System.runAs so the standard user owns/has permissions on the file link
        System.runAs(u) {
            ContentVersion cv = new ContentVersion(
                Title = 'Test File',
                PathOnClient = 'test.txt',
                VersionData = Blob.valueOf('test data')
            );
            insert cv;

            ContentDocument cd = [
                SELECT Id 
                FROM ContentDocument 
                WHERE Id IN (SELECT ContentDocumentId FROM ContentVersion WHERE Id = :cv.Id) 
                LIMIT 1
            ];

            ContentDocumentLink cdl = new ContentDocumentLink(
                ContentDocumentId = cd.Id,
                LinkedEntityId = opp.Id,
                ShareType = 'V',
                Visibility = 'AllUsers'
            );
            insert cdl;

            Test.startTest();
            Boolean exceptionCaught = false;
            try {
                delete cdl;
            } catch (DmlException e) {
                exceptionCaught = true;
                System.assert(
                    e.getMessage().contains('You do not have permission to delete files from Opportunities.'),
                    'Unexpected error message: ' + e.getMessage()
                );
            }
            Test.stopTest();
            
            System.assert(exceptionCaught, 'The trigger should have blocked the deletion for a Standard User.');
        }
    }

    @isTest
    static void testBlockFileDelete_Blocked() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User u = new User(
            Alias = 'tuser2',
            Email = 'testuser2@testorg.com',
            EmailEncodingKey = 'UTF-8',
            LastName = 'Testing2',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            ProfileId = p.Id,
            TimeZoneSidKey = 'America/Los_Angeles',
            Username = 'testuser2' + DateTime.now().getTime() + '@testorg.com'
        );
        insert u;

        // Insert ContentVersion inside System.runAs so the standard user owns the file and can attempt deletion
        System.runAs(u) {
            ContentVersion cv = new ContentVersion(
                Title = 'Test File 2',
                PathOnClient = 'test2.txt',
                VersionData = Blob.valueOf('test data 2')
            );
            insert cv;

            ContentDocument cd = [
                SELECT Id 
                FROM ContentDocument 
                WHERE Id IN (SELECT ContentDocumentId FROM ContentVersion WHERE Id = :cv.Id) 
                LIMIT 1
            ];

            Test.startTest();
            Boolean exceptionCaught = false;
            try {
                delete cd;
            } catch (DmlException e) {
                exceptionCaught = true;
                System.assert(
                    e.getMessage().contains('You are not allowed to delete files.'),
                    'Unexpected error message: ' + e.getMessage()
                );
            }
            Test.stopTest();

            System.assert(exceptionCaught, 'The BlockFileDelete trigger should have blocked document deletion.');
        }
    }

    @isTest
    static void testAllowedFileDeleteFlow() {
        // Test the allowed path as an Admin / allowed profile user to achieve 100% coverage
        Opportunity opp = new Opportunity(
            Name = 'Test Opp 2',
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(10)
        );
        insert opp;

        ContentVersion cv = new ContentVersion(
            Title = 'Test File 3',
            PathOnClient = 'test3.txt',
            VersionData = Blob.valueOf('test data 3')
        );
        insert cv;

        ContentDocument cd = [
            SELECT Id 
            FROM ContentDocument 
            WHERE Id IN (SELECT ContentDocumentId FROM ContentVersion WHERE Id = :cv.Id) 
            LIMIT 1
        ];

        ContentDocumentLink cdl = new ContentDocumentLink(
            ContentDocumentId = cd.Id,
            LinkedEntityId = opp.Id,
            ShareType = 'V',
            Visibility = 'AllUsers'
        );
        insert cdl;

        Test.startTest();
        delete cdl; // Allowed path succeeds
        Test.stopTest();
        
        System.assertEquals(0, [SELECT COUNT() FROM ContentDocumentLink WHERE Id = :cdl.Id], 'Link should be successfully deleted.');
    }
}
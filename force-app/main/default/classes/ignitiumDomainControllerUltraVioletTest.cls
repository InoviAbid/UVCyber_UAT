@isTest
public class ignitiumDomainControllerUltraVioletTest {
    @isTest
    static void testController() {
        // Create test account with an Ignitium Domain value
        Account testAccount = new Account(Name = 'Test Account', ignitium_Domain__c = 'testdomain.com');
        insert testAccount;

        // Set the current page and parameters
        Test.setCurrentPageReference(new PageReference('/apex/yourVisualforcePage'));
        ApexPages.currentPage().getParameters().put('id', testAccount.Id);

        // Set the mock callout
        Test.setMock(HttpCalloutMock.class, new MockHttpResponseGenerator());

        Test.startTest();
        
        // Instantiate the controller
        ignitiumDomainControllerUltraViolet controller = new ignitiumDomainControllerUltraViolet();
        controller.authorizeAndAuthenticate(); // Explicitly call the method
        
        Test.stopTest();

        // Check if the Ignitium Domain is set correctly
        System.assertEquals('testdomain.com', controller.getIgnitiumDomain());

        // Check if the embed token is set correctly
        System.assertNotEquals(null, controller.getEmbedToken());
    }

    // Mock HTTP response generator
    private class MockHttpResponseGenerator implements HttpCalloutMock {
        public HTTPResponse respond(HTTPRequest req) {
            HttpResponse res = new HttpResponse();
            
            // Determine which mock response to return based on the endpoint
            if (req.getEndpoint().contains('oauth/token')) {
                res.setHeader('Content-Type', 'application/json');
                res.setBody('{"access_token": "dummyAccessToken"}');
                res.setStatusCode(200);
            } else if (req.getEndpoint().contains('embed/auth')) {
                res.setHeader('Content-Type', 'application/json');
                res.setBody('{"authentication": "dummyEmbedToken"}');
                res.setStatusCode(200);
            } else {
                res.setStatusCode(400);
            }

            return res;
        }
    }
}
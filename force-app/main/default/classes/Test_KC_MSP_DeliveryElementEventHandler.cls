@isTest(SeeAllData=true)
private class Test_KC_MSP_DeliveryElementEventHandler{
    @isTest static void test_cancelMSPTest() {
        List<KC_MSP_DeliveryElementEventHandler.CancelMSPTestRequest> requests = new List<KC_MSP_DeliveryElementEventHandler.CancelMSPTestRequest>();

        // find active DeliveryElement with a Generic ActivityAssignment
        KC_MSP_DeliveryElementEventHandler.CancelMSPTestRequest requestWithGenericAssignment = new KC_MSP_DeliveryElementEventHandler.CancelMSPTestRequest();
        String deWithGenericAssignment = [
            SELECT KimbleOne__ResourcedActivity__r.KimbleOne__DeliveryElement__c
            FROM KimbleOne__ActivityAssignment__c
            WHERE 
                KimbleOne__ResourcedActivity__r.KimbleOne__ResourcedActivityType__r.Kimbleone__Enum__c = 'DeliveryElement'                
                //AND KimbleOne__Resource__r.KimbleOne__ResourceType__r.KimbleOne__IsGeneric__c = true
            LIMIT 1
        ].KimbleOne__ResourcedActivity__r.KimbleOne__DeliveryElement__c;

        requestWithGenericAssignment.deliveryElementId = deWithGenericAssignment;
        requestWithGenericAssignment.cancelDate = system.today();
        requests.add(requestWithGenericAssignment);
        
        // find active DeliveryElement with a Present ActivityAssignment
        KC_MSP_DeliveryElementEventHandler.CancelMSPTestRequest requestWithPresentAssignment = new KC_MSP_DeliveryElementEventHandler.CancelMSPTestRequest();
        String deWithPresentAssignment = [
            SELECT KimbleOne__ResourcedActivity__r.KimbleOne__DeliveryElement__c
            FROM KimbleOne__ActivityAssignment__c
            WHERE 
                KimbleOne__ResourcedActivity__r.KimbleOne__ResourcedActivityType__r.Kimbleone__Enum__c = 'DeliveryElement'
                //AND KimbleOne__ResourcedActivity__r.KimbleOne__ActivityStatus__r.Name = 'Active'
                AND KimbleOne__StartDate__c <= TODAY
                AND KimbleOne__ForecastP1EndDate__c >= TODAY
            LIMIT 1
        ].KimbleOne__ResourcedActivity__r.KimbleOne__DeliveryElement__c;

        requestWithPresentAssignment.deliveryElementId = deWithPresentAssignment;
        requestWithPresentAssignment.cancelDate = system.today();
        requests.add(requestWithPresentAssignment);

        // find active DeliveryElement with a Future ActivityAssignment
        KC_MSP_DeliveryElementEventHandler.CancelMSPTestRequest requestWithFutureAssignment = new KC_MSP_DeliveryElementEventHandler.CancelMSPTestRequest();
        String deWithFutureAssignment = [
            SELECT KimbleOne__ResourcedActivity__r.KimbleOne__DeliveryElement__c
            FROM KimbleOne__ActivityAssignment__c
            WHERE 
                KimbleOne__ResourcedActivity__r.KimbleOne__ResourcedActivityType__r.Kimbleone__Enum__c = 'DeliveryElement'
                //AND KimbleOne__ResourcedActivity__r.KimbleOne__ActivityStatus__r.Name = 'Active'
                AND KimbleOne__StartDate__c > TODAY
            LIMIT 1
        ].KimbleOne__ResourcedActivity__r.KimbleOne__DeliveryElement__c;

        requestWithFutureAssignment.deliveryElementId = deWithFutureAssignment;
        requestWithFutureAssignment.cancelDate = system.today();
        requests.add(requestWithFutureAssignment);

        Test.startTest();
        List<KC_MSP_DeliveryElementEventHandler.CancelMSPTestResult> results = KC_MSP_DeliveryElementEventHandler.cancelMSPTest(requests);
        Test.stopTest();
    }
}
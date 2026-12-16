@isTest(SeeAllData=true)
private class Test_KC_MSP_ActivityAssignmentHandler{
    @isTest static void test_recalcEndDate() {
        Test.startTest();
        List<KC_MSP_ActivityAssignmentHandler.RecalcEndDateRequest> requests = new List<KC_MSP_ActivityAssignmentHandler.RecalcEndDateRequest>();

        // find oldest ActivityAssignment for DeliveryElement with Product EndDateOffset of null
        KC_MSP_ActivityAssignmentHandler.RecalcEndDateRequest request = new KC_MSP_ActivityAssignmentHandler.RecalcEndDateRequest();
        String activityAssignmentId = [SELECT Id
                                       FROM KimbleOne__ActivityAssignment__c
                                       WHERE KimbleOne__ResourcedActivity__r.KimbleOne__ResourcedActivityType__r.Kimbleone__Enum__c = 'DeliveryElement'
                                       AND KimbleOne__ResourcedActivity__r.KimbleOne__DeliveryElement__r.KimbleOne__Product__r.KC_MSPEndDateOffset__c = null
                                       ORDER BY CreatedDate
                                       LIMIT 1].Id;

        // build request and add to requests list
        request.activityAssignmentId = activityAssignmentId;
        requests.add(request);

        // sending in an ActivityAssignment without a Product EndDateOffset is a no-op
        KC_MSP_ActivityAssignmentHandler.recalcEndDate(requests);
        Test.stopTest();
    }
}
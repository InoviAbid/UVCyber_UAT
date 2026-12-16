global with sharing class KC_KimbleStaffedAssignments {
    global class KC_CountStaffedAssignmentRequest {
        @InvocableVariable(required=true)
        global ID deliveryElementId;
        
        @InvocableVariable(required=true)
        global Boolean includeCancelled;
    }

    @InvocableMethod(label='Count staffed ActivityAssignments' description='Counts resourced ActivityAssignments for a DeliveryElement.')
    global static List<Integer> countStaffedAssignment(List<KC_CountStaffedAssignmentRequest> requests) {
                
        // declare list of staffed assignment counts
        List<Integer> staffedAssignmentCounts = new List<Integer>();

        // loop over all requests
        for (KC_CountStaffedAssignmentRequest request : requests) {
            System.debug('Handling countStaffedAssignment request for DeliveryElement Id: ' + request.deliveryElementId);

            AggregateResult aggregateResult;
            if (request.includeCancelled) {
                // retrieve staffed ActivityAssignment count for DeliveryElement including cancelled
                aggregateResult = [
                        SELECT COUNT(Id) cnt
                          FROM KimbleOne__ActivityAssignment__c
                         WHERE KimbleOne__ActivityAssignmentType__r.KimbleOne__Enum__c like 'Resourced%'
                           AND KimbleOne__Resourcedactivity__r.KimbleOne__DeliveryElement__c = :request.deliveryElementId];
            } else {
                // retrieve staffed ActivityAssignment count for DeliveryElement excluding cancelled
                aggregateResult = [
                        SELECT COUNT(Id) cnt
                          FROM KimbleOne__ActivityAssignment__c
                         WHERE KimbleOne__ActivityAssignmentType__r.KimbleOne__Enum__c like 'Resourced%'
                           AND KimbleOne__Resourcedactivity__r.KimbleOne__DeliveryElement__c = :request.deliveryElementId
                           AND KimbleOne__LostReason__c = null];
            }

            Integer staffedAssignmentCount = (Integer)aggregateResult.get('cnt');
            System.debug('DeliveryElement Id: ' + request.deliveryElementId + ' staffed ActivityAssignment count: ' + staffedAssignmentCount);
            staffedAssignmentCounts.add(staffedAssignmentCount);
        }
         
        return staffedAssignmentCounts;
    }
}
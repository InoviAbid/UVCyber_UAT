global with sharing class KC_MSP_DeliveryElementEventHandler {
    global class CancelMSPTestRequest {
        @InvocableVariable(required=true)
        global ID deliveryElementId;
        
        @InvocableVariable(required=true)
        global Date cancelDate;
    }
    
    global class CancelMSPTestResult {
        @InvocableVariable
        global List<ID> activityAssignmentIds;
    }
    
    @InvocableMethod(label='Cancel MSP Test' description='Cancels MSP test corresponding to the specified DeliveryElement Ids and returns list of updated ActivityAssignment Ids excluding deleted ones.')
    global static List<CancelMSPTestResult> cancelMSPTest(List<CancelMSPTestRequest> requests) {
        // declare list of results
        List<CancelMSPTestResult> results = new List<CancelMSPTestResult>();

        // retrieve Lost ProbabilityCode
        String ProbabilityCode_P0 = [
            SELECT Id
            FROM KimbleOne__ReferenceData__c
            WHERE KimbleOne__Domain__c = 'ForecastStatusProbabilityCode'
            AND KimbleOne__Enum__c = 'P0'
        ].Id;
        
        // Loop over all requests
        for (CancelMSPTestRequest request : requests) {
                System.debug('Handling cancelMSPTest request for DeliveryElement Id: ' + request.deliveryElementId);
            
            CancelMSPTestResult result = new CancelMSPTestResult();
            result.activityAssignmentIds = new List<ID>();
            
            // declare list for ActivityAssignments to delete
            List<KimbleOne__ActivityAssignment__c> assignmentsListToDelete = new List<KimbleOne__ActivityAssignment__c>();
            // declare list for ActivityAssignments to update
            List<KimbleOne__ActivityAssignment__c> assignmentsListToUpdate = new List<KimbleOne__ActivityAssignment__c>();
        
            // Retrieve ActivityAssignments related to DeliveryElement
            List<KimbleOne__ActivityAssignment__c> assignmentsList = [
                SELECT Id, 
                    Name,
                    KimbleOne__Resource__r.KimbleOne__ResourceType__r.KimbleOne__IsGeneric__c,
                    KimbleOne__StartDate__c,
                    KimbleOne__ForecastP1EndDate__c,
                    KimbleOne__ForecastP2EndDate__c,
                    KimbleOne__ForecastP3EndDate__c,
                    KimbleOne__ActivityAssignmentClass__c,
                    KimbleOne__IncludeInRollUp__c,
                    KimbleOne__LostReason__c,
                    KimbleOne__LostReasonNarrative__c,
                    KimbleOne__ProbabilityCode__c
                FROM KimbleOne__ActivityAssignment__c
                WHERE KimbleOne__ResourcedActivity__r.KimbleOne__DeliveryElement__c= :request.deliveryElementId
            ];
            // Loop over all ActivityAssignments
            for (KimbleOne__ActivityAssignment__c a : assignmentsList) {
                // Determine if assignment is staffed or unstaffed (generic)
                if(a.KimbleOne__Resource__r.KimbleOne__ResourceType__r.KimbleOne__IsGeneric__c == true) {
                    // Process unstaffed (generic) assignment
                    // All unstaffed assignments - Delete
                    assignmentsListToDelete.add(a);
                    result.activityAssignmentIds.add(a.Id);
                        System.debug('Deleting unstaffed ActivityAssignment: ' + a.name);
                } 
                else{
                    // Process staffed assignment
                    // Past assignments - Ignore
                    // Present assignments - Reset EndDate to today
                    if(a.KimbleOne__StartDate__c <= request.cancelDate && (
                            a.KimbleOne__ForecastP1EndDate__c >= request.cancelDate || 
                            a.KimbleOne__ForecastP2EndDate__c >= request.cancelDate ||
                            a.KimbleOne__ForecastP3EndDate__c >= request.cancelDate
                        ))
                    {
                            System.debug('Updating present staffed ActivityAssignment: ' + a.name + ' with EndDate: ' + request.cancelDate);
                        a.KimbleOne__ForecastP1EndDate__c = request.cancelDate;
                        a.KimbleOne__ForecastP2EndDate__c = request.cancelDate;
                        a.KimbleOne__ForecastP3EndDate__c = request.cancelDate;
                        
                        assignmentsListToUpdate.add(a);
                        result.activityAssignmentIds.add(a.Id);
                    }
                    // Future assignments - Cancel
                    if(a.KimbleOne__StartDate__c > request.cancelDate){
                            System.debug('Cancelling future staffed ActivityAssignment: ' + a.name + ' LostReason: MSP test cancelled or aborted');
                        a.KimbleOne__ActivityAssignmentClass__c = null;
                        a.KimbleOne__IncludeInRollUp__c = false;
                        a.KimbleOne__ProbabilityCode__c = ProbabilityCode_P0;
                        a.KimbleOne__LostReason__c = 'Cancelled';
                        a.KimbleOne__LostReasonNarrative__c = 'MSP test cancelled or aborted';
                       
                        assignmentsListToUpdate.add(a);
                        result.activityAssignmentIds.add(a.Id);
                    }
                }
            }
            
            /*
            if(!Test.isRunningTest()) {
                // Create Kimble UnitOfWork
                KimbleOne.ReferenceDataWebService.GetRiskImpacts('uow.create.t7igtIinDF7wT7hgcAIncPROD');
            }
                delete assignmentsListToDelete;
                update assignmentsListToUpdate;
            
            if(!Test.isRunningTest()) {
                // Complete Kimble UnitOfWork (skip in tests)
                KimbleOne.ReferenceDataWebService.GetRiskImpacts('uow.commit.yhFqFoRf7YmUB56XcgGKTPROD');
            }*/

            try{
                KimbleOne.ReferenceDataWebService.GetRiskImpacts('uow.create.t7igtIinDF7wT7hgcAIncPROD'); //Create UnitOfWork
                delete assignmentsListToDelete;
                update assignmentsListToUpdate;
                KimbleOne.ReferenceDataWebService.GetRiskImpacts('uow.commit.yhFqFoRf7YmUB56XcgGKTPROD'); //Complete UnitOfWork                
            }catch(Exception e){
                System.debug('Error while upserting milestones: ' + e.getMessage());
            } 

            results.add(result);
        }
        return results;
    }
}
global with sharing class KC_MSP_ActivityAssignmentHandler {
    global class RecalcEndDateRequest {
        @InvocableVariable(required=true)
        global ID activityAssignmentId;
    }
    
    @InvocableMethod(label='Recalculate ActivityAssignment EndDate' description='Recalculates and updates EndDate for an MSP ActivityAssignment Id.')
    global static void recalcEndDate(List<RecalcEndDateRequest> requests) {
        // declare list of record updates
        List<KimbleOne__ActivityAssignment__c> assignmentsListToUpdate = new List<KimbleOne__ActivityAssignment__c>();

        // loop over all requests
        for (RecalcEndDateRequest request : requests) {
            System.debug('Handling recalcEndDate request for ActivityAssignment Id: ' + request.activityAssignmentId);
            
            // retrieve ActivityAssignment
            KimbleOne__ActivityAssignment__c activityAssignment = [SELECT Id, 
                                                                   KimbleOne__StartDate__c,
                                                                   KimbleOne__ForecastP1EndDate__c,
                                                                   KimbleOne__ForecastP2EndDate__c,
                                                                   KimbleOne__ForecastP3EndDate__c,
                                                                   KimbleOne__ActivityAssignmentTemplate__c,
                                                                   KimbleOne__ActivityAssignmentTemplate__r.KimbleOne__EndDateOffset__c,
                                                                   KimbleOne__ResourcedActivity__r.KimbleOne__DeliveryElement__r.KimbleOne__Product__r.KC_MSPEndDateOffset__c
                                                                   FROM KimbleOne__ActivityAssignment__c
                                                                   WHERE Id = :request.activityAssignmentId];

            System.debug('Updating activityAssignment: ' + activityAssignment.Id);

            Integer businessDaysOffset = 0;
            Boolean hasOffset = false;
            // check if product defines a value for EndDateOffset
            if (activityAssignment.KimbleOne__ResourcedActivity__r.KimbleOne__DeliveryElement__r.KimbleOne__Product__r.KC_MSPEndDateOffset__c != null) {
                businessDaysOffset = Integer.valueOf(activityAssignment.KimbleOne__ResourcedActivity__r.KimbleOne__DeliveryElement__r.KimbleOne__Product__r.KC_MSPEndDateOffset__c);
                hasOffset = true;
            } else {
                // assign a dummy non-zero offset to use below, but won't be saved
                businessDaysOffset = 1;
                System.debug('KC_MSPEndDateOffset__c is null!');
            }
            
            System.debug('Using businessDaysOffset: ' + businessDaysOffset);
            
            // derive new EndDate based on StartDate and derived EndDateOffset (assuming BusinessDays!)
            List<KimbleOne__TimePeriod__c> timePeriodList = [
                    SELECT KimbleOne__StartDate__c
                    FROM KimbleOne__TimePeriod__c
                    WHERE KimbleOne__Calendar__r.KimbleOne__IsCorporate__c = true
                    AND KimbleOne__PeriodType__r.Name = 'BusDay'
                    AND KimbleOne__StartDate__c > :activityAssignment.KimbleOne__StartDate__c
                    ORDER BY KimbleOne__StartDate__c
                    LIMIT :businessDaysOffset];

            Date endDate = timePeriodList[timePeriodList.size() - 1].KimbleOne__StartDate__c;
            System.debug('Updating EndDate to : ' + endDate);

            // update EndDates
            activityAssignment.KimbleOne__ForecastP1EndDate__c = endDate;
            activityAssignment.KimbleOne__ForecastP2EndDate__c = endDate;
            activityAssignment.KimbleOne__ForecastP3EndDate__c = endDate;
            
            if (hasOffset) {
                // add updated ActivityAssignment to list of records to update
                assignmentsListToUpdate.add(activityAssignment);
            }  // else don't update record at all - used by test class
        }
            
        // Create Kimble UnitOfWork
        KimbleOne.ReferenceDataWebService.GetRiskImpacts('uow.create.t7igtIinDF7wT7hgcAIncPROD');

        update assignmentsListToUpdate;

        // DO NOT Complete Kimble UnitOfWork (done by Kimble for ResourcedActivity)
        // KimbleOne.ReferenceDataWebService.GetRiskImpacts('uow.commit.yhFqFoRf7YmUB56XcgGKTPROD');

        return;
    }
}
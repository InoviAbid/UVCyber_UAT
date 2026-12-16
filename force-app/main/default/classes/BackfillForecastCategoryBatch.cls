global class BackfillForecastCategoryBatch implements Database.Batchable<SObject> {

    global Database.QueryLocator start(Database.BatchableContext bc) {
        return Database.getQueryLocator(
            'SELECT Id, ForecastCategoryName, Forecast_Category_Update__c ' +
            'FROM Opportunity ' +
            'WHERE Forecast_Category_Update__c = NULL'
        );
    }

    global void execute(Database.BatchableContext bc, List<Opportunity> scope) {

        List<Opportunity> oppsToUpdate = new List<Opportunity>();

        for (Opportunity opp : scope) {
            if (opp.ForecastCategoryName != null) {
                opp.Forecast_Category_Update__c = opp.ForecastCategoryName;
                oppsToUpdate.add(opp);
            }
        }

        if (!oppsToUpdate.isEmpty()) {
            update oppsToUpdate;
        }
    }

    global void finish(Database.BatchableContext bc) {
        System.debug('Backfill completed');
    }
}
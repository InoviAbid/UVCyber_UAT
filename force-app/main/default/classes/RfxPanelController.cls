/**
 * Server side of the rfxPanel component on the Opportunity page: reads where the bid stands and
 * starts the Read, Draft and Build jobs through RfxFiles (which checks every precondition and the
 * RFx File Runner permission).
 */
public with sharing class RfxPanelController {
    public class State {
        @AuraEnabled public String status;
        @AuraEnabled public String lastError;
        @AuraEnabled public String outputUrl;
        @AuraEnabled public String fileUrl;
        @AuraEnabled public Boolean busy;
        @AuraEnabled public Boolean canRun;
        @AuraEnabled public Integer fallbackCount;
        @AuraEnabled public String progress;
        @AuraEnabled public List<Count> counts = new List<Count>();
    }

    public class Count {
        @AuraEnabled public String status;
        @AuraEnabled public Integer total;
    }

    public class RunResult {
        @AuraEnabled public Boolean success;
        @AuraEnabled public String message;
    }

    private static final List<String> ORDER = new List<String>{ 'New', 'Drafted', 'Submitted', 'Rejected', 'Approved', 'Skipped' };
    private static final Set<String> BUSY = new Set<String>{ 'Reading', 'Drafting', 'Building' };

    @AuraEnabled
    public static State getState(Id opportunityId) {
        List<Opportunity> opps = [SELECT RFx_Status__c, RFx_Last_Error__c, RFx_Output_URL__c, RFx_File_URL__c, RFx_Progress__c
                                  FROM Opportunity WHERE Id = :opportunityId WITH USER_MODE LIMIT 1];
        if (opps.isEmpty()) {
            throw new AuraHandledException('Opportunity not found, or you do not have access to it.');
        }
        Opportunity o = opps[0];
        State s = new State();
        s.status = o.RFx_Status__c == null ? 'Not started' : o.RFx_Status__c;
        s.lastError = o.RFx_Last_Error__c;
        s.outputUrl = o.RFx_Output_URL__c;
        s.fileUrl = o.RFx_File_URL__c;
        s.progress = o.RFx_Progress__c;
        s.fallbackCount = [SELECT COUNT() FROM RFx_Question__c WHERE Opportunity__c = :opportunityId
                           AND Status__c = 'New' AND Offering_Source__c = 'Fallback' WITH USER_MODE];
        s.busy = BUSY.contains(s.status);
        s.canRun = FeatureManagement.checkPermission(RfxFiles.RUNNER_PERMISSION);
        Map<String, Integer> byStatus = new Map<String, Integer>();
        for (AggregateResult ar : [SELECT Status__c st, COUNT(Id) n FROM RFx_Question__c
                                   WHERE Opportunity__c = :opportunityId WITH USER_MODE GROUP BY Status__c]) {
            byStatus.put((String) ar.get('st'), (Integer) ar.get('n'));
        }
        for (String st : ORDER) {
            if (byStatus.containsKey(st)) {
                Count c = new Count();
                c.status = st;
                c.total = byStatus.get(st);
                s.counts.add(c);
            }
        }
        return s;
    }

    @AuraEnabled
    public static RunResult run(Id opportunityId, String action) {
        if (action != 'read' && action != 'draft' && action != 'build' && action != 'retag') {
            throw new AuraHandledException('Unknown action ' + action + '.');
        }
        RfxFiles.Request r = new RfxFiles.Request();
        r.opportunityId = opportunityId;
        r.action = action;
        RfxFiles.Result res = RfxFiles.run(new List<RfxFiles.Request>{ r })[0];
        RunResult out = new RunResult();
        out.success = res.success;
        out.message = res.message;
        return out;
    }

    public class CatalogStatus {
        @AuraEnabled public String status;
        @AuraEnabled public Datetime startedAt;
        @AuraEnabled public Integer activeCount;
        @AuraEnabled public String message;
        @AuraEnabled public Boolean canRun;
    }

    /** Latest catalog sync run (the LOCK row is not a run). All fields null when it has never run. */
    @AuraEnabled
    public static CatalogStatus catalogStatus() {
        CatalogStatus cs = new CatalogStatus();
        cs.canRun = FeatureManagement.checkPermission(RfxFiles.RUNNER_PERMISSION);
        List<RFx_Catalog_Sync__c> rows = [SELECT Status__c, Started__c, Active_Count__c, Message__c
                                          FROM RFx_Catalog_Sync__c WHERE Run_Key__c = null
                                          WITH USER_MODE ORDER BY Started__c DESC NULLS LAST, CreatedDate DESC LIMIT 1];
        if (!rows.isEmpty()) {
            cs.status = rows[0].Status__c;
            cs.startedAt = rows[0].Started__c;
            cs.activeCount = rows[0].Active_Count__c == null ? null : Integer.valueOf(rows[0].Active_Count__c);
            cs.message = rows[0].Message__c;
        }
        return cs;
    }

    @AuraEnabled
    public static RunResult syncCatalog() {
        if (!FeatureManagement.checkPermission(RfxFiles.RUNNER_PERMISSION)) {
            throw new AuraHandledException('You need the RFx File Runner permission set to sync the catalog.');
        }
        Id logId = RfxCatalogSync.runNow();
        RunResult out = new RunResult();
        out.success = logId != null;
        out.message = logId == null ? 'A catalog sync is already running. Try again in a few minutes.'
                                    : 'Catalog sync started.';
        return out;
    }

    /** DEMO ONLY: approves every approvable question on the Opportunity. See RfxDemoApprove. */
    @AuraEnabled
    public static RfxDemoApprove.Result approveAllDemo(Id opportunityId) {
        return RfxDemoApprove.approveAll(opportunityId);
    }
}
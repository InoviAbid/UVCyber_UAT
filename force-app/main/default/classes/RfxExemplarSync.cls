/**
 * Entry point, lock and run log of the exemplar sync (past answers from a SharePoint .xlsx).
 * runNow() takes the singleton LOCK row (Run_Key__c = 'LOCK') with a token, inserts a Running log row holding the
 * token and enqueues RfxExemplarJob. The lock has a lease (LOCK_MINUTES) that each step renews in its write phase.
 * Every message written to the log is fixed text: never an exception message or a value from Graph or the model.
 */
public with sharing class RfxExemplarSync {
    public static final String LOCK_KEY = 'LOCK';
    public static final Integer LOCK_MINUTES = 30;
    public static final String NO_LINK_MESSAGE = 'The exemplar file link is not set. Fill Exemplar File URL on RFx Settings (Default).';
    public static final String SUPERSEDED_MESSAGE = 'This run was superseded by a newer run.';

    /** Test seams: tokens whose lease reads as lost (leaseValid and renewLock) or lost only at write time (renewLock). */
    @TestVisible
    static Set<String> simulatedLostLeases = new Set<String>();
    @TestVisible
    static Set<String> simulatedLostAtWrite = new Set<String>();

    public class SyncException extends Exception {}

    /**
     * Starts a sync now: takes the lock, inserts a Running log row and enqueues the job.
     * @return the log row Id, or null when another sync holds an unexpired lock
     */
    public static Id runNow() {
        if (String.isBlank(RfxSettings.exemplarFileUrl())) {
            throw new SyncException(NO_LINK_MESSAGE);
        }
        Datetime now = Datetime.now();
        String newToken = acquireLock(now);
        if (newToken == null) {
            return null;
        }
        RFx_Exemplar_Sync__c log = new RFx_Exemplar_Sync__c(Status__c = 'Running', Started__c = now, Lock_Owner__c = newToken);
        Database.insert(log, AccessLevel.USER_MODE);
        RfxJobs.enqueue(new RfxExemplarJob(log.Id, newToken), null);
        return log.Id;
    }

    // ---------- Lock ----------

    /**
     * Takes the LOCK row only if it is free or expired (SELECT ... FOR UPDATE). Creates the row if missing; a
     * concurrent insert (DUPLICATE_VALUE) is answered by re-querying.
     * @return the new owner token, or null when the lock is held and unexpired
     */
    @TestVisible
    public static String acquireLock(Datetime now) {
        List<RFx_Exemplar_Sync__c> rows = lockRows(true);
        if (rows.isEmpty()) {
            Database.SaveResult sr = Database.insert(new RFx_Exemplar_Sync__c(Run_Key__c = LOCK_KEY), false, AccessLevel.USER_MODE);
            if (!sr.isSuccess()) {
                for (Database.Error err : sr.getErrors()) {
                    if (err.getStatusCode() != StatusCode.DUPLICATE_VALUE) {
                        throw new SyncException('Could not create the exemplar sync lock.');
                    }
                }
            }
            rows = lockRows(true);
        }
        RFx_Exemplar_Sync__c lock = rows[0];
        if (lock.Lock_Owner__c != null && lock.Lock_Expires__c != null && lock.Lock_Expires__c > now) {
            return null;
        }
        String newToken = EncodingUtil.convertToHex(Crypto.generateAESKey(128));
        lock.Lock_Owner__c = newToken;
        lock.Lock_Expires__c = now.addMinutes(LOCK_MINUTES);
        Database.update(lock, AccessLevel.USER_MODE);
        return newToken;
    }

    /** Clears the lock only if Lock_Owner__c == token. */
    @TestVisible
    public static void releaseLock(String token) {
        if (String.isBlank(token)) {
            return;
        }
        List<RFx_Exemplar_Sync__c> rows = lockRows(true);
        if (rows.isEmpty() || !token.equals(rows[0].Lock_Owner__c)) {
            return;
        }
        rows[0].Lock_Owner__c = null;
        rows[0].Lock_Expires__c = null;
        Database.update(rows[0], AccessLevel.USER_MODE);
    }

    /** True only if the token still owns an unexpired lock. Locks the row for the rest of the transaction. */
    @TestVisible
    public static Boolean holdsLock(String token) {
        if (String.isBlank(token)) {
            return false;
        }
        return owns(lockRows(true), token);
    }

    /** Read-only (no FOR UPDATE, no DML): true if the token owns an unexpired lock. Call at the start of a step. */
    @TestVisible
    public static Boolean leaseValid(String token) {
        if (String.isBlank(token) || simulatedLostLeases.contains(token)) {
            return false;
        }
        return owns(lockRows(false), token);
    }

    /** Write phase only: under the row lock, extends the lease by LOCK_MINUTES if the token owns an unexpired lock. */
    @TestVisible
    public static Boolean renewLock(String token) {
        if (String.isBlank(token) || simulatedLostLeases.contains(token) || simulatedLostAtWrite.contains(token)) {
            return false;
        }
        List<RFx_Exemplar_Sync__c> rows = lockRows(true);
        if (!owns(rows, token)) {
            return false;
        }
        rows[0].Lock_Expires__c = Datetime.now().addMinutes(LOCK_MINUTES);
        Database.update(rows[0], AccessLevel.USER_MODE);
        return true;
    }

    private static Boolean owns(List<RFx_Exemplar_Sync__c> rows, String token) {
        return !rows.isEmpty() && token.equals(rows[0].Lock_Owner__c)
            && rows[0].Lock_Expires__c != null && rows[0].Lock_Expires__c > Datetime.now();
    }

    private static List<RFx_Exemplar_Sync__c> lockRows(Boolean forUpdate) {
        if (forUpdate) {
            return [SELECT Id, Lock_Owner__c, Lock_Expires__c FROM RFx_Exemplar_Sync__c
                    WHERE Run_Key__c = :LOCK_KEY WITH USER_MODE LIMIT 1 FOR UPDATE];
        }
        return [SELECT Id, Lock_Owner__c, Lock_Expires__c FROM RFx_Exemplar_Sync__c
                WHERE Run_Key__c = :LOCK_KEY WITH USER_MODE LIMIT 1];
    }

    // ---------- Run log ----------

    /** Sets the run's own log row Failed and releases the lock only if the token still owns it. */
    public static void failRun(Id logId, String token, String safeMessage) {
        if (logId != null) {
            Database.update(new RFx_Exemplar_Sync__c(Id = logId, Status__c = 'Failed', Finished__c = Datetime.now(),
                Message__c = abbreviate(safeMessage)), AccessLevel.USER_MODE);
        }
        releaseLock(token);
    }

    /** Marks only this log row Failed (a newer run owns the lock); never touches the lock row. */
    public static void supersede(Id logId) {
        if (logId != null) {
            Database.update(new RFx_Exemplar_Sync__c(Id = logId, Status__c = 'Failed', Finished__c = Datetime.now(),
                Message__c = SUPERSEDED_MESSAGE), AccessLevel.USER_MODE);
        }
    }

    /** Sets the final status (Success, Partial or Failed), Finished__c and message, and releases the lock by token. */
    public static void finishRun(Id logId, String token, String status, String safeMessage) {
        if (logId != null) {
            Database.update(new RFx_Exemplar_Sync__c(Id = logId, Status__c = status, Finished__c = Datetime.now(),
                Message__c = abbreviate(safeMessage)), AccessLevel.USER_MODE);
        }
        releaseLock(token);
    }

    private static String abbreviate(String s) {
        return s == null ? null : s.abbreviate(10000);
    }

    // ---------- Finalizer ----------

    /** On an unhandled exception, fails the run with a fixed text (type name only, never the exception message). */
    @TestVisible
    public static void handleFinalizerResult(Id logId, String token, System.ParentJobResult result, String exceptionTypeName) {
        if (result == System.ParentJobResult.UNHANDLED_EXCEPTION) {
            failRun(logId, token, 'The sync stopped on an unexpected error (' + exceptionTypeName + '). See the Apex job.');
        }
    }

    public class RunFinalizer implements System.Finalizer {
        private final Id logId;
        private final String token;

        public RunFinalizer(Id logId, String token) {
            this.logId = logId;
            this.token = token;
        }

        public void execute(System.FinalizerContext ctx) {
            handleFinalizerResult(logId, token, ctx.getResult(), ctx.getException()?.getTypeName());
        }
    }
}

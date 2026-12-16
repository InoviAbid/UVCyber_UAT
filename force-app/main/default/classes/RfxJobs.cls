/**
 * Shared plumbing for the RFx Queueable jobs: chaining (with delay), status and error updates on the
 * Opportunity, and a Transaction Finalizer that marks the run as Error if a job dies on an unhandled
 * exception or limit.
 */
public without sharing class RfxJobs {
    public static final Integer MAX_THROTTLE_RETRIES = 5;

    /**
     * In Apex tests, jobs are held here instead of enqueued, and the test runs them in order
     * (Queueable chaining is not allowed in tests).
     */
    @TestVisible
    private static List<Queueable> heldInTest = new List<Queueable>();

    public static void enqueue(Queueable job, Integer delayMinutes) {
        if (Test.isRunningTest()) {
            heldInTest.add(job);
            return;
        }
        if (delayMinutes != null && delayMinutes > 0) {
            System.enqueueJob(job, Math.min(delayMinutes, 10));
        } else {
            System.enqueueJob(job);
        }
    }

    /** Minutes to wait before retrying after Graph throttling (Retry-After is in seconds). */
    public static Integer delayFor(GraphClient.GraphException e) {
        Integer seconds = e.retryAfterSeconds == null ? 60 : e.retryAfterSeconds;
        return Math.max(1, (Integer) Math.ceil(seconds / 60.0));
    }

    /** Attach the error finalizer when running as a real Queueable (tests run jobs inline with no context). */
    public static void attachFinalizer(QueueableContext ctx, Id opportunityId, String step) {
        if (ctx != null) {
            System.attachFinalizer(new JobFinalizer(opportunityId, step));
        }
    }

    public static void setStatus(Id opportunityId, String status, String lastError) {
        update new Opportunity(Id = opportunityId, RFx_Status__c = status, RFx_Last_Error__c = trimError(lastError), RFx_Progress__c = null);
    }

    /** Updates only the progress line (RFx Progress is Text(80)). Call it after a job's callouts and inserts. */
    public static void setProgress(Id opportunityId, String text) {
        update new Opportunity(Id = opportunityId, RFx_Progress__c = text == null ? null : text.abbreviate(80));
    }

    public static String progressText(Integer done, Integer total, String noun) {
        return done + ' of ' + total + ' ' + noun + ' done';
    }

    public static void fail(Id opportunityId, String message) {
        setStatus(opportunityId, 'Error', message);
    }

    @TestVisible
    private static String trimError(String message) {
        return message == null ? null : message.abbreviate(5000);
    }

    /** Marks the Opportunity as Error when the job that attached it ended on an unhandled exception. */
    public class JobFinalizer implements System.Finalizer {
        private final Id opportunityId;
        private final String step;

        public JobFinalizer(Id opportunityId, String step) {
            this.opportunityId = opportunityId;
            this.step = step;
        }

        public void execute(System.FinalizerContext ctx) {
            if (ctx.getResult() == System.ParentJobResult.UNHANDLED_EXCEPTION) {
                Exception e = ctx.getException();
                fail(opportunityId, step + ' failed: ' + (e == null ? 'unknown error' : e.getMessage()));
            }
        }
    }
}
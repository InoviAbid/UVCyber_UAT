/**
 * Syncs the UVC offerings catalog (uvc_services.json in SharePoint) into RFx_Offering__c and
 * RFx_Catalog_Text__c. Read-only towards SharePoint: only GraphClient.resolveShareLink and
 * downloadContent (GET) are used. Mock mode reads the RFx_Mock_Catalog static resource.
 *
 * Run flow (spec 5.2 / 11):
 *  runNow (initiating transaction): take the singleton LOCK row (Run_Key__c = 'LOCK') with a token, insert a
 *  Running log row holding the token, enqueue this class through RfxJobs.enqueue.
 *  Queueable: all callouts first (resolve, compare hash with the last Success, download, re-read and require
 *  the same non-blank hash, retry once), then parse and guard (no DML yet), then one final all-or-nothing
 *  transaction: savepoint, re-check the token (a stale worker writes nothing), upsert offerings and company
 *  texts in user mode, deactivate missing offerings, map owners, set the log row Success and release the lock.
 *  Every terminal path releases the lock by token; a DML failure rolls back to the savepoint and is logged.
 *  CatalogFinalizer logs the run Failed and releases the lock when the job dies on an unhandled exception.
 *
 * The Queueable is the inner class Job: the platform refuses System.enqueueJob for a class that implements
 * Queueable together with another system interface (Schedulable) ("Queueable cannot be implemented with
 * other system interfaces"), so the scheduled class and the queued job are separate types.
 *
 * Schedule: one CronTrigger named JOB_NAME built from RFx_Settings.Catalog_Sync_Hours__c (applySchedule),
 * re-applied after every scheduled run so a changed setting takes effect then.
 */
public with sharing class RfxCatalogSync implements Schedulable {
    public static final String JOB_NAME = 'RFx catalog sync';
    public static final String LOCK_KEY = 'LOCK';
    public static final Integer LOCK_MINUTES = 30;
    public static final Integer SEARCH_TEXT_MAX = 20000;
    /** Lifecycle_Status__c of an offering deactivated because it is no longer in the file. */
    public static final String REMOVED_FROM_FILE = 'removed from file';
    public static final Integer MESSAGE_MAX = 10000;
    public static final String DAILY_CRON = '0 0 3 * * ?';
    private static final Set<Integer> HOURLY_STEPS = new Set<Integer>{ 1, 2, 3, 4, 6, 8, 12 };
    private static final String MOCK_RESOURCE = 'RFx_Mock_Catalog';

    @TestVisible
    static Source source; // null = default (mock: static resource; real: Graph GET calls)
    @TestVisible
    static Boolean failAfterOfferings = false;
    @TestVisible
    static Boolean crashUnhandled = false;
    @TestVisible
    static Boolean failScheduleChange = false;

    /** Where the file comes from. The default reads Graph (GET only) or, in mock mode, the static resource. */
    public interface Source {
        GraphClient.DriveItem item();
        Blob content(GraphClient.DriveItem it);
    }

    public class SyncException extends Exception {}

    // ---------- Entry points ----------

    /**
     * Starts a sync now: takes the lock, inserts a Running log row and enqueues the job.
     * @return the log row Id, or null when another sync holds an unexpired lock
     */
    public static Id runNow() {
        Datetime now = Datetime.now();
        String newToken = acquireLock(now);
        if (newToken == null) {
            return null;
        }
        RFx_Catalog_Sync__c log = new RFx_Catalog_Sync__c(Status__c = 'Running', Started__c = now, Lock_Owner__c = newToken);
        Database.insert(log, AccessLevel.USER_MODE);
        RfxJobs.enqueue(new Job(log.Id, newToken), null);
        return log.Id;
    }

    /** Scheduled run: start a sync, then re-apply the schedule from the current setting. */
    public void execute(SchedulableContext ctx) {
        Id logId = runNow();
        try {
            applySchedule();
        } catch (Exception e) {
            // Only applySchedule's failure is caught: the sync started above must not be rolled back, and the
            // current trigger stays. The problem is recorded on this run's log row (kept by an Unchanged/Success end).
            String note = 'Schedule not changed: ' + e.getMessage();
            System.debug(LoggingLevel.WARN, note);
            if (logId != null) {
                Database.update(new RFx_Catalog_Sync__c(Id = logId, Message__c = safeMessage(note)), AccessLevel.USER_MODE);
            }
        }
    }

    // ---------- Schedule ----------

    /**
     * Replaces the CronTrigger named JOB_NAME. 24 = daily 03:00; 1, 2, 3, 4, 6, 8, 12 = every h hours.
     * @param hours sync interval
     * @throws SyncException for any other value (the existing trigger is left alone)
     */
    public static void schedule(Integer hours) {
        String cron = cronFor(hours);
        if (failScheduleChange) {
            throw new IllegalArgumentException('Simulated failure while replacing the trigger (test).');
        }
        for (CronTrigger ct : currentTriggers()) {
            System.abortJob(ct.Id);
        }
        System.schedule(JOB_NAME, cron, new RfxCatalogSync());
    }

    /** Reads Catalog_Sync_Hours__c and replaces the trigger only when the wanted cron differs. */
    public static void applySchedule() {
        Decimal hours = RfxSettings.catalogSyncHours();
        String cron = cronFor(hours);
        List<CronTrigger> existing = currentTriggers();
        if (existing.size() == 1 && existing[0].CronExpression == cron) {
            return;
        }
        schedule(hours.intValue());
    }

    @TestVisible
    static String cronFor(Decimal hours) {
        if (hours == null || hours != hours.intValue()) {
            throw new SyncException('Catalog sync hours must be 24 or one of 1, 2, 3, 4, 6, 8, 12; got ' + hours + '.');
        }
        Integer h = hours.intValue();
        if (h == 24) {
            return DAILY_CRON;
        }
        if (HOURLY_STEPS.contains(h)) {
            return '0 0 */' + h + ' * * ?';
        }
        throw new SyncException('Catalog sync hours must be 24 or one of 1, 2, 3, 4, 6, 8, 12; got ' + h + '.');
    }

    private static List<CronTrigger> currentTriggers() {
        // System mode: CronTrigger is setup data for this class's own job, not user records.
        return [SELECT Id, CronExpression FROM CronTrigger WHERE CronJobDetail.Name = :JOB_NAME WITH SYSTEM_MODE];
    }

    // ---------- Lock ----------

    /**
     * Takes the LOCK row only if it is free or expired. Never writes before checking (SELECT ... FOR UPDATE).
     * Creates the row if missing; a concurrent insert (DUPLICATE_VALUE) is answered by re-querying.
     * @return the new owner token, or null when the lock is held and unexpired
     */
    @TestVisible
    static String acquireLock(Datetime now) {
        List<RFx_Catalog_Sync__c> rows = lockRows();
        if (rows.isEmpty()) {
            Database.SaveResult sr = Database.insert(new RFx_Catalog_Sync__c(Run_Key__c = LOCK_KEY), false, AccessLevel.USER_MODE);
            if (!sr.isSuccess()) {
                for (Database.Error err : sr.getErrors()) {
                    if (err.getStatusCode() != StatusCode.DUPLICATE_VALUE) {
                        throw new SyncException('Could not create the catalog sync lock: ' + err.getMessage());
                    }
                }
            }
            rows = lockRows();
        }
        RFx_Catalog_Sync__c lock = rows[0];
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
    static void releaseLock(String ownerToken) {
        if (String.isBlank(ownerToken)) {
            return;
        }
        List<RFx_Catalog_Sync__c> rows = lockRows();
        if (rows.isEmpty() || !ownerToken.equals(rows[0].Lock_Owner__c)) {
            return;
        }
        rows[0].Lock_Owner__c = null;
        rows[0].Lock_Expires__c = null;
        Database.update(rows[0], AccessLevel.USER_MODE);
    }

    /** True only if the token still owns an unexpired lock. Locks the row for the rest of the transaction. */
    @TestVisible
    static Boolean holdsLock(String ownerToken) {
        if (String.isBlank(ownerToken)) {
            return false;
        }
        List<RFx_Catalog_Sync__c> rows = lockRows();
        return !rows.isEmpty() && ownerToken.equals(rows[0].Lock_Owner__c)
            && rows[0].Lock_Expires__c != null && rows[0].Lock_Expires__c > Datetime.now();
    }

    private static List<RFx_Catalog_Sync__c> lockRows() {
        return [SELECT Id, Lock_Owner__c, Lock_Expires__c FROM RFx_Catalog_Sync__c
                WHERE Run_Key__c = :LOCK_KEY WITH USER_MODE LIMIT 1 FOR UPDATE];
    }

    /** Sets the run's own log row Failed with the message and releases the lock by token. */
    @TestVisible
    static void failRun(Id runLogId, String ownerToken, String message) {
        if (runLogId != null) {
            Database.update(new RFx_Catalog_Sync__c(Id = runLogId, Status__c = 'Failed', Message__c = safeMessage(message)), AccessLevel.USER_MODE);
        }
        releaseLock(ownerToken);
    }

    // ---------- Run ----------

    /** Runs one sync for the given Running log row with the token stored on it (tests). */
    @TestVisible
    static RFx_Catalog_Sync__c runInline(Id runLogId) {
        return runInline(runLogId, [SELECT Lock_Owner__c FROM RFx_Catalog_Sync__c WHERE Id = :runLogId WITH USER_MODE].Lock_Owner__c);
    }

    /**
     * Runs one sync for the given Running log row. The token is the one the job was created with (not re-read
     * from the editable log row); every lock check, release and failRun uses it. Returns the updated log row.
     */
    @TestVisible
    static RFx_Catalog_Sync__c runInline(Id runLogId, String ownerToken) {
        String priorNote = [SELECT Message__c FROM RFx_Catalog_Sync__c WHERE Id = :runLogId WITH USER_MODE].Message__c;
        RfxCatalogParser.Catalog cat;
        String hash;
        // Phase 1: callouts and parsing. No DML until every callout is done.
        try {
            Source src = currentSource();
            GraphClient.DriveItem item = src.item();
            hash = item == null ? null : item.quickXorHash;
            if (String.isNotBlank(hash) && hashKey(hash).equals(lastGoodHash())) {
                Database.update(new RFx_Catalog_Sync__c(Id = runLogId, Status__c = 'Unchanged', File_Hash__c = hashKey(hash),
                    Message__c = joinNotes(priorNote, 'The catalog file has not changed since the last successful sync.')), AccessLevel.USER_MODE);
                releaseLock(ownerToken);
                return reload(runLogId);
            }
            Blob body = src.content(item);
            GraphClient.DriveItem again = src.item();
            if (!sameHash(item, again)) {
                body = src.content(again);
                GraphClient.DriveItem third = src.item();
                if (!sameHash(again, third)) {
                    throw new SyncException('The catalog file changed while it was being read (or has no quickXorHash); try again later.');
                }
            }
            hash = again.quickXorHash;
            cat = RfxCatalogParser.parse(body.toString());
            body = null;
        } catch (Exception e) {
            failRun(runLogId, ownerToken, 'Catalog sync failed before any change: ' + e.getMessage());
            return reload(runLogId);
        }

        // Phase 2: guards (reads only).
        Map<String, RFx_Offering__c> existing = existingOfferings();
        String refusal = guard(cat, existing.values());
        if (refusal != null) {
            failRun(runLogId, ownerToken, 'Catalog sync refused, nothing changed: ' + refusal);
            return reload(runLogId);
        }

        // Phase 3: one all-or-nothing write.
        Savepoint sp = Database.setSavepoint();
        try {
            if (!holdsLock(ownerToken)) {
                failRun(runLogId, ownerToken, lostLockMessage(ownerToken));
                return reload(runLogId);
            }
            write(runLogId, ownerToken, hash, cat, existing, priorNote);
        } catch (Exception e) {
            Database.rollback(sp);
            failRun(runLogId, ownerToken, 'Catalog sync failed and was rolled back: ' + e.getMessage());
        }
        return reload(runLogId);
    }

    private static Source currentSource() {
        if (source != null) {
            return source;
        }
        return RfxSettings.useMockGraph() ? (Source) new MockSource() : (Source) new GraphSource(RfxSettings.catalogFileUrl());
    }

    private static Boolean sameHash(GraphClient.DriveItem a, GraphClient.DriveItem b) {
        return a != null && b != null && String.isNotBlank(a.quickXorHash) && a.quickXorHash.equals(b.quickXorHash);
    }

    /** Why holdsLock failed: our own lock ran out (nobody took it) or another run owns it now. */
    private static String lostLockMessage(String ownerToken) {
        List<RFx_Catalog_Sync__c> rows = lockRows();
        if (!rows.isEmpty() && ownerToken != null && ownerToken.equals(rows[0].Lock_Owner__c)) {
            return 'Catalog sync lock expired before the run committed (over ' + LOCK_MINUTES + ' minutes); nothing was written.';
        }
        return 'Catalog sync superseded: another sync took the lock; nothing was written.';
    }

    /**
     * Rejected offering keys for log text: only keys that pass wouldScrub are listed; the rest are counted.
     * (The parser rejects an offering for a price-like key or name, and keeps the raw key either way.)
     */
    @TestVisible
    static String rejectedNote(List<String> rejected) {
        if (rejected == null || rejected.isEmpty()) {
            return null;
        }
        List<String> shown = new List<String>();
        Integer withheld = 0;
        for (String key : rejected) {
            if (RfxCatalogParser.wouldScrub(key)) {
                withheld++;
            } else {
                shown.add(key);
            }
        }
        List<String> parts = new List<String>();
        if (!shown.isEmpty()) {
            parts.add(String.join(shown, ', '));
        }
        if (withheld > 0) {
            parts.add(withheld + (withheld == 1 ? ' key' : ' keys') + ' withheld');
        }
        return String.join(parts, '; ');
    }

    private static String joinNotes(String first, String second) {
        return String.isBlank(first) ? second : first + '\n' + second;
    }

    /**
     * What File_Hash__c stores and the Unchanged check compares: the file's quickXorHash plus the parser version,
     * so a parser or field allow-list change re-applies an unchanged file.
     */
    @TestVisible
    static String hashKey(String quickXorHash) {
        return quickXorHash + '|' + RfxCatalogParser.PARSER_VERSION;
    }

    /** File_Hash__c of the latest successful run log row (never the LOCK row). */
    private static String lastGoodHash() {
        List<RFx_Catalog_Sync__c> rows = [SELECT File_Hash__c FROM RFx_Catalog_Sync__c WHERE Status__c = 'Success' AND Run_Key__c = null
                                          WITH USER_MODE ORDER BY Started__c DESC NULLS LAST, Name DESC LIMIT 1];
        return rows.isEmpty() ? null : rows[0].File_Hash__c;
    }

    private static Map<String, RFx_Offering__c> existingOfferings() {
        Map<String, RFx_Offering__c> byKey = new Map<String, RFx_Offering__c>();
        for (RFx_Offering__c o : [SELECT Id, Offering_Id__c, Active__c FROM RFx_Offering__c WITH USER_MODE]) {
            byKey.put(o.Offering_Id__c, o);
        }
        return byKey;
    }

    /** Returns why the file is refused, or null. */
    @TestVisible
    static String guard(RfxCatalogParser.Catalog cat, List<RFx_Offering__c> existing) {
        if (cat.schemaVersion == null || !cat.schemaVersion.startsWith('4.')) {
            return 'schema_version must start with "4." (got "' + (RfxCatalogParser.wouldScrub(cat.schemaVersion) ? '?' : cat.schemaVersion) + '").';
        }
        if (cat.offerings.isEmpty()) {
            return 'the file has no usable offerings' + (cat.rejected.isEmpty() ? '.' : ' (skipped for price-like text: ' + rejectedNote(cat.rejected) + ').');
        }
        Set<String> activeNow = new Set<String>();
        for (RfxCatalogParser.Offering o : cat.offerings) {
            if (isActive(o)) {
                activeNow.add(o.id);
            }
        }
        Integer before = 0;
        Integer stay = 0;
        for (RFx_Offering__c r : existing) {
            if (r.Active__c) {
                before++;
                if (activeNow.contains(r.Offering_Id__c)) {
                    stay++;
                }
            }
        }
        if (before > 0 && stay * 2 < before) {
            return 'only ' + stay + ' of ' + before + ' active offerings would stay active (fewer than half).';
        }
        return null;
    }

    private static Boolean isActive(RfxCatalogParser.Offering o) {
        return o.lifecycleStatus == 'active';
    }

    private static void write(Id runLogId, String ownerToken, String hash, RfxCatalogParser.Catalog cat,
                              Map<String, RFx_Offering__c> existing, String priorNote) {
        Datetime now = Datetime.now();
        List<String> notes = new List<String>();
        if (String.isNotBlank(priorNote)) {
            notes.add(priorNote);
        }
        Map<String, Integer> lengths = fieldLengths();
        OwnerMap owners = new OwnerMap(cat.offerings);

        List<RFx_Offering__c> upserts = new List<RFx_Offering__c>();
        Set<String> inFile = new Set<String>();
        List<String> tooLong = new List<String>();
        Integer created = 0;
        Integer updated = 0;
        Integer active = 0;
        Integer deactivated = 0;
        for (RfxCatalogParser.Offering o : cat.offerings) {
            if (o.id.length() > lengths.get('Offering_Id__c')) {
                tooLong.add(o.id.left(40) + '...');
                continue;
            }
            inFile.add(o.id);
            RFx_Offering__c prior = existing.get(o.id);
            Boolean nowActive = isActive(o);
            if (prior == null) {
                created++;
            } else {
                updated++;
                if (prior.Active__c && !nowActive) {
                    deactivated++;
                }
            }
            if (nowActive) {
                active++;
            }
            upserts.add(toRecord(o, nowActive, owners, lengths, now));
        }
        List<RFx_Offering__c> toDeactivate = new List<RFx_Offering__c>();
        for (RFx_Offering__c r : existing.values()) {
            if (!inFile.contains(r.Offering_Id__c) && r.Active__c) {
                toDeactivate.add(new RFx_Offering__c(Id = r.Id, Active__c = false, Lifecycle_Status__c = REMOVED_FROM_FILE));
                deactivated++;
            }
        }

        Database.upsert(upserts, RFx_Offering__c.Offering_Id__c, true, AccessLevel.USER_MODE);
        if (failAfterOfferings) {
            throw new SyncException('Simulated failure after the offering upsert (test).');
        }
        if (!toDeactivate.isEmpty()) {
            Database.update(toDeactivate, true, AccessLevel.USER_MODE);
        }
        List<RFx_Catalog_Text__c> texts = new List<RFx_Catalog_Text__c>();
        for (String key : cat.companyTexts.keySet()) {
            texts.add(new RFx_Catalog_Text__c(Name = key.left(80), Key__c = key, Text__c = cat.companyTexts.get(key).left(10000), Last_Synced__c = now));
        }
        if (!texts.isEmpty()) {
            Database.upsert(texts, RFx_Catalog_Text__c.Key__c, true, AccessLevel.USER_MODE);
        }

        if (!cat.rejected.isEmpty()) {
            notes.add('Skipped offerings (price-like text in the key or name): ' + rejectedNote(cat.rejected) + '.');
        }
        if (!tooLong.isEmpty()) {
            notes.add('Skipped offerings with a key longer than 80 characters: ' + String.join(tooLong, ', ') + '.');
        }
        List<String> disagree = lifecycleDisagreements(cat);
        if (!disagree.isEmpty()) {
            notes.add('Lifecycle status and retired events disagree for: ' + String.join(disagree, ', ') + '.');
        }
        if (!owners.ambiguous.isEmpty()) {
            List<String> names = new List<String>(owners.ambiguous);
            names.sort();
            notes.add('Owner name matches more than one active user, Owner User left empty: ' + String.join(names, ', ') + '.');
        }

        Database.update(new RFx_Catalog_Sync__c(Id = runLogId, Status__c = 'Success', File_Hash__c = hashKey(hash),
            Offerings_Read__c = cat.offerings.size() + cat.rejected.size(), Active_Count__c = active,
            Created_Count__c = created, Updated_Count__c = updated, Deactivated_Count__c = deactivated,
            Price_Removed__c = cat.priceRemoved, Message__c = notes.isEmpty() ? null : safeMessage(String.join(notes, '\n'))),
            AccessLevel.USER_MODE);
        releaseLock(ownerToken);
    }

    private static RFx_Offering__c toRecord(RfxCatalogParser.Offering o, Boolean nowActive, OwnerMap owners,
                                            Map<String, Integer> lengths, Datetime now) {
        RFx_Offering__c r = new RFx_Offering__c(Offering_Id__c = o.id);
        for (String api : RfxCatalogParser.OFFERING_FIELDS.values()) {
            r.put(api, fit(o.fields.get(api), lengths.get(api))); // absent values clear old ones
        }
        if (r.Name == null) {
            r.Name = o.id.left(80);
        }
        r.Active__c = nowActive;
        r.Lifecycle_Status__c = fit(o.lifecycleStatus, lengths.get('Lifecycle_Status__c'));
        r.Catalog_Version__c = fit(o.version, lengths.get('Catalog_Version__c'));
        r.Catalog_Updated__c = o.updated;
        r.Owner_Name__c = fit(o.owner, lengths.get('Owner_Name__c'));
        r.Owner_User__c = owners.userFor(o.owner);
        r.Price_Text_Removed__c = o.priceTextRemoved;
        r.Last_Synced__c = now;
        r.Search_Text__c = searchText(o);
        return r;
    }

    /** Name, short name, aliases, description, concept, method; capped at 20,000 characters. */
    @TestVisible
    static String searchText(RfxCatalogParser.Offering o) {
        List<String> parts = new List<String>();
        for (String api : new List<String>{ 'Name', 'Short_Name__c', 'Aliases__c', 'Description__c', 'Service_Concept__c', 'Methodology__c' }) {
            String v = o.fields.get(api);
            if (String.isNotBlank(v)) {
                parts.add(v);
            }
        }
        return parts.isEmpty() ? null : String.join(parts, '\n').left(SEARCH_TEXT_MAX);
    }

    private static List<String> lifecycleDisagreements(RfxCatalogParser.Catalog cat) {
        List<String> ids = new List<String>();
        for (RfxCatalogParser.Offering o : cat.offerings) {
            Boolean retiredEvent = cat.retiredEventIds.contains(o.id);
            Boolean retiredStatus = o.lifecycleStatus == 'retired';
            if (retiredEvent != retiredStatus) {
                ids.add(o.id);
            }
        }
        ids.sort();
        return ids;
    }

    private static Map<String, Integer> fieldLengths() {
        Map<String, Integer> out = new Map<String, Integer>();
        Map<String, Schema.SObjectField> fields = Schema.SObjectType.RFx_Offering__c.fields.getMap();
        for (String api : fields.keySet()) {
            Schema.DescribeFieldResult d = fields.get(api).getDescribe();
            out.put(d.getName(), d.getLength());
        }
        return out;
    }

    private static String fit(String value, Integer length) {
        return value == null || length == null || length == 0 ? value : value.left(length);
    }

    /** Log text is built from checked values; as a last guard, a message with price-like text is withheld. */
    private static String safeMessage(String message) {
        if (message == null) {
            return null;
        }
        if (RfxCatalogParser.wouldScrub(message)) {
            return 'Details withheld: the message contained price-like text.';
        }
        return message.left(MESSAGE_MAX);
    }

    private static RFx_Catalog_Sync__c reload(Id runLogId) {
        return [SELECT Id, Status__c, Message__c, File_Hash__c, Offerings_Read__c, Active_Count__c, Created_Count__c,
                       Updated_Count__c, Deactivated_Count__c, Price_Removed__c, Lock_Owner__c
                FROM RFx_Catalog_Sync__c WHERE Id = :runLogId WITH USER_MODE];
    }

    // ---------- Owners ----------

    /**
     * Owner text to User: exact Name match with exactly one active user. "A and B" maps A (full text kept in
     * Owner Name). Names matching several active users stay unmapped and are listed in the log.
     */
    private with sharing class OwnerMap {
        final Map<String, Id> idByName = new Map<String, Id>();
        final Set<String> ambiguous = new Set<String>();

        OwnerMap(List<RfxCatalogParser.Offering> offerings) {
            Set<String> names = new Set<String>();
            for (RfxCatalogParser.Offering o : offerings) {
                String n = firstOwner(o.owner);
                if (n != null) {
                    names.add(n);
                }
            }
            if (names.isEmpty()) {
                return;
            }
            Map<String, List<Id>> found = new Map<String, List<Id>>();
            for (User u : [SELECT Id, Name FROM User WHERE IsActive = true AND Name IN :names WITH USER_MODE]) {
                if (!names.contains(u.Name)) {
                    continue; // SOQL IN is case-insensitive; the match must be exact
                }
                if (!found.containsKey(u.Name)) {
                    found.put(u.Name, new List<Id>());
                }
                found.get(u.Name).add(u.Id);
            }
            for (String n : found.keySet()) {
                if (found.get(n).size() == 1) {
                    idByName.put(n, found.get(n)[0]);
                } else {
                    ambiguous.add(n);
                }
            }
        }

        Id userFor(String owner) {
            String n = firstOwner(owner);
            return n == null ? null : idByName.get(n);
        }
    }

    @TestVisible
    static String firstOwner(String owner) {
        if (String.isBlank(owner)) {
            return null;
        }
        String first = owner.split('(?i)\\s+(and|&)\\s+')[0].trim();
        return String.isBlank(first) ? null : first;
    }

    // ---------- Sources ----------

    /** Real mode: Graph GET calls only (resolveShareLink, downloadContent). */
    private with sharing class GraphSource implements Source {
        private final String url;
        private final GraphClient graph = new GraphClient();

        GraphSource(String url) {
            if (String.isBlank(url)) {
                throw new SyncException('RFx Settings Catalog File URL is not set.');
            }
            this.url = url;
        }

        public GraphClient.DriveItem item() {
            return graph.resolveShareLink(url);
        }

        public Blob content(GraphClient.DriveItem it) {
            return graph.downloadContent(it.driveId, it.id, it.size);
        }
    }

    /** Mock mode: the RFx_Mock_Catalog static resource; its hash is a digest of the body. */
    private with sharing class MockSource implements Source {
        private Blob body;

        private Blob body() {
            if (body == null) {
                // System mode: the packaged mock fixture, not user data.
                body = [SELECT Body FROM StaticResource WHERE Name = :MOCK_RESOURCE WITH SYSTEM_MODE LIMIT 1].Body;
            }
            return body;
        }

        public GraphClient.DriveItem item() {
            GraphClient.DriveItem d = new GraphClient.DriveItem();
            d.id = MOCK_RESOURCE;
            d.name = 'uvc_services.json';
            d.size = body().size();
            d.quickXorHash = 'mock-' + EncodingUtil.base64Encode(Crypto.generateDigest('SHA-256', body()));
            return d;
        }

        public Blob content(GraphClient.DriveItem it) {
            return body();
        }
    }

    // ---------- Queueable ----------

    /** The queued sync for one Running log row and its lock token. */
    public class Job implements Queueable, Database.AllowsCallouts {
        private final Id logId;
        private final String token;

        public Job(Id logId, String token) {
            this.logId = logId;
            this.token = token;
        }

        /** Attaches CatalogFinalizer (real async only), then runs the sync. */
        public void execute(QueueableContext ctx) {
            if (ctx != null) {
                System.attachFinalizer(new CatalogFinalizer(logId, token));
            }
            if (crashUnhandled) {
                throw new SyncException('Simulated unhandled failure (test).');
            }
            runInline(logId, token);
        }
    }

    // ---------- Finalizer ----------

    /** Logs the run Failed and releases the lock (by token) when the job ends on an unhandled exception. */
    public class CatalogFinalizer implements System.Finalizer {
        private final Id logId;
        private final String token;

        public CatalogFinalizer(Id logId, String token) {
            this.logId = logId;
            this.token = token;
        }

        public void execute(System.FinalizerContext ctx) {
            if (ctx.getResult() == System.ParentJobResult.UNHANDLED_EXCEPTION) {
                Exception e = ctx.getException();
                failRun(logId, token, 'Catalog sync stopped on an unhandled error: ' + (e == null ? 'unknown error' : e.getMessage()));
            }
        }
    }
}
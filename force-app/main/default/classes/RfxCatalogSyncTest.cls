@IsTest
private class RfxCatalogSyncTest {
    private static final List<String> ACTIVE_IDS = new List<String>{ 'off_a', 'off_b', 'off_d', 'off_e', 'off_g' };
    private static final List<String> STORED_IDS = new List<String>{ 'off_a', 'off_b', 'off_c', 'off_d', 'off_e', 'off_g' };

    /** Fixed file: a list of hashes answered in order by item() (the last one repeats), and a body. */
    private class StubSource implements RfxCatalogSync.Source {
        List<String> hashes;
        String body;
        Boolean throwOnItem = false;
        Integer itemCalls = 0;
        Integer contentCalls = 0;

        StubSource(String body, List<String> hashes) {
            this.body = body;
            this.hashes = hashes;
        }

        public GraphClient.DriveItem item() {
            if (throwOnItem) {
                throw new GraphClient.GraphException('Simulated Graph outage NOT_FOUND');
            }
            GraphClient.DriveItem d = new GraphClient.DriveItem();
            d.id = 'item1';
            d.driveId = 'drive1';
            d.size = body.length();
            d.quickXorHash = hashes[Math.min(itemCalls, hashes.size() - 1)];
            itemCalls++;
            return d;
        }

        public Blob content(GraphClient.DriveItem it) {
            contentCalls++;
            return Blob.valueOf(body);
        }
    }

    /** Records every request; answers the share lookup, the /content 302 and the redirected download. */
    private class Recorder implements HttpCalloutMock {
        List<HttpRequest> requests = new List<HttpRequest>();
        String body;

        public HttpResponse respond(HttpRequest req) {
            requests.add(req);
            HttpResponse res = new HttpResponse();
            String ep = req.getEndpoint();
            if (ep.contains('/shares/') && ep.contains('/driveItem')) {
                res.setStatusCode(200);
                res.setBody(JSON.serialize(new Map<String, Object>{
                    'id' => 'ITEM1', 'name' => 'uvc_services.json', 'size' => body.length(),
                    'parentReference' => new Map<String, Object>{ 'driveId' => 'DRIVE1', 'id' => 'PARENT' },
                    'file' => new Map<String, Object>{ 'hashes' => new Map<String, Object>{ 'quickXorHash' => 'qx1=' } }
                }));
            } else if (ep.endsWith('/content')) {
                res.setStatusCode(302);
                res.setHeader('Location', 'https://uvcyber.sharepoint.com/download/abc');
            } else if (ep == 'https://uvcyber.sharepoint.com/download/abc') {
                res.setStatusCode(200);
                res.setBody(body);
            } else {
                res.setStatusCode(404);
                res.setBody('{}');
            }
            return res;
        }
    }

    @TestSetup
    static void setup() {
        RfxTestData.grantRunner();
    }

    // ---------- helpers ----------

    private static User me() {
        return new User(Id = UserInfo.getUserId());
    }

    private static String fixture() {
        return [SELECT Body FROM StaticResource WHERE Name = 'RFx_Mock_Catalog'].Body.toString();
    }

    private static Map<String, Object> fixtureMap() {
        return (Map<String, Object>) JSON.deserializeUntyped(fixture());
    }

    private static Map<String, Object> offeringsOf(Map<String, Object> file) {
        return (Map<String, Object>) file.get('offerings');
    }

    private static void setLifecycle(Map<String, Object> file, List<String> ids, String status) {
        for (String id : ids) {
            ((Map<String, Object>) offeringsOf(file).get(id)).put('lifecycle_status', status);
        }
    }

    private static String catalogJson(String schema, Map<String, Object> offerings) {
        return JSON.serialize(new Map<String, Object>{
            'schema_version' => schema,
            'company' => new Map<String, Object>{ 'proposal_disclaimer' => 'Disclaimer text.' },
            'offerings' => offerings
        });
    }

    private static Map<String, Object> offering(String name, String lifecycle, String owner) {
        return new Map<String, Object>{ 'nm' => name, 'lifecycle_status' => lifecycle, 'owner' => owner, 'desc' => name + ' description.' };
    }

    private static void drain() {
        Integer guard = 0;
        while (!RfxJobs.heldInTest.isEmpty() && guard++ < 10) {
            RfxJobs.heldInTest.remove(0).execute(null);
        }
    }

    /** One complete sync as the runner (runNow + the held queueable). */
    private static RFx_Catalog_Sync__c run(RfxCatalogSync.Source s) {
        RfxCatalogSync.source = s;
        Id logId;
        System.runAs(me()) {
            logId = RfxCatalogSync.runNow();
            Assert.isNotNull(logId, 'runNow should take a free lock');
            drain();
        }
        return log(logId);
    }

    private static RFx_Catalog_Sync__c runFixture(String hash) {
        return run(new StubSource(fixture(), new List<String>{ hash }));
    }

    private static RFx_Catalog_Sync__c log(Id logId) {
        return [SELECT Id, Status__c, Message__c, File_Hash__c, Offerings_Read__c, Active_Count__c, Created_Count__c,
                       Updated_Count__c, Deactivated_Count__c, Price_Removed__c, Lock_Owner__c
                FROM RFx_Catalog_Sync__c WHERE Id = :logId];
    }

    private static RFx_Catalog_Sync__c lockRow() {
        List<RFx_Catalog_Sync__c> rows = [SELECT Id, Lock_Owner__c, Lock_Expires__c FROM RFx_Catalog_Sync__c WHERE Run_Key__c = 'LOCK'];
        return rows.isEmpty() ? null : rows[0];
    }

    private static Map<String, RFx_Offering__c> offerings() {
        Map<String, RFx_Offering__c> out = new Map<String, RFx_Offering__c>();
        for (RFx_Offering__c o : [SELECT Id, Name, Offering_Id__c, Active__c, Description__c, Last_Synced__c, Lifecycle_Status__c,
                                         Owner_Name__c, Owner_User__c, Search_Text__c, Price_Text_Removed__c, Short_Name__c, Aliases__c
                                  FROM RFx_Offering__c]) {
            out.put(o.Offering_Id__c, o);
        }
        return out;
    }

    private static String snapshot() {
        return JSON.serialize([SELECT Id, Name, Offering_Id__c, Active__c, Description__c, Last_Synced__c, Lifecycle_Status__c
                               FROM RFx_Offering__c ORDER BY Offering_Id__c])
            + JSON.serialize([SELECT Id, Key__c, Text__c, Last_Synced__c FROM RFx_Catalog_Text__c ORDER BY Key__c]);
    }

    private static List<User> makeUsers(List<String> fullNames) {
        Id profileId = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1].Id;
        List<User> users = new List<User>();
        Integer i = 0;
        String stamp = String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        for (String fullName : fullNames) {
            String alias = 'rfxc' + i;
            users.add(new User(FirstName = fullName.substringBefore(' '), LastName = fullName.substringAfter(' '),
                Username = 'rfxcatalog' + i + '.' + stamp + '@example.com.test', Email = 'rfxcatalog' + i + '@example.com',
                Alias = alias, ProfileId = profileId, TimeZoneSidKey = 'America/New_York', LocaleSidKey = 'en_US',
                EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US'));
            i++;
        }
        System.runAs(me()) {
            insert users;
        }
        return users;
    }

    // ---------- first run, pricing ----------

    @IsTest
    static void firstRunCreatesRecords() {
        RFx_Catalog_Sync__c l = runFixture('h1');
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        Map<String, RFx_Offering__c> byId = offerings();
        Assert.areEqual(new Set<String>(STORED_IDS), byId.keySet(), 'six stored offerings (off_f rejected)');
        for (String id : ACTIVE_IDS) {
            Assert.isTrue(byId.get(id).Active__c, id + ' active');
        }
        Assert.isFalse(byId.get('off_c').Active__c, 'off_c retired');
        Assert.areEqual('Alpha Service', byId.get('off_a').Name);
        Assert.isTrue(byId.get('off_a').Search_Text__c.contains('Alpha desc text.'), byId.get('off_a').Search_Text__c);
        Assert.isTrue(byId.get('off_a').Search_Text__c.contains('Alpha meth text.'));
        Assert.isTrue(byId.get('off_a').Search_Text__c.startsWith('Alpha Service'));

        RfxCatalogParser.Catalog cat = RfxCatalogParser.parse(fixture());
        Set<String> keys = new Set<String>();
        for (RFx_Catalog_Text__c t : [SELECT Key__c FROM RFx_Catalog_Text__c]) {
            keys.add(t.Key__c);
        }
        Assert.areEqual(cat.companyTexts.keySet(), keys, 'one text per company key present');
        Assert.isTrue(keys.contains('marketing.mission'));

        Assert.areEqual(6, l.Created_Count__c);
        Assert.areEqual(0, l.Updated_Count__c);
        Assert.areEqual(5, l.Active_Count__c);
        Assert.areEqual(0, l.Deactivated_Count__c);
        Assert.areEqual(7, l.Offerings_Read__c, 'six stored + one rejected');
        Assert.areEqual(cat.priceRemoved, l.Price_Removed__c);
        Assert.isTrue(l.Message__c.contains('off_f'), 'rejected offering listed: ' + l.Message__c);
        Assert.areEqual('h1|' + RfxCatalogParser.PARSER_VERSION, l.File_Hash__c, 'quickXorHash plus parser version');
        Assert.isNull(lockRow().Lock_Owner__c, 'lock released');
    }

    @IsTest
    static void noPricingStored() {
        runFixture('h1');
        List<String> forbidden = new List<String>{ 'sku_', 'NEWPRICE', '$9,999', '$3.3', 'USD 100', 'USD 5,000', 'PRICINGNOTE',
            'PXFACTOR', 'UPSELL', 'COMMERCIAL-ALPHA', 'ICP-ALPHA', 'INVOICING', 'OSS-PRICING', 'VALUE-PROP', 'Service $500', 'Ada $5' };
        List<SObject> rows = new List<SObject>();
        for (SObjectType t : new List<SObjectType>{ RFx_Offering__c.SObjectType, RFx_Catalog_Text__c.SObjectType, RFx_Catalog_Sync__c.SObjectType }) {
            List<String> fields = new List<String>(t.getDescribe().fields.getMap().keySet());
            rows.addAll(Database.query('SELECT ' + String.join(fields, ',') + ' FROM ' + t.getDescribe().getName()));
        }
        Integer checked = 0;
        for (SObject r : rows) {
            for (Object v : r.getPopulatedFieldsAsMap().values()) {
                if (!(v instanceof String)) {
                    continue;
                }
                String s = (String) v;
                checked++;
                for (String f : forbidden) {
                    Assert.isFalse(s.contains(f), 'stored value contains "' + f + '": ' + s);
                }
                Assert.isFalse(RfxCatalogParser.wouldScrub(s), 'stored value matches a price pattern: ' + s);
            }
        }
        Assert.isTrue(checked > 50, 'values were checked: ' + checked);
        RFx_Offering__c d = offerings().get('off_d');
        Assert.isTrue(d.Price_Text_Removed__c, 'off_d had its $3.3 million sentence removed');
        Assert.isNull(offerings().get('off_g').Owner_Name__c, 'price-like owner stored empty');
    }

    // ---------- hash, removal, guards ----------

    @IsTest
    static void unchangedHashStops() {
        runFixture('h1');
        Datetime past = Datetime.newInstanceGmt(2020, 1, 1);
        RFx_Offering__c a = offerings().get('off_a');
        update new RFx_Offering__c(Id = a.Id, Last_Synced__c = past);
        StubSource again = new StubSource(fixture(), new List<String>{ 'h1' });
        RFx_Catalog_Sync__c l = run(again);
        Assert.areEqual('Unchanged', l.Status__c);
        Assert.areEqual(0, again.contentCalls, 'no download when unchanged');
        Assert.areEqual(past, offerings().get('off_a').Last_Synced__c, 'offering not touched');
        Assert.isNull(lockRow().Lock_Owner__c);
    }

    @IsTest
    static void lockRowNeverCountsAsLastGoodRun() {
        // The org's LOCK row carries Status 'Success' with no Started__c or File_Hash__c; it must not hide the real last run.
        insert new RFx_Catalog_Sync__c(Run_Key__c = 'LOCK', Status__c = 'Success');
        Assert.areEqual('Success', runFixture('h1').Status__c);
        RFx_Catalog_Sync__c l = runFixture('h1');
        Assert.areEqual('Unchanged', l.Status__c, l.Message__c);
        Assert.areEqual(RfxCatalogSync.hashKey('h1'), l.File_Hash__c);
    }

    @IsTest
    static void parserVersionChangeReappliesSameFile() {
        // A last good run recorded with another parser version (here: the pre-version format) is not Unchanged.
        insert new RFx_Catalog_Sync__c(Status__c = 'Success', File_Hash__c = 'h1', Started__c = Datetime.now().addHours(-1));
        RFx_Catalog_Sync__c l = runFixture('h1');
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        Assert.areEqual(6, [SELECT COUNT() FROM RFx_Offering__c], 'file re-applied');
        Assert.areEqual('Unchanged', runFixture('h1').Status__c, 'same file, same parser version');
    }

    @IsTest
    static void removedOfferingIsDeactivatedNotDeleted() {
        runFixture('h1');
        Account acc = new Account(Name = 'Catalog test account');
        insert acc;
        Opportunity opp = new Opportunity(Name = 'Catalog test RFP', AccountId = acc.Id, StageName = 'Lead/Qualification',
            CloseDate = Date.today().addDays(30), Sector__c = 'SLED');
        insert opp;
        Id offA = offerings().get('off_a').Id;
        RFx_Question__c q = new RFx_Question__c(Opportunity__c = opp.Id, Question_Text__c = 'Describe Alpha.', Offering__c = offA);
        insert q;

        Map<String, Object> file = fixtureMap();
        offeringsOf(file).remove('off_a');
        RFx_Catalog_Sync__c l = run(new StubSource(JSON.serialize(file), new List<String>{ 'h2' }));
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        RFx_Offering__c a = offerings().get('off_a');
        Assert.isNotNull(a, 'never deleted');
        Assert.isFalse(a.Active__c, 'deactivated');
        Assert.areEqual(RfxCatalogSync.REMOVED_FROM_FILE, a.Lifecycle_Status__c, 'missing from the file is recorded');
        Assert.areEqual('retired', offerings().get('off_c').Lifecycle_Status__c, 'present but retired keeps its file status');
        Assert.areEqual(1, l.Deactivated_Count__c);
        Assert.areEqual(offA, [SELECT Offering__c FROM RFx_Question__c WHERE Id = :q.Id].Offering__c, 'question keeps its lookup');
    }

    @IsTest
    static void badFileChangesNothing() {
        runFixture('h1');
        String before = snapshot();

        Map<String, Object> schema3 = fixtureMap();
        schema3.put('schema_version', '3');
        RFx_Catalog_Sync__c l = run(new StubSource(JSON.serialize(schema3), new List<String>{ 'h2' }));
        Assert.areEqual('Failed', l.Status__c);
        Assert.isTrue(l.Message__c.contains('schema_version'), l.Message__c);

        Map<String, Object> empty = fixtureMap();
        empty.put('offerings', new Map<String, Object>());
        l = run(new StubSource(JSON.serialize(empty), new List<String>{ 'h3' }));
        Assert.areEqual('Failed', l.Status__c);
        Assert.isTrue(l.Message__c.contains('no offerings'), l.Message__c);

        Map<String, Object> mass = fixtureMap();
        setLifecycle(mass, new List<String>{ 'off_b', 'off_d', 'off_e', 'off_g' }, 'retired');
        l = run(new StubSource(JSON.serialize(mass), new List<String>{ 'h4' }));
        Assert.areEqual('Failed', l.Status__c);
        Assert.isTrue(l.Message__c.contains('only 1 of 5'), l.Message__c);

        Assert.areEqual(before, snapshot(), 'records identical after refused files');
        Assert.isNull(lockRow().Lock_Owner__c);

        Map<String, Object> good = fixtureMap();
        ((Map<String, Object>) offeringsOf(good).get('off_a')).put('desc', 'Alpha new description.');
        l = run(new StubSource(JSON.serialize(good), new List<String>{ 'h5' }));
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        Assert.areEqual('Alpha new description.', offerings().get('off_a').Description__c);
    }

    @IsTest
    static void allOfferingsRejectedIsRefused() {
        runFixture('h1');
        String before = snapshot();
        Map<String, Object> onlyPriced = new Map<String, Object>{ 'off_x' => offering('Service $100', 'active', null) };
        RFx_Catalog_Sync__c l = run(new StubSource(catalogJson('4.0', onlyPriced), new List<String>{ 'h2' }));
        Assert.areEqual('Failed', l.Status__c);
        Assert.isTrue(l.Message__c.contains('no usable offerings'), l.Message__c);
        Assert.isTrue(l.Message__c.contains('off_x'), l.Message__c);
        Assert.areEqual(before, snapshot(), 'nothing deactivated');
    }

    @IsTest
    static void failureBeforeDmlIsLogged() {
        StubSource s = new StubSource(fixture(), new List<String>{ 'h1' });
        s.throwOnItem = true;
        RFx_Catalog_Sync__c l = run(s);
        Assert.areEqual('Failed', l.Status__c);
        Assert.isTrue(l.Message__c.contains('Simulated Graph outage'), l.Message__c);
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Offering__c]);
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Catalog_Text__c]);
        Assert.isNull(lockRow().Lock_Owner__c);
    }

    @IsTest
    static void dmlFailureRollsBack() {
        runFixture('h1');
        String before = snapshot();
        Map<String, Object> file = fixtureMap();
        offeringsOf(file).put('off_new', offering('November Service', 'active', null));
        ((Map<String, Object>) offeringsOf(file).get('off_a')).put('desc', 'Changed alpha.');
        RfxCatalogSync.failAfterOfferings = true;
        RFx_Catalog_Sync__c l = run(new StubSource(JSON.serialize(file), new List<String>{ 'h2' }));
        Assert.areEqual('Failed', l.Status__c);
        Assert.isTrue(l.Message__c.contains('rolled back'), l.Message__c);
        Assert.isFalse(offerings().containsKey('off_new'), 'new offering not persisted');
        Assert.areEqual(before, snapshot(), 'existing offerings unchanged');
        Assert.isNull(lockRow().Lock_Owner__c, 'lock released after rollback');
    }

    // ---------- owners, lifecycle ----------

    @IsTest
    static void ownerMapping() {
        List<User> users = makeUsers(new List<String>{ 'Zorvan Exactowner', 'Zorvan Twinowner', 'Zorvan Twinowner' });
        Map<String, Object> offs = new Map<String, Object>{
            'o_exact' => offering('Exact', 'active', 'Zorvan Exactowner'),
            'o_twin' => offering('Twin', 'active', 'Zorvan Twinowner'),
            'o_pair' => offering('Pair', 'active', 'Zorvan Exactowner and Somebody Else'),
            'o_none' => offering('None', 'active', 'Nobody Matchesthis')
        };
        RFx_Catalog_Sync__c l = run(new StubSource(catalogJson('4.1', offs), new List<String>{ 'h1' }));
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        Map<String, RFx_Offering__c> byId = offerings();
        Assert.areEqual(users[0].Id, byId.get('o_exact').Owner_User__c);
        Assert.isNull(byId.get('o_twin').Owner_User__c, 'two users with the name: empty');
        Assert.isTrue(l.Message__c.contains('Zorvan Twinowner'), l.Message__c);
        Assert.areEqual(users[0].Id, byId.get('o_pair').Owner_User__c, 'first name of "A and B"');
        Assert.areEqual('Zorvan Exactowner and Somebody Else', byId.get('o_pair').Owner_Name__c, 'full text kept');
        Assert.isNull(byId.get('o_none').Owner_User__c);
        Assert.areEqual('Nobody Matchesthis', byId.get('o_none').Owner_Name__c);
        Assert.areEqual('Zorvan Exactowner', RfxCatalogSync.firstOwner('Zorvan Exactowner & Other Person'));
        Assert.isNull(RfxCatalogSync.firstOwner('  '));
    }

    @IsTest
    static void logsLifecycleDisagreement() {
        RFx_Catalog_Sync__c l = runFixture('h1');
        Assert.isTrue(l.Message__c.contains('off_c'), 'retired without a retired event: ' + l.Message__c);
        String line = l.Message__c.substringAfter('disagree for:').substringBefore('\n');
        Assert.isFalse(line.contains('off_a'), 'active with a created event agrees: ' + line);
    }

    // ---------- sources ----------

    @IsTest
    static void onlyReadsFromSharePoint() {
        RfxCatalogSync.source = null;
        RfxSettings.mockGraphOverride = false;
        Recorder rec = new Recorder();
        rec.body = fixture();
        Test.setMock(HttpCalloutMock.class, rec);
        Id logId;
        System.runAs(me()) {
            logId = RfxCatalogSync.runNow();
            Test.startTest();
            drain();
            Test.stopTest();
        }
        RFx_Catalog_Sync__c l = log(logId);
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        Assert.areEqual(RfxCatalogSync.hashKey('qx1='), l.File_Hash__c);
        Assert.areEqual(6, [SELECT COUNT() FROM RFx_Offering__c], 'file parsed');
        Assert.areEqual(4, rec.requests.size(), 'resolve, content (302), redirected download, re-read');
        Boolean sawDownload = false;
        for (HttpRequest r : rec.requests) {
            String ep = r.getEndpoint();
            Assert.areEqual('GET', r.getMethod(), ep);
            Assert.isFalse(ep.contains('/copy'), ep);
            Assert.isFalse(ep.contains('/workbook'), ep);
            Assert.isFalse(ep.contains('$batch'), ep);
            sawDownload = sawDownload || ep == 'https://uvcyber.sharepoint.com/download/abc';
        }
        Assert.isTrue(sawDownload, 'followed the Location of the 302');
    }

    @IsTest
    static void mockModeUsesStaticResource() {
        RfxCatalogSync.source = null;
        RfxSettings.mockGraphOverride = true;
        Id logId;
        System.runAs(me()) {
            logId = RfxCatalogSync.runNow();
            drain();
        }
        RFx_Catalog_Sync__c l = log(logId);
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        Assert.isTrue(l.File_Hash__c.startsWith('mock-'), l.File_Hash__c);
        Assert.areEqual(6, [SELECT COUNT() FROM RFx_Offering__c]);
        // No HttpCalloutMock is set: any callout would have thrown and failed the run.
    }

    // ---------- lock ----------

    @IsTest
    static void lockNeverOverwritesBeforeChecking() {
        System.runAs(me()) {
            Assert.isNull(lockRow(), 'tests start without the org LOCK row');
            String a = RfxCatalogSync.acquireLock(Datetime.now());
            Assert.isNotNull(a);
            Assert.areEqual(1, [SELECT COUNT() FROM RFx_Catalog_Sync__c WHERE Run_Key__c = 'LOCK'], 'created once');
            Assert.isNull(RfxCatalogSync.acquireLock(Datetime.now()), 'held and unexpired');
            Assert.areEqual(a, lockRow().Lock_Owner__c, 'owner unchanged');
            Assert.areEqual(1, [SELECT COUNT() FROM RFx_Catalog_Sync__c WHERE Run_Key__c = 'LOCK'], 'no second LOCK row');
        }
    }

    @IsTest
    static void lockSemantics() {
        System.runAs(me()) {
            Datetime now = Datetime.now();
            String a = RfxCatalogSync.acquireLock(now);
            Assert.isNotNull(a);
            Assert.isTrue(RfxCatalogSync.holdsLock(a));
            Assert.isNull(RfxCatalogSync.acquireLock(now.addMinutes(29)), 'unexpired');
            String b = RfxCatalogSync.acquireLock(now.addMinutes(31));
            Assert.isNotNull(b, 'expired lock can be taken');
            Assert.areNotEqual(a, b);
            Assert.isFalse(RfxCatalogSync.holdsLock(a), 'old owner lost the lock');
            Assert.isTrue(RfxCatalogSync.holdsLock(b));
            Assert.isFalse(RfxCatalogSync.holdsLock(null));
        }
    }

    @IsTest
    static void staleWorkerIsSuperseded() {
        RfxCatalogSync.source = new StubSource(fixture(), new List<String>{ 'h1' });
        Id logId;
        String newer;
        System.runAs(me()) {
            logId = RfxCatalogSync.runNow();
            newer = RfxCatalogSync.acquireLock(Datetime.now().addMinutes(31)); // the first lock expired, another run took it
            drain();
        }
        RFx_Catalog_Sync__c l = log(logId);
        Assert.areEqual('Failed', l.Status__c);
        Assert.isTrue(l.Message__c.contains('superseded'), l.Message__c);
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Offering__c], 'stale worker wrote nothing');
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Catalog_Text__c]);
        Assert.areEqual(newer, lockRow().Lock_Owner__c, 'newer owner keeps the lock');
    }

    @IsTest
    static void everyTerminalPathReleases() {
        Assert.areEqual('Success', runFixture('h1').Status__c);
        Assert.isNull(lockRow().Lock_Owner__c, 'after Success');
        Assert.areEqual('Unchanged', runFixture('h1').Status__c);
        Assert.isNull(lockRow().Lock_Owner__c, 'after Unchanged');
        StubSource broken = new StubSource(fixture(), new List<String>{ 'h2' });
        broken.throwOnItem = true;
        Assert.areEqual('Failed', run(broken).Status__c);
        Assert.isNull(lockRow().Lock_Owner__c, 'after a pre-DML failure');
        RfxCatalogSync.failAfterOfferings = true;
        Assert.areEqual('Failed', runFixture('h3').Status__c);
        Assert.isNull(lockRow().Lock_Owner__c, 'after a DML failure');
        RfxCatalogSync.failAfterOfferings = false;

        Test.startTest();
        RfxCatalogSync.source = new StubSource(fixture(), new List<String>{ 'h4' });
        Id staleLog;
        String newer;
        Id otherLog;
        System.runAs(me()) {
            staleLog = RfxCatalogSync.runNow();
            String stale = lockRow().Lock_Owner__c;
            newer = RfxCatalogSync.acquireLock(Datetime.now().addMinutes(31));
            otherLog = [SELECT Id FROM RFx_Catalog_Sync__c WHERE Status__c = 'Success' LIMIT 1].Id;
            drain();
            Assert.areEqual(newer, lockRow().Lock_Owner__c, 'superseded run leaves the newer owner');
            RfxCatalogSync.releaseLock(stale);
            Assert.areEqual(newer, lockRow().Lock_Owner__c, 'old token cannot clear a newer lock');
        }
        Test.stopTest();
        Assert.areEqual('Failed', log(staleLog).Status__c);
        Assert.areEqual('Success', log(otherLog).Status__c, 'a mismatching run updates only its own row');
    }

    @IsTest
    static void runNowDoesNotDoubleStart() {
        RfxCatalogSync.source = new StubSource(fixture(), new List<String>{ 'h1' });
        System.runAs(me()) {
            Id first = RfxCatalogSync.runNow();
            Id second = RfxCatalogSync.runNow();
            Assert.isNotNull(first);
            Assert.isNull(second, 'second start refused while the first holds the lock');
            Assert.areEqual(1, RfxJobs.heldInTest.size(), 'one job enqueued');
            Assert.areEqual('Running', log(first).Status__c);
            Assert.areEqual(lockRow().Lock_Owner__c, log(first).Lock_Owner__c, 'token stored on the log row');
        }
    }

    @IsTest
    static void fileChangesBetweenReads() {
        StubSource twice = new StubSource(fixture(), new List<String>{ 'h1', 'h2', 'h3' });
        RFx_Catalog_Sync__c l = run(twice);
        Assert.areEqual('Failed', l.Status__c);
        Assert.isTrue(l.Message__c.contains('changed while it was being read'), l.Message__c);
        Assert.areEqual(2, twice.contentCalls, 'retried the download once');
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Offering__c]);

        StubSource once = new StubSource(fixture(), new List<String>{ 'h1', 'h2', 'h2' });
        l = run(once);
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        Assert.areEqual(RfxCatalogSync.hashKey('h2'), l.File_Hash__c, 'hash of the content that was parsed');

        StubSource blank = new StubSource(fixture(), new List<String>{ '' });
        l = run(blank);
        Assert.areNotEqual('Unchanged', l.Status__c, 'a blank hash is never unchanged');
        Assert.areEqual('Failed', l.Status__c, 'content cannot be bound to a blank hash');
        Assert.areEqual(2, blank.contentCalls, 'downloaded (not short-cut as unchanged)');
    }

    @IsTest
    static void secondUserCanSyncOverFirstUsersRecords() {
        User b = makeUsers(new List<String>{ 'Rfxsecond Runner' })[0];
        Id ps = [SELECT Id FROM PermissionSet WHERE Name = 'RFx_File_Runner'].Id;
        System.runAs(me()) {
            insert new PermissionSetAssignment(AssigneeId = b.Id, PermissionSetId = ps);
        }
        runFixture('h1');
        Id createdBy = [SELECT CreatedById FROM RFx_Offering__c WHERE Offering_Id__c = 'off_a'].CreatedById;
        Assert.areEqual(UserInfo.getUserId(), createdBy);

        Map<String, Object> file = fixtureMap();
        ((Map<String, Object>) offeringsOf(file).get('off_a')).put('desc', 'Updated by B.');
        RfxCatalogSync.source = new StubSource(JSON.serialize(file), new List<String>{ 'h2' });
        Id logId;
        System.runAs(b) {
            logId = RfxCatalogSync.runNow();
            drain();
        }
        Assert.areEqual('Success', log(logId).Status__c, log(logId).Message__c);
        RFx_Offering__c a = [SELECT Description__c, LastModifiedById FROM RFx_Offering__c WHERE Offering_Id__c = 'off_a'];
        Assert.areEqual('Updated by B.', a.Description__c);
        Assert.areEqual(b.Id, a.LastModifiedById);
    }

    // ---------- schedule ----------

    private static List<CronTrigger> triggers() {
        return [SELECT Id, CronExpression FROM CronTrigger WHERE CronJobDetail.Name = :RfxCatalogSync.JOB_NAME];
    }

    @IsTest
    static void applyScheduleFollowsSetting() {
        System.runAs(me()) {
            RfxSettings.catalogSyncHoursOverride = 24;
            RfxCatalogSync.applySchedule();
            List<CronTrigger> t = triggers();
            Assert.areEqual(1, t.size());
            Assert.areEqual('0 0 3 * * ?', t[0].CronExpression);
            Id first = t[0].Id;

            RfxCatalogSync.applySchedule();
            Assert.areEqual(first, triggers()[0].Id, 'unchanged setting: trigger not recreated');

            RfxSettings.catalogSyncHoursOverride = 6;
            RfxCatalogSync.applySchedule();
            t = triggers();
            Assert.areEqual(1, t.size(), 'still one trigger');
            Assert.areEqual('0 0 */6 * * ?', t[0].CronExpression);
            Id sixHourly = t[0].Id;

            RfxSettings.catalogSyncHoursOverride = 5;
            try {
                RfxCatalogSync.applySchedule();
                Assert.fail('5 hours is not supported');
            } catch (RfxCatalogSync.SyncException e) {
                Assert.isTrue(e.getMessage().contains('5'), e.getMessage());
            }
            Assert.areEqual(sixHourly, triggers()[0].Id, 'invalid value leaves the trigger');

            // The scheduled run starts a sync, then applies the changed setting.
            RfxSettings.catalogSyncHoursOverride = 12;
            RfxCatalogSync.source = new StubSource(fixture(), new List<String>{ 'h1' });
            new RfxCatalogSync().execute((SchedulableContext) null);
            Assert.areEqual(1, RfxJobs.heldInTest.size(), 'sync started');
            Assert.areEqual('0 0 */12 * * ?', triggers()[0].CronExpression);

            // An invalid setting during a scheduled run keeps the trigger and does not undo the started sync.
            drain(); // finish the started sync so the lock is free again
            Id twelve = triggers()[0].Id;
            RfxSettings.catalogSyncHoursOverride = 2.5;
            new RfxCatalogSync().execute((SchedulableContext) null);
            Assert.areEqual(twelve, triggers()[0].Id);
            Assert.areEqual(1, RfxJobs.heldInTest.size(), 'the sync started despite the invalid setting');
            Id heldLog = [SELECT Id FROM RFx_Catalog_Sync__c WHERE Status__c = 'Running' LIMIT 1].Id;
            Assert.isTrue(log(heldLog).Message__c.contains('Schedule not changed'), log(heldLog).Message__c);
        }
        RfxSettings.catalogSyncHoursOverride = null;
        Decimal fromSetting = RfxSettings.catalogSyncHours();
        Assert.isNotNull(fromSetting, 'the Default record (or 24) gives a value');
        RFx_Settings__mdt def = RFx_Settings__mdt.getInstance('Default');
        Decimal expected = def == null || def.Catalog_Sync_Hours__c == null ? 24 : def.Catalog_Sync_Hours__c;
        Assert.areEqual(expected, fromSetting);
    }

    @IsTest
    static void scheduleRejectsUnsupportedHours() {
        System.runAs(me()) {
            for (Integer bad : new List<Integer>{ 5, 0, 25, 7 }) {
                try {
                    RfxCatalogSync.schedule(bad);
                    Assert.fail(bad + ' should be rejected');
                } catch (RfxCatalogSync.SyncException e) {
                    Assert.isTrue(e.getMessage().contains(String.valueOf(bad)), e.getMessage());
                }
            }
            Assert.areEqual(0, triggers().size());
            RfxCatalogSync.schedule(24);
            Assert.areEqual('0 0 3 * * ?', triggers()[0].CronExpression);
            RfxCatalogSync.schedule(6);
            Assert.areEqual(1, triggers().size());
            Assert.areEqual('0 0 */6 * * ?', triggers()[0].CronExpression);
            Assert.areEqual('0 0 */1 * * ?', RfxCatalogSync.cronFor(1));
        }
    }

    @IsTest
    static void scheduleBoundary() {
        System.runAs(me()) {
            RfxCatalogSync.schedule(24);
            RfxCatalogSync.schedule(24);
            Assert.areEqual(1, triggers().size(), 'one trigger named JOB_NAME');
            RfxSettings.catalogSyncHoursOverride = 24;
            RfxCatalogSync.source = new StubSource(fixture(), new List<String>{ 'h1' });
            new RfxCatalogSync().execute((SchedulableContext) null);
            Assert.areEqual(1, RfxJobs.heldInTest.size(), 'scheduled execute starts a sync through RfxJobs.enqueue');
            Assert.isTrue(RfxJobs.heldInTest[0] instanceof RfxCatalogSync.Job);
            Assert.areEqual(1, triggers().size());
        }
    }

    // ---------- finalizer ----------

    @IsTest
    static void finalizerRunsAfterUnhandledFailure() {
        Id logId;
        String token;
        System.runAs(me()) {
            logId = RfxCatalogSync.runNow(); // takes the lock and inserts the Running row (held job discarded)
            RfxJobs.heldInTest.clear();
            token = lockRow().Lock_Owner__c;
            RfxCatalogSync.crashUnhandled = true;
            Test.startTest();
            System.enqueueJob(new RfxCatalogSync.Job(logId, token));
            try {
                Test.stopTest();
            } catch (Exception e) {
                // The platform may surface the job's unhandled exception here; the finalizer still runs.
                Assert.isTrue(e.getMessage().contains('Simulated unhandled'), e.getMessage());
            }
        }
        RFx_Catalog_Sync__c l = log(logId);
        Assert.areEqual('Failed', l.Status__c, 'finalizer logged the failure');
        Assert.isTrue(l.Message__c.contains('unhandled'), l.Message__c);
        Assert.isNull(lockRow().Lock_Owner__c, 'finalizer released the lock');
    }

    /**
     * The finalizer body is just failRun(logId, token, message); this covers its token check directly.
     */
    @IsTest
    static void failRunIsTokenChecked() {
        System.runAs(me()) {
            Id oldLog = RfxCatalogSync.runNow();
            String oldToken = lockRow().Lock_Owner__c;
            String newer = RfxCatalogSync.acquireLock(Datetime.now().addMinutes(31));
            RFx_Catalog_Sync__c other = new RFx_Catalog_Sync__c(Status__c = 'Running', Lock_Owner__c = newer);
            insert other;
            RfxCatalogSync.failRun(oldLog, oldToken, 'x');
            Assert.areEqual('Failed', log(oldLog).Status__c);
            Assert.areEqual('x', log(oldLog).Message__c);
            Assert.areEqual('Running', log(other.Id).Status__c, 'other run untouched');
            Assert.areEqual(newer, lockRow().Lock_Owner__c, 'newer owner keeps the lock');
            RfxCatalogSync.failRun(other.Id, newer, 'y');
            Assert.isNull(lockRow().Lock_Owner__c, 'own token releases');
        }
    }

    // ---------- review fixes ----------

    @IsTest
    static void rejectedKeysAreWithheldNotes() {
        Map<String, Object> offs = new Map<String, Object>{
            'sku_x' => offering('Plain Name', 'active', null),
            'off_named' => offering('Svc $5', 'active', null),
            'off_ok' => offering('Fine Service', 'retired', null),
            'off_live' => offering('Live Service', 'active', null)
        };
        RFx_Catalog_Sync__c l = run(new StubSource(catalogJson('4.0', offs), new List<String>{ 'h1' }));
        Assert.areEqual('Success', l.Status__c, l.Message__c);
        Assert.isFalse(l.Message__c.contains('Details withheld'), 'notes survive: ' + l.Message__c);
        Assert.isTrue(l.Message__c.contains('off_named'), 'clean key of a rejected offering listed: ' + l.Message__c);
        Assert.isTrue(l.Message__c.contains('1 key withheld'), l.Message__c);
        Assert.isTrue(l.Message__c.contains('disagree for: off_ok'), 'other notes kept: ' + l.Message__c);
        Assert.isFalse(l.Message__c.contains('sku_'), l.Message__c);
        Assert.isFalse(RfxCatalogParser.wouldScrub(l.Message__c), l.Message__c);
        Assert.areEqual(new Set<String>{ 'off_ok', 'off_live' }, offerings().keySet(), 'rejected offerings not stored');

        Map<String, Object> onlyRejected = new Map<String, Object>{
            'sku_y' => offering('Plain', 'active', null),
            'off_p' => offering('Priced $9', 'active', null)
        };
        l = run(new StubSource(catalogJson('4.0', onlyRejected), new List<String>{ 'h2' }));
        Assert.areEqual('Failed', l.Status__c);
        Assert.isTrue(l.Message__c.contains('no usable offerings'), 'refusal reason kept: ' + l.Message__c);
        Assert.isTrue(l.Message__c.contains('off_p'), l.Message__c);
        Assert.isTrue(l.Message__c.contains('1 key withheld'), l.Message__c);
        Assert.isFalse(l.Message__c.contains('sku_'), l.Message__c);
        Assert.areEqual('a; 2 keys withheld', RfxCatalogSync.rejectedNote(new List<String>{ 'a', 'sku_b', 'sku_c' }));
        Assert.isNull(RfxCatalogSync.rejectedNote(new List<String>()));
    }

    @IsTest
    static void hashCompareIsCaseSensitive() {
        Assert.areEqual('Success', runFixture('abcD=').Status__c);
        RFx_Catalog_Sync__c l = runFixture('ABCD=');
        Assert.areEqual('Success', l.Status__c, 'a hash differing only in case is a change');
        Assert.areEqual(RfxCatalogSync.hashKey('ABCD='), l.File_Hash__c);
        StubSource mixed = new StubSource(fixture(), new List<String>{ 'xY1', 'XY1', 'xy1' });
        l = run(mixed);
        Assert.areEqual('Failed', l.Status__c, 'case-only differences between reads do not bind the content');
    }

    @IsTest
    static void jobUsesItsOwnToken() {
        RfxCatalogSync.source = new StubSource(fixture(), new List<String>{ 'h1' });
        Id logId;
        System.runAs(me()) {
            logId = RfxCatalogSync.runNow();
            update new RFx_Catalog_Sync__c(Id = logId, Lock_Owner__c = 'edited-by-someone');
            drain();
        }
        RFx_Catalog_Sync__c l = log(logId);
        Assert.areEqual('Success', l.Status__c, 'the job checked and released with its own token: ' + l.Message__c);
        Assert.isNull(lockRow().Lock_Owner__c, 'released');
    }

    @IsTest
    static void expiredLockIsReportedDistinctly() {
        RfxCatalogSync.source = new StubSource(fixture(), new List<String>{ 'h1' });
        Id logId;
        System.runAs(me()) {
            logId = RfxCatalogSync.runNow();
            RFx_Catalog_Sync__c lock = lockRow();
            update new RFx_Catalog_Sync__c(Id = lock.Id, Lock_Expires__c = Datetime.now().addMinutes(-1));
            drain();
        }
        RFx_Catalog_Sync__c l = log(logId);
        Assert.areEqual('Failed', l.Status__c);
        Assert.isTrue(l.Message__c.contains('lock expired before the run committed'), l.Message__c);
        Assert.isFalse(l.Message__c.contains('superseded'), l.Message__c);
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Offering__c], 'nothing written');
        Assert.isNull(lockRow().Lock_Owner__c, 'own expired lock released');
    }

    @IsTest
    static void scheduleFailureDoesNotUndoTheStartedSync() {
        System.runAs(me()) {
            RfxCatalogSync.schedule(24);
            Id daily = triggers()[0].Id;
            RfxSettings.catalogSyncHoursOverride = 6;
            RfxCatalogSync.failScheduleChange = true;
            RfxCatalogSync.source = new StubSource(fixture(), new List<String>{ 'h1' });
            new RfxCatalogSync().execute((SchedulableContext) null);
            Assert.areEqual(1, RfxJobs.heldInTest.size(), 'runNow kept its job');
            Assert.areEqual(daily, triggers()[0].Id, 'existing trigger kept');
            Assert.areEqual(1, triggers().size());
            Id logId = [SELECT Id FROM RFx_Catalog_Sync__c WHERE Status__c = 'Running' LIMIT 1].Id;
            Assert.isTrue(log(logId).Message__c.contains('Schedule not changed'), log(logId).Message__c);
            Assert.isNotNull(lockRow().Lock_Owner__c, 'lock still held by the started run');
            drain();
            RFx_Catalog_Sync__c l = log(logId);
            Assert.areEqual('Success', l.Status__c, l.Message__c);
            Assert.isTrue(l.Message__c.contains('Schedule not changed'), 'note kept after the run: ' + l.Message__c);
        }
    }
}
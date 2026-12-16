@IsTest
private class RfxTaggerTest {
    private class StubRaw implements RfxPrompts.RawGenerator {
        public List<String> prompts = new List<String>();
        public String reply;
        public StubRaw(String reply) {
            this.reply = reply;
        }
        public String generate(String prompt) {
            prompts.add(prompt);
            return reply;
        }
    }

    private static void insertOffering() {
        insert new RFx_Offering__c(Name = 'Offering off_a', Offering_Id__c = 'off_a', Active__c = true, Search_Text__c = 'zzzz');
    }

    @IsTest
    static void promptListsNumberedCollapsedQuestions() {
        insertOffering();
        RfxOfferingTagger t = new RfxOfferingTagger();
        String list1 = t.offeringList();
        String p = RfxOfferingTagger.buildPrompt(new List<String>{ 'a\nb | c', 'x'.repeat(900) }, list1);
        List<String> lines = p.split('\n');
        Assert.areEqual('Questions, one per line as "itemRef | question":', lines[0]);
        Assert.areEqual('1 | a b / c', lines[1]);
        Assert.areEqual('2 | ' + 'x'.repeat(500), lines[2]);
        Assert.isTrue(p.contains(list1));
        Assert.isTrue(p.contains('off_a'));
        Assert.isTrue(p.contains('Offering list, one "id: name" per line:'));
        Assert.isTrue(p.contains('Do not force a match'));
    }

    @IsTest
    static void tagReturnsIdsByIndex() {
        StubRaw raw = new StubRaw('[{"itemRef":"1","offeringIds":["off_a"]},{"itemRef":"2","offeringIds":[]}]');
        RfxPrompts.rawStub = raw;
        Map<Integer, List<String>> r = new RfxOfferingTagger().tag(new List<String>{ 'q1', 'q2' });
        Assert.areEqual(2, r.size());
        Assert.areEqual(new List<String>{ 'off_a' }, r.get(1));
        Assert.areEqual(new List<String>(), r.get(2));
        Assert.areEqual(1, raw.prompts.size());
    }

    @IsTest
    static void tagSkipsMissingAndUnknownItems() {
        RfxPrompts.rawStub = new StubRaw('[{"itemRef":"1","offeringIds":["off_a"]},{"itemRef":"99","offeringIds":["off_a"]}]');
        Map<Integer, List<String>> r = new RfxOfferingTagger().tag(new List<String>{ 'q1', 'q2', 'q3' });
        Assert.areEqual(new Set<Integer>{ 1 }, r.keySet());
    }

    @IsTest
    static void tagTreatsMissingOrNonListIdsAsNotReturned() {
        RfxPrompts.rawStub = new StubRaw('[{"itemRef":"1"},{"itemRef":"2","offeringIds":"off_a"}]');
        Map<Integer, List<String>> r = new RfxOfferingTagger().tag(new List<String>{ 'q1', 'q2' });
        Assert.isTrue(r.isEmpty());
    }

    private class EchoRaw implements RfxPrompts.RawGenerator {
        public List<String> prompts = new List<String>();
        public String generate(String prompt) {
            prompts.add(prompt);
            List<String> items = new List<String>();
            Integer n = 0;
            for (String line : prompt.split('\n')) {
                if (line.startsWith('Offering list')) {
                    break;
                }
                if (line.contains(' | ') && !line.startsWith('Questions')) {
                    n++;
                    items.add('{"itemRef":"' + line.substringBefore(' | ') + '","offeringIds":["off_a"]}');
                }
            }
            return '[' + String.join(items, ',') + ']';
        }
    }

    @IsTest
    static void tagCapsCallsAtTwoBatches() {
        EchoRaw raw = new EchoRaw();
        RfxPrompts.rawStub = raw;
        List<String> texts = new List<String>();
        for (Integer i = 1; i <= 85; i++) {
            texts.add('question ' + i);
        }
        Map<Integer, List<String>> r = new RfxOfferingTagger().tag(texts);
        Assert.areEqual(2, raw.prompts.size());
        for (String p : raw.prompts) {
            Assert.isTrue(p.contains('\n1 | question '), 'each prompt numbers from 1');
        }
        Assert.isTrue(raw.prompts[1].contains('\n1 | question 41'));
        Assert.areEqual(80, r.size());
        for (Integer i = 1; i <= 80; i++) {
            Assert.isTrue(r.containsKey(i), 'key ' + i);
        }
        for (Integer i = 81; i <= 85; i++) {
            Assert.isFalse(r.containsKey(i), 'key ' + i);
        }
    }

    @IsTest
    static void tagThrowsOnBadReply() {
        RfxPrompts.rawStub = new StubRaw('sorry');
        try {
            new RfxOfferingTagger().tag(new List<String>{ 'q1' });
            Assert.fail('expected PromptException');
        } catch (RfxPrompts.PromptException e) {
            Assert.isNotNull(e.getMessage());
        }
    }

    @IsTest
    static void generateRawWithoutStubThrowsInTests() {
        try {
            RfxPrompts.generateRaw('hi');
            Assert.fail('expected PromptException');
        } catch (RfxPrompts.PromptException e) {
            Assert.isTrue(e.getMessage().contains('rawStub'));
        }
    }

    @IsTest
    static void rawTextOfReadsGeneratedText() {
        Assert.areEqual('hi', RfxPrompts.rawTextOf('{"Code200":{"generation":{"generatedText":"hi"}}}'));
        for (String bad : new List<String>{ '{}', 'nope', '{"Code200":{"generation":{"generatedText":" "}}}' }) {
            try {
                RfxPrompts.rawTextOf(bad);
                Assert.fail('expected PromptException for ' + bad);
            } catch (RfxPrompts.PromptException e) {
                Assert.isNotNull(e.getMessage());
            }
        }
    }

    @IsTest
    static void rawRequestCarriesModelAndPrompt() {
        aiplatform.ModelsAPI.createGenerations_Request req = RfxPrompts.rawRequest('hello');
        Assert.areEqual('sfdc_ai__DefaultGPT4Omni', req.modelName);
        Assert.areEqual('hello', req.body.prompt);
    }

    // ---------- Retag (Task 5) ----------

    @TestSetup
    static void setupRunner() {
        RfxTestData.grantRunner();
    }

    private static Opportunity seedOpp(String status, Id ownerId) {
        Account a = new Account(Name = 'Retag test account');
        insert a;
        Opportunity o = new Opportunity(Name = 'Retag RFP', AccountId = a.Id, StageName = 'Lead/Qualification',
            CloseDate = Date.today().addDays(30), Sector__c = 'SLED', RFx_Status__c = status);
        if (ownerId != null) {
            o.OwnerId = ownerId;
        }
        insert o;
        return o;
    }

    private static List<RFx_Question__c> seedQuestions(Id oppId, Integer n) {
        List<RFx_Question__c> qs = new List<RFx_Question__c>();
        for (Integer i = 1; i <= n; i++) {
            qs.add(new RFx_Question__c(Opportunity__c = oppId, Item_Ref__c = 'q' + i, Question_Text__c = 'question text ' + i,
                Answer_Type__c = 'Free text', Status__c = 'New', Offering_Source__c = 'Fallback', Topic__c = 'Other',
                Answer_Location__c = '{"sheet":"S","answer":"D' + i + '"}'));
        }
        insert qs;
        return qs;
    }

    private static RFx_Offering__c insertOffering(String key, Id owner) {
        RFx_Offering__c o = new RFx_Offering__c(Name = 'Offering ' + key, Offering_Id__c = key, Active__c = true, Search_Text__c = 'zzzz',
            Owner_User__c = owner, Escalate_When__c = 'Escalate ' + key);
        insert o;
        return o;
    }

    private static void drain() {
        Integer guard = 0;
        while (!RfxJobs.heldInTest.isEmpty() && guard++ < 20) {
            RfxJobs.heldInTest.remove(0).execute(null);
        }
    }

    private static RfxFiles.Result retagAction(Id oppId) {
        RfxFiles.Request r = new RfxFiles.Request();
        r.opportunityId = oppId;
        r.action = 'retag';
        return RfxFiles.run(new List<RfxFiles.Request>{ r })[0];
    }

    private static Opportunity oppRow(Id oppId) {
        return [SELECT RFx_Status__c, RFx_Last_Error__c, RFx_Progress__c FROM Opportunity WHERE Id = :oppId];
    }

    private static Map<String, RFx_Question__c> byRef(Id oppId) {
        Map<String, RFx_Question__c> m = new Map<String, RFx_Question__c>();
        for (RFx_Question__c q : [SELECT Id, Item_Ref__c, Status__c, Topic__c, Question_Text__c, Offering__c, Offering_2__c, Offering_Source__c,
                                  Assigned_SME__c, Escalate_When__c FROM RFx_Question__c WHERE Opportunity__c = :oppId]) {
            m.put(q.Item_Ref__c, q);
        }
        return m;
    }

    private static User makeUser(String alias, List<String> permissionSets) {
        User u = new User(FirstName = 'Retag', LastName = alias, Alias = alias, Email = alias + '@example.invalid',
            Username = 'rfx.' + alias + '.' + System.currentTimeMillis() + '@example.invalid',
            ProfileId = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1].Id,
            TimeZoneSidKey = 'America/New_York', LocaleSidKey = 'en_US', LanguageLocaleKey = 'en_US', EmailEncodingKey = 'UTF-8');
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert u;
            for (String ps : permissionSets) {
                insert new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = :ps].Id);
            }
        }
        return u;
    }

    /** Replies for every numbered question line with the given ids, and runs an optional edit before replying. */
    private virtual class EditingRaw implements RfxPrompts.RawGenerator {
        public Integer calls = 0;
        public String idsJson = '["off_a"]';
        public virtual void beforeReply() {
        }
        public String generate(String prompt) {
            calls++;
            beforeReply();
            List<String> items = new List<String>();
            for (String line : prompt.split('\n')) {
                if (line.startsWith('Offering list')) {
                    break;
                }
                if (line.contains(' | ') && !line.startsWith('Questions')) {
                    items.add('{"itemRef":"' + line.substringBefore(' | ') + '","offeringIds":' + idsJson + '}');
                }
            }
            return '[' + String.join(items, ',') + ']';
        }
    }

    @IsTest
    static void retagFixesFallbackQuestions() {
        RFx_Offering__c off = insertOffering('off_a', UserInfo.getUserId());
        Opportunity o = seedOpp('Items ready', null);
        seedQuestions(o.Id, 3);
        RfxPrompts.rawStub = new EditingRaw();
        RfxFiles.Result started;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            started = retagAction(o.Id);
        }
        Assert.isTrue(started.success, started.message);
        Assert.areEqual('Retagging 3 question(s). RFx Status returns to "Items ready" when finished.', started.message);
        Assert.areEqual('Reading', oppRow(o.Id).RFx_Status__c);
        Assert.areEqual('0 of 1 batches done', oppRow(o.Id).RFx_Progress__c);
        drain();
        Assert.areEqual('Items ready', oppRow(o.Id).RFx_Status__c);
        Assert.areEqual('Retagged 3 question(s); 0 still on fallback.', oppRow(o.Id).RFx_Last_Error__c);
        for (RFx_Question__c q : byRef(o.Id).values()) {
            Assert.areEqual(off.Id, q.Offering__c);
            Assert.areEqual('AI', q.Offering_Source__c);
            Assert.areEqual(UserInfo.getUserId(), q.Assigned_SME__c);
            Assert.areEqual('Escalate off_a', q.Escalate_When__c);
        }
    }

    @IsTest
    static void retagLeavesWorkedQuestionsAlone() {
        insertOffering('off_a', UserInfo.getUserId());
        RFx_Offering__c offB = insertOffering('off_b', null);
        Opportunity o = seedOpp('Items ready', null);
        List<RFx_Question__c> qs = seedQuestions(o.Id, 3);
        update new List<RFx_Question__c>{
            new RFx_Question__c(Id = qs[1].Id, Status__c = 'Drafted', Offering__c = offB.Id),
            new RFx_Question__c(Id = qs[2].Id, Offering_Source__c = 'AI', Offering__c = offB.Id)
        };
        EditingRaw raw = new EditingRaw();
        RfxPrompts.rawStub = raw;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Assert.isTrue(retagAction(o.Id).success);
        }
        drain();
        Assert.areEqual(1, raw.calls);
        Map<String, RFx_Question__c> m = byRef(o.Id);
        Assert.areEqual('AI', m.get('q1').Offering_Source__c);
        Assert.areNotEqual(offB.Id, m.get('q1').Offering__c);
        Assert.areEqual(offB.Id, m.get('q2').Offering__c);
        Assert.areEqual('Fallback', m.get('q2').Offering_Source__c);
        Assert.areEqual('Drafted', m.get('q2').Status__c);
        Assert.areEqual(offB.Id, m.get('q3').Offering__c);
        Assert.areEqual('AI', m.get('q3').Offering_Source__c);
        Assert.areEqual('Retagged 1 question(s); 0 still on fallback.', oppRow(o.Id).RFx_Last_Error__c);
    }

    private class ConcurrentEditRaw extends EditingRaw {
        public List<Id> ids;
        public Id otherOffering;
        public override void beforeReply() {
            List<RFx_Question__c> edits = new List<RFx_Question__c>();
            edits.add(new RFx_Question__c(Id = ids[0], Status__c = 'Drafted'));
            edits.add(new RFx_Question__c(Id = ids[1], Offering__c = otherOffering));
            edits.add(new RFx_Question__c(Id = ids[2], Question_Text__c = 'edited text'));
            edits.add(new RFx_Question__c(Id = ids[3], Topic__c = 'Legal and Contractual'));
            edits.add(new RFx_Question__c(Id = ids[4], Escalate_When__c = 'edited escalation'));
            edits.add(new RFx_Question__c(Id = ids[5], Item_Ref__c = 'edited-ref'));
            update edits;
        }
    }

    @IsTest
    static void retagSkipsRowsChangedDuringTheCall() {
        insertOffering('off_a', UserInfo.getUserId());
        RFx_Offering__c offB = insertOffering('off_b', null);
        Opportunity o = seedOpp('Items ready', null);
        List<RFx_Question__c> qs = seedQuestions(o.Id, 12);
        ConcurrentEditRaw raw = new ConcurrentEditRaw();
        raw.otherOffering = offB.Id;
        raw.ids = new List<Id>();
        for (RFx_Question__c q : [SELECT Id FROM RFx_Question__c WHERE Opportunity__c = :o.Id ORDER BY CreatedDate, Id]) {
            raw.ids.add(q.Id);
        }
        RfxPrompts.rawStub = raw;
        Map<Id, String> refById = new Map<Id, String>();
        for (RFx_Question__c q : qs) {
            refById.put(q.Id, q.Item_Ref__c);
        }
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Assert.isTrue(retagAction(o.Id).success);
        }
        drain();
        Map<Id, RFx_Question__c> byId = new Map<Id, RFx_Question__c>([SELECT Id, Status__c, Topic__c, Question_Text__c, Offering__c,
            Offering_Source__c, Escalate_When__c, Item_Ref__c FROM RFx_Question__c WHERE Opportunity__c = :o.Id]);
        RFx_Question__c drafted = byId.get(raw.ids[0]);
        Assert.areEqual('Drafted', drafted.Status__c);
        Assert.areEqual('Fallback', drafted.Offering_Source__c);
        Assert.areEqual(offB.Id, byId.get(raw.ids[1]).Offering__c);
        Assert.areEqual('Fallback', byId.get(raw.ids[1]).Offering_Source__c);
        Assert.areEqual('edited text', byId.get(raw.ids[2]).Question_Text__c);
        Assert.areEqual('Fallback', byId.get(raw.ids[2]).Offering_Source__c);
        Assert.areEqual('Legal and Contractual', byId.get(raw.ids[3]).Topic__c);
        Assert.areEqual('Fallback', byId.get(raw.ids[3]).Offering_Source__c);
        Assert.areEqual('edited escalation', byId.get(raw.ids[4]).Escalate_When__c);
        Assert.areEqual('Fallback', byId.get(raw.ids[4]).Offering_Source__c);
        Assert.areEqual('edited-ref', byId.get(raw.ids[5]).Item_Ref__c);
        Assert.areEqual('AI', byId.get(raw.ids[5]).Offering_Source__c, 'unrelated field does not block the retag');
        for (Integer i = 6; i < 12; i++) {
            Assert.areEqual('AI', byId.get(raw.ids[i]).Offering_Source__c);
        }
        Assert.areEqual('Retagged 7 question(s); 4 still on fallback.', oppRow(o.Id).RFx_Last_Error__c);
        Integer left = [SELECT COUNT() FROM RFx_Question__c WHERE Opportunity__c = :o.Id AND Status__c = 'New' AND Offering_Source__c = 'Fallback'];
        Assert.areEqual(4, left);
        RfxPanelController.State s;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            s = RfxPanelController.getState(o.Id);
        }
        Assert.areEqual(left, s.fallbackCount);
    }

    @IsTest
    static void retagInvalidOnlyIdsStayFallback() {
        RFx_Offering__c off = insertOffering('off_a', UserInfo.getUserId());
        Opportunity o = seedOpp('Items ready', null);
        seedQuestions(o.Id, 2);
        List<Id> ordered = new List<Id>();
        for (RFx_Question__c q : [SELECT Id FROM RFx_Question__c WHERE Opportunity__c = :o.Id ORDER BY CreatedDate, Id]) {
            ordered.add(q.Id);
        }
        RfxPrompts.rawStub = new StubRaw('[{"itemRef":"1","offeringIds":["general"]},{"itemRef":"2","offeringIds":["general","off_a"]}]');
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Assert.isTrue(retagAction(o.Id).success);
        }
        drain();
        Map<Id, RFx_Question__c> m = new Map<Id, RFx_Question__c>([SELECT Id, Offering__c, Offering_Source__c FROM RFx_Question__c]);
        Assert.areEqual('Fallback', m.get(ordered[0]).Offering_Source__c);
        Assert.areEqual('AI', m.get(ordered[1]).Offering_Source__c);
        Assert.areEqual(off.Id, m.get(ordered[1]).Offering__c);
        Assert.areEqual('Retagged 1 question(s); 1 still on fallback.', oppRow(o.Id).RFx_Last_Error__c);
    }

    @IsTest
    static void retagRunsAsRunner() {
        insertOffering('off_a', UserInfo.getUserId());
        User runner = makeUser('rtrun', new List<String>{ 'RFx_File_Runner', 'RFx_User' });
        Opportunity o = seedOpp('Items ready', runner.Id);
        seedQuestions(o.Id, 3);
        RfxPrompts.rawStub = new EditingRaw();
        System.runAs(runner) {
            RfxFiles.Result r = retagAction(o.Id);
            Assert.isTrue(r.success, r.message);
            drain();
        }
        Assert.areEqual('Items ready', oppRow(o.Id).RFx_Status__c, oppRow(o.Id).RFx_Last_Error__c);
        Assert.areEqual('Retagged 3 question(s); 0 still on fallback.', oppRow(o.Id).RFx_Last_Error__c);
        for (RFx_Question__c q : byRef(o.Id).values()) {
            Assert.areEqual('AI', q.Offering_Source__c);
            Assert.areEqual(UserInfo.getUserId(), q.Assigned_SME__c);
        }
    }

    @IsTest
    static void retagFailureKeepsFallbackAndReturnsToItemsReady() {
        insertOffering('off_a', null);
        Opportunity o = seedOpp('Items ready', null);
        seedQuestions(o.Id, 3);
        RfxPrompts.rawStub = new StubRaw('sorry, no json');
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Assert.isTrue(retagAction(o.Id).success);
        }
        drain();
        Assert.areEqual('Items ready', oppRow(o.Id).RFx_Status__c);
        Assert.areEqual('Retagged 0 question(s); 3 still on fallback.', oppRow(o.Id).RFx_Last_Error__c);
        for (RFx_Question__c q : byRef(o.Id).values()) {
            Assert.areEqual('Fallback', q.Offering_Source__c);
        }
    }

    @IsTest
    static void retagBatchesOver40() {
        insertOffering('off_a', null);
        Opportunity o = seedOpp('Items ready', null);
        seedQuestions(o.Id, 85);
        EditingRaw raw = new EditingRaw();
        RfxPrompts.rawStub = raw;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Assert.isTrue(retagAction(o.Id).success);
        }
        Assert.areEqual('0 of 3 batches done', oppRow(o.Id).RFx_Progress__c);
        RfxJobs.heldInTest.remove(0).execute(null);
        Assert.areEqual('1 of 3 batches done', oppRow(o.Id).RFx_Progress__c);
        Assert.areEqual('Reading', oppRow(o.Id).RFx_Status__c);
        RfxJobs.heldInTest.remove(0).execute(null);
        Assert.areEqual('2 of 3 batches done', oppRow(o.Id).RFx_Progress__c);
        RfxJobs.heldInTest.remove(0).execute(null);
        Assert.isNull(oppRow(o.Id).RFx_Progress__c);
        Assert.areEqual('Items ready', oppRow(o.Id).RFx_Status__c);
        Assert.areEqual('Retagged 85 question(s); 0 still on fallback.', oppRow(o.Id).RFx_Last_Error__c);
        Assert.areEqual(3, raw.calls);
        Assert.isTrue(RfxJobs.heldInTest.isEmpty());
        Assert.areEqual(85, [SELECT COUNT() FROM RFx_Question__c WHERE Offering_Source__c = 'AI']);
    }

    @IsTest
    static void retagRefusedUnlessItemsReady() {
        insertOffering('off_a', null);
        Opportunity o = seedOpp('Drafting', null);
        seedQuestions(o.Id, 2);
        for (String status : new List<String>{ 'Drafting', 'Reading' }) {
            update new Opportunity(Id = o.Id, RFx_Status__c = status);
            RfxFiles.Result r;
            System.runAs(new User(Id = UserInfo.getUserId())) {
                r = retagAction(o.Id);
            }
            Assert.isFalse(r.success);
            Assert.areEqual('Retag offerings only works when RFx Status is "Items ready" (before drafting starts).', r.message);
        }
        Assert.isTrue(RfxJobs.heldInTest.isEmpty());
    }

    @IsTest
    static void retagWithNothingEligibleIsRefused() {
        Opportunity o = seedOpp('Items ready', null);
        RfxFiles.Result r;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            r = retagAction(o.Id);
        }
        Assert.isFalse(r.success);
        Assert.areEqual('No RFx Question needs retagging.', r.message);
        Assert.areEqual('Items ready', oppRow(o.Id).RFx_Status__c);
    }

    @IsTest
    static void retagNeedsRunnerPermission() {
        User plain = makeUser('rtplain', new List<String>{ 'RFx_User' });
        Opportunity o = seedOpp('Items ready', plain.Id);
        seedQuestions(o.Id, 1);
        RfxFiles.Result r;
        System.runAs(plain) {
            r = retagAction(o.Id);
        }
        Assert.isFalse(r.success);
        Assert.isTrue(r.message.contains('Only RFx file runners can retag'), r.message);
        Assert.areEqual('Items ready', oppRow(o.Id).RFx_Status__c);
        Assert.isTrue(RfxJobs.heldInTest.isEmpty());
    }
}
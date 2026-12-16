@IsTest
private class RfxReadTest {
    /** Canned model replies: a realistic set for the Vendor Response sheet, nothing for Pricing. */
    private class StubModel implements RfxPrompts.Generator {
        String reply;
        List<Map<String, String>> calls = new List<Map<String, String>>();
        /** itemRef -> offeringIds the reply carries for that item */
        Map<String, List<String>> offeringIdsByRef = new Map<String, List<String>>();

        public String generate(String templateDevName, Map<String, String> inputs) {
            Assert.areEqual(RfxExtractJob.TEMPLATE, templateDevName);
            calls.add(inputs);
            if (reply != null) {
                return reply;
            }
            if (inputs.get('Sheet_Data').contains('"sheet":"Pricing"')) {
                return '```json\n[]\n```';
            }
            List<Object> items = new List<Object>{
                item('1.1', 'Provide an overview of your company. (Maximum 250 words)', 'D6', null, 'Free text', new List<String>(), null, null, 'Company Information'),
                item('1.2', 'Is your firm registered to do business in the State?', 'D7', 'C7', 'Fixed choice', new List<String>{ 'Yes', 'No' }, null, null, 'Legal and Contractual'),
                item('2.3', 'Describe your MDR tooling.', 'D11', null, 'Free text', new List<String>(), '2,000', 'Characters', 'Technical Approach'),
                item('3.2', 'Will you comply with the CJIS Security Policy?', '$D$14', 'C14', 'Free text', new List<String>(), null, null, 'Not A Real Topic'),
                item('5.1', 'Complete the Pricing tab.', 'D19', null, 'Pricing', new List<String>(), null, null, 'Pricing'),
                item('9.9', 'Outside the sheet', 'Z99', null, 'Free text', new List<String>(), null, null, 'Other'),
                item('1.1b', 'Duplicate answer cell', 'D6', null, 'Free text', new List<String>(), null, null, 'Other'),
                item('2.0', '', 'D8', null, 'Free text', new List<String>(), null, null, 'Other'),
                'not an object'
            };
            for (Object o : items) {
                if (o instanceof Map<String, Object>) {
                    Map<String, Object> m = (Map<String, Object>) o;
                    if (offeringIdsByRef.containsKey((String) m.get('itemRef'))) {
                        m.put('offeringIds', offeringIdsByRef.get((String) m.get('itemRef')));
                    }
                }
            }
            return 'Here are the items:\n' + JSON.serialize(items);
        }
    }

    private static RFx_Offering__c offering(String key, Boolean active, String searchText, Id owner, String escalate) {
        return new RFx_Offering__c(Name = 'Offering ' + key, Offering_Id__c = key, Active__c = active, Search_Text__c = searchText,
            Owner_User__c = owner, Escalate_When__c = escalate);
    }

    private static Id offId(String key) {
        return [SELECT Id FROM RFx_Offering__c WHERE Offering_Id__c = :key].Id;
    }

    private static Map<String, RFx_Question__c> readAll(StubModel model) {
        RfxSettings.mockGraphOverride = true;
        RfxPrompts.stub = model;
        Opportunity o = opp();
        Test.startTest();
        read(o.Id);
        drainJobs();
        Test.stopTest();
        Assert.areEqual('Items ready', opp().RFx_Status__c, opp().RFx_Last_Error__c);
        Map<String, RFx_Question__c> byRef = new Map<String, RFx_Question__c>();
        for (RFx_Question__c q : [SELECT Item_Ref__c, Offering__c, Offering_2__c, Escalate_When__c, Assigned_SME__r.Username, Assigned_SME__c
                                  FROM RFx_Question__c]) {
            byRef.put(q.Item_Ref__c, q);
        }
        return byRef;
    }

    @IsTest
    static void extractTagsOfferingsFromReply() {
        insert new List<RFx_Offering__c>{ offering('off_a', true, 'zzzz', null, null), offering('off_b', true, 'zzzz', null, null), offering('off_c', true, 'zzzz', null, null) };
        StubModel model = new StubModel();
        model.offeringIdsByRef.put('2.3', new List<String>{ 'off_a', 'off_b', 'off_c' });
        Map<String, RFx_Question__c> byRef = readAll(model);
        Assert.areEqual(offId('off_a'), byRef.get('2.3').Offering__c);
        Assert.areEqual(offId('off_b'), byRef.get('2.3').Offering_2__c, 'a third id is dropped');
        Assert.isNull(byRef.get('1.2').Offering__c, 'no ids and no keyword overlap');
    }

    /** Answers every numbered "n | text" line of a tagging prompt. */
    private class RawStub implements RfxPrompts.RawGenerator {
        Map<String, List<String>> idsByText = new Map<String, List<String>>();
        Set<String> omitTexts = new Set<String>();
        Boolean fail = false;
        /** 1-based call number that fails, 0 = none */
        Integer failOnCall = 0;
        List<String> prompts = new List<String>();

        public String generate(String prompt) {
            prompts.add(prompt);
            if (fail || failOnCall == prompts.size()) {
                throw new RfxPrompts.PromptException('stub failure');
            }
            List<Object> out = new List<Object>();
            for (String line : prompt.split('\n')) {
                Matcher m = Pattern.compile('^([0-9]+) \\| (.*)$').matcher(line);
                if (m.matches() && !omitTexts.contains(m.group(2))) {
                    List<String> ids = idsByText.get(m.group(2));
                    out.add(new Map<String, Object>{ 'itemRef' => m.group(1), 'offeringIds' => ids == null ? new List<String>() : ids });
                }
            }
            return JSON.serialize(out);
        }
    }

    private static Map<String, RFx_Question__c> readAllTagged(StubModel model, RawStub raw) {
        RfxPrompts.rawStub = raw;
        RfxSettings.mockGraphOverride = true;
        RfxPrompts.stub = model;
        Opportunity o = opp();
        Test.startTest();
        read(o.Id);
        drainJobs();
        Test.stopTest();
        Assert.areEqual('Items ready', opp().RFx_Status__c, opp().RFx_Last_Error__c);
        Map<String, RFx_Question__c> byRef = new Map<String, RFx_Question__c>();
        for (RFx_Question__c q : [SELECT Item_Ref__c, Offering__c, Offering_2__c, Escalate_When__c, Offering_Source__c FROM RFx_Question__c]) {
            byRef.put(q.Item_Ref__c, q);
        }
        return byRef;
    }

    private static void threeOffers() {
        insert new List<RFx_Offering__c>{ offering('off_a', true, 'zzzz', null, 'Escalate A.'), offering('off_b', true, 'zzzz', null, 'Escalate B.'),
            offering('off_c', true, 'zzzz', null, null) };
    }

    private static final String MDR = 'Describe your MDR tooling.';

    @IsTest
    static void tagStepOverridesExtractionIds() {
        threeOffers();
        StubModel model = new StubModel();
        model.offeringIdsByRef.put('2.3', new List<String>{ 'off_b' });
        RawStub raw = new RawStub();
        raw.idsByText.put(MDR, new List<String>{ 'off_a' });
        Map<String, RFx_Question__c> byRef = readAllTagged(model, raw);
        Assert.areEqual(offId('off_a'), byRef.get('2.3').Offering__c);
        Assert.areEqual('AI', byRef.get('2.3').Offering_Source__c);
        Assert.areEqual('Escalate A.', byRef.get('2.3').Escalate_When__c);
    }

    @IsTest
    static void tagStepExplicitEmptyListStaysUntagged() {
        insert new List<RFx_Offering__c>{ offering('off_a', true, 'managed detection response MDR tooling', null, null) };
        RawStub raw = new RawStub();
        raw.idsByText.put(MDR, new List<String>());
        Map<String, RFx_Question__c> byRef = readAllTagged(new StubModel(), raw);
        Assert.isNull(byRef.get('2.3').Offering__c, 'no keyword fallback after an explicit []');
        Assert.areEqual('AI', byRef.get('2.3').Offering_Source__c);
    }

    @IsTest
    static void tagStepSendsOnlyNonPricingQuestions() {
        threeOffers();
        RawStub raw = new RawStub();
        Map<String, RFx_Question__c> byRef = readAllTagged(new StubModel(), raw);
        Assert.areEqual(1, raw.prompts.size());
        Assert.isTrue(raw.prompts[0].contains(MDR));
        Assert.isFalse(raw.prompts[0].contains('Complete the Pricing tab.'));
        Assert.isNull(byRef.get('5.1').Offering_Source__c);
    }

    @IsTest
    static void tagStepFailureFallsBackAndWarns() {
        threeOffers();
        StubModel model = new StubModel();
        model.offeringIdsByRef.put('2.3', new List<String>{ 'off_b' });
        RawStub raw = new RawStub();
        raw.fail = true;
        Map<String, RFx_Question__c> byRef = readAllTagged(model, raw);
        Assert.areEqual(offId('off_b'), byRef.get('2.3').Offering__c);
        Assert.areEqual('Fallback', byRef.get('2.3').Offering_Source__c);
        Assert.isNull(byRef.get('5.1').Offering_Source__c);
        String err = opp().RFx_Last_Error__c;
        Assert.isTrue(err.contains('Offering tagging fell back for'), err);
        Assert.isTrue(err.contains('(chunk 1'), err);
    }

    @IsTest
    static void tagStepInvalidOnlyIdsFallBack() {
        threeOffers();
        StubModel model = new StubModel();
        model.offeringIdsByRef.put('2.3', new List<String>{ 'off_b' });
        RawStub raw = new RawStub();
        raw.idsByText.put(MDR, new List<String>{ 'general' });
        raw.idsByText.put('Is your firm registered to do business in the State?', new List<String>{ 'general', 'off_a' });
        Map<String, RFx_Question__c> byRef = readAllTagged(model, raw);
        Assert.areEqual('Fallback', byRef.get('2.3').Offering_Source__c);
        Assert.areEqual(offId('off_b'), byRef.get('2.3').Offering__c, 'extraction result kept');
        Assert.areEqual('AI', byRef.get('1.2').Offering_Source__c);
        Assert.areEqual(offId('off_a'), byRef.get('1.2').Offering__c);
        Assert.isTrue(opp().RFx_Last_Error__c.contains('fell back for 1 question(s) (chunk 1)'), opp().RFx_Last_Error__c);
    }

    @IsTest
    static void tagStepMissingItemFallsBackIndividually() {
        threeOffers();
        StubModel model = new StubModel();
        model.offeringIdsByRef.put('2.3', new List<String>{ 'off_b' });
        RawStub raw = new RawStub();
        raw.omitTexts.add(MDR);
        Map<String, RFx_Question__c> byRef = readAllTagged(model, raw);
        Assert.areEqual('Fallback', byRef.get('2.3').Offering_Source__c);
        Assert.areEqual(offId('off_b'), byRef.get('2.3').Offering__c);
        Assert.areEqual('AI', byRef.get('1.1').Offering_Source__c);
        Assert.areEqual('AI', byRef.get('1.2').Offering_Source__c);
        Assert.areEqual('AI', byRef.get('3.2').Offering_Source__c);
    }

    /** A one-sheet plan: questions in B3.., answer cells in C, chunked by the given (rows per chunk, context rows). */
    private static RfxExtractJob.Plan chunkedPlan(Integer rowCount, Integer perChunk, Integer contextRows) {
        RfxSettings.chunkSizeCache = new List<Integer>{ perChunk, contextRows };
        RfxExtractJob.Plan plan = new RfxExtractJob.Plan();
        plan.opportunityId = opp().Id;
        plan.fileName = 'big.xlsx';
        GraphClient.UsedRange r = new GraphClient.UsedRange();
        r.address = 'Sheet1!B3:C' + (2 + rowCount);
        r.values = new List<List<Object>>();
        for (Integer i = 0; i < rowCount; i++) {
            r.values.add(new List<Object>{ 'Q' + i, '' });
        }
        RfxReadJob.addChunks(plan, 'Sheet1', r, null);
        return plan;
    }

    /** 6 rows, 2 per chunk, 1 context row: three chunks. */
    private static RfxExtractJob.Plan threeChunkPlan() {
        return chunkedPlan(6, 2, 1);
    }

    @IsTest
    static void tagStepFailureInSecondChunkOnly() {
        threeOffers();
        RfxExtractJob.Plan plan = threeChunkPlan();
        RfxPrompts.stub = new ChunkModel();
        RawStub raw = new RawStub();
        raw.failOnCall = 2;
        RfxPrompts.rawStub = raw;
        Test.startTest();
        new RfxExtractJob(plan, 0).execute(null);
        RfxExtractJob.Plan last = runHeldJobsWithSerializedPlan();
        Test.stopTest();
        Assert.isTrue(RfxJobs.heldInTest.isEmpty());
        Assert.areEqual(new List<Integer>{ 2 }, last.offeringFallbackChunks);
        Assert.areEqual(2, last.offeringFallbackItems);
        Assert.isTrue(opp().RFx_Last_Error__c.contains('(chunk 2)'), opp().RFx_Last_Error__c);
        Assert.areEqual('Items ready', opp().RFx_Status__c);
        Assert.areEqual(6, [SELECT COUNT() FROM RFx_Question__c]);
        for (RFx_Question__c q : [SELECT Item_Ref__c, Offering_Source__c FROM RFx_Question__c]) {
            Assert.areEqual(q.Item_Ref__c.startsWith('k1.') ? 'Fallback' : 'AI', q.Offering_Source__c, q.Item_Ref__c);
        }
    }

    @IsTest
    static void tagStepCallsOncePerChunk() {
        threeOffers();
        RfxExtractJob.Plan plan = threeChunkPlan();
        RfxPrompts.stub = new ChunkModel();
        RawStub raw = new RawStub();
        RfxPrompts.rawStub = raw;
        Test.startTest();
        new RfxExtractJob(plan, 0).execute(null);
        Assert.areEqual(1, raw.prompts.size());
        runNextHeldWithSerializedPlan();
        Assert.areEqual(2, raw.prompts.size());
        runHeldJobsWithSerializedPlan();
        Test.stopTest();
        Assert.areEqual(3, raw.prompts.size());
    }

    private class BigModel implements RfxPrompts.Generator {
        public String generate(String templateDevName, Map<String, String> inputs) {
            List<Object> items = new List<Object>();
            for (Integer i = 0; i < 85; i++) {
                items.add(item('r' + i, 'Big question ' + i, 'C' + (3 + i), null, 'Free text', new List<String>(), null, null, 'Other'));
            }
            return JSON.serialize(items);
        }
    }

    @IsTest
    static void tagStepCapsOversizedReply() {
        threeOffers();
        RfxExtractJob.Plan plan = chunkedPlan(85, 100, 5);
        Assert.areEqual(1, plan.chunks.size());
        RfxPrompts.stub = new BigModel();
        RawStub raw = new RawStub();
        RfxPrompts.rawStub = raw;
        Test.startTest();
        new RfxExtractJob(plan, 0).execute(null);
        Test.stopTest();
        Assert.areEqual(2, raw.prompts.size());
        Assert.areEqual(5, plan.offeringFallbackItems);
        Assert.areEqual(80, [SELECT COUNT() FROM RFx_Question__c WHERE Offering_Source__c = 'AI']);
        Assert.areEqual(5, [SELECT COUNT() FROM RFx_Question__c WHERE Offering_Source__c = 'Fallback']);
        Assert.areEqual('Items ready', opp().RFx_Status__c, opp().RFx_Last_Error__c);
    }

    @IsTest
    static void unknownOrRetiredOfferingIdIgnored() {
        insert new List<RFx_Offering__c>{ offering('off_a', true, 'zzzz', null, null), offering('off_old', false, 'zzzz', null, null) };
        StubModel model = new StubModel();
        model.offeringIdsByRef.put('2.3', new List<String>{ 'off_x', 'OFF_A', offId('off_a'), 'off_old' });
        model.offeringIdsByRef.put('1.2', new List<String>{ 'not an id', 'off_a' });
        Map<String, RFx_Question__c> byRef = readAll(model);
        Assert.isNull(byRef.get('2.3').Offering__c, 'unknown and retired ids are ignored');
        Assert.isNull(byRef.get('2.3').Offering_2__c);
        Assert.areEqual(offId('off_a'), byRef.get('1.2').Offering__c, 'the valid id among invalid ones is kept');
        Assert.isNull(byRef.get('1.2').Offering_2__c);
    }

    @IsTest
    static void fallbackMatchesByKeywords() {
        insert new List<RFx_Offering__c>{ offering('off_a', true, 'managed detection response MDR tooling', null, null), offering('off_b', true, 'zzzz', null, null) };
        StubModel model = new StubModel();
        model.offeringIdsByRef.put('1.1', new List<String>{ 'bogus' });
        Map<String, RFx_Question__c> byRef = readAll(model);
        Assert.areEqual(offId('off_a'), byRef.get('2.3').Offering__c, 'no offeringIds key in the reply -> keyword match');
        Assert.isNull(byRef.get('2.3').Offering_2__c);
        Assert.isNull(byRef.get('1.1').Offering__c, 'an explicit list with only invalid ids -> no fallback');
    }

    @IsTest
    static void explicitEmptyListMeansNoOffering() {
        insert new List<RFx_Offering__c>{ offering('off_a', true, 'managed detection response MDR tooling', null, null),
            offering('off_b', true, 'CJIS security policy compliance', null, null) };
        StubModel model = new StubModel();
        model.offeringIdsByRef.put('2.3', new List<String>());
        model.offeringIdsByRef.put('3.2', null);
        Map<String, RFx_Question__c> byRef = readAll(model);
        Assert.isNull(byRef.get('2.3').Offering__c, '[] from the model means no offering, even with keyword overlap');
        Assert.isNull(byRef.get('2.3').Escalate_When__c);
        Assert.areEqual(offId('off_b'), byRef.get('3.2').Offering__c, 'offeringIds null -> keyword fallback');
    }

    @IsTest
    static void pricingQuestionHasNoOffering() {
        insert offering('off_a', true, 'pricing complete tab', null, 'Escalate pricing.');
        StubModel model = new StubModel();
        model.offeringIdsByRef.put('5.1', new List<String>{ 'off_a' });
        Map<String, RFx_Question__c> byRef = readAll(model);
        Assert.isNull(byRef.get('5.1').Offering__c);
        Assert.isNull(byRef.get('5.1').Offering_2__c);
        Assert.isNull(byRef.get('5.1').Escalate_When__c);
    }

    @IsTest
    static void escalateWhenCopied() {
        insert new List<RFx_Offering__c>{ offering('off_a', true, 'zzzz', null, 'Escalate to the deal desk.'),
            offering('off_b', true, 'zzzz', null, 'Second offering text.'), offering('off_c', true, 'zzzz', null, 'x'.repeat(5000)) };
        StubModel model = new StubModel();
        model.offeringIdsByRef.put('2.3', new List<String>{ 'off_a', 'off_b' });
        model.offeringIdsByRef.put('1.2', new List<String>{ 'off_c' });
        model.offeringIdsByRef.put('3.2', new List<String>{ 'off_b' });
        Map<String, RFx_Question__c> byRef = readAll(model);
        Assert.areEqual('Escalate to the deal desk.', byRef.get('2.3').Escalate_When__c, 'copied from the first offering');
        Assert.areEqual(4000, byRef.get('1.2').Escalate_When__c.length(), 'truncated to the field size');
        Assert.areEqual('Second offering text.', byRef.get('3.2').Escalate_When__c);
        Assert.isNull(byRef.get('1.1').Escalate_When__c, 'no offering -> blank');
    }

    @IsTest
    static void ownerSuggestedAsSme() {
        Id owner = UserInfo.getUserId();
        insert new List<RFx_Offering__c>{ offering('off_a', true, 'zzzz', owner, null) };
        StubModel model = new StubModel();
        model.offeringIdsByRef.put('2.3', new List<String>{ 'off_a' });
        model.offeringIdsByRef.put('1.1', new List<String>{ 'off_a' });
        Map<String, RFx_Question__c> byRef = readAll(model);
        Assert.areEqual(owner, byRef.get('2.3').Assigned_SME__c, 'Technical Approach -> offering owner');
        Assert.areEqual(owner, byRef.get('1.1').Assigned_SME__c, 'any topic -> offering owner');
    }

    @IsTest
    static void offeringWithoutOwnerKeepsTopicSme() {
        insert offering('off_a', true, 'zzzz', null, null);
        StubModel model = new StubModel();
        model.offeringIdsByRef.put('2.3', new List<String>{ 'off_a' });
        Map<String, RFx_Question__c> byRef = readAll(model);
        Assert.areEqual('rfx.sme.technical@uvc-poc.inoviuat', byRef.get('2.3').Assigned_SME__r.Username);
    }

    @IsTest
    static void promptReceivesOfferingList() {
        insert offering('off_a', true, 'zzzz', null, null);
        insert offering('off_old', false, 'zzzz', null, null);
        StubModel model = new StubModel();
        readAll(model);
        String lines = model.calls[0].get('Offering_List');
        Assert.isTrue(lines.contains('off_a: Offering off_a'), lines);
        Assert.isFalse(lines.contains('Offering off_old'), 'retired offerings are not offered');
    }

    private static Map<String, Object> item(String ref, String text, String answer, String choice, String type,
                                            List<String> allowed, String maxLength, String unit, String topic) {
        return new Map<String, Object>{
            'itemRef' => ref, 'questionText' => text, 'answerType' => type, 'allowedValues' => allowed,
            'maxLength' => maxLength, 'lengthUnit' => unit, 'topic' => topic,
            'answerLocation' => new Map<String, Object>{ 'answer' => answer, 'choice' => choice, 'evidence' => 'E' + answer.replaceAll('[^0-9]', ''), 'risks' => 'F' + answer.replaceAll('[^0-9]', '') }
        };
    }

    @TestSetup
    static void setup() {
        RfxTestData.grantRunner();
        Account a = new Account(Name = 'State of Example (test)');
        insert a;
        insert new Opportunity(Name = 'State of Example RFP 2027-114', AccountId = a.Id, StageName = 'Lead/Qualification',
            CloseDate = Date.today().addDays(30), Sector__c = 'SLED',
            RFx_File_URL__c = 'https://uvcpoc.sharepoint.com/:x:/s/Bids/EaMockLink');
    }

    private static Opportunity opp() {
        return [SELECT Id, RFx_Status__c, RFx_Last_Error__c, RFx_Drive_Id__c, RFx_Item_Id__c, RFx_Original_Hash__c FROM Opportunity LIMIT 1];
    }

    /** Runs the held job chain inline, as the platform would one job at a time. */
    private static void drainJobs() {
        Integer guard = 0;
        while (!RfxJobs.heldInTest.isEmpty() && guard++ < 20) {
            Queueable next = RfxJobs.heldInTest.remove(0);
            next.execute(null);
        }
    }

    /** The rows of a chunk's Sheet_Data that are real rows of the chunk (not repeated context rows). */
    private static List<Integer> realRows(String sheetData) {
        Map<String, Object> chunk = (Map<String, Object>) JSON.deserializeUntyped(sheetData);
        Set<Integer> ctx = new Set<Integer>();
        for (Object c : (List<Object>) chunk.get('contextRows')) {
            ctx.add((Integer) c);
        }
        List<Integer> out = new List<Integer>();
        for (Object r : (List<Object>) chunk.get('rows')) {
            Integer n = (Integer) ((Map<String, Object>) r).get('row');
            if (!ctx.contains(n)) {
                out.add(n);
            }
        }
        return out;
    }

    /** Reply per chunk: items for the chunk's first two real rows (answer cell C<row>), k = number of calls so far. */
    private class ChunkModel implements RfxPrompts.Generator {
        Integer calls = 0;
        public String generate(String templateDevName, Map<String, String> inputs) {
            Integer k = calls++;
            List<Integer> rows = realRows(inputs.get('Sheet_Data'));
            List<Object> items = new List<Object>();
            for (Integer d = 0; d < 2; d++) {
                items.add(item('k' + k + '.' + d, 'Question ' + k + '.' + d, 'C' + rows[d], null, 'Free text',
                    new List<String>(), null, null, 'Other'));
            }
            return JSON.serialize(items);
        }
    }

    /** Runs one held job with its carried plan round-tripped through JSON, as a Queueable would be. */
    private static RfxExtractJob.Plan runNextHeldWithSerializedPlan() {
        RfxExtractJob j = (RfxExtractJob) RfxJobs.heldInTest.remove(0);
        RfxExtractJob.Plan copy = (RfxExtractJob.Plan) JSON.deserialize(JSON.serialize(j.plan), RfxExtractJob.Plan.class);
        new RfxExtractJob(copy, j.index).execute(null);
        return copy;
    }

    private static RfxExtractJob.Plan runHeldJobsWithSerializedPlan() {
        RfxExtractJob.Plan last;
        while (!RfxJobs.heldInTest.isEmpty()) {
            last = runNextHeldWithSerializedPlan();
        }
        return last;
    }

    private static String progress() {
        return [SELECT RFx_Progress__c FROM Opportunity LIMIT 1].RFx_Progress__c;
    }

    @IsTest
    static void progressStartsAtZeroAndAdvancesPerChunk() {
        RfxSettings.mockGraphOverride = true;
        RfxPrompts.stub = new StubModel();
        Opportunity o = opp();
        Test.startTest();
        read(o.Id);
        RfxJobs.heldInTest.remove(0).execute(null); // the Read job
        Assert.areEqual('0 of 2 chunks done', progress());
        Assert.areEqual(1, RfxJobs.heldInTest.size());
        RfxJobs.heldInTest.remove(0).execute(null); // first extract
        Assert.areEqual('1 of 2 chunks done', progress());
        Assert.areEqual('Reading', opp().RFx_Status__c);
        RfxJobs.heldInTest.remove(0).execute(null); // second extract
        Test.stopTest();
        Assert.areEqual('Items ready', opp().RFx_Status__c);
        Assert.isNull(progress());
    }

    @IsTest
    static void statusChangeClearsProgress() {
        Opportunity o = opp();
        RfxJobs.setProgress(o.Id, '2 of 9 chunks done');
        Assert.areEqual('2 of 9 chunks done', progress());
        RfxJobs.setProgress(o.Id, 'x'.repeat(200));
        Assert.areEqual(80, progress().length());
        RfxJobs.setStatus(o.Id, 'Error', 'x');
        Assert.isNull(progress());
    }

    @IsTest
    static void progressTextFormats() {
        Assert.areEqual('3 of 8 chunks done', RfxJobs.progressText(3, 8, 'chunks'));
    }

    @IsTest
    static void threeChunksPersistProgressAndSurviveSerialization() {
        RfxExtractJob.Plan plan = threeChunkPlan();
        Assert.areEqual(3, plan.chunks.size());
        RfxPrompts.stub = new ChunkModel();

        Test.startTest();
        new RfxExtractJob(plan, 0).execute(null);
        Assert.areEqual('1 of 3 chunks done', progress());
        Assert.areEqual(1, RfxJobs.heldInTest.size());
        runNextHeldWithSerializedPlan();
        Assert.areEqual('2 of 3 chunks done', progress());
        Assert.areEqual(1, RfxJobs.heldInTest.size());
        RfxExtractJob.Plan last = runHeldJobsWithSerializedPlan();
        Test.stopTest();

        Assert.areEqual(6, last.created);
        Assert.areEqual(6, [SELECT COUNT() FROM RFx_Question__c]);
        Assert.areEqual('Items ready', opp().RFx_Status__c, 'last error: ' + opp().RFx_Last_Error__c);
        Assert.isNull(progress());
        Assert.isTrue(RfxJobs.heldInTest.isEmpty());
    }

    private static RfxFiles.Result read(Id oppId) {
        RfxFiles.Request r = new RfxFiles.Request();
        r.opportunityId = oppId;
        r.action = 'read';
        return asRunner(new List<RfxFiles.Request>{ r })[0];
    }

    /** runAs the same user so the RFx File Runner assignment from setup is seen by FeatureManagement. */
    private static List<RfxFiles.Result> asRunner(List<RfxFiles.Request> reqs) {
        List<RfxFiles.Result> out;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            out = RfxFiles.run(reqs);
        }
        return out;
    }

    @IsTest
    static void readsMockQuestionnaireIntoQuestions() {
        RfxSettings.mockGraphOverride = true;
        StubModel model = new StubModel();
        RfxPrompts.stub = model;
        Opportunity o = opp();

        Test.startTest();
        RfxFiles.Result started = read(o.Id);
        Assert.isTrue(started.success, started.message);
        Assert.areEqual('Reading', opp().RFx_Status__c);
        drainJobs();
        Test.stopTest();

        o = opp();
        Assert.areEqual('Items ready', o.RFx_Status__c, o.RFx_Last_Error__c);
        Assert.areEqual('b!MOCKBIDSDRIVE', o.RFx_Drive_Id__c);
        Assert.areEqual('01MOCKSTATERFPITEM', o.RFx_Item_Id__c);
        Assert.areEqual('TU9DS1NUQVRFUkZQSEFTSDE=', o.RFx_Original_Hash__c);
        Assert.isTrue(o.RFx_Last_Error__c.contains('4 proposed item(s) were dropped'), o.RFx_Last_Error__c);

        Assert.isTrue(o.RFx_Last_Error__c.contains('row(s) were not extracted'), 'the canned reply skips sheet rows: ' + o.RFx_Last_Error__c);

        // Two visible sheets -> two extraction calls, each asked again twice for the rows the canned reply never covers;
        // the hidden Lists sheet is not sent.
        Assert.areEqual(6, model.calls.size());
        Assert.isFalse(model.calls[0].get('Sheet_Data').contains('"sheet":"Lists"'));
        Map<String, Object> chunk = (Map<String, Object>) JSON.deserializeUntyped(model.calls[0].get('Sheet_Data'));
        Assert.areEqual('Vendor Response', chunk.get('sheet'));
        Map<String, Object> dropdowns = (Map<String, Object>) chunk.get('dropdowns');
        Assert.areEqual(new Set<String>{ 'C7', 'C10', 'C14' }, dropdowns.keySet());
        Assert.isTrue(model.calls[0].get('Topic_List').contains('Security Operations'));

        Map<String, RFx_Question__c> byRef = new Map<String, RFx_Question__c>();
        for (RFx_Question__c q : [SELECT Item_Ref__c, Question_Text__c, Answer_Location__c, Answer_Type__c, Allowed_Values__c, Max_Length__c,
                                         Length_Unit__c, Topic__c, Status__c, Assigned_SME__r.Username FROM RFx_Question__c]) {
            byRef.put(q.Item_Ref__c, q);
        }
        Assert.areEqual(new Set<String>{ '1.1', '1.2', '2.3', '3.2', '5.1' }, byRef.keySet());

        RFx_Question__c q11 = byRef.get('1.1');
        Assert.areEqual(250, q11.Max_Length__c, 'limit read from the question text');
        Assert.areEqual('Words', q11.Length_Unit__c);
        Assert.areEqual('New', q11.Status__c);
        Assert.areEqual('rfx.sme.company@uvc-poc.inoviuat', q11.Assigned_SME__r.Username);
        Map<String, Object> loc = (Map<String, Object>) JSON.deserializeUntyped(q11.Answer_Location__c);
        Assert.areEqual('Vendor Response', loc.get('sheet'));
        Assert.areEqual('D6', loc.get('answer'));
        Assert.areEqual('E6', loc.get('evidence'));

        RFx_Question__c q12 = byRef.get('1.2');
        Assert.areEqual('C;PC;NC', q12.Allowed_Values__c, 'the file dropdown beats the model');
        Assert.areEqual('Free text', q12.Answer_Type__c, 'separate choice cell -> narrative answer');
        Assert.areEqual('C7', ((Map<String, Object>) JSON.deserializeUntyped(q12.Answer_Location__c)).get('choice'));

        RFx_Question__c q23 = byRef.get('2.3');
        Assert.areEqual(2000, q23.Max_Length__c);
        Assert.areEqual('Characters', q23.Length_Unit__c);
        Assert.areEqual('rfx.sme.technical@uvc-poc.inoviuat', q23.Assigned_SME__r.Username);

        RFx_Question__c q32 = byRef.get('3.2');
        Assert.areEqual('C;PC;NC', q32.Allowed_Values__c, 'dropdown on the hidden Lists sheet');
        Assert.areEqual('Other', q32.Topic__c, 'unknown topic -> Other');
        Assert.areEqual('D14', ((Map<String, Object>) JSON.deserializeUntyped(q32.Answer_Location__c)).get('answer'));

        RFx_Question__c q51 = byRef.get('5.1');
        Assert.areEqual('Pricing', q51.Answer_Type__c);
        Assert.areEqual('Skipped', q51.Status__c);
        Assert.isNull(q51.Assigned_SME__c);
    }

    @IsTest
    static void rereadReplacesNewQuestionsButNotWorkedOnes() {
        RfxSettings.mockGraphOverride = true;
        RfxPrompts.stub = new StubModel();
        Opportunity o = opp();
        insert new RFx_Question__c(Opportunity__c = o.Id, Question_Text__c = 'old', Item_Ref__c = 'OLD', Status__c = 'New');

        Test.startTest();
        read(o.Id);
        drainJobs();
        Test.stopTest();
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Question__c WHERE Item_Ref__c = 'OLD']);
        Assert.areEqual(5, [SELECT COUNT() FROM RFx_Question__c]);

        RFx_Question__c q = [SELECT Id FROM RFx_Question__c WHERE Status__c = 'New' LIMIT 1];
        q.Status__c = 'Drafted';
        update q;
        RfxFiles.Result blocked = read(o.Id);
        Assert.isFalse(blocked.success);
        Assert.isTrue(blocked.message.contains('already drafted or in approval'), blocked.message);
    }

    @IsTest
    static void startReadChecksPreconditions() {
        Opportunity o = opp();
        Map<String, Opportunity> cases = new Map<String, Opportunity>{
            'SLED' => new Opportunity(Id = o.Id, Sector__c = 'Commercial'),
            'RFx File URL' => new Opportunity(Id = o.Id, Sector__c = 'SLED', RFx_File_URL__c = null),
            'already running' => new Opportunity(Id = o.Id, RFx_File_URL__c = 'https://x.sharepoint.com/a', RFx_Status__c = 'Reading')
        };
        for (String expected : cases.keySet()) {
            update cases.get(expected);
            RfxFiles.Result r = read(o.Id);
            Assert.isFalse(r.success);
            Assert.isTrue(r.message.contains(expected), expected + ' -> ' + r.message);
        }
        RfxFiles.Result missing = read(o.Id.getSObjectType().getDescribe().getKeyPrefix() + '000000000000AAA');
        Assert.isTrue(missing.message.contains('not found'), missing.message);
    }

    @IsTest
    static void fileActionsNeedTheRunnerPermission() {
        Opportunity o = opp();
        // A user with RFx User only (no RFx File Runner) is refused before anything runs.
        User sme = new User(
            FirstName = 'No', LastName = 'Runner', Alias = 'norun', Email = 'norunner@example.invalid',
            Username = 'rfx.norunner.' + System.currentTimeMillis() + '@example.invalid',
            ProfileId = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1].Id,
            TimeZoneSidKey = 'America/New_York', LocaleSidKey = 'en_US', LanguageLocaleKey = 'en_US', EmailEncodingKey = 'UTF-8');
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert sme;
            insert new PermissionSetAssignment(AssigneeId = sme.Id, PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'RFx_User'].Id);
        }
        System.runAs(sme) {
            for (String action : new List<String>{ 'read', 'draft', 'build' }) {
                RfxFiles.Request r = new RfxFiles.Request();
                r.opportunityId = o.Id;
                r.action = action;
                RfxFiles.Result res = RfxFiles.run(new List<RfxFiles.Request>{ r })[0];
                Assert.isFalse(res.success);
                Assert.isTrue(res.message.contains('RFx File Runner'), res.message);
            }
        }
        Assert.areEqual('Not started', opp().RFx_Status__c, 'nothing started');
    }

    @IsTest
    static void unknownActionsAndBuildBeforeReadAreRefused() {
        Opportunity o = opp();
        List<RfxFiles.Request> reqs = new List<RfxFiles.Request>();
        for (String a : new List<String>{ 'build', 'build', 'dance', null }) {
            RfxFiles.Request r = new RfxFiles.Request();
            r.opportunityId = o.Id;
            r.action = a;
            reqs.add(r);
        }
        List<RfxFiles.Result> out = asRunner(reqs);
        Assert.isTrue(out[0].message.contains('Read the RFP file first'), out[0].message);
        Assert.isTrue(out[1].message.contains('Read the RFP file first'), out[1].message);
        Assert.isTrue(out[2].message.contains('Unknown action'));
        Assert.isTrue(out[3].message.contains('Unknown action'));
    }

    @IsTest
    static void throttlingRetriesTheReadJob() {
        RfxSettings.mockGraphOverride = false;
        Test.setMock(HttpCalloutMock.class, new GraphMock());
        GraphMock.failNext(429, '120');
        Opportunity o = opp();
        Test.startTest();
        new RfxReadJob(o.Id, 0).execute(null);
        Test.stopTest();
        Assert.areEqual(1, RfxJobs.heldInTest.size(), 'read job re-queued');
        Assert.isTrue(RfxJobs.heldInTest[0] instanceof RfxReadJob);
        Assert.areEqual(2, RfxJobs.delayFor(newThrottle(120)));
        Assert.areEqual(1, RfxJobs.delayFor(newThrottle(null)));
    }

    private static GraphClient.GraphException newThrottle(Integer seconds) {
        GraphClient.GraphException e = new GraphClient.GraphException('throttled');
        e.code = 'THROTTLED';
        e.retryAfterSeconds = seconds;
        return e;
    }

    @IsTest
    static void graphErrorSetsError() {
        RfxSettings.mockGraphOverride = false;
        Opportunity o = opp();
        Test.startTest();
        Test.setMock(HttpCalloutMock.class, new GraphMock());
        GraphMock.failNext(404, null);
        new RfxReadJob(o.Id, 0).execute(null);
        Opportunity afterNotFound = opp();
        Assert.areEqual('Error', afterNotFound.RFx_Status__c);
        Assert.isTrue(afterNotFound.RFx_Last_Error__c.contains('NOT_FOUND'), afterNotFound.RFx_Last_Error__c);
        Test.stopTest();
    }

    @IsTest
    static void nonExcelFileSetsError() {
        RfxSettings.mockGraphOverride = false;
        Opportunity o = opp();
        Test.startTest();
        HttpResponse word = new HttpResponse();
        word.setStatusCode(200);
        word.setBody('{"id":"1","name":"Response.docx","parentReference":{"driveId":"d","id":"p"}}');
        Test.setMock(HttpCalloutMock.class, new Fixed(word));
        new RfxReadJob(o.Id, 0).execute(null);
        Test.stopTest();
        Assert.isTrue(opp().RFx_Last_Error__c.contains('not an .xlsx'), opp().RFx_Last_Error__c);
    }

    @IsTest
    static void badModelReplySetsError() {
        RfxSettings.mockGraphOverride = true;
        StubModel model = new StubModel();
        model.reply = 'Sorry, I cannot help with that.';
        RfxPrompts.stub = model;
        Opportunity o = opp();
        Test.startTest();
        read(o.Id);
        drainJobs();
        Test.stopTest();
        o = opp();
        Assert.areEqual('Error', o.RFx_Status__c);
        Assert.isTrue(o.RFx_Last_Error__c.contains('no JSON array'), o.RFx_Last_Error__c);
    }

    @IsTest
    static void chunksLongSheetsWithContextRows() {
        RfxSettings.chunkSizeCache = new List<Integer>{ 40, 5 };
        RfxExtractJob.Plan plan = new RfxExtractJob.Plan();
        plan.fileName = 'big.xlsx';
        GraphClient.UsedRange r = new GraphClient.UsedRange();
        r.address = 'Sheet1!B3:C102';
        r.values = new List<List<Object>>();
        for (Integer i = 0; i < 100; i++) {
            r.values.add(new List<Object>{ 'Q' + i, i == 50 ? null : '' });
        }
        Test.startTest();
        RfxReadJob.addChunks(plan, 'Sheet1', r, null);
        RfxReadJob.addChunks(plan, 'Empty', new GraphClient.UsedRange(), null);
        Test.stopTest();
        Assert.areEqual(3, plan.chunks.size(), '100 rows / 40 per chunk');
        Map<String, Object> second = (Map<String, Object>) JSON.deserializeUntyped(plan.chunks[1]);
        Assert.areEqual(5, ((List<Object>) second.get('contextRows')).size());
        Assert.areEqual(new List<Object>{ 'B', 'C' }, second.get('columns'));
        Assert.areEqual(new List<Integer>{ 3, 102, 2, 3 }, plan.sheets.get('Sheet1'));
        Assert.isFalse(plan.sheets.containsKey('Empty'));
    }

    @IsTest
    static void finalizerMarksErrorOnUnhandledException() {
        Opportunity o = opp();
        new RfxJobs.JobFinalizer(o.Id, 'Reading the RFP file').execute(new Ctx(System.ParentJobResult.UNHANDLED_EXCEPTION, new DmlException('boom')));
        Assert.areEqual('Error', opp().RFx_Status__c);
        Assert.isTrue(opp().RFx_Last_Error__c.startsWith('Reading the RFP file failed: boom'));

        RfxJobs.setStatus(o.Id, 'Items ready', null);
        new RfxJobs.JobFinalizer(o.Id, 'x').execute(new Ctx(System.ParentJobResult.SUCCESS, null));
        Assert.areEqual('Items ready', opp().RFx_Status__c);
        Assert.areEqual(5000, RfxJobs.trimError('x'.repeat(6000)).length());
    }

    @IsTest
    static void parsesModelArrays() {
        Assert.areEqual(0, RfxPrompts.jsonArray('[]').size());
        Assert.areEqual(1, RfxPrompts.jsonArray('```json\n[{"a":1}]\n```').size());
        for (String bad : new List<String>{ '', 'no array here', '[not json' + ']' }) {
            try {
                RfxPrompts.jsonArray(bad);
                Assert.fail('Expected PromptException for ' + bad);
            } catch (RfxPrompts.PromptException e) {
                Assert.isNotNull(e.getMessage());
            }
        }
    }

    @IsTest
    static void buildsEinsteinRequestAndReadsReply() {
        ConnectApi.EinsteinPromptTemplateGenerationsInput req = RfxPrompts.buildRequest(new Map<String, String>{ 'Sheet_Data' => '{}', 'Topic_List' => 'Other' });
        Assert.isFalse(req.isPreview);
        Assert.areEqual(new Set<String>{ 'Input:Sheet_Data', 'Input:Topic_List' }, req.inputParams.keySet());
        Assert.areEqual('{}', req.inputParams.get('Input:Sheet_Data').value);

        ConnectApi.EinsteinPromptTemplateGenerationsRepresentation res = new ConnectApi.EinsteinPromptTemplateGenerationsRepresentation();
        ConnectApi.EinsteinLLMGenerationItemOutput gen = new ConnectApi.EinsteinLLMGenerationItemOutput();
        gen.text = '[]';
        res.generations = new List<ConnectApi.EinsteinLLMGenerationItemOutput>{ gen };
        Assert.areEqual('[]', RfxPrompts.textOf('T', res));
        try {
            RfxPrompts.textOf('T', new ConnectApi.EinsteinPromptTemplateGenerationsRepresentation());
            Assert.fail('Expected PromptException');
        } catch (RfxPrompts.PromptException e) {
            Assert.isTrue(e.getMessage().contains('returned no text'));
        }
    }

    // ---------- Chunk size setting ----------

    @IsTest
    static void chunkSizesFallBackToDefaultsWhenMissingOrBelowOne() {
        Assert.areEqual(new List<Integer>{ 20, 5 }, RfxSettings.resolveChunkSizes(null));
        Assert.areEqual(new List<Integer>{ 20, 5 }, RfxSettings.resolveChunkSizes(new RFx_Settings__mdt()));
        Assert.areEqual(new List<Integer>{ 20, 5 }, RfxSettings.resolveChunkSizes(new RFx_Settings__mdt(Rows_Per_Chunk__c = 0, Context_Rows__c = -1)));
        Assert.areEqual(new List<Integer>{ 12, 5 }, RfxSettings.resolveChunkSizes(new RFx_Settings__mdt(Rows_Per_Chunk__c = 12, Context_Rows__c = 0)));
        Assert.areEqual(new List<Integer>{ 7, 2 }, RfxSettings.resolveChunkSizes(new RFx_Settings__mdt(Rows_Per_Chunk__c = 7, Context_Rows__c = 2)));
        Assert.areEqual(20, RfxReadJob.ROWS_PER_CHUNK);
        Assert.areEqual(5, RfxReadJob.CONTEXT_ROWS);
    }

    @IsTest
    static void deployedDefaultRecordIsTwentyAndFive() {
        RfxSettings.chunkSizeCache = null;
        Assert.areEqual(20, RfxSettings.rowsPerChunk());
        Assert.areEqual(5, RfxSettings.contextRows());
    }

    @IsTest
    static void settingsReadTheDefaultRecord() {
        RfxSettings.mockGraphOverride = null;
        Assert.isNotNull(RfxSettings.useMockGraph());
        RfxSettings.mockGraphOverride = true;
        Assert.isTrue(RfxSettings.useMockGraph());
        Assert.isNotNull(RfxSettings.catalogFileUrl());
        Assert.areEqual(24, RfxSettings.catalogSyncHours());
        RfxSettings.catalogSyncHoursOverride = 6;
        Assert.areEqual(6, RfxSettings.catalogSyncHours());
    }

    @IsTest
    static void defaultChunkSizeIsTwentyRowsWithFiveContextRows() {
        RfxSettings.chunkSizeCache = null;
        RfxExtractJob.Plan plan = new RfxExtractJob.Plan();
        plan.fileName = 'big.xlsx';
        GraphClient.UsedRange r = new GraphClient.UsedRange();
        r.address = 'Sheet1!B3:C102';
        r.values = new List<List<Object>>();
        for (Integer i = 0; i < 100; i++) {
            r.values.add(new List<Object>{ 'Q' + i, '' });
        }
        RfxReadJob.addChunks(plan, 'Sheet1', r, null);
        Assert.areEqual(5, plan.chunks.size(), '100 rows / 20 per chunk');
        Map<String, Object> second = (Map<String, Object>) JSON.deserializeUntyped(plan.chunks[1]);
        Assert.areEqual(5, ((List<Object>) second.get('contextRows')).size());
        Assert.areEqual(25, ((List<Object>) second.get('rows')).size(), '5 context + 20 rows');
    }

    @IsTest
    static void configuredChunkSizeIsHonoured() {
        RfxExtractJob.Plan plan = chunkedPlan(100, 10, 2);
        Assert.areEqual(10, plan.chunks.size());
        Map<String, Object> second = (Map<String, Object>) JSON.deserializeUntyped(plan.chunks[1]);
        Assert.areEqual(2, ((List<Object>) second.get('contextRows')).size());
        Assert.areEqual(12, ((List<Object>) second.get('rows')).size());
    }

    // ---------- Completeness check ----------

    /**
     * Answers every real row of the chunk it is sent (answer cell C<row>) except: neverAnswer rows, and skipOnce rows the
     * first time they are asked. Records each call's Sheet_Data. throwOnRetry throws when a row is asked a second time.
     */
    private class CoverModel implements RfxPrompts.Generator {
        Set<Integer> neverAnswer = new Set<Integer>();
        Set<Integer> skipOnce = new Set<Integer>();
        Boolean throwOnRetry = false;
        Set<Integer> asked = new Set<Integer>();
        List<String> sheetData = new List<String>();

        public String generate(String templateDevName, Map<String, String> inputs) {
            sheetData.add(inputs.get('Sheet_Data'));
            List<Integer> rows = realRows(inputs.get('Sheet_Data'));
            List<Object> items = new List<Object>();
            for (Integer n : rows) {
                Boolean again = asked.contains(n);
                if (again && throwOnRetry) {
                    throw new RfxPrompts.PromptException('model down');
                }
                asked.add(n);
                if (neverAnswer.contains(n) || (skipOnce.contains(n) && !again)) {
                    continue;
                }
                items.add(item('r' + n, 'Question ' + n, 'C' + n, null, 'Free text', new List<String>(), null, null, 'Other'));
            }
            return JSON.serialize(items);
        }
    }

    private static List<Integer> rowNumbers(String sheetData, String key) {
        Map<String, Object> chunk = (Map<String, Object>) JSON.deserializeUntyped(sheetData);
        List<Integer> out = new List<Integer>();
        if (key == 'contextRows') {
            for (Object o : (List<Object>) chunk.get(key)) {
                out.add((Integer) o);
            }
        } else {
            for (Object o : (List<Object>) chunk.get(key)) {
                out.add((Integer) ((Map<String, Object>) o).get('row'));
            }
        }
        return out;
    }

    private static final String NOTE_TAIL = '; they may be headings or instructions). Check the Excel rows listed or run Read RFP again.';

    /** 40 rows (sheet rows 3..42), 20 per chunk, 5 context rows (3..7). */
    private static RfxExtractJob.Plan runCoverage(CoverModel model) {
        RfxPrompts.stub = model;
        RfxPrompts.rawStub = new RawStub();
        RfxExtractJob.Plan plan = chunkedPlan(40, 20, 5);
        Test.startTest();
        new RfxExtractJob(plan, 0).execute(null);
        RfxExtractJob.Plan last = runHeldJobsWithSerializedPlan();
        Test.stopTest();
        return last;
    }

    @IsTest
    static void skippedRowsAreAskedAgainAndMerged() {
        CoverModel model = new CoverModel();
        model.skipOnce.addAll(new List<Integer>{ 25, 26, 27, 28, 29, 30 });
        runCoverage(model);
        Assert.areEqual(3, model.sheetData.size(), 'two chunks + one retry');
        List<Integer> retryRows = rowNumbers(model.sheetData[2], 'rows');
        Assert.areEqual(new List<Integer>{ 3, 4, 5, 6, 7, 25, 26, 27, 28, 29, 30 }, retryRows, 'context rows + only the missing rows');
        Assert.areEqual(new List<Integer>{ 3, 4, 5, 6, 7 }, rowNumbers(model.sheetData[2], 'contextRows'));
        Assert.areEqual(40, [SELECT COUNT() FROM RFx_Question__c]);
        Assert.areEqual('Items ready', opp().RFx_Status__c);
        Assert.isNull(opp().RFx_Last_Error__c);
    }

    @IsTest
    static void rowsStillMissingAfterTwoRetriesAreListedInTheNote() {
        CoverModel model = new CoverModel();
        model.neverAnswer.addAll(new List<Integer>{ 25, 26, 27, 40 });
        RfxExtractJob.Plan last = runCoverage(model);
        Assert.areEqual(4, model.sheetData.size(), 'chunk 0, chunk 1 and 2 retries');
        Assert.areEqual(36, [SELECT COUNT() FROM RFx_Question__c]);
        Assert.areEqual('Items ready', opp().RFx_Status__c);
        Assert.areEqual('4 row(s) were not extracted (rows 25-27, 40' + NOTE_TAIL, opp().RFx_Last_Error__c);
        Assert.areEqual(4, last.missingCount);
    }

    @IsTest
    static void rowsInChunkZeroAreCheckedToo() {
        CoverModel model = new CoverModel();
        model.neverAnswer.add(3);
        runCoverage(model);
        Assert.areEqual(39, [SELECT COUNT() FROM RFx_Question__c]);
        Assert.areEqual('Items ready', opp().RFx_Status__c);
        Assert.areEqual('1 row(s) were not extracted (rows 3' + NOTE_TAIL, opp().RFx_Last_Error__c);
    }

    @IsTest
    static void failingRetryDoesNotFailTheExtraction() {
        CoverModel model = new CoverModel();
        model.skipOnce.add(25);
        model.throwOnRetry = true;
        runCoverage(model);
        Assert.areEqual(3, model.sheetData.size(), 'the failed retry is not repeated');
        Assert.areEqual('Items ready', opp().RFx_Status__c);
        Assert.areEqual(39, [SELECT COUNT() FROM RFx_Question__c]);
        Assert.areEqual('1 row(s) were not extracted (rows 25' + NOTE_TAIL, opp().RFx_Last_Error__c);
    }

    @IsTest
    static void legitimateDuplicateAnswerCellIsNotMissing() {
        CoverModel model = new CoverModel();
        RfxPrompts.stub = model;
        RfxPrompts.rawStub = new RawStub();
        RfxExtractJob.Plan plan = chunkedPlan(20, 20, 5);
        plan.seen.add('Sheet1!C10'); // already created by an earlier chunk
        Test.startTest();
        new RfxExtractJob(plan, 0).execute(null);
        Test.stopTest();
        Assert.areEqual(1, model.sheetData.size(), 'no retry for a row whose cell was already taken');
        Assert.areEqual(19, [SELECT COUNT() FROM RFx_Question__c]);
        Assert.isFalse(opp().RFx_Last_Error__c.contains('not extracted'), opp().RFx_Last_Error__c);
    }

    @IsTest
    static void invalidItemsDoNotCountAsCovered() {
        RfxPrompts.rawStub = new RawStub();
        RfxExtractJob.Plan plan = chunkedPlan(3, 20, 5);
        RfxPrompts.stub = new BlankTextModel();
        Test.startTest();
        new RfxExtractJob(plan, 0).execute(null);
        Test.stopTest();
        Assert.isTrue(opp().RFx_Last_Error__c.contains('3 row(s) were not extracted (rows 3-5'), opp().RFx_Last_Error__c);
    }

    private class BlankTextModel implements RfxPrompts.Generator {
        public String generate(String templateDevName, Map<String, String> inputs) {
            return JSON.serialize(new List<Object>{ item('x', '', 'C3', null, 'Free text', new List<String>(), null, null, 'Other') });
        }
    }

    @IsTest
    static void retriesAreSkippedWhenTimeIsRunningOut() {
        CoverModel model = new CoverModel();
        model.skipOnce.add(25);
        RfxExtractJob.elapsedMsOverride = 999999L;
        runCoverage(model);
        Assert.areEqual(2, model.sheetData.size(), 'no retry call');
        Assert.areEqual('1 row(s) were not extracted (rows 25' + NOTE_TAIL, opp().RFx_Last_Error__c);
    }

    @IsTest
    static void missingRowNoteListsRangesCapped() {
        RfxExtractJob.Plan plan = new RfxExtractJob.Plan();
        plan.sheets.put('Sheet1', new List<Integer>{ 1, 500, 1, 3 });
        for (Integer i = 0; i < 20; i++) {
            RfxExtractJob.addMissing(plan, 'Sheet1', new List<Integer>{ 10 + 5 * i, 11 + 5 * i });
        }
        Assert.areEqual(40, plan.missingCount);
        String note = RfxExtractJob.missingNote(plan);
        Assert.isTrue(note.startsWith('40 row(s) were not extracted (rows 10-11, 15-16, 20-21'), note);
        Assert.isTrue(note.contains(', and more' + NOTE_TAIL), note);
        Assert.areEqual(15, note.substringBefore(', and more').split(',').size());
    }

    @IsTest
    static void missingRowsAreSheetQualifiedWithSeveralSheets() {
        RfxExtractJob.Plan plan = new RfxExtractJob.Plan();
        plan.sheets.put('A', new List<Integer>{ 1, 9, 1, 3 });
        plan.sheets.put('B', new List<Integer>{ 1, 9, 1, 3 });
        RfxExtractJob.addMissing(plan, 'A', new List<Integer>{ 4, 5, 6 });
        RfxExtractJob.addMissing(plan, 'B', new List<Integer>{ 7 });
        Assert.areEqual('4 row(s) were not extracted (rows A!4-6, B!7' + NOTE_TAIL, RfxExtractJob.missingNote(plan));
    }

    @IsTest
    static void eighteenChunksKeepProgressAndPlanSize() {
        RfxExtractJob.Plan plan = chunkedPlan(358, 20, 5);
        Assert.areEqual(18, plan.chunks.size());
        Assert.areEqual('17 of 18 chunks done', RfxJobs.progressText(17, 18, 'chunks'));
        Integer size = JSON.serialize(plan).length();
        Assert.isTrue(size < 400000, 'Plan JSON is ' + size + ' characters');
        RfxPrompts.stub = new CoverModel();
        RfxPrompts.rawStub = new RawStub();
        Test.startTest();
        new RfxExtractJob(plan, 0).execute(null);
        Assert.areEqual('1 of 18 chunks done', progress());
        // Only three chunks inline: each Opportunity update runs the org's flows, which share this transaction's SOQL limit.
        RfxExtractJob.Plan third = runNextHeldWithSerializedPlan();
        runNextHeldWithSerializedPlan();
        Test.stopTest();
        Assert.areEqual('3 of 18 chunks done', progress());
        Assert.areEqual(60, [SELECT COUNT() FROM RFx_Question__c]);
        Assert.areEqual(1, RfxJobs.heldInTest.size());
        Assert.areEqual(0, third.missingCount);
    }

    private class Fixed implements HttpCalloutMock {
        final HttpResponse res;
        Fixed(HttpResponse res) {
            this.res = res;
        }
        public HttpResponse respond(HttpRequest req) {
            return res;
        }
    }

    private class Ctx implements System.FinalizerContext {
        final System.ParentJobResult result;
        final Exception ex;
        Ctx(System.ParentJobResult result, Exception ex) {
            this.result = result;
            this.ex = ex;
        }
        public Id getAsyncApexJobId() { return null; }
        public String getRequestId() { return null; }
        public System.ParentJobResult getResult() { return result; }
        public Exception getException() { return ex; }
    }
}
@IsTest
private class RfxDraftTest {
    /** Canned model: replies by item number, records every call. */
    private class StubModel implements RfxPrompts.Generator {
        Map<String, List<Map<String, String>>> calls = new Map<String, List<Map<String, String>>>();

        public String generate(String templateDevName, Map<String, String> inputs) {
            Assert.areEqual(RfxDraftJob.TEMPLATE, templateDevName);
            Map<String, Object> q = (Map<String, Object>) JSON.deserializeUntyped(inputs.get('Question'));
            String ref = (String) q.get('itemRef');
            if (!calls.containsKey(ref)) {
                calls.put(ref, new List<Map<String, String>>());
            }
            calls.get(ref).add(inputs);
            Integer n = calls.get(ref).size();
            switch on ref {
                when '1.1' {
                    // First draft too long (limit 10 words), retry fits.
                    String text = n == 1 ? 'UVC operates a 24x7 security operations center staffed by analysts across several US time zones today.'
                                         : 'UVC runs a 24x7 US SOC.';
                    return reply(text, null, new List<Object>{ 'UVC SOC overview.pdf' });
                }
                when '1.2' {
                    return '```json\n' + reply('UVC will register with the State before award. [registration date]', 'pc',
                        new List<Object>{ 'a.pdf', 'b.docx', 'c.pptx' }) + '\n```';
                }
                when '2.1' {
                    return reply('yes', null, new List<Object>{ 'x.pdf', 'y.pdf' });
                }
                when '3.1' {
                    return 'I cannot answer that.';
                }
                when '4.1' {
                    return reply('This answer is always far too long for the limit.', null, new List<Object>());
                }
                when else {
                    return reply('Redrafted answer.', null, new List<Object>());
                }
            }
        }
    }

    private static String reply(String response, String choice, List<Object> sources) {
        return JSON.serialize(new Map<String, Object>{
            'response' => response, 'choice' => choice, 'evidence' => 'SOC 2 Type II report [date]',
            'risks' => 'Confirm staffing numbers.', 'sources' => sources
        });
    }

    /** Canned Sales Kit search: passages by the start of the question text. */
    private class KitStub implements RfxKnowledge.Retriever {
        Map<String, List<RfxKnowledge.Passage>> byQuestion = new Map<String, List<RfxKnowledge.Passage>>();

        KitStub add(String questionStart, List<String> fileNames) {
            List<RfxKnowledge.Passage> passages = new List<RfxKnowledge.Passage>();
            for (Integer i = 0; i < fileNames.size(); i++) {
                passages.add(new RfxKnowledge.Passage(fileNames[i], 'https://example.test/' + i,
                    'Passage number ' + i + ' of the Sales Kit.', 0.9 - i * 0.01));
            }
            byQuestion.put(questionStart, passages);
            return this;
        }

        public List<RfxKnowledge.Passage> search(String queryText, Integer candidates) {
            for (String start : byQuestion.keySet()) {
                if (queryText.startsWith(start)) {
                    return byQuestion.get(start);
                }
            }
            return new List<RfxKnowledge.Passage>();
        }
    }

    /** Canned model: the same reply to every call, records every call. */
    private class FixedModel implements RfxPrompts.Generator {
        final String answer;
        List<Map<String, String>> calls = new List<Map<String, String>>();

        FixedModel(String answer) {
            this.answer = answer;
        }

        public String generate(String templateDevName, Map<String, String> inputs) {
            calls.add(inputs);
            return answer;
        }
    }

    private static String fullReply(String response, String choice, String evidence, String risks, List<Object> sources) {
        return JSON.serialize(new Map<String, Object>{
            'response' => response, 'choice' => choice, 'evidence' => evidence, 'risks' => risks, 'sources' => sources
        });
    }

    private static RFx_Offering__c offering(String name, String description) {
        RFx_Offering__c o = new RFx_Offering__c(Name = name, Offering_Id__c = 'id-' + name, Active__c = true,
            Description__c = description);
        insert o;
        return o;
    }

    private static String catalogLabel(String offeringName) {
        return RfxCatalog.COMPANY_SOURCE.replace('Company text', offeringName);
    }

    /** Drafts one in-memory question with the given model reply and returns what would be written. */
    private static RFx_Question__c draftOne(RFx_Question__c q, FixedModel model) {
        RfxPrompts.stub = model;
        return new RfxDraftJob(opp().Id, null, null).draft(q, 'Agency: Test.');
    }

    private static RFx_Question__c freeText(String text) {
        return new RFx_Question__c(Item_Ref__c = '7.1', Question_Text__c = text, Answer_Type__c = 'Free text');
    }

    private static void assertNoPrice(RFx_Question__c drafted) {
        for (String field : new List<String>{ 'Draft_Response__c', 'Choice__c', 'Evidence__c', 'Risks__c', 'Sources__c' }) {
            String value = (String) drafted.get(field);
            Assert.isFalse(RfxCatalogParser.wouldScrub(value), field + ' has price text: ' + value);
        }
    }

    @TestSetup
    static void setup() {
        RfxTestData.grantRunner();
        Account a = new Account(Name = 'State of Example (test)');
        insert a;
        Opportunity o = new Opportunity(Name = 'State of Example RFP 2027-114', AccountId = a.Id, StageName = 'Lead/Qualification',
            CloseDate = Date.today().addDays(30), Sector__c = 'SLED', RFx_Status__c = 'Items ready',
            RFx_File_URL__c = 'https://uvcpoc.sharepoint.com/:x:/s/Bids/EaMockLink');
        insert o;
        String loc = '{"sheet":"Vendor Response","answer":"D6"}';
        String locChoice = '{"sheet":"Vendor Response","answer":"D7","choice":"C7"}';
        insert new List<RFx_Question__c>{
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = '1.1', Question_Text__c = 'Describe your SOC. (Maximum 10 words)',
                Answer_Type__c = 'Free text', Max_Length__c = 10, Length_Unit__c = 'Words', Answer_Location__c = loc, Status__c = 'New'),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = '1.2', Question_Text__c = 'Registered in the State?',
                Answer_Type__c = 'Free text', Allowed_Values__c = 'C;PC;NC', Answer_Location__c = locChoice, Status__c = 'New'),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = '2.1', Question_Text__c = 'Retainer included?',
                Answer_Type__c = 'Fixed choice', Allowed_Values__c = 'Yes;No', Answer_Location__c = loc, Status__c = 'New'),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = '3.1', Question_Text__c = 'Certifications?',
                Answer_Type__c = 'Free text', Answer_Location__c = loc, Status__c = 'New'),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = '4.1', Question_Text__c = 'Staffing? (Maximum 3 words)',
                Answer_Type__c = 'Free text', Max_Length__c = 3, Length_Unit__c = 'Words', Answer_Location__c = loc, Status__c = 'New'),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = '5.1', Question_Text__c = 'Pricing tab',
                Answer_Type__c = 'Pricing', Answer_Location__c = loc, Status__c = 'Skipped')
        };
    }

    private static Opportunity opp() {
        return [SELECT Id, RFx_Status__c, RFx_Last_Error__c FROM Opportunity LIMIT 1];
    }

    private static Map<String, RFx_Question__c> questions() {
        Map<String, RFx_Question__c> out = new Map<String, RFx_Question__c>();
        for (RFx_Question__c q : [SELECT Id, Item_Ref__c, Status__c, Draft_Response__c, Choice__c, Evidence__c, Risks__c,
                                         Sources__c, Match_Level__c, Answer_Type__c FROM RFx_Question__c]) {
            out.put(q.Item_Ref__c, q);
        }
        return out;
    }

    private static void drainJobs() {
        Integer guard = 0;
        while (!RfxJobs.heldInTest.isEmpty() && guard++ < 20) {
            RfxJobs.heldInTest.remove(0).execute(null);
        }
    }

    private static RfxFiles.Result run(String action, Id questionId, String note) {
        RfxFiles.Request r = new RfxFiles.Request();
        r.opportunityId = opp().Id;
        r.action = action;
        r.questionId = questionId;
        r.note = note;
        RfxFiles.Result out;
        // runAs the same user so the RFx File Runner assignment from setup is seen by FeatureManagement.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            out = RfxFiles.run(new List<RfxFiles.Request>{ r })[0];
        }
        return out;
    }

    @IsTest
    static void draftsEveryNewItemAndAppliesAnswerRules() {
        StubModel model = new StubModel();
        RfxPrompts.stub = model;
        // Sources now come from what was supplied, not from the model's list.
        RfxKnowledge.stub = new KitStub()
            .add('Describe your SOC', new List<String>{ 'UVC SOC overview.pdf' })
            .add('Registered in the State', new List<String>{ 'a.pdf', 'b.docx', 'c.pptx' })
            .add('Retainer included', new List<String>{ 'x.pdf', 'y.pdf' });

        Test.startTest();
        RfxFiles.Result started = run('draft', null, null);
        Assert.isTrue(started.success, started.message);
        Assert.isTrue(started.message.contains('Drafting 5 response(s)'), started.message);
        Assert.areEqual('Drafting', opp().RFx_Status__c);
        drainJobs();
        Test.stopTest();

        Opportunity o = opp();
        Assert.areEqual('In approval', o.RFx_Status__c);
        Assert.isTrue(o.RFx_Last_Error__c.contains('3.1:'), o.RFx_Last_Error__c);
        Map<String, RFx_Question__c> q = questions();

        // 1.1: too long first, the retry gets the problem as a Revision Note and fits.
        Assert.areEqual(2, model.calls.get('1.1').size());
        Assert.isTrue(model.calls.get('1.1')[1].get('Revision_Note').contains('limit is 10 words'), model.calls.get('1.1')[1].get('Revision_Note'));
        Assert.areEqual('(none)', model.calls.get('1.1')[0].get('Revision_Note'));
        Assert.isTrue(model.calls.get('1.1')[0].get('Knowledge').startsWith('Source: UVC SOC overview.pdf'), model.calls.get('1.1')[0].get('Knowledge'));
        Assert.areEqual(model.calls.get('1.1')[0].get('Knowledge'), model.calls.get('1.1')[1].get('Knowledge'), 'the retry gets the same knowledge');
        Assert.isTrue(model.calls.get('1.1')[0].get('Bid_Context').contains('State of Example (test)'));
        Assert.areEqual('UVC runs a 24x7 US SOC.', q.get('1.1').Draft_Response__c);
        Assert.areEqual('Drafted', q.get('1.1').Status__c);
        Assert.areEqual('Weak', q.get('1.1').Match_Level__c);
        Assert.areEqual('UVC SOC overview.pdf', q.get('1.1').Sources__c);

        // 1.2: choice cell, model said "pc" -> PC.
        Map<String, Object> sent = (Map<String, Object>) JSON.deserializeUntyped(model.calls.get('1.2')[0].get('Question'));
        Assert.areEqual(true, sent.get('hasChoiceCell'));
        Assert.areEqual(new List<Object>{ 'C', 'PC', 'NC' }, sent.get('allowedValues'));
        Assert.areEqual('PC', q.get('1.2').Choice__c);
        Assert.areEqual('Strong', q.get('1.2').Match_Level__c);
        Assert.areEqual('a.pdf\nb.docx\nc.pptx', q.get('1.2').Sources__c);
        Assert.areEqual(1, model.calls.get('1.2').size());

        // 2.1: Fixed choice "yes" -> "Yes".
        Assert.areEqual('Yes', q.get('2.1').Draft_Response__c);
        Assert.areEqual('Partial', q.get('2.1').Match_Level__c);
        Assert.isNull(q.get('2.1').Choice__c);

        // 3.1: model failed -> still New.
        Assert.areEqual('New', q.get('3.1').Status__c);
        Assert.isNull(q.get('3.1').Draft_Response__c);

        // 4.1: still too long after the retry -> kept, flagged in Risks.
        Assert.areEqual(2, model.calls.get('4.1').size());
        Assert.areEqual('Drafted', q.get('4.1').Status__c);
        Assert.isTrue(q.get('4.1').Risks__c.startsWith('ANSWER RULES NOT MET: The response has 10 words; the limit is 3 words.'), q.get('4.1').Risks__c);
        Assert.areEqual('No Match', q.get('4.1').Match_Level__c);
        Assert.isNull(q.get('4.1').Sources__c);

        // 5.1: pricing is never drafted.
        Assert.isFalse(model.calls.containsKey('5.1'));
        Assert.areEqual('Skipped', q.get('5.1').Status__c);
    }

    @IsTest
    static void redraftsOneItemWithReviewerNote() {
        StubModel model = new StubModel();
        RfxPrompts.stub = model;
        RFx_Question__c q11 = questions().get('1.1');
        q11.Status__c = 'Rejected';
        q11.Item_Ref__c = '9.9';
        update q11;

        Test.startTest();
        RfxFiles.Result r = run('redraft', q11.Id, 'Shorter please');
        Assert.isTrue(r.success, r.message);
        Assert.isTrue(r.message.contains('with your note'));
        drainJobs();
        Test.stopTest();

        RFx_Question__c after = [SELECT Status__c, Draft_Response__c FROM RFx_Question__c WHERE Id = :q11.Id];
        Assert.areEqual('Drafted', after.Status__c);
        Assert.areEqual('Redrafted answer.', after.Draft_Response__c);
        Assert.areEqual('Shorter please', model.calls.get('9.9')[0].get('Revision_Note'));
        Assert.areEqual(1, model.calls.size(), 'only that item was drafted');
        Assert.areEqual('Items ready', opp().RFx_Status__c, 'redraft leaves RFx Status alone');
    }

    @IsTest
    static void redraftReportsModelFailureOnOpportunity() {
        RfxPrompts.stub = new StubModel();
        RFx_Question__c q31 = questions().get('3.1');
        Test.startTest();
        run('redraft', q31.Id, null);
        drainJobs();
        Test.stopTest();
        Assert.isTrue(opp().RFx_Last_Error__c.contains('3.1:'));
        Assert.areEqual('New', [SELECT Status__c FROM RFx_Question__c WHERE Id = :q31.Id].Status__c);
    }

    @IsTest
    static void redraftRefusesLockedPricingAndUnknownItems() {
        Map<String, RFx_Question__c> q = questions();
        RFx_Question__c submitted = q.get('1.2');
        submitted.Status__c = 'Submitted';
        update submitted;

        Assert.isTrue(run('redraft', submitted.Id, null).message.contains('locked'));
        Assert.isTrue(run('redraft', q.get('5.1').Id, null).message.contains('pricing item'));
        Assert.isTrue(run('redraft', null, null).message.contains('Say which'));

        Account other = new Account(Name = 'Other');
        insert other;
        Opportunity o2 = new Opportunity(Name = 'Other', AccountId = other.Id, StageName = 'Lead/Qualification', CloseDate = Date.today().addDays(5));
        insert o2;
        RFx_Question__c foreign = new RFx_Question__c(Opportunity__c = o2.Id, Question_Text__c = 'x', Status__c = 'New');
        insert foreign;
        Assert.isTrue(run('redraft', foreign.Id, null).message.contains('not on this Opportunity'));
    }

    @IsTest
    static void draftRefusesWhenBusyOrNothingNew() {
        Opportunity o = opp();
        update new Opportunity(Id = o.Id, RFx_Status__c = 'Reading');
        Assert.isTrue(run('draft', null, null).message.contains('already running'));

        update new Opportunity(Id = o.Id, RFx_Status__c = 'Items ready');
        List<RFx_Question__c> all = [SELECT Id FROM RFx_Question__c WHERE Status__c = 'New'];
        for (RFx_Question__c q : all) {
            q.Status__c = 'Drafted';
        }
        update all;
        Assert.isTrue(run('draft', null, null).message.contains('no New RFx Questions'));
    }

    @IsTest
    static void nothingDraftedReturnsToItemsReady() {
        RfxPrompts.stub = new StubModel();
        delete [SELECT Id FROM RFx_Question__c WHERE Item_Ref__c != '3.1'];
        Test.startTest();
        run('draft', null, null);
        drainJobs();
        Test.stopTest();
        Assert.areEqual('Items ready', opp().RFx_Status__c);
    }

    @IsTest
    static void answerRulesHelpers() {
        RFx_Question__c q = new RFx_Question__c(Allowed_Values__c = 'C; PC ;NC', Answer_Type__c = 'Fixed choice',
            Max_Length__c = 5, Length_Unit__c = 'Characters');
        Assert.areEqual(new List<String>{ 'C', 'PC', 'NC' }, RfxAnswerRules.allowed(q));
        Assert.areEqual('PC', RfxAnswerRules.canonical(q, ' pc '));
        Assert.isNull(RfxAnswerRules.canonical(q, 'maybe'));
        Assert.isNull(RfxAnswerRules.canonical(q, ''));
        Assert.areEqual(0, RfxAnswerRules.wordCount('  '));
        Assert.areEqual(3, RfxAnswerRules.wordCount(' one\ntwo  three '));
        Assert.areEqual(0, RfxAnswerRules.lengthOf(q, null));
        Assert.isFalse(RfxAnswerRules.hasChoiceCell(q));

        List<String> p = RfxAnswerRules.problems(q, 'Maybe so', null);
        Assert.areEqual(2, p.size(), String.valueOf(p));
        Assert.isTrue(p[0].contains('8 characters'));
        Assert.isTrue(p[1].contains('exactly one of'));
        Assert.areEqual('The response is empty.', RfxAnswerRules.problems(q, null, null)[0]);
        Assert.isTrue(RfxAnswerRules.problems(q, 'NC', null).isEmpty());

        Assert.areEqual(RfxDraftJob.NO_KNOWLEDGE, RfxKnowledge.forQuestion(q));
    }

    // ---- Task 6: sources and Match Level from what Apex supplied; price scrub ----

    @IsTest
    static void catalogOnlyGivesOfferingsBased() {
        Assert.areEqual('Offerings-based', RfxDraftJob.matchLevel(1, 0));
        Assert.areEqual('Offerings-based', RfxDraftJob.matchLevel(2, 0));
        Assert.areEqual('Offerings-based', RfxDraftJob.matchLevel(5, 0));
    }

    @IsTest
    static void mixedSourcesUseCountRule() {
        Assert.areEqual('Partial', RfxDraftJob.matchLevel(1, 1));
        Assert.areEqual('Strong', RfxDraftJob.matchLevel(1, 2));
        Assert.areEqual('Weak', RfxDraftJob.matchLevel(0, 1));
        Assert.areEqual('Partial', RfxDraftJob.matchLevel(0, 2));
        Assert.areEqual('Strong', RfxDraftJob.matchLevel(0, 3));
    }

    @IsTest
    static void noSourcesNoMatch() {
        Assert.areEqual('No Match', RfxDraftJob.matchLevel(0, 0));
        Assert.areEqual('No Match', RfxDraftJob.matchLevel(null, null));
    }

    @IsTest
    static void modelOmitsSourcesStillListsCatalog() {
        RFx_Offering__c o = offering('Managed SOC', 'A 24x7 managed security operations service.');
        RFx_Question__c q = freeText('Describe your managed SOC.');
        q.Offering__c = o.Id;
        RFx_Question__c d = draftOne(q, new FixedModel(fullReply('UVC runs a SOC.', null, null, null, new List<Object>())));
        Assert.areEqual(catalogLabel('Managed SOC'), d.Sources__c);
        Assert.areEqual('Offerings-based', d.Match_Level__c);
    }

    @IsTest
    static void modelInventsSourcesIgnored() {
        RFx_Question__c d = draftOne(freeText('Describe your SOC.'), new FixedModel(fullReply('UVC runs a SOC.', null, null, null,
            new List<Object>{ catalogLabel('Fake'), 'fake.pdf' })));
        Assert.isNull(d.Sources__c);
        Assert.isNull(d.Source_Links__c, 'No Sales Kit file, no link');
        Assert.areEqual('No Match', d.Match_Level__c);
        Assert.areEqual('UVC runs a SOC.', d.Draft_Response__c);
    }

    @IsTest
    static void modelOmitsSalesKitSources() {
        RfxKnowledge.stub = new KitStub().add('Describe', new List<String>{ 'a.pdf', 'b.pdf' });
        RFx_Question__c d = draftOne(freeText('Describe your SOC.'),
            new FixedModel(fullReply('UVC runs a SOC.', null, null, null, new List<Object>())));
        Assert.areEqual('a.pdf\nb.pdf', d.Sources__c);
        Assert.areEqual('<a href="https://example.test/0" target="_blank" rel="noopener noreferrer">a.pdf</a><br>'
            + '<a href="https://example.test/1" target="_blank" rel="noopener noreferrer">b.pdf</a>', d.Source_Links__c);
        Assert.areEqual('Partial', d.Match_Level__c);
    }

    @IsTest
    static void repeatedFileNameCountsPassagesNotNames() {
        RfxKnowledge.stub = new KitStub().add('Describe', new List<String>{ 'kit.pdf', 'kit.pdf', 'kit.pdf' });
        RFx_Question__c d = draftOne(freeText('Describe your SOC.'),
            new FixedModel(fullReply('UVC runs a SOC.', null, null, null, new List<Object>{ 'kit.pdf' })));
        Assert.areEqual('kit.pdf', d.Sources__c);
        Assert.areEqual('Strong', d.Match_Level__c);
    }

    @IsTest
    static void draftPassesCatalogTextToTemplate() {
        RFx_Offering__c o = offering('Incident Response', 'Retainer-based incident response with a 1-hour callback.');
        RFx_Question__c q = freeText('Describe incident response. (Maximum 3 words)');
        q.Max_Length__c = 3;
        q.Length_Unit__c = 'Words';
        q.Offering__c = o.Id;
        FixedModel model = new FixedModel(fullReply('This answer is far too long.', null, null, null, new List<Object>()));
        RFx_Question__c d = draftOne(q, model);
        Assert.areEqual(2, model.calls.size(), 'too long, so retried');
        String knowledge = model.calls[0].get('Knowledge');
        Assert.isTrue(knowledge.contains('Source: ' + catalogLabel('Incident Response')), knowledge);
        Assert.isTrue(knowledge.contains('Retainer-based incident response with a 1-hour callback.'), knowledge);
        Assert.areEqual(knowledge, model.calls[1].get('Knowledge'));
        Assert.areEqual('Offerings-based', d.Match_Level__c);
    }

    @IsTest
    static void draftWithoutOfferingUnchanged() {
        FixedModel model = new FixedModel(fullReply('UVC runs a SOC.', null, 'SOC 2 report [date]', 'Confirm staffing.', new List<Object>()));
        RFx_Question__c d = draftOne(freeText('Describe your SOC.'), model);
        Assert.areEqual(RfxDraftJob.NO_KNOWLEDGE, model.calls[0].get('Knowledge'));
        Assert.areEqual('UVC runs a SOC.', d.Draft_Response__c);
        Assert.areEqual('SOC 2 report [date]', d.Evidence__c);
        Assert.areEqual('Confirm staffing.', d.Risks__c);
        Assert.isNull(d.Sources__c);
        Assert.areEqual('No Match', d.Match_Level__c);
        Assert.areEqual('Drafted', d.Status__c);
    }

    @IsTest
    static void pricingQuestionStillSkipped() {
        RFx_Offering__c o = offering('Managed SOC', 'A managed SOC.');
        RFx_Question__c pricing = questions().get('5.1');
        pricing.Offering__c = o.Id;
        update pricing;
        StubModel model = new StubModel();
        RfxPrompts.stub = model;
        Test.startTest();
        run('draft', null, null);
        drainJobs();
        Test.stopTest();
        Assert.isFalse(model.calls.containsKey('5.1'));
        RFx_Question__c after = [SELECT Status__c, Draft_Response__c, Sources__c, Match_Level__c FROM RFx_Question__c WHERE Id = :pricing.Id];
        Assert.areEqual('Skipped', after.Status__c);
        Assert.isNull(after.Draft_Response__c);
        Assert.isNull(after.Sources__c);
        Assert.isTrue(run('redraft', pricing.Id, null).message.contains('pricing item'));
    }

    @IsTest
    static void sourceLabelsHaveNoPriceText() {
        RFx_Offering__c o = offering('Managed SOC', 'A managed SOC.');
        RfxKnowledge.stub = new KitStub().add('Describe', new List<String>{ 'Rates $500.pdf', 'Ok.pdf' });
        RFx_Question__c q = freeText('Describe your managed SOC.');
        q.Offering__c = o.Id;
        RFx_Question__c d = draftOne(q, new FixedModel(fullReply('UVC runs a SOC.', null, null, null,
            new List<Object>{ 'Rates $500.pdf' })));
        Assert.areEqual(catalogLabel('Managed SOC') + '\nOk.pdf', d.Sources__c);
        Assert.isFalse(d.Sources__c.contains('Rates'), d.Sources__c);
        Assert.areEqual('Partial', d.Match_Level__c, '1 catalog entry + 1 passage; the price-named file is never supplied');
        assertNoPrice(d);
    }

    @IsTest
    static void draftTextHasNoPriceText() {
        RFx_Offering__c o = offering('Managed SOC', 'A 24x7 managed SOC. It costs $500 per month.');
        RfxKnowledge.stub = new PriceKit();
        RFx_Question__c q = freeText('Describe your managed SOC.');
        q.Offering__c = o.Id;
        FixedModel model = new FixedModel(fullReply('UVC runs a SOC.', null, null, null, new List<Object>()));
        draftOne(q, model);
        String knowledge = model.calls[0].get('Knowledge');
        Assert.isTrue(knowledge.contains('A 24x7 managed SOC.'), knowledge);
        Assert.isTrue(knowledge.contains('Kit passage stays.'), knowledge);
        Assert.isFalse(knowledge.contains('$'), knowledge);
        Assert.isFalse(RfxCatalogParser.wouldScrub(knowledge), knowledge);
    }

    /** One Sales Kit passage with a price sentence. */
    private class PriceKit implements RfxKnowledge.Retriever {
        public List<RfxKnowledge.Passage> search(String queryText, Integer candidates) {
            return new List<RfxKnowledge.Passage>{
                new RfxKnowledge.Passage('kit.pdf', 'https://example.test/kit', 'Kit passage stays. Fee is USD 900 yearly.', 0.9)
            };
        }
    }

    @IsTest
    static void allowedValueWithPriceNeverStored() {
        RFx_Question__c q = new RFx_Question__c(Item_Ref__c = '7.2', Question_Text__c = 'Which option?', Answer_Type__c = 'Fixed choice',
            Allowed_Values__c = 'Yes;Option $500', Answer_Location__c = '{"sheet":"S","answer":"D7","choice":"C7"}');
        FixedModel model = new FixedModel(fullReply('Option $500', 'option $500', 'Option $500 applies.', 'Option $500.', new List<Object>()));
        RFx_Question__c d = draftOne(q, model);
        Assert.areEqual(2, model.calls.size(), 'scrubbed empty draft breaks the rules, so retried');
        Assert.isNull(d.Draft_Response__c);
        Assert.isNull(d.Choice__c);
        Assert.isNull(d.Evidence__c);
        Assert.isTrue(d.Risks__c.startsWith('ANSWER RULES NOT MET: The response is empty.'), d.Risks__c);
        Assert.isTrue(d.Risks__c.contains(RfxDraftJob.PRICE_RULE), d.Risks__c);
        assertNoPrice(d);

        // A canonical match to a price-bearing value is not written back either.
        q.Allowed_Values__c = 'Yes;Option $500;No';
        d = draftOne(q, new FixedModel(fullReply('yes', 'no', null, null, new List<Object>())));
        Assert.areEqual('Yes', d.Draft_Response__c);
        Assert.areEqual('No', d.Choice__c);
        Assert.isNull(d.Risks__c);
        assertNoPrice(d);
    }

    @IsTest
    static void fixedChoiceWithPriceIsScrubbed() {
        RFx_Question__c q = new RFx_Question__c(Item_Ref__c = '7.3', Question_Text__c = 'Comply?', Answer_Type__c = 'Fixed choice',
            Allowed_Values__c = 'C;PC;NC', Answer_Location__c = '{"sheet":"S","answer":"D7","choice":"C7"}');
        FixedModel model = new FixedModel(fullReply('C', 'C $5', null, null, new List<Object>()));
        RFx_Question__c d = draftOne(q, model);
        Assert.areEqual(2, model.calls.size());
        Assert.isNull(d.Choice__c);
        Assert.areEqual('C', d.Draft_Response__c);
        Assert.areEqual('ANSWER RULES NOT MET: The choice must be one of: C, PC, NC.', d.Risks__c);
        assertNoPrice(d);
    }

    private class FailingKit implements RfxKnowledge.Retriever {
        public List<RfxKnowledge.Passage> search(String queryText, Integer candidates) {
            throw new CalloutException('Data 360 is not reachable');
        }
    }

    @IsTest
    static void failedSalesKitSearchIsWrittenToRisks() {
        RfxKnowledge.stub = new FailingKit();
        RFx_Question__c d = draftOne(freeText('Describe your SOC.'), new FixedModel(fullReply('UVC runs a SOC.', null, null, 'Confirm staffing.', new List<Object>())));
        Assert.isTrue(d.Risks__c.startsWith(RfxDraftJob.SEARCH_FAILED), d.Risks__c);
        Assert.isTrue(d.Risks__c.contains('Confirm staffing.'), 'The model risks are kept: ' + d.Risks__c);
        Assert.areEqual('Drafted', d.Status__c);
    }

    @IsTest
    static void modelPriceIsScrubbed() {
        FixedModel model = new FixedModel(fullReply('UVC runs a 24x7 SOC. Costs $500.', null,
            'SOC 2 Type II report. Fee is US$ 5 a seat.', 'Confirm staffing. Offer 20% off.', new List<Object>()));
        RFx_Question__c d = draftOne(freeText('Describe your SOC.'), model);
        Assert.areEqual(1, model.calls.size());
        Assert.areEqual('UVC runs a 24x7 SOC.', d.Draft_Response__c);
        Assert.areEqual('SOC 2 Type II report.', d.Evidence__c);
        Assert.areEqual('Confirm staffing.', d.Risks__c);
        assertNoPrice(d);
    }

    // ---- Exemplars: past approved answers (sanitized) passed as a style guide ----

    /** Gives the running user RFx Exemplar access, as an admin running a draft would have. */
    private static void grantExemplarReader() {
        Id ps = [SELECT Id FROM PermissionSet WHERE Name = 'RFx_Exemplar_Access'].Id;
        Id me = UserInfo.getUserId();
        if ([SELECT COUNT() FROM PermissionSetAssignment WHERE AssigneeId = :me AND PermissionSetId = :ps] == 0) {
            System.runAs(new User(Id = me)) {
                insert new PermissionSetAssignment(AssigneeId = me, PermissionSetId = ps);
            }
        }
    }

    @IsTest
    static void draftPassesMatchingExemplarsToTemplate() {
        grantExemplarReader();
        insert new List<RFx_Exemplar__c>{
            new RFx_Exemplar__c(Key__c = 'd|s|1', Question__c = 'Describe your security operations center staffing.',
                Answer__c = '[UVC] runs a [NUMBER]-analyst SOC in [LOCATION].', Category__c = 'Security Operations', Shape__c = 'narrative'),
            new RFx_Exemplar__c(Key__c = 'd|s|2', Question__c = 'Parking policy for visitors?',
                Answer__c = 'Visitors park in lot [OTHER_FACT].', Category__c = 'Facilities', Shape__c = 'table')
        };
        RFx_Question__c q = freeText('Describe your security operations center. (Maximum 3 words)');
        q.Topic__c = 'Security Operations';
        q.Max_Length__c = 3;
        q.Length_Unit__c = 'Words';
        FixedModel model = new FixedModel(fullReply('This answer is far too long.', null, null, null, new List<Object>()));
        RFx_Question__c d;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            d = draftOne(q, model);
        }
        Assert.areEqual(2, model.calls.size(), 'too long, so retried');
        String exemplars = model.calls[0].get('Exemplars');
        Assert.isTrue(exemplars.startsWith('Example 1\nQuestion: Describe your security operations center staffing.'), exemplars);
        Assert.isFalse(exemplars.contains('Parking'), exemplars);
        Assert.areEqual(exemplars, model.calls[1].get('Exemplars'), 'the retry gets the same exemplars');
        Assert.areEqual('Drafted', d.Status__c);
    }

    @IsTest
    static void draftWithoutExemplarsSendsNoneAndStillDrafts() {
        FixedModel model = new FixedModel(fullReply('UVC runs a SOC.', null, null, null, new List<Object>()));
        RFx_Question__c d = draftOne(freeText('Describe your SOC.'), model);
        Assert.isTrue(model.calls[0].containsKey('Exemplars'), 'the input is always supplied');
        Assert.areEqual('(none)', model.calls[0].get('Exemplars'), 'never an empty input value');
        Assert.areEqual('UVC runs a SOC.', d.Draft_Response__c);
        Assert.areEqual('Drafted', d.Status__c);
    }

    @IsTest
    static void draftAllSuppliesExemplarsInputOnEveryCall() {
        StubModel model = new StubModel();
        RfxPrompts.stub = model;
        Test.startTest();
        run('draft', null, null);
        drainJobs();
        Test.stopTest();
        Assert.isFalse(model.calls.isEmpty(), 'the model was called');
        for (List<Map<String, String>> calls : model.calls.values()) {
            for (Map<String, String> inputs : calls) {
                Assert.isTrue(inputs.containsKey('Exemplars'), String.valueOf(inputs.keySet()));
                Assert.isTrue(String.isNotBlank(inputs.get('Exemplars')), 'never blank');
            }
        }
        Assert.areEqual('In approval', opp().RFx_Status__c);
    }

    @IsTest
    static void parsesModelObjects() {
        Assert.areEqual('x', RfxPrompts.jsonObject('Sure: {"response":"x"} done').get('response'));
        for (String bad : new List<String>{ '', 'nothing', '{not json}' }) {
            try {
                RfxPrompts.jsonObject(bad);
                Assert.fail('Expected PromptException for ' + bad);
            } catch (RfxPrompts.PromptException e) {
                Assert.isNotNull(e.getMessage());
            }
        }
    }
}
@IsTest
private class RfxUiTest {
    @TestSetup
    static void setup() {
        RfxTestData.grantRunner();
        RfxTestData.grantProposalManager();
        Account a = new Account(Name = 'RFx UI test');
        insert a;
        Opportunity o = new Opportunity(Name = 'State of Example RFP UI', AccountId = a.Id, StageName = 'Lead/Qualification',
            CloseDate = Date.today().addDays(30), Sector__c = 'SLED', RFx_Status__c = 'In approval',
            RFx_Last_Error__c = 'note', RFx_Output_URL__c = 'https://example.invalid/out.xlsx');
        insert o;
        String loc = '{"sheet":"Vendor Response","answer":"D6"}';
        String locChoice = '{"sheet":"Vendor Response","answer":"D7","choice":"C7"}';
        insert new List<RFx_Question__c>{
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = 'ok', Question_Text__c = 'Q', Answer_Type__c = 'Free text',
                Status__c = 'Drafted', Draft_Response__c = 'A fine answer.', Max_Length__c = 10, Length_Unit__c = 'Words', Answer_Location__c = loc),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = 'long', Question_Text__c = 'Q', Answer_Type__c = 'Free text',
                Status__c = 'Drafted', Draft_Response__c = 'one two three four', Max_Length__c = 3, Length_Unit__c = 'Words', Answer_Location__c = loc),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = 'choice', Question_Text__c = 'Q', Answer_Type__c = 'Free text',
                Allowed_Values__c = 'C;PC;NC', Status__c = 'Drafted', Draft_Response__c = 'We comply.', Answer_Location__c = locChoice),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = 'fixed', Question_Text__c = 'Q', Answer_Type__c = 'Fixed choice',
                Allowed_Values__c = 'Yes;No', Status__c = 'Drafted', Draft_Response__c = 'yes', Answer_Location__c = loc),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = 'empty', Question_Text__c = 'Q', Answer_Type__c = 'Free text',
                Status__c = 'New', Answer_Location__c = loc),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = 'chars', Question_Text__c = 'Q', Answer_Type__c = 'Free text',
                Status__c = 'Drafted', Draft_Response__c = 'abcdef', Max_Length__c = 3, Length_Unit__c = 'Characters', Answer_Location__c = loc),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = 'price', Question_Text__c = 'Q', Answer_Type__c = 'Pricing',
                Status__c = 'Skipped', Answer_Location__c = loc)
        };
    }

    private static Id qid(String ref) {
        return [SELECT Id FROM RFx_Question__c WHERE Item_Ref__c = :ref].Id;
    }

    private static RfxSubmit.Result submit(String ref) {
        RfxSubmit.Request r = new RfxSubmit.Request();
        r.questionId = qid(ref);
        r.comment = 'Please review';
        return RfxSubmit.submit(new List<RfxSubmit.Request>{ r })[0];
    }

    @IsTest
    static void submitsAValidItem() {
        RfxSubmit.Result r = submit('ok');
        Assert.isTrue(r.success, r.message);
        Assert.areEqual('Submitted', [SELECT Status__c FROM RFx_Question__c WHERE Item_Ref__c = 'ok'].Status__c);
        RfxSubmit.Result again = submit('ok');
        Assert.isFalse(again.success);
        Assert.isTrue(again.message.contains('already waiting'), again.message);
    }

    @IsTest
    static void explainsEachBlockedRule() {
        Assert.isTrue(submit('long').message.contains('has 4 words; the limit is 3 words'), submit('long').message);
        Assert.isTrue(submit('chars').message.contains('6 characters'), submit('chars').message);
        Assert.isTrue(submit('choice').message.contains('Set Choice to one of: C, PC, NC'), submit('choice').message);
        Assert.isTrue(submit('fixed').message.contains('exactly one of: Yes, No'), submit('fixed').message);
        Assert.isTrue(submit('empty').message.contains('Draft Response is empty'), submit('empty').message);
        Assert.isTrue(submit('price').message.contains('leadership'), submit('price').message);
        Assert.areEqual('Drafted', [SELECT Status__c FROM RFx_Question__c WHERE Item_Ref__c = 'long'].Status__c, 'nothing submitted');
    }

    @IsTest
    static void blockersForOtherStatuses() {
        RFx_Question__c q = new RFx_Question__c(Item_Ref__c = 'x', Answer_Type__c = 'Free text', Draft_Response__c = 'a');
        q.Status__c = 'Approved';
        Assert.isTrue(RfxSubmit.blockers(q)[0].contains('already approved'));
        q.Status__c = 'Skipped';
        Assert.isTrue(RfxSubmit.blockers(q)[0].contains('Only New, Drafted or Rejected'));
        RfxSubmit.Request r = new RfxSubmit.Request();
        r.questionId = RFx_Question__c.SObjectType.getDescribe().getKeyPrefix() + '000000000000AAA';
        Assert.isTrue(RfxSubmit.submit(new List<RfxSubmit.Request>{ r })[0].message.contains('not found'));
    }

    @IsTest
    static void panelStateAndRun() {
        Id oppId = [SELECT Id FROM Opportunity LIMIT 1].Id;
        RfxPanelController.State s;
        RfxPanelController.RunResult build;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            s = RfxPanelController.getState(oppId);
            build = RfxPanelController.run(oppId, 'build');
        }
        Assert.areEqual('In approval', s.status);
        Assert.isFalse(s.busy);
        Assert.isTrue(s.canRun, 'runner permission seen');
        Assert.areEqual('out.xlsx', s.outputUrl.substringAfterLast('/'));
        Assert.areEqual('New', s.counts[0].status);
        Assert.areEqual(5, s.counts[1].total, 'Drafted count');
        Assert.isFalse(build.success);
        Assert.isTrue(build.message.contains('Read the RFP file first'), build.message);
        try {
            RfxPanelController.run(oppId, 'dance');
            Assert.fail('unknown action should throw');
        } catch (AuraHandledException e) {
            Assert.isNotNull(e);
        }
        try {
            RfxPanelController.getState(RFx_Question__c.SObjectType.getDescribe().getKeyPrefix() + '000000000000AAA');
            Assert.fail('missing record should throw');
        } catch (AuraHandledException e) {
            Assert.isNotNull(e);
        }
    }

    @IsTest
    static void catalogStatusReturnsLatestRow() {
        Datetime now = Datetime.now();
        insert new List<RFx_Catalog_Sync__c>{
            new RFx_Catalog_Sync__c(Status__c = 'Failed', Started__c = now.addHours(-5), Active_Count__c = 3, Message__c = 'old'),
            new RFx_Catalog_Sync__c(Status__c = 'Success', Started__c = now.addHours(-1), Active_Count__c = 12, Message__c = 'checked message'),
            new RFx_Catalog_Sync__c(Status__c = 'Running', Run_Key__c = 'LOCK', Started__c = now)
        };
        RfxPanelController.CatalogStatus cs;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            cs = RfxPanelController.catalogStatus();
        }
        Assert.areEqual('Success', cs.status, 'latest run row, LOCK row excluded');
        Assert.areEqual(12, cs.activeCount);
        Assert.areEqual('checked message', cs.message);
        Assert.areEqual(now.addHours(-1), cs.startedAt);
        Assert.isTrue(cs.canRun);
    }

    @IsTest
    static void catalogStatusEmptyWhenNeverRun() {
        insert new RFx_Catalog_Sync__c(Status__c = 'Running', Run_Key__c = 'LOCK', Started__c = Datetime.now());
        RfxPanelController.CatalogStatus cs;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            cs = RfxPanelController.catalogStatus();
        }
        Assert.isNull(cs.status);
        Assert.isNull(cs.startedAt);
        Assert.isNull(cs.activeCount);
        Assert.isNull(cs.message);
    }

    @IsTest
    static void syncCatalogRequiresRunnerPermission() {
        User u = new User(Username = 'rfxui' + System.currentTimeMillis() + '@example.invalid', LastName = 'NoRun', Email = 'x@example.invalid',
            Alias = 'norun', ProfileId = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1].Id,
            TimeZoneSidKey = 'America/New_York', LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US');
        insert u;
        Boolean threw = false;
        System.runAs(u) {
            try {
                RfxPanelController.syncCatalog();
            } catch (AuraHandledException e) {
                threw = true;
            }
        }
        Assert.isTrue(threw, 'no runner permission');
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Catalog_Sync__c], 'nothing started');
        Assert.areEqual(0, RfxJobs.heldInTest.size(), 'nothing enqueued');
    }

    @IsTest
    static void syncCatalogQueuesJob() {
        RfxPanelController.RunResult r;
        RfxPanelController.RunResult second;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            r = RfxPanelController.syncCatalog();
            second = RfxPanelController.syncCatalog();
        }
        Assert.isTrue(r.success, r.message);
        Assert.areEqual(1, RfxJobs.heldInTest.size());
        Assert.isTrue(RfxJobs.heldInTest[0] instanceof RfxCatalogSync.Job);
        Assert.areEqual(1, [SELECT COUNT() FROM RFx_Catalog_Sync__c WHERE Status__c = 'Running' AND Run_Key__c = null]);
        Assert.isFalse(second.success, 'lock is held');
        Assert.areEqual(1, RfxJobs.heldInTest.size(), 'no second job');
    }

    @IsTest
    static void stateReportsProgress() {
        Id oppId = [SELECT Id FROM Opportunity LIMIT 1].Id;
        RfxJobs.setProgress(oppId, '3 of 8 chunks done');
        RfxPanelController.State s;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            s = RfxPanelController.getState(oppId);
        }
        Assert.areEqual('3 of 8 chunks done', s.progress);
        RfxJobs.setStatus(oppId, 'Items ready', null);
        System.runAs(new User(Id = UserInfo.getUserId())) {
            s = RfxPanelController.getState(oppId);
        }
        Assert.isNull(s.progress);
    }

    private static void addFallbackQuestions(Id oppId) {
        String loc = '{"sheet":"Vendor Response","answer":"D6"}';
        insert new List<RFx_Question__c>{
            new RFx_Question__c(Opportunity__c = oppId, Item_Ref__c = 'fb1', Question_Text__c = 'Q', Answer_Type__c = 'Free text',
                Status__c = 'New', Offering_Source__c = 'Fallback', Answer_Location__c = loc),
            new RFx_Question__c(Opportunity__c = oppId, Item_Ref__c = 'fb2', Question_Text__c = 'Q', Answer_Type__c = 'Free text',
                Status__c = 'New', Offering_Source__c = 'Fallback', Answer_Location__c = loc),
            new RFx_Question__c(Opportunity__c = oppId, Item_Ref__c = 'ai1', Question_Text__c = 'Q', Answer_Type__c = 'Free text',
                Status__c = 'New', Offering_Source__c = 'AI', Answer_Location__c = loc),
            new RFx_Question__c(Opportunity__c = oppId, Item_Ref__c = 'fb3d', Question_Text__c = 'Q', Answer_Type__c = 'Free text',
                Status__c = 'Drafted', Offering_Source__c = 'Fallback', Draft_Response__c = 'a', Answer_Location__c = loc)
        };
    }

    @IsTest
    static void stateReportsFallbackCount() {
        Id oppId = [SELECT Id FROM Opportunity LIMIT 1].Id;
        addFallbackQuestions(oppId);
        RfxPanelController.State s;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            s = RfxPanelController.getState(oppId);
        }
        Assert.areEqual(2, s.fallbackCount);
    }

    @IsTest
    static void runAcceptsRetag() {
        Id oppId = [SELECT Id FROM Opportunity LIMIT 1].Id;
        addFallbackQuestions(oppId);
        update new Opportunity(Id = oppId, RFx_Status__c = 'Items ready');
        RfxPanelController.RunResult r;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            r = RfxPanelController.run(oppId, 'retag');
        }
        Assert.isTrue(r.success, r.message);
        Assert.areEqual(1, RfxJobs.heldInTest.size());
        Assert.isTrue(RfxJobs.heldInTest[0] instanceof RfxRetagJob);
        Assert.areEqual('Reading', [SELECT RFx_Status__c FROM Opportunity WHERE Id = :oppId].RFx_Status__c);
    }

    @IsTest
    static void getStateWorksForRfxUserPersonaOnly() {
        User persona = new User(FirstName = 'Persona', LastName = 'Only', Alias = 'persona', Email = 'persona@example.invalid',
            Username = 'rfx.persona.' + System.currentTimeMillis() + '@example.invalid',
            ProfileId = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1].Id,
            TimeZoneSidKey = 'America/New_York', LocaleSidKey = 'en_US', LanguageLocaleKey = 'en_US', EmailEncodingKey = 'UTF-8');
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert persona;
            insert new PermissionSetAssignment(AssigneeId = persona.Id, PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'RFx_User'].Id);
        }
        Id oppId = [SELECT Id FROM Opportunity LIMIT 1].Id;
        update new Opportunity(Id = oppId, OwnerId = persona.Id);
        addFallbackQuestions(oppId);
        RfxJobs.setProgress(oppId, '2 of 5 batches done');
        RfxPanelController.State s;
        System.runAs(persona) {
            s = RfxPanelController.getState(oppId);
        }
        Assert.areEqual('2 of 5 batches done', s.progress);
        Assert.areEqual(2, s.fallbackCount);
        Assert.isFalse(s.canRun);
    }

    private static void assertRefused(String expected, String action, Id oppId, Id questionId) {
        RfxFiles.Request r = new RfxFiles.Request();
        r.opportunityId = oppId;
        r.action = action;
        r.questionId = questionId;
        RfxFiles.Result res = RfxFiles.run(new List<RfxFiles.Request>{ r })[0];
        Assert.isFalse(res.success, action);
        Assert.isTrue(res.message.contains(expected), res.message);
    }

    @IsTest
    static void draftRedraftAndBuildPreconditions() {
        Opportunity o = [SELECT Id FROM Opportunity LIMIT 1];
        System.runAs(new User(Id = UserInfo.getUserId())) {
            // build: no file read yet, then nothing approved
            assertRefused('Read the RFP file first', 'build', o.Id, null);
            update new Opportunity(Id = o.Id, RFx_Drive_Id__c = 'drive', RFx_Item_Id__c = 'item');
            assertRefused('No RFx Question is approved yet', 'build', o.Id, null);
            // redraft rules
            assertRefused('Say which RFx Question', 'redraft', o.Id, null);
            assertRefused('not on this Opportunity', 'redraft', o.Id, o.Id);
            assertRefused('pricing item', 'redraft', o.Id, qid('price'));
            insert new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = 'appr', Question_Text__c = 'Q', Answer_Type__c = 'Free text',
                Status__c = 'Approved', Approved_Response__c = 'A fine answer.', Answer_Location__c = '{"sheet":"Vendor Response","answer":"D9"}');
            assertRefused('locked', 'redraft', o.Id, qid('appr'));
            // busy blocks draft, redraft is allowed and build is blocked
            update new Opportunity(Id = o.Id, RFx_Status__c = 'Drafting');
            assertRefused('already running', 'draft', o.Id, null);
            assertRefused('already running', 'build', o.Id, null);
            assertRefused('Unknown action', 'dance', o.Id, null);
            update new Opportunity(Id = o.Id, RFx_Status__c = 'In approval');
            RfxFiles.Result re = redraftOf(o.Id, qid('long'), 'shorter');
            Assert.isTrue(re.success, re.message);
            Assert.isTrue(redraftOf(o.Id, qid('fixed'), null).success);
            RfxFiles.Result built = actionOf('build', o.Id);
            Assert.isTrue(built.success, built.message);
            Assert.isTrue(built.message.contains('1 approved response(s)'), built.message);
            Assert.areEqual('Building', [SELECT RFx_Status__c FROM Opportunity WHERE Id = :o.Id].RFx_Status__c);
            update new Opportunity(Id = o.Id, RFx_Status__c = 'In approval');
            RfxFiles.Result drafted = actionOf('draft', o.Id);
            Assert.isTrue(drafted.success, drafted.message);
            Assert.areEqual('Drafting', [SELECT RFx_Status__c FROM Opportunity WHERE Id = :o.Id].RFx_Status__c);
            Assert.areEqual(4, RfxJobs.heldInTest.size());
            delete [SELECT Id FROM RFx_Question__c WHERE Status__c = 'New'];
            update new Opportunity(Id = o.Id, RFx_Status__c = 'In approval');
            assertRefused('no New RFx Questions', 'draft', o.Id, null);
        }
    }

    private static RfxFiles.Result actionOf(String action, Id oppId) {
        RfxFiles.Request r = new RfxFiles.Request();
        r.opportunityId = oppId;
        r.action = action;
        return RfxFiles.run(new List<RfxFiles.Request>{ r })[0];
    }

    private static RfxFiles.Result redraftOf(Id oppId, Id questionId, String note) {
        RfxFiles.Request r = new RfxFiles.Request();
        r.opportunityId = oppId;
        r.action = 'redraft';
        r.questionId = questionId;
        r.note = note;
        return RfxFiles.run(new List<RfxFiles.Request>{ r })[0];
    }
}
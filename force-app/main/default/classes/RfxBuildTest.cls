@IsTest
private class RfxBuildTest {
    private static final String ORIGINAL_HASH = 'TU9DS1NUQVRFUkZQSEFTSDE=';  // matches RFx_Mock_Kit driveItem
    private static final String OUTPUT_ID = '01MOCKUVCRESPONSEITEM';

    @TestSetup
    static void setup() {
        RfxTestData.grantRunner();
        Account a = new Account(Name = 'State of Example (build test)');
        insert a;
        Opportunity o = new Opportunity(Name = 'State of Example RFP 2027-114', AccountId = a.Id, StageName = 'Lead/Qualification',
            CloseDate = Date.today().addDays(30), Sector__c = 'SLED', RFx_Status__c = 'In approval',
            RFx_File_URL__c = 'https://uvcpoc.sharepoint.com/:x:/s/Bids/EaMockLink',
            RFx_Drive_Id__c = 'b!MOCKBIDSDRIVE', RFx_Item_Id__c = '01MOCKSTATERFPITEM', RFx_Original_Hash__c = ORIGINAL_HASH);
        insert o;
        // Inserted as Approved: the approval-only rule checks ISCHANGED, which is false on insert.
        insert new List<RFx_Question__c>{
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = '1.1', Question_Text__c = 'Describe your SOC.', Answer_Type__c = 'Free text',
                Status__c = 'Approved', Approved_Response__c = 'UVC runs a 24x7 US SOC.\r\nStaffed in three time zones.',
                Evidence__c = '- SOC 2 Type II', Risks__c = 'INTERNAL: confirm staffing',
                Answer_Location__c = '{"sheet":"Vendor Response","answer":"d6","evidence":"E6","risks":"F6"}'),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = '1.2', Question_Text__c = 'Registered in the State?', Answer_Type__c = 'Free text',
                Allowed_Values__c = 'C;PC;NC', Choice__c = 'PC', Status__c = 'Approved', Approved_Response__c = '=Registration before award',
                Answer_Location__c = '{"sheet":"Vendor Response","answer":"D7","choice":"C7"}'),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = '2.1', Question_Text__c = 'Bad location', Answer_Type__c = 'Free text',
                Status__c = 'Approved', Approved_Response__c = 'Text', Answer_Location__c = 'not json'),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = '3.1', Question_Text__c = 'Still drafting', Answer_Type__c = 'Free text',
                Status__c = 'Drafted', Draft_Response__c = 'Draft only', Answer_Location__c = '{"sheet":"Vendor Response","answer":"D9"}'),
            new RFx_Question__c(Opportunity__c = o.Id, Item_Ref__c = '5.1', Question_Text__c = 'Pricing', Answer_Type__c = 'Pricing',
                Status__c = 'Skipped', Answer_Location__c = '{"sheet":"Pricing","answer":"B2"}')
        };
    }

    private static Opportunity opp() {
        return [SELECT Id, RFx_Status__c, RFx_Last_Error__c, RFx_Output_Item_Id__c, RFx_Output_URL__c FROM Opportunity LIMIT 1];
    }

    private static RfxFiles.Result build() {
        RfxFiles.Request r = new RfxFiles.Request();
        r.opportunityId = opp().Id;
        r.action = 'build';
        RfxFiles.Result out;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            out = RfxFiles.run(new List<RfxFiles.Request>{ r })[0];
        }
        return out;
    }

    private static void drainJobs() {
        Integer guard = 0;
        while (!RfxJobs.heldInTest.isEmpty() && guard++ < 20) {
            RfxJobs.heldInTest.remove(0).execute(null);
        }
    }

    /** batchLog entries as address -> written value. */
    private static Map<String, String> written() {
        Map<String, String> out = new Map<String, String>();
        for (Map<String, Object> sub : GraphMock.batchLog) {
            String url = (String) sub.get('url');
            Assert.isTrue(url.contains('/items/' + OUTPUT_ID + '/'), 'writes go to the copy only: ' + url);
            String address = url.substringAfter('address=\'').substringBefore('\'');
            List<Object> rows = (List<Object>) ((Map<String, Object>) sub.get('body')).get('values');
            out.put(EncodingUtil.urlDecode(url.substringAfter('/worksheets/').substringBefore('/range'), 'UTF-8') + '!' + address,
                (String) ((List<Object>) rows[0])[0]);
        }
        return out;
    }

    @IsTest
    static void writesApprovedCellsIntoTheCopy() {
        RfxSettings.mockGraphOverride = true;
        GraphMock.copyPollsBeforeDone = 2;
        Test.startTest();
        RfxFiles.Result started = build();
        Assert.isTrue(started.success, started.message);
        Assert.isTrue(started.message.contains('3 approved response(s)'), started.message);
        Assert.isTrue(started.message.contains('1 item(s) not approved'), started.message);
        Assert.areEqual('Building', opp().RFx_Status__c);
        drainJobs();
        Test.stopTest();

        Opportunity o = opp();
        Assert.areEqual('Built', o.RFx_Status__c, o.RFx_Last_Error__c);
        Assert.areEqual(OUTPUT_ID, o.RFx_Output_Item_Id__c);
        Assert.isTrue(o.RFx_Output_URL__c.contains('UVC%20Response'), o.RFx_Output_URL__c);
        Assert.isTrue(o.RFx_Last_Error__c.contains('Item 2.1'), 'bad location reported: ' + o.RFx_Last_Error__c);

        Map<String, String> cells = written();
        Assert.areEqual(4, cells.size(), String.valueOf(cells));
        Assert.areEqual('UVC runs a 24x7 US SOC.\nStaffed in three time zones.', cells.get('Vendor Response!D6'));
        Assert.areEqual('\'- SOC 2 Type II', cells.get('Vendor Response!E6'), 'leading dash kept as text');
        Assert.isFalse(cells.containsKey('Vendor Response!F6'), 'internal Risks never written to the agency file');
        Assert.areEqual('\'=Registration before award', cells.get('Vendor Response!D7'), 'formula prefix neutralised');
        Assert.areEqual('PC', cells.get('Vendor Response!C7'), 'choice written to its own cell');
        Assert.isFalse(cells.containsKey('Vendor Response!D9'), 'unapproved item not written');
        Assert.isFalse(cells.containsKey('Pricing!B2'), 'skipped item not written');
    }

    @IsTest
    static void waitsForSlowCopyThenContinues() {
        RfxSettings.mockGraphOverride = true;
        GraphMock.copyPollsBeforeDone = RfxBuildJob.POLLS_PER_JOB + 1;
        Test.startTest();
        new RfxBuildJob(opp().Id).execute(null);
        Assert.areEqual(1, RfxJobs.heldInTest.size(), 're-queued while copying');
        Assert.isTrue(GraphMock.batchLog.isEmpty(), 'no writes before the copy is done');
        drainJobs();
        Test.stopTest();
        Assert.areEqual('Built', opp().RFx_Status__c);
    }

    @IsTest
    static void throttlingRetriesAndOtherErrorsFail() {
        RfxSettings.mockGraphOverride = true;
        Test.startTest();
        GraphMock.failNext(429, '90');
        new RfxBuildJob(opp().Id).execute(null);
        Assert.areEqual(1, RfxJobs.heldInTest.size(), 're-queued after throttling');
        RfxJobs.heldInTest.clear();

        GraphMock.failNext(423, null);
        new RfxBuildJob(opp().Id).execute(null);
        Test.stopTest();
        Opportunity o = opp();
        Assert.areEqual('Error', o.RFx_Status__c);
        Assert.isTrue(o.RFx_Last_Error__c.contains('LOCKED'), o.RFx_Last_Error__c);
    }

    @IsTest
    static void changedOriginalIsReported() {
        RfxSettings.mockGraphOverride = true;
        update new Opportunity(Id = opp().Id, RFx_Original_Hash__c = 'DIFFERENT');
        Test.startTest();
        new RfxBuildJob(opp().Id).execute(null);
        Assert.isTrue(opp().RFx_Last_Error__c.contains('has changed since it was read'), opp().RFx_Last_Error__c);
        Test.stopTest();
    }

    @IsTest
    static void buildIsRefusedWhenNothingApprovedOrBusy() {
        Opportunity o = opp();
        update new Opportunity(Id = o.Id, RFx_Status__c = 'Drafting');
        Assert.isTrue(build().message.contains('already running'));

        update new Opportunity(Id = o.Id, RFx_Status__c = 'In approval');
        delete [SELECT Id FROM RFx_Question__c WHERE Status__c = 'Approved'];
        RfxFiles.Result r = build();
        Assert.isFalse(r.success);
        Assert.isTrue(r.message.contains('No RFx Question is approved'), r.message);
    }

    @IsTest
    static void copyMonitorRedirectMeansDone() {
        GraphClient g = new GraphClient(new RedirectMock());
        GraphClient.CopyStatus s = g.checkCopy(GraphMock.MONITOR_PREFIX + 'x');
        Assert.isTrue(s.isDone());
        Assert.areEqual('01NEWITEM', s.resourceId);
    }

    private class RedirectMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse r = new HttpResponse();
            r.setStatusCode(303);
            r.setHeader('Location', 'https://graph.microsoft.com/v1.0/drives/b!X/items/01NEWITEM?x=1');
            return r;
        }
    }

    @IsTest
    static void namesAndPlainText() {
        Assert.areEqual('Attachment C - UVC Response.xlsx', RfxBuildJob.outputName('Attachment C.xlsx'));
        Assert.areEqual('Attachment C - UVC Response.xlsx', RfxBuildJob.outputName('Attachment C - UVC Response.xlsx'));
        Assert.areEqual('a\tb', RfxBuildJob.plainText('a\u0007\tb'));
        String big = RfxBuildJob.plainText('x'.repeat(40000));
        Assert.areEqual(RfxBuildJob.EXCEL_CELL_MAX, big.length());
        Assert.isTrue(big.endsWith('limit]'));
    }
}
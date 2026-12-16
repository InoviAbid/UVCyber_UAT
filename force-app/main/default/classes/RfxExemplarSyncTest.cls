@IsTest
private class RfxExemplarSyncTest {
    private static User me() {
        return new User(Id = UserInfo.getUserId());
    }

    private static RFx_Exemplar_Sync__c lockRow() {
        return [SELECT Id, Lock_Owner__c, Lock_Expires__c FROM RFx_Exemplar_Sync__c WHERE Run_Key__c = 'LOCK'];
    }

    private static RFx_Exemplar_Sync__c log(Id logId) {
        return [SELECT Id, Status__c, Message__c, Finished__c, Started__c, Lock_Owner__c FROM RFx_Exemplar_Sync__c WHERE Id = :logId];
    }

    private static Id newLog(String token) {
        RFx_Exemplar_Sync__c l = new RFx_Exemplar_Sync__c(Status__c = 'Running', Started__c = Datetime.now(), Lock_Owner__c = token);
        insert l;
        return l.Id;
    }

    @IsTest
    static void runNowRefusesBlankLink() {
        RfxSettings.exemplarFileUrlOverride = '   ';
        System.runAs(me()) {
            try {
                RfxExemplarSync.runNow();
                Assert.fail('expected SyncException');
            } catch (RfxExemplarSync.SyncException e) {
                Assert.areEqual('The exemplar file link is not set. Fill Exemplar File URL on RFx Settings (Default).', e.getMessage());
            }
        }
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Exemplar_Sync__c WHERE Run_Key__c = null]);
        Assert.areEqual(0, [SELECT COUNT() FROM RFx_Exemplar_Sync__c WHERE Run_Key__c = 'LOCK']);
    }

    @IsTest
    static void runNowCreatesRunningLogAndHoldsLock() {
        RfxSettings.exemplarFileUrlOverride = 'https://example.test/file.xlsx';
        System.runAs(me()) {
            Id logId = RfxExemplarSync.runNow();
            Assert.isNotNull(logId);
            RFx_Exemplar_Sync__c l = log(logId);
            Assert.areEqual('Running', l.Status__c);
            Assert.isNotNull(l.Started__c);
            Assert.isTrue(RfxExemplarSync.holdsLock(l.Lock_Owner__c));
            Assert.areEqual(l.Lock_Owner__c, lockRow().Lock_Owner__c);
            Assert.areEqual(1, RfxJobs.heldInTest.size());
            Assert.isTrue(RfxJobs.heldInTest[0] instanceof RfxExemplarJob);
        }
    }

    @IsTest
    static void secondRunNowWhileLockedReturnsNull() {
        RfxSettings.exemplarFileUrlOverride = 'https://example.test/file.xlsx';
        System.runAs(me()) {
            Id first = RfxExemplarSync.runNow();
            Id second = RfxExemplarSync.runNow();
            Assert.isNotNull(first);
            Assert.isNull(second);
            Assert.areEqual(1, RfxJobs.heldInTest.size());
        }
    }

    @IsTest
    static void expiredLockCanBeTaken() {
        System.runAs(me()) {
            String t1 = RfxExemplarSync.acquireLock(Datetime.now().addMinutes(-60));
            Assert.isNotNull(t1);
            Assert.isNull(RfxExemplarSync.acquireLock(Datetime.now().addMinutes(-60)), 'still held at that time');
            String t2 = RfxExemplarSync.acquireLock(Datetime.now());
            Assert.isNotNull(t2);
            Assert.areNotEqual(t1, t2);
            Assert.isFalse(RfxExemplarSync.holdsLock(t1));
            Assert.isTrue(RfxExemplarSync.holdsLock(t2));
        }
    }

    @IsTest
    static void leaseValidIsReadOnly() {
        System.runAs(me()) {
            String t = RfxExemplarSync.acquireLock(Datetime.now());
            RFx_Exemplar_Sync__c before = lockRow();
            Integer dml = Limits.getDmlStatements();
            Assert.isTrue(RfxExemplarSync.leaseValid(t));
            Assert.isFalse(RfxExemplarSync.leaseValid('other'));
            Assert.isFalse(RfxExemplarSync.leaseValid(null));
            Assert.areEqual(dml, Limits.getDmlStatements(), 'no DML');
            RFx_Exemplar_Sync__c after = lockRow();
            Assert.areEqual(before.Lock_Expires__c, after.Lock_Expires__c);
            Assert.areEqual(before.Lock_Owner__c, after.Lock_Owner__c);
        }
    }

    @IsTest
    static void seamsSimulateLostLease() {
        System.runAs(me()) {
            String t = RfxExemplarSync.acquireLock(Datetime.now());
            RfxExemplarSync.simulatedLostLeases = new Set<String>{ t };
            Assert.isFalse(RfxExemplarSync.leaseValid(t));
            Assert.isFalse(RfxExemplarSync.renewLock(t));
            RfxExemplarSync.simulatedLostLeases = new Set<String>();
            RfxExemplarSync.simulatedLostAtWrite = new Set<String>{ t };
            Assert.isTrue(RfxExemplarSync.leaseValid(t));
            Assert.isFalse(RfxExemplarSync.renewLock(t));
            RfxExemplarSync.simulatedLostAtWrite = new Set<String>();
            Assert.isTrue(RfxExemplarSync.renewLock(t));
        }
    }

    @IsTest
    static void renewLockExtendsOnlyForOwner() {
        System.runAs(me()) {
            String t = RfxExemplarSync.acquireLock(Datetime.now().addMinutes(-20));
            Datetime e1 = lockRow().Lock_Expires__c;
            Assert.isTrue(RfxExemplarSync.renewLock(t));
            Datetime e2 = lockRow().Lock_Expires__c;
            Assert.isTrue(e2 > e1, 'later expiry');
            Assert.isFalse(RfxExemplarSync.renewLock('other'));
            Assert.areEqual(e2, lockRow().Lock_Expires__c, 'unchanged');
            RFx_Exemplar_Sync__c row = lockRow();
            row.Lock_Expires__c = Datetime.now().addMinutes(-1);
            update row;
            Assert.isFalse(RfxExemplarSync.renewLock(t), 'expired lease');
            Assert.areEqual(row.Lock_Expires__c, lockRow().Lock_Expires__c);
        }
    }

    @IsTest
    static void failRunReleasesLockOnlyForOwner() {
        System.runAs(me()) {
            String t = RfxExemplarSync.acquireLock(Datetime.now());
            Id logId = newLog(t);
            RfxExemplarSync.failRun(logId, 'other', 'Boom');
            Assert.areEqual('Failed', log(logId).Status__c);
            Assert.areEqual('Boom', log(logId).Message__c);
            Assert.areEqual(t, lockRow().Lock_Owner__c, 'lock kept for non-owner');
            RfxExemplarSync.failRun(logId, t, 'Boom');
            Assert.isNull(lockRow().Lock_Owner__c);
            Assert.isNull(lockRow().Lock_Expires__c);
        }
    }

    @IsTest
    static void supersedeMarksOnlyItsLogAndKeepsSuccessorLock() {
        System.runAs(me()) {
            String t = RfxExemplarSync.acquireLock(Datetime.now());
            Id oldLog = newLog('old');
            Id newerLog = newLog(t);
            RfxExemplarSync.supersede(oldLog);
            Assert.areEqual('Failed', log(oldLog).Status__c);
            Assert.areEqual('This run was superseded by a newer run.', log(oldLog).Message__c);
            Assert.areEqual('Running', log(newerLog).Status__c);
            Assert.areEqual(t, lockRow().Lock_Owner__c);
            Assert.isTrue(RfxExemplarSync.holdsLock(t));
        }
    }

    @IsTest
    static void finishRunSetsStatusAndReleases() {
        System.runAs(me()) {
            String t = RfxExemplarSync.acquireLock(Datetime.now());
            Id logId = newLog(t);
            RfxExemplarSync.finishRun(logId, t, 'Partial', 'x'.repeat(12000));
            RFx_Exemplar_Sync__c l = log(logId);
            Assert.areEqual('Partial', l.Status__c);
            Assert.isNotNull(l.Finished__c);
            Assert.areEqual(10000, l.Message__c.length());
            Assert.isNull(lockRow().Lock_Owner__c);
        }
    }

    @IsTest
    static void finalizerHelperUsesFixedMessageWithNoExceptionText() {
        System.runAs(me()) {
            String t = RfxExemplarSync.acquireLock(Datetime.now());
            Id logId = newLog(t);
            RfxExemplarSync.handleFinalizerResult(logId, t, System.ParentJobResult.SUCCESS, null);
            Assert.areEqual('Running', log(logId).Status__c);
            Assert.areEqual(t, lockRow().Lock_Owner__c);
            RfxExemplarSync.handleFinalizerResult(logId, t, System.ParentJobResult.UNHANDLED_EXCEPTION, 'System.NullPointerException');
            Assert.areEqual('Failed', log(logId).Status__c);
            Assert.areEqual('The sync stopped on an unexpected error (System.NullPointerException). See the Apex job.', log(logId).Message__c);
            Assert.isNull(lockRow().Lock_Owner__c);
            Assert.isNotNull(new RfxExemplarSync.RunFinalizer(logId, t));
        }
    }
}

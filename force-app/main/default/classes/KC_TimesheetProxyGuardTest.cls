@isTest(SeeAllData=true)
private class KC_TimesheetProxyGuardTest {

    private static Integer counter = 1;
    private static Id mintId(Schema.SObjectType t) {
        String p = t.getDescribe().getKeyPrefix();
        String b = String.valueOf(counter++);
        while (b.length() < 12) b = '0' + b;
        return Id.valueOf(p + b);
    }

    // ---------------- TimeEntry decision logic ----------------

    @isTest static void timeEntry_ownTimeAllowed() {
        Id me = UserInfo.getUserId();
        Id resId = mintId(KimbleOne__Resource__c.SObjectType);
        Map<Id, Id> resUser = new Map<Id, Id>{ resId => me };
        KimbleOne__TimeEntry__c te = new KimbleOne__TimeEntry__c(KimbleOne__Resource__c = resId, KimbleOne__EntryUnits__c = 8);
        System.assertEquals(0, KC_TimesheetProxyGuard.violatingTimeEntries(
            new List<KimbleOne__TimeEntry__c>{ te }, null, 'insert', me, resUser).size(),
            'Own time must be allowed');
    }

    @isTest static void timeEntry_othersInsertWithHoursBlocked() {
        Id me = UserInfo.getUserId();
        Id resId = mintId(KimbleOne__Resource__c.SObjectType);
        Map<Id, Id> resUser = new Map<Id, Id>{ resId => mintId(User.SObjectType) };
        KimbleOne__TimeEntry__c te = new KimbleOne__TimeEntry__c(KimbleOne__Resource__c = resId, KimbleOne__EntryUnits__c = 5);
        System.assertEquals(1, KC_TimesheetProxyGuard.violatingTimeEntries(
            new List<KimbleOne__TimeEntry__c>{ te }, null, 'insert', me, resUser).size(),
            'Entering others time must be blocked');
    }

    @isTest static void timeEntry_othersInsertBlankAllowed() {
        Id me = UserInfo.getUserId();
        Id resId = mintId(KimbleOne__Resource__c.SObjectType);
        Map<Id, Id> resUser = new Map<Id, Id>{ resId => mintId(User.SObjectType) };
        KimbleOne__TimeEntry__c te = new KimbleOne__TimeEntry__c(KimbleOne__Resource__c = resId, KimbleOne__EntryUnits__c = 0);
        System.assertEquals(0, KC_TimesheetProxyGuard.violatingTimeEntries(
            new List<KimbleOne__TimeEntry__c>{ te }, null, 'insert', me, resUser).size(),
            'Blank placeholder rows must not be blocked');
    }

    @isTest static void timeEntry_othersUpdateHoursChangedBlocked() {
        Id me = UserInfo.getUserId();
        Id resId = mintId(KimbleOne__Resource__c.SObjectType);
        Id teId = mintId(KimbleOne__TimeEntry__c.SObjectType);
        Map<Id, Id> resUser = new Map<Id, Id>{ resId => mintId(User.SObjectType) };
        KimbleOne__TimeEntry__c oldTe = new KimbleOne__TimeEntry__c(Id = teId, KimbleOne__Resource__c = resId, KimbleOne__EntryUnits__c = 3);
        KimbleOne__TimeEntry__c newTe = new KimbleOne__TimeEntry__c(Id = teId, KimbleOne__Resource__c = resId, KimbleOne__EntryUnits__c = 6);
        System.assertEquals(1, KC_TimesheetProxyGuard.violatingTimeEntries(
            new List<KimbleOne__TimeEntry__c>{ newTe },
            new Map<Id, KimbleOne__TimeEntry__c>{ teId => oldTe }, 'update', me, resUser).size(),
            'Editing others hours must be blocked');
    }

    @isTest static void timeEntry_othersUpdateNoTimeChangeAllowed() {
        Id me = UserInfo.getUserId();
        Id resId = mintId(KimbleOne__Resource__c.SObjectType);
        Id teId = mintId(KimbleOne__TimeEntry__c.SObjectType);
        Map<Id, Id> resUser = new Map<Id, Id>{ resId => mintId(User.SObjectType) };
        KimbleOne__TimeEntry__c oldTe = new KimbleOne__TimeEntry__c(Id = teId, KimbleOne__Resource__c = resId, KimbleOne__EntryUnits__c = 8);
        KimbleOne__TimeEntry__c newTe = new KimbleOne__TimeEntry__c(Id = teId, KimbleOne__Resource__c = resId, KimbleOne__EntryUnits__c = 8);
        System.assertEquals(0, KC_TimesheetProxyGuard.violatingTimeEntries(
            new List<KimbleOne__TimeEntry__c>{ newTe },
            new Map<Id, KimbleOne__TimeEntry__c>{ teId => oldTe }, 'update', me, resUser).size(),
            'Status-only / approval roll-down on others time must pass');
    }

    @isTest static void timeEntry_othersDeleteWithHoursBlocked() {
        Id me = UserInfo.getUserId();
        Id resId = mintId(KimbleOne__Resource__c.SObjectType);
        Id teId = mintId(KimbleOne__TimeEntry__c.SObjectType);
        Map<Id, Id> resUser = new Map<Id, Id>{ resId => mintId(User.SObjectType) };
        KimbleOne__TimeEntry__c oldTe = new KimbleOne__TimeEntry__c(Id = teId, KimbleOne__Resource__c = resId, KimbleOne__EntryUnits__c = 4);
        System.assertEquals(1, KC_TimesheetProxyGuard.violatingTimeEntries(
            null, new Map<Id, KimbleOne__TimeEntry__c>{ teId => oldTe }, 'delete', me, resUser).size(),
            'Deleting others time must be blocked');
    }

    // ---------------- Timesheet submit decision logic ----------------

    @isTest static void timesheet_submitOwnAllowed() {
        Id me = UserInfo.getUserId();
        Id resId = mintId(KimbleOne__Resource__c.SObjectType);
        Id tsId = mintId(KimbleOne__Timesheet__c.SObjectType);
        Map<Id, Id> resUser = new Map<Id, Id>{ resId => me };
        KimbleOne__Timesheet__c oldTs = new KimbleOne__Timesheet__c(Id = tsId, KimbleOne__Resource__c = resId, KimbleOne__ApprovalStatus__c = 'Unapproved');
        KimbleOne__Timesheet__c newTs = new KimbleOne__Timesheet__c(Id = tsId, KimbleOne__Resource__c = resId, KimbleOne__ApprovalStatus__c = 'ReadyForApproval');
        System.assertEquals(0, KC_TimesheetProxyGuard.violatingTimesheets(
            new List<KimbleOne__Timesheet__c>{ newTs },
            new Map<Id, KimbleOne__Timesheet__c>{ tsId => oldTs }, me, resUser).size(),
            'Submitting own timesheet must be allowed');
    }

    @isTest static void timesheet_submitOthersBlocked() {
        Id me = UserInfo.getUserId();
        Id resId = mintId(KimbleOne__Resource__c.SObjectType);
        Id tsId = mintId(KimbleOne__Timesheet__c.SObjectType);
        Map<Id, Id> resUser = new Map<Id, Id>{ resId => mintId(User.SObjectType) };
        KimbleOne__Timesheet__c oldTs = new KimbleOne__Timesheet__c(Id = tsId, KimbleOne__Resource__c = resId, KimbleOne__ApprovalStatus__c = 'Unapproved');
        KimbleOne__Timesheet__c newTs = new KimbleOne__Timesheet__c(Id = tsId, KimbleOne__Resource__c = resId, KimbleOne__ApprovalStatus__c = 'ReadyForApproval');
        System.assertEquals(1, KC_TimesheetProxyGuard.violatingTimesheets(
            new List<KimbleOne__Timesheet__c>{ newTs },
            new Map<Id, KimbleOne__Timesheet__c>{ tsId => oldTs }, me, resUser).size(),
            'Submitting others timesheet must be blocked');
    }

    @isTest static void timesheet_approveOthersAllowed() {
        Id me = UserInfo.getUserId();
        Id resId = mintId(KimbleOne__Resource__c.SObjectType);
        Id tsId = mintId(KimbleOne__Timesheet__c.SObjectType);
        Map<Id, Id> resUser = new Map<Id, Id>{ resId => mintId(User.SObjectType) };
        KimbleOne__Timesheet__c oldTs = new KimbleOne__Timesheet__c(Id = tsId, KimbleOne__Resource__c = resId, KimbleOne__ApprovalStatus__c = 'ReadyForApproval');
        KimbleOne__Timesheet__c newTs = new KimbleOne__Timesheet__c(Id = tsId, KimbleOne__Resource__c = resId, KimbleOne__ApprovalStatus__c = 'Approved');
        System.assertEquals(0, KC_TimesheetProxyGuard.violatingTimesheets(
            new List<KimbleOne__Timesheet__c>{ newTs },
            new Map<Id, KimbleOne__Timesheet__c>{ tsId => oldTs }, me, resUser).size(),
            'Approving (not submitting) must be allowed');
    }

    // ---------------- wrapper + trigger coverage ----------------

    @isTest static void coverageWrappersAndTriggers() {
        System.assertEquals(false, KC_TimesheetProxyGuard.isAutomation(), 'Test runs synchronously');
        KC_TimesheetProxyGuard.canActForOthers();     // exercise the SOQL/permission path

        List<KimbleOne__Resource__c> res = [SELECT Id, KimbleOne__User__c FROM KimbleOne__Resource__c WHERE KimbleOne__User__c != null LIMIT 1];
        List<User> stdUsers = [SELECT Id FROM User WHERE Profile.Name = 'Kimble Standard Platform User' AND IsActive = true LIMIT 5];
        if (!res.isEmpty() && !stdUsers.isEmpty()) {
            User runner = null;
            for (User u : stdUsers) if (u.Id != res[0].KimbleOne__User__c) { runner = u; break; }
            if (runner != null) {
                System.runAs(runner) {
                    KC_TimesheetProxyGuard.canActForOthersCache = null;   // recompute as the non-proxy runner
                    KimbleOne__TimeEntry__c te = new KimbleOne__TimeEntry__c(KimbleOne__Resource__c = res[0].Id, KimbleOne__EntryUnits__c = 5);
                    KC_TimesheetProxyGuard.enforceTimeEntry(new List<KimbleOne__TimeEntry__c>{ te }, null, System.TriggerOperation.BEFORE_INSERT);
                    Id tsId = mintId(KimbleOne__Timesheet__c.SObjectType);
                    KimbleOne__Timesheet__c oldTs = new KimbleOne__Timesheet__c(Id = tsId, KimbleOne__Resource__c = res[0].Id, KimbleOne__ApprovalStatus__c = 'Unapproved');
                    KimbleOne__Timesheet__c newTs = new KimbleOne__Timesheet__c(Id = tsId, KimbleOne__Resource__c = res[0].Id, KimbleOne__ApprovalStatus__c = 'ReadyForApproval');
                    KC_TimesheetProxyGuard.enforceTimesheetSubmit(new List<KimbleOne__Timesheet__c>{ newTs }, new Map<Id, KimbleOne__Timesheet__c>{ tsId => oldTs });
                }
            }
        }

        // Fire the triggers for line coverage (benign no-op update as the admin test user).
        List<KimbleOne__Timesheet__c> ts = [SELECT Id FROM KimbleOne__Timesheet__c LIMIT 1];
        if (!ts.isEmpty()) { try { update ts; } catch (Exception e) {} }
        List<KimbleOne__TimeEntry__c> tes = [SELECT Id FROM KimbleOne__TimeEntry__c LIMIT 1];
        if (!tes.isEmpty()) { try { update tes; } catch (Exception e) {} }
    }

    // ---------------- Same-day rule decision logic ----------------

    private static KimbleOne__TimeEntry__c sameDayEntry(Id aaId, Id tpId, Decimal units) {
        return new KimbleOne__TimeEntry__c(
            KimbleOne__ActivityAssignment__c = aaId,
            KimbleOne__TimePeriod__c = tpId,
            KimbleOne__EntryUnits__c = units);
    }

    @isTest static void sameDay_todayAllowed() {
        Id aa = mintId(KimbleOne__ActivityAssignment__c.SObjectType);
        Id tp = mintId(KimbleOne__TimePeriod__c.SObjectType);
        Date today = Date.today();
        System.assertEquals(0, KC_TimesheetProxyGuard.violatingSameDayEntries(
            new List<KimbleOne__TimeEntry__c>{ sameDayEntry(aa, tp, 8) }, null, 'insert', today,
            new Map<Id, Date>{ tp => today }, new Map<Id, Date>{ tp => today },
            new Set<Id>{ aa }).size(), 'Deliverable time for today must pass');
    }

    @isTest static void sameDay_yesterdayAllowed() {
        Id aa = mintId(KimbleOne__ActivityAssignment__c.SObjectType);
        Id tp = mintId(KimbleOne__TimePeriod__c.SObjectType);
        Date today = Date.today();
        System.assertEquals(0, KC_TimesheetProxyGuard.violatingSameDayEntries(
            new List<KimbleOne__TimeEntry__c>{ sameDayEntry(aa, tp, 8) }, null, 'insert', today,
            new Map<Id, Date>{ tp => today.addDays(-1) }, new Map<Id, Date>{ tp => today.addDays(-1) },
            new Set<Id>{ aa }).size(), 'Retroactive entry on deliverable work must be allowed (SCS-1431 2026-09-01)');
    }

    @isTest static void sameDay_lastWeekAllowed() {
        Id aa = mintId(KimbleOne__ActivityAssignment__c.SObjectType);
        Id tp = mintId(KimbleOne__TimePeriod__c.SObjectType);
        Date today = Date.today();
        System.assertEquals(0, KC_TimesheetProxyGuard.violatingSameDayEntries(
            new List<KimbleOne__TimeEntry__c>{ sameDayEntry(aa, tp, 8) }, null, 'insert', today,
            new Map<Id, Date>{ tp => today.addDays(-7) }, new Map<Id, Date>{ tp => today.addDays(-7) },
            new Set<Id>{ aa }).size(), 'Catch-up entry from last week must be allowed');
    }

    @isTest static void sameDay_tomorrowBlocked() {
        Id aa = mintId(KimbleOne__ActivityAssignment__c.SObjectType);
        Id tp = mintId(KimbleOne__TimePeriod__c.SObjectType);
        Date today = Date.today();
        System.assertEquals(1, KC_TimesheetProxyGuard.violatingSameDayEntries(
            new List<KimbleOne__TimeEntry__c>{ sameDayEntry(aa, tp, 8) }, null, 'insert', today,
            new Map<Id, Date>{ tp => today.addDays(1) }, new Map<Id, Date>{ tp => today.addDays(1) },
            new Set<Id>{ aa }).size(), 'Future deliverable time must be blocked');
    }

    @isTest static void sameDay_ptoAnyDateAllowed() {
        Id aa = mintId(KimbleOne__ActivityAssignment__c.SObjectType); // NOT in deliverable set
        Id tp = mintId(KimbleOne__TimePeriod__c.SObjectType);
        Date today = Date.today();
        System.assertEquals(0, KC_TimesheetProxyGuard.violatingSameDayEntries(
            new List<KimbleOne__TimeEntry__c>{ sameDayEntry(aa, tp, 8) }, null, 'insert', today,
            new Map<Id, Date>{ tp => today.addDays(30) }, new Map<Id, Date>{ tp => today.addDays(30) },
            new Set<Id>()).size(), 'PTO / Other Activities must be exempt in both directions');
    }

    @isTest static void sameDay_statusOnlyUpdateAllowed() {
        Id aa = mintId(KimbleOne__ActivityAssignment__c.SObjectType);
        Id tp = mintId(KimbleOne__TimePeriod__c.SObjectType);
        Id teId = mintId(KimbleOne__TimeEntry__c.SObjectType);
        Date today = Date.today();
        KimbleOne__TimeEntry__c oldTe = sameDayEntry(aa, tp, 8);
        oldTe.Id = teId;
        KimbleOne__TimeEntry__c newTe = sameDayEntry(aa, tp, 8); // units unchanged
        newTe.Id = teId;
        System.assertEquals(0, KC_TimesheetProxyGuard.violatingSameDayEntries(
            new List<KimbleOne__TimeEntry__c>{ newTe },
            new Map<Id, KimbleOne__TimeEntry__c>{ teId => oldTe }, 'update', today,
            new Map<Id, Date>{ tp => today.addDays(-5) }, new Map<Id, Date>{ tp => today.addDays(-5) },
            new Set<Id>{ aa }).size(), 'Status-only rolldowns on old entries must pass');
    }
}
/**
 * KC_TimesheetProxyGuard
 * -----------------------------------------------------------------------------
 * Enforces: a resource may only create / edit / submit their OWN time.
 * Acting on another resource's time entries or timesheet ("on behalf") is only
 * allowed for holders of the Kimble custom permission
 * KimbleOne__EnterTimesheetByProxy (i.e. "Kantata admins").
 *
 * WHY A TRIGGER: the ability to submit on behalf comes from (a) object-level
 * Edit on Timesheet/TimeEntry and (b) Kimble manager-hierarchy managed sharing
 * (KimbleOne__ManagedShare__c). Neither can be removed via application-role or
 * profile permissions without breaking own-time entry, and the managed shares
 * are package-owned (deleting them does not stick). Intercepting the DML is the
 * only durable control.
 *
 * SAFETY: Kimble's own automation is never blocked because we exit early for
 *   - async contexts (batch/future/queueable/scheduled) — where recalc runs, and
 *   - users who can act for others: proxy-permission holders OR ModifyAllData
 *     admins (the "Kimble Admin" recalc user is a System Administrator).
 * The edit guard only fires when actual time DATA changes (EntryUnits / Start /
 * End time), so approvals and status roll-downs are unaffected.
 */
public without sharing class KC_TimesheetProxyGuard {

    @TestVisible private static final String PROXY_PERM = 'KimbleOne__EnterTimesheetByProxy';
    @TestVisible private static final String SUBMIT_STATUS = 'ReadyForApproval';

    private static final String MSG_TE =
        'You can only enter or edit time on your own timesheet. Editing time on behalf of ' +
        'another resource requires the "Enter Timesheet By Proxy" permission (Kantata admins only).';
    private static final String MSG_TS =
        'You can only submit your own timesheet. Submitting on behalf of another resource ' +
        'requires the "Enter Timesheet By Proxy" permission (Kantata admins only).';

    // Cached per-transaction decision: may the running user act on others' time?
    @TestVisible private static Boolean canActForOthersCache;

    /** Proxy permission OR ModifyAllData (true admins / Kimble integration user). */
    public static Boolean canActForOthers() {
        if (canActForOthersCache != null) return canActForOthersCache;
        Boolean ok = FeatureManagement.checkPermission(PROXY_PERM);
        if (!ok) {
            ok = [SELECT COUNT() FROM PermissionSetAssignment
                  WHERE AssigneeId = :UserInfo.getUserId()
                  AND PermissionSet.PermissionsModifyAllData = true] > 0;
        }
        canActForOthersCache = ok;
        return ok;
    }

    /** Kimble recalc / generation runs in these contexts — never block them. */
    public static Boolean isAutomation() {
        return System.isBatch() || System.isFuture() || System.isQueueable() || System.isScheduled();
    }

    private static Map<Id, Id> resourceUserMap(Set<Id> resourceIds) {
        Map<Id, Id> m = new Map<Id, Id>();
        for (KimbleOne__Resource__c r : [SELECT Id, KimbleOne__User__c
                                         FROM KimbleOne__Resource__c WHERE Id IN :resourceIds]) {
            m.put(r.Id, r.KimbleOne__User__c);
        }
        return m;
    }

    // ---- TimeEntry (create / edit / delete on behalf) --------------------------

    public static void enforceTimeEntry(List<KimbleOne__TimeEntry__c> newList,
                                        Map<Id, KimbleOne__TimeEntry__c> oldMap, System.TriggerOperation ctx) {
        if (isAutomation() || canActForOthers()) return;
        String op = (ctx == System.TriggerOperation.BEFORE_INSERT) ? 'insert'
                  : (ctx == System.TriggerOperation.BEFORE_DELETE) ? 'delete' : 'update';
        List<KimbleOne__TimeEntry__c> scope = (op == 'delete') ? oldMap.values() : newList;
        Set<Id> resIds = new Set<Id>();
        for (KimbleOne__TimeEntry__c te : scope) if (te.KimbleOne__Resource__c != null) resIds.add(te.KimbleOne__Resource__c);
        if (resIds.isEmpty()) return;
        Map<Id, Id> resUser = resourceUserMap(resIds);
        for (KimbleOne__TimeEntry__c te : violatingTimeEntries(newList, oldMap, op, UserInfo.getUserId(), resUser)) {
            te.addError(MSG_TE);
        }
    }

    /** Pure decision logic — no SOQL/DML, unit-testable with in-memory records. */
    @TestVisible
    private static List<KimbleOne__TimeEntry__c> violatingTimeEntries(
            List<KimbleOne__TimeEntry__c> newList, Map<Id, KimbleOne__TimeEntry__c> oldMap,
            String op, Id me, Map<Id, Id> resUser) {
        List<KimbleOne__TimeEntry__c> bad = new List<KimbleOne__TimeEntry__c>();
        List<KimbleOne__TimeEntry__c> scope = (op == 'delete') ? oldMap.values() : newList;
        for (KimbleOne__TimeEntry__c te : scope) {
            Id ownerUser = resUser.get(te.KimbleOne__Resource__c);
            if (ownerUser == me) continue;                       // own time — always allowed
            Boolean timeChange;
            if (op == 'insert') {
                timeChange = te.KimbleOne__EntryUnits__c != null && te.KimbleOne__EntryUnits__c != 0;
            } else if (op == 'delete') {
                timeChange = te.KimbleOne__EntryUnits__c != null && te.KimbleOne__EntryUnits__c != 0;
            } else { // update — only when actual time data moves
                KimbleOne__TimeEntry__c o = oldMap.get(te.Id);
                timeChange = te.KimbleOne__EntryUnits__c != o.KimbleOne__EntryUnits__c
                          || te.KimbleOne__StartTime__c != o.KimbleOne__StartTime__c
                          || te.KimbleOne__EndTime__c   != o.KimbleOne__EndTime__c;
            }
            if (timeChange) bad.add(te);
        }
        return bad;
    }

    // ---- No-future rule for deliverable time (2026-09-01, per Kathy/Jen on SCS-1431) --
    // Actual time on ENGAGEMENT activities may not be entered/edited/deleted for
    // FUTURE days. Retroactive (past-day) entry is allowed so users can catch up.
    // (Was a strict same-day rule 2026-08-24; relaxed per client 2026-09-01.)
    // PTO and Other Activities (activities with no delivery element) are exempt.
    // Kantata admins / proxy holders / automation bypass as usual.

    private static final String MSG_SAMEDAY =
        'Time on client engagements cannot be entered for future days. Past and ' +
        'current days are allowed. PTO and internal activities are not restricted.';

    public static void enforceSameDay(List<KimbleOne__TimeEntry__c> newList,
                                      Map<Id, KimbleOne__TimeEntry__c> oldMap, System.TriggerOperation ctx) {
        if (isAutomation() || canActForOthers()) return;
        String op = (ctx == System.TriggerOperation.BEFORE_INSERT) ? 'insert'
                  : (ctx == System.TriggerOperation.BEFORE_DELETE) ? 'delete' : 'update';
        List<KimbleOne__TimeEntry__c> scope = (op == 'delete') ? oldMap.values() : newList;

        Set<Id> periodIds = new Set<Id>();
        Set<Id> aaIds = new Set<Id>();
        for (KimbleOne__TimeEntry__c te : scope) {
            if (te.KimbleOne__TimePeriod__c != null) periodIds.add(te.KimbleOne__TimePeriod__c);
            if (te.KimbleOne__ActivityAssignment__c != null) aaIds.add(te.KimbleOne__ActivityAssignment__c);
        }
        if (periodIds.isEmpty() || aaIds.isEmpty()) return;

        Map<Id, Date> pStart = new Map<Id, Date>();
        Map<Id, Date> pEnd = new Map<Id, Date>();
        for (KimbleOne__TimePeriod__c tp : [SELECT Id, KimbleOne__StartDate__c, KimbleOne__EndDate__c
                                            FROM KimbleOne__TimePeriod__c WHERE Id IN :periodIds]) {
            pStart.put(tp.Id, tp.KimbleOne__StartDate__c);
            pEnd.put(tp.Id, tp.KimbleOne__EndDate__c);
        }
        Set<Id> deliverableAAs = new Set<Id>();
        for (KimbleOne__ActivityAssignment__c aa : [
                SELECT Id FROM KimbleOne__ActivityAssignment__c
                WHERE Id IN :aaIds
                  AND KimbleOne__ResourcedActivity__r.KimbleOne__DeliveryElement__c != null]) {
            deliverableAAs.add(aa.Id);
        }
        for (KimbleOne__TimeEntry__c te : violatingSameDayEntries(
                newList, oldMap, op, Date.today(), pStart, pEnd, deliverableAAs)) {
            te.addError(MSG_SAMEDAY);
        }
    }

    /** Pure decision logic — no SOQL/DML, unit-testable with in-memory records. */
    @TestVisible
    private static List<KimbleOne__TimeEntry__c> violatingSameDayEntries(
            List<KimbleOne__TimeEntry__c> newList, Map<Id, KimbleOne__TimeEntry__c> oldMap,
            String op, Date today, Map<Id, Date> pStart, Map<Id, Date> pEnd, Set<Id> deliverableAAs) {
        List<KimbleOne__TimeEntry__c> bad = new List<KimbleOne__TimeEntry__c>();
        List<KimbleOne__TimeEntry__c> scope = (op == 'delete') ? oldMap.values() : newList;
        for (KimbleOne__TimeEntry__c te : scope) {
            if (!deliverableAAs.contains(te.KimbleOne__ActivityAssignment__c)) continue; // PTO/other: exempt
            Boolean timeChange;
            if (op == 'update') {
                KimbleOne__TimeEntry__c o = oldMap.get(te.Id);
                timeChange = te.KimbleOne__EntryUnits__c != o.KimbleOne__EntryUnits__c
                          || te.KimbleOne__StartTime__c != o.KimbleOne__StartTime__c
                          || te.KimbleOne__EndTime__c   != o.KimbleOne__EndTime__c;
            } else {
                timeChange = te.KimbleOne__EntryUnits__c != null && te.KimbleOne__EntryUnits__c != 0;
            }
            if (!timeChange) continue;                            // status-only changes pass
            Date ps = pStart.get(te.KimbleOne__TimePeriod__c);
            Date pe = pEnd.get(te.KimbleOne__TimePeriod__c);
            if (ps == null || pe == null) continue;               // unknown period: don't block
            if (today < ps) bad.add(te);                          // entry's day is in the future
        }
        return bad;
    }

    // ---- Timesheet (submit on behalf) -----------------------------------------

    public static void enforceTimesheetSubmit(List<KimbleOne__Timesheet__c> newList,
                                              Map<Id, KimbleOne__Timesheet__c> oldMap) {
        if (isAutomation() || canActForOthers()) return;
        Set<Id> resIds = new Set<Id>();
        for (KimbleOne__Timesheet__c t : newList) {
            if (isSubmitTransition(t, oldMap.get(t.Id)) && t.KimbleOne__Resource__c != null) resIds.add(t.KimbleOne__Resource__c);
        }
        if (resIds.isEmpty()) return;
        Map<Id, Id> resUser = resourceUserMap(resIds);
        for (KimbleOne__Timesheet__c t : violatingTimesheets(newList, oldMap, UserInfo.getUserId(), resUser)) {
            t.addError(MSG_TS);
        }
    }

    @TestVisible
    private static Boolean isSubmitTransition(KimbleOne__Timesheet__c n, KimbleOne__Timesheet__c o) {
        return n.KimbleOne__ApprovalStatus__c == SUBMIT_STATUS
            && (o == null || o.KimbleOne__ApprovalStatus__c != SUBMIT_STATUS);
    }

    @TestVisible
    private static List<KimbleOne__Timesheet__c> violatingTimesheets(
            List<KimbleOne__Timesheet__c> newList, Map<Id, KimbleOne__Timesheet__c> oldMap,
            Id me, Map<Id, Id> resUser) {
        List<KimbleOne__Timesheet__c> bad = new List<KimbleOne__Timesheet__c>();
        for (KimbleOne__Timesheet__c t : newList) {
            if (!isSubmitTransition(t, oldMap.get(t.Id))) continue;
            if (resUser.get(t.KimbleOne__Resource__c) != me) bad.add(t);   // submitting someone else's
        }
        return bad;
    }
}
/**
 * Auto-shares Federal engagements (KimbleOne__DeliveryGroup__c with Is_Federal_Engagement__c = true)
 * to the Federal access groups:
 *   "Federal"       -> Read  (view-only)
 *   "Federal - Edit" -> Edit
 * When an engagement is un-flagged, the group shares are removed. DeliveryElement (ControlledByParent)
 * inherits the engagement's access automatically. Uses Manual-cause shares because DeliveryGroup is a
 * managed object (no custom Apex sharing reason can be added). Companion to FederalAccessGroupSync,
 * which puts users in these groups from the User checkboxes.
 */
public without sharing class FederalEngagementShareSync {

    private static final String VIEW_GROUP = 'Federal';
    private static final String EDIT_GROUP = 'Federal_Edit';

    private static Map<String, Id> groupIds() {
        Map<String, Id> m = new Map<String, Id>();
        for (Group g : [SELECT Id, DeveloperName FROM Group WHERE DeveloperName IN (:VIEW_GROUP, :EDIT_GROUP) AND Type = 'Regular'])
            m.put(g.DeveloperName, g.Id);
        return m;
    }

    public static void syncShares(Set<Id> nowFederal, Set<Id> noLongerFederal) {
        Map<String, Id> grps = groupIds();
        Id viewGrp = grps.get(VIEW_GROUP);
        Id editGrp = grps.get(EDIT_GROUP);
        if (viewGrp == null && editGrp == null) return;

        if (noLongerFederal != null && !noLongerFederal.isEmpty()) {
            delete [SELECT Id FROM KimbleOne__DeliveryGroup__Share
                    WHERE ParentId IN :noLongerFederal AND UserOrGroupId IN :grps.values() AND RowCause = 'Manual'];
        }

        if (nowFederal != null && !nowFederal.isEmpty()) {
            Set<String> existing = new Set<String>();
            for (KimbleOne__DeliveryGroup__Share s : [SELECT ParentId, UserOrGroupId FROM KimbleOne__DeliveryGroup__Share
                    WHERE ParentId IN :nowFederal AND UserOrGroupId IN :grps.values()])
                existing.add(s.ParentId + '|' + s.UserOrGroupId);

            List<KimbleOne__DeliveryGroup__Share> toInsert = new List<KimbleOne__DeliveryGroup__Share>();
            for (Id engId : nowFederal) {
                if (viewGrp != null && !existing.contains(engId + '|' + viewGrp))
                    toInsert.add(new KimbleOne__DeliveryGroup__Share(ParentId = engId, UserOrGroupId = viewGrp, AccessLevel = 'Read', RowCause = 'Manual'));
                if (editGrp != null && !existing.contains(engId + '|' + editGrp))
                    toInsert.add(new KimbleOne__DeliveryGroup__Share(ParentId = engId, UserOrGroupId = editGrp, AccessLevel = 'Edit', RowCause = 'Manual'));
            }
            if (!toInsert.isEmpty()) Database.insert(toInsert, false);
        }
    }

    /** Full reconcile: share every current Federal engagement to both groups, and remove our
     *  group shares from any engagement that is no longer Federal. Safe to run on a schedule. */
    public static void backfill() {
        // Repair materialized-flag drift first: a Proposal Business-Unit change flips the
        // Is_Federal_Engagement__c formula without firing the DeliveryGroup triggers, so
        // Is_Federal_Flag__c (used by the criteria sharing rules) can go stale. Re-saving
        // the drifted rows fires FederalFlagSync_Trigger, which recomputes the flag from
        // the Proposal. Partial-success DML so one bad row can't block the reconcile.
        List<KimbleOne__DeliveryGroup__c> drifted = [SELECT Id FROM KimbleOne__DeliveryGroup__c
                WHERE (Is_Federal_Engagement__c = true AND Is_Federal_Flag__c = false)
                   OR (Is_Federal_Engagement__c = false AND Is_Federal_Flag__c = true)];
        if (!drifted.isEmpty()) Database.update(drifted, false);

        Set<Id> fed = new Set<Id>();
        for (KimbleOne__DeliveryGroup__c dg : [SELECT Id FROM KimbleOne__DeliveryGroup__c WHERE Is_Federal_Engagement__c = true]) fed.add(dg.Id);

        Map<String, Id> grps = groupIds();
        Set<Id> stale = new Set<Id>();
        if (!grps.isEmpty()) {
            for (KimbleOne__DeliveryGroup__Share s : [SELECT ParentId FROM KimbleOne__DeliveryGroup__Share
                    WHERE UserOrGroupId IN :grps.values() AND RowCause = 'Manual' AND ParentId NOT IN :fed])
                stale.add(s.ParentId);
        }
        syncShares(fed, stale);
    }
}
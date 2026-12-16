public class UltimateParentService {

    public static void updateUltimateParent(Set<Id> accountIds) {

        if (accountIds == null || accountIds.isEmpty()) {
            return;
        }

        // Get initial accounts
        Map<Id, Account> accMap = new Map<Id, Account>(
            [SELECT Id, Name, ParentId FROM Account WHERE Id IN :accountIds]
        );

        // Collect all parents
        Set<Id> parentIds = new Set<Id>();

        for (Account acc : accMap.values()) {
            if (acc.ParentId != null) {
                parentIds.add(acc.ParentId);
            }
        }

        while (!parentIds.isEmpty()) {
            Map<Id, Account> parentMap = new Map<Id, Account>(
                [SELECT Id, Name, ParentId FROM Account WHERE Id IN :parentIds]
            );

            parentIds.clear();

            for (Account p : parentMap.values()) {
                accMap.put(p.Id, p);

                if (p.ParentId != null && !accMap.containsKey(p.ParentId)) {
                    parentIds.add(p.ParentId);
                }
            }
        }

        List<Account> updates = new List<Account>();

        for (Id accId : accountIds) {

            Account current = accMap.get(accId);

            // Traverse to ultimate parent
            while (current.ParentId != null) {
                current = accMap.get(current.ParentId);
            }

            updates.add(new Account(
                Id = accId,
                Ultimate_Parent_ID_18__c = current.Id,
                Ultimate_Parent_Name__c = current.Name
            ));
        }

        if (!updates.isEmpty()) {
            update updates;
        }
    }
}
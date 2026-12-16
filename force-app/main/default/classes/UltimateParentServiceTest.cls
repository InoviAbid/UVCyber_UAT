@IsTest
public class UltimateParentServiceTest {

    // Helper method to create unique Accounts
    private static Account createAccount(String name, Id parentId) {
        return new Account(
            Name = name,
            ParentId = parentId,
            Website = 'https://' + name.replace(' ', '').toLowerCase() + '.com' // ✅ unique website
        );
    }

    @IsTest
    static void testUltimateParentLogic() {

        // Create top-level account A
        Account accA = createAccount('Account A', null);
        insert accA;

        // Create child account B → A
        Account accB = createAccount('Account B', accA.Id);
        insert accB;

        // Create child account C → B
        Account accC = createAccount('Account C', accB.Id);
        insert accC;

        // Fetch updated records
        List<Account> results = [
            SELECT Id, Name, ParentId,
                   Ultimate_Parent_Name__c,
                   Ultimate_Parent_ID_18__c
            FROM Account
            WHERE Id IN :new List<Id>{accA.Id, accB.Id, accC.Id}
        ];

        Map<String, Account> accMap = new Map<String, Account>();

        for (Account acc : results) {
            accMap.put(acc.Name, acc);
        }

        // ✅ A → itself
        System.assertEquals('Account A', accMap.get('Account A').Ultimate_Parent_Name__c);
        System.assertEquals(accA.Id, accMap.get('Account A').Ultimate_Parent_ID_18__c);

        // ✅ B → A
        System.assertEquals('Account A', accMap.get('Account B').Ultimate_Parent_Name__c);
        System.assertEquals(accA.Id, accMap.get('Account B').Ultimate_Parent_ID_18__c);

        // ✅ C → A
        System.assertEquals('Account A', accMap.get('Account C').Ultimate_Parent_Name__c);
        System.assertEquals(accA.Id, accMap.get('Account C').Ultimate_Parent_ID_18__c);
    }
}
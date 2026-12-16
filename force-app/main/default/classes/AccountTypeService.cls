public class AccountTypeService {
    public static void updateAccountType(Set<Id> accountIds) {
        if (accountIds == null || accountIds.isEmpty()) {
            return;
        }

        List<Account> accountsToUpdate = new List<Account>();
        Date oneYearAgo = Date.today().addYears(-1);

        List<Account> accounts = [
            SELECT Id, Type,
                   (SELECT Id, StageName, CloseDate, Start_Date__c FROM Opportunities)
            FROM Account
            WHERE Id IN :accountIds
        ];

        for (Account acc : accounts) {
            List<Opportunity> opps = acc.Opportunities;
            
            // If no opportunities exist, skip evaluation to preserve existing Account Type
            if (opps == null || opps.isEmpty()) {
                continue;
            }

            Boolean hasAnyOpp = false;
            Boolean hasClosedWon = false;
            Boolean hasOpen = false;
            Boolean allClosedLost = true;
            Boolean hasRecentCustomerDates = false; // Start_Date__c or CloseDate within the past 1 year
            Boolean hasOldCustomerDates = true;     // Both Start_Date__c and CloseDate are more than 1 year ago

            for (Opportunity opp : opps) {
                hasAnyOpp = true;
                String stage = opp.StageName;
                
                // Determine stage category
                // Adjust stage values here if your org uses custom Stage Types mapping instead of exact names
                if (stage == 'Closed Won') {
                    hasClosedWon = true;
                    allClosedLost = false;
                } else if (stage == 'Closed Lost') {
                    // Does not count as Open, Won, or Lapsed
                } else {
                    // Treat any other stage as Open
                    hasOpen = true;
                    allClosedLost = false;
                }

                // Date checks for Closed Won opportunities
                if (stage == 'Closed Won') {
                    Boolean isCloseRecent = (opp.CloseDate != null && opp.CloseDate >= oneYearAgo);
                    Boolean isStartRecent = (opp.Start_Date__c != null && opp.Start_Date__c >= oneYearAgo);
                    
                    if (isCloseRecent || isStartRecent) {
                        hasRecentCustomerDates = true;
                    }

                    Boolean isCloseOld = (opp.CloseDate != null && opp.CloseDate < oneYearAgo);
                    Boolean isStartOld = (opp.Start_Date__c != null && opp.Start_Date__c < oneYearAgo);
                    
                    if (!isCloseOld || !isStartOld) {
                        hasOldCustomerDates = false;
                    }
                }
            }

            String targetType = acc.Type;

            // 1. Lapsed Customer (API Name: Inactive)
            // Rule: Has at least one Closed/Won AND both Start_Date__c and CloseDate are > 1 year ago AND no open opps conflicting
            if (hasAnyOpp && hasClosedWon && hasOldCustomerDates && !hasOpen) {
                targetType = 'Inactive';
            }
            // 2. Customer
            // Rule: Has at least one Closed/Won AND either Start_Date__c or CloseDate is within the past 1 year
            else if (hasAnyOpp && hasClosedWon && hasRecentCustomerDates) {
                targetType = 'Customer';
            }
            // 3. Lapsed Customer - Prospect
            // Rule: Has open opp AND has previous Closed Won
            else if (hasAnyOpp && hasOpen && hasClosedWon) {
                targetType = 'Lapsed Customer - Prospect';
            }
            // 4. Prospect
            // Rule: Has open opp AND NO Closed Won AND does not meet Customer/Lapsed
            else if (hasAnyOpp && hasOpen && !hasClosedWon) {
                targetType = 'Prospect';
            }
            // 5. Disqualified
            // Rule: Stage of all associated opportunities are Closed/Lost AND does not meet Lapsed Customer
            else if (hasAnyOpp && allClosedLost) {
                targetType = 'Disqualified';
            }

            if (acc.Type != targetType) {
                acc.Type = targetType;
                accountsToUpdate.add(acc);
            }
        }

        if (!accountsToUpdate.isEmpty()) {
            update accountsToUpdate;
        }
    }
}
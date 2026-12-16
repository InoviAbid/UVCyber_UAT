public class AccountOwnerTransferHandler {
    
    // Static set to hold onto the team members mid-transaction
    private static List<AccountTeamMember> cachedAccountTeams = new List<AccountTeamMember>();
    private static List<OpportunityTeamMember> cachedOppTeams = new List<OpportunityTeamMember>();

    public static void cacheOriginalTeams(Map<Id, Account> newMap, Map<Id, Account> oldMap) {
        Set<Id> changedAccountIds = new Set<Id>();
        
        for (Account newAcc : newMap.values()) {
            Account oldAcc = oldMap.get(newAcc.Id);
            if (newAcc.OwnerId != oldAcc.OwnerId) {
                changedAccountIds.add(newAcc.Id);
            }
        }
        
        if (changedAccountIds.isEmpty()) return;

        // GRAB THEM HERE while they still exist in the database
        cachedAccountTeams = [
            SELECT TeamMemberRole, UserId, AccountId, AccountAccessLevel, 
                   OpportunityAccessLevel, CaseAccessLevel, ContactAccessLevel
            FROM AccountTeamMember 
            WHERE AccountId IN :changedAccountIds
        ];

        cachedOppTeams = [
            SELECT OpportunityId, Opportunity.AccountId, UserId, TeamMemberRole, OpportunityAccessLevel
            FROM OpportunityTeamMember
            WHERE Opportunity.AccountId IN :changedAccountIds AND Opportunity.IsClosed = false
        ];
    }
    
    public static void restoreTeams() {
        // RE-INSERT THEM HERE after Salesforce completes its deletion routine
        if (!cachedAccountTeams.isEmpty()) {
            List<AccountTeamMember> teamsToReinsert = new List<AccountTeamMember>();
            for (AccountTeamMember atm : cachedAccountTeams) {
                teamsToReinsert.add(new AccountTeamMember(
                    AccountId = atm.AccountId,
                    UserId = atm.UserId,
                    TeamMemberRole = atm.TeamMemberRole,
                    AccountAccessLevel = atm.AccountAccessLevel,
                    OpportunityAccessLevel = atm.OpportunityAccessLevel,
                    CaseAccessLevel = atm.CaseAccessLevel,
                    ContactAccessLevel = atm.ContactAccessLevel
                ));
            }
            Database.insert(teamsToReinsert, false);
            cachedAccountTeams.clear(); // Clear cache
        }

        if (!cachedOppTeams.isEmpty()) {
            List<OpportunityTeamMember> oppTeamsToReinsert = new List<OpportunityTeamMember>();
            for (OpportunityTeamMember otm : cachedOppTeams) {
                oppTeamsToReinsert.add(new OpportunityTeamMember(
                    OpportunityId = otm.OpportunityId,
                    UserId = otm.UserId,
                    TeamMemberRole = otm.TeamMemberRole,
                    OpportunityAccessLevel = otm.OpportunityAccessLevel
                ));
            }
            Database.insert(oppTeamsToReinsert, false);
            cachedOppTeams.clear(); // Clear cache
        }
    }
}
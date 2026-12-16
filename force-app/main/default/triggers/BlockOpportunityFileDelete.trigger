trigger BlockOpportunityFileDelete on ContentDocumentLink (before delete) {

    String profileName = [SELECT Profile.Name FROM User WHERE Id = :UserInfo.getUserId()]
                         .Profile.Name;

    for (ContentDocumentLink cdl : Trigger.old) {

        // Check if it's an Opportunity (ID starts with 006)
        if (cdl.LinkedEntityId != null && String.valueOf(cdl.LinkedEntityId).startsWith('006')) {

            // Allow only specific profiles
            if (profileName != 'System Administrator.' &&
                profileName != 'Rev Ops Commercial' &&
                profileName != 'Rev Ops Federal' &&
                profileName != 'Business Systems Support') {

                cdl.addError('You do not have permission to delete files from Opportunities.');
            }
        }
    }
}
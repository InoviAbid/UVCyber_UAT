trigger BlockFileDelete on ContentDocument (before delete) {

    String profileName = [
        SELECT Profile.Name
        FROM User
        WHERE Id = :UserInfo.getUserId()
    ].Profile.Name;

    for (ContentDocument cd : Trigger.old) {

        if (profileName != 'System Administrator.'
            && profileName != 'Rev Ops Commercial'
            && profileName != 'Rev Ops Federal'
            && profileName != 'Business Systems Support') {

            cd.addError('You are not allowed to delete files.');
        }
    }
}
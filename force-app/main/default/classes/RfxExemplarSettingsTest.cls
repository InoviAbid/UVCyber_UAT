@IsTest
private class RfxExemplarSettingsTest {
    @IsTest
    static void blankOverrideReturnsNull() {
        RfxSettings.exemplarFileUrlOverride = '   ';
        System.assertEquals(null, RfxSettings.exemplarFileUrl());
    }

    @IsTest
    static void valueIsTrimmed() {
        RfxSettings.exemplarFileUrlOverride = ' https://x/y ';
        System.assertEquals('https://x/y', RfxSettings.exemplarFileUrl());
    }

    @IsTest
    static void noOverrideReadsMdt() {
        RfxSettings.exemplarFileUrlOverride = null;
        RFx_Settings__mdt s = RFx_Settings__mdt.getInstance('Default');
        String raw = s?.Exemplar_File_URL__c;
        String expected = String.isBlank(raw) ? null : raw.trim();
        System.assertEquals(expected, RfxSettings.exemplarFileUrl());
    }
}

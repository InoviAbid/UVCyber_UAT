/**
 * UVC RFP POC settings, read from RFx_Settings__mdt (record "Default").
 * Mock mode is the safe default: with no record, or with Mock_Graph__c checked, GraphClient
 * answers from the RFx_Mock_Kit static resource and makes no callouts.
 */
public with sharing class RfxSettings {
    @TestVisible
    private static Boolean mockGraphOverride;
    /** Test hook for the catalog sync interval (applySchedule tests). */
    @TestVisible
    private static Decimal catalogSyncHoursOverride;

    public static Boolean useMockGraph() {
        if (mockGraphOverride != null) {
            return mockGraphOverride;
        }
        RFx_Settings__mdt s = RFx_Settings__mdt.getInstance('Default');
        return s == null || s.Mock_Graph__c;
    }

    /** SharePoint URL of the offerings catalog file (uvc_services.json), or null when not set. */
    public static String catalogFileUrl() {
        RFx_Settings__mdt s = RFx_Settings__mdt.getInstance('Default');
        return s == null ? null : s.Catalog_File_URL__c;
    }

    /** Test hook for the exemplar file link (null = read the record). */
    @TestVisible
    private static String exemplarFileUrlOverride;

    /** SharePoint link of the exemplar .xlsx (past answers), trimmed, or null when blank or no record. */
    public static String exemplarFileUrl() {
        String raw = exemplarFileUrlOverride;
        if (raw == null) {
            RFx_Settings__mdt s = RFx_Settings__mdt.getInstance('Default');
            raw = s == null ? null : s.Exemplar_File_URL__c;
        }
        return String.isBlank(raw) ? null : raw.trim();
    }

    /** Catalog sync interval in hours (24 when not set). Validated by RfxCatalogSync.applySchedule. */
    public static Decimal catalogSyncHours() {
        if (catalogSyncHoursOverride != null) {
            return catalogSyncHoursOverride;
        }
        RFx_Settings__mdt s = RFx_Settings__mdt.getInstance('Default');
        return s == null || s.Catalog_Sync_Hours__c == null ? 24 : s.Catalog_Sync_Hours__c;
    }

    /** Test hook and per-transaction cache: [rowsPerChunk, contextRows]. */
    @TestVisible
    private static List<Integer> chunkSizeCache;

    /** Worksheet rows per extract chunk (20 when not set or below 1). */
    public static Integer rowsPerChunk() {
        return chunkSizes()[0];
    }

    /** Context rows repeated in every chunk after the first (5 when not set or below 1). */
    public static Integer contextRows() {
        return chunkSizes()[1];
    }

    private static List<Integer> chunkSizes() {
        if (chunkSizeCache == null) {
            chunkSizeCache = resolveChunkSizes(RFx_Settings__mdt.getInstance('Default'));
        }
        return chunkSizeCache;
    }

    @TestVisible
    private static List<Integer> resolveChunkSizes(RFx_Settings__mdt s) {
        return new List<Integer>{
            positive(s == null ? null : s.Rows_Per_Chunk__c, RfxReadJob.ROWS_PER_CHUNK),
            positive(s == null ? null : s.Context_Rows__c, RfxReadJob.CONTEXT_ROWS)
        };
    }

    private static Integer positive(Decimal value, Integer fallback) {
        return value == null || value < 1 ? fallback : value.intValue();
    }
}
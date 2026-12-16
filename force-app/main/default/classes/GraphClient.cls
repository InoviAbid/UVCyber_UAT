/**
 * Every Microsoft Graph call the UVC RFP POC makes (Excel questionnaire in SharePoint).
 *
 * Real mode: calls go through the "Graph" Named Credential (callout:Graph = https://graph.microsoft.com/v1.0).
 * Mock mode (RfxSettings.useMockGraph()): calls are answered by GraphMock from the RFx_Mock_Kit static
 * resource, so the whole flow runs before SharePoint access exists. Callers don't change between modes.
 *
 * The client is stateless and does not retry. It raises GraphException with a code the Queueable jobs
 * act on: THROTTLED (re-enqueue after retryAfterSeconds), LOCKED, NOT_FOUND, ACCESS_DENIED,
 * NOT_CONFIGURED, CONFLICT, BAD_REQUEST, TOO_LARGE, GRAPH_ERROR.
 *
 * Dropdown lists: Graph's workbook API cannot read data validation, so callers download the file
 * (downloadContent) and read the lists with XlsxValidations.
 *
 * Limits to respect in callers: 100 callouts and 120 s callout time per transaction, 12 MB per
 * response, at most 20 requests per $batch.
 */
public with sharing class GraphClient {
    public static final String BASE = 'callout:Graph';
    public static final Integer MAX_BATCH = 20;
    private static final Integer TIMEOUT_MS = 120000;
    private static final Integer DEFAULT_RETRY_AFTER = 30;
    public static final Long MAX_DOWNLOAD_BYTES = 12L * 1024 * 1024;

    private final HttpCalloutMock fake;

    public GraphClient() {
        this(RfxSettings.useMockGraph() ? new GraphMock() : null);
    }

    @TestVisible
    private GraphClient(HttpCalloutMock fake) {
        this.fake = fake;
    }

    public Boolean isMock() {
        return fake != null;
    }

    // ---------- Types ----------

    public class GraphException extends Exception {
        public String code;
        public Integer statusCode;
        public Integer retryAfterSeconds;

        public Boolean isRetryable() {
            return code == 'THROTTLED';
        }
    }

    public class DriveItem {
        public String id;
        public String name;
        public Long size;
        public String webUrl;
        public String driveId;
        public String parentId;
        public String quickXorHash;
    }

    public class UsedRange {
        public String address;
        public List<List<Object>> values;
    }

    public class CopyStatus {
        public String status;      // notStarted, inProgress, completed, failed
        public String resourceId;  // the new item's id once completed

        public Boolean isDone() {
            return status == 'completed';
        }
        public Boolean isFailed() {
            return status == 'failed';
        }
    }

    public class BatchRequest {
        public String id;
        public String method;
        public String url;
        public Map<String, String> headers;
        public Object body;
    }

    public class BatchResponse {
        public String id;
        public Integer status;
        public Object body;

        public Boolean isSuccess() {
            return status != null && status >= 200 && status < 300;
        }
    }

    // ---------- Files ----------

    /** Graph share id for a sharing link: "u!" + unpadded base64url of the URL. */
    public static String encodeShareUrl(String url) {
        String b64 = EncodingUtil.base64Encode(Blob.valueOf(url.trim()));
        return 'u!' + b64.replace('=', '').replace('/', '_').replace('+', '-');
    }

    /** Resolve the link pasted on the Opportunity to drive id, item id, parent folder and hash. */
    public DriveItem resolveShareLink(String url) {
        Map<String, Object> m = getJson('/shares/' + encodeShareUrl(url) + '/driveItem?$select=id,name,size,webUrl,file,parentReference');
        return toDriveItem(m);
    }

    public DriveItem getItem(String driveId, String itemId) {
        Map<String, Object> m = getJson(itemPath(driveId, itemId) + '?$select=id,name,size,webUrl,file,parentReference');
        return toDriveItem(m);
    }

    /**
     * Start a server-side copy into a folder. Graph answers 202 with a monitor URL in Location.
     * conflictBehavior=replace makes re-running Build File overwrite the same "- UVC Response" copy.
     */
    public String startCopy(String driveId, String itemId, String parentFolderId, String newName) {
        Map<String, Object> body = new Map<String, Object>{
            'parentReference' => new Map<String, Object>{ 'driveId' => driveId, 'id' => parentFolderId },
            'name' => newName
        };
        HttpResponse res = send('POST', BASE + itemPath(driveId, itemId) + '/copy?@microsoft.graph.conflictBehavior=replace', JSON.serialize(body), null);
        String monitor = res.getHeader('Location');
        if (String.isBlank(monitor)) {
            throw newError('GRAPH_ERROR', res.getStatusCode(), 'Graph accepted the copy but returned no monitor URL.');
        }
        return monitor;
    }

    /**
     * Poll a copy monitor URL. The URL is pre-authenticated and on the SharePoint host, so it is called
     * without the Named Credential. Real mode needs a Remote Site Setting for that host (step B1).
     */
    public CopyStatus checkCopy(String monitorUrl) {
        HttpResponse res = send('GET', monitorUrl, null, null, true);
        CopyStatus s = new CopyStatus();
        // Some tenants answer a finished copy with 303 to the new item instead of 200 + resourceId.
        if (res.getStatusCode() >= 300 && res.getStatusCode() < 400) {
            String location = res.getHeader('Location');
            s.status = 'completed';
            s.resourceId = location == null ? null : location.substringAfterLast('/items/').substringBefore('?').substringBefore('/');
            return s;
        }
        Map<String, Object> m = parse(res);
        s.status = (String) m.get('status');
        s.resourceId = (String) m.get('resourceId');
        return s;
    }

    // ---------- Excel ----------

    public List<String> listWorksheets(String driveId, String itemId) {
        return worksheetNames(driveId, itemId, true);
    }

    /** Worksheets a person can see. Hidden and very hidden sheets (often dropdown source lists) are left out. */
    public List<String> listVisibleWorksheets(String driveId, String itemId) {
        return worksheetNames(driveId, itemId, false);
    }

    private List<String> worksheetNames(String driveId, String itemId, Boolean includeHidden) {
        Map<String, Object> m = getJson(itemPath(driveId, itemId) + '/workbook/worksheets?$select=name,visibility');
        List<String> names = new List<String>();
        for (Object o : (List<Object>) m.get('value')) {
            Map<String, Object> ws = (Map<String, Object>) o;
            String visibility = (String) ws.get('visibility');
            if (includeHidden || visibility == null || visibility == 'Visible') {
                names.add((String) ws.get('name'));
            }
        }
        return names;
    }

    public UsedRange usedRange(String driveId, String itemId, String sheet) {
        Map<String, Object> m = getJson(sheetPath(driveId, itemId, sheet) + '/usedRange?$select=address,values');
        UsedRange r = new UsedRange();
        r.address = (String) m.get('address');
        r.values = new List<List<Object>>();
        for (Object row : (List<Object>) m.get('values')) {
            r.values.add((List<Object>) row);
        }
        return r;
    }

    /** Address of the sheet's used range only, no cell values (bounds are checked before any rows are read). */
    public String usedRangeAddress(String driveId, String itemId, String sheet) {
        Map<String, Object> m = getJson(sheetPath(driveId, itemId, sheet) + '/usedRange(valuesOnly=true)?$select=address');
        return (String) m.get('address');
    }

    /** Read one A1 block, e.g. A3:C5, of a sheet. */
    public UsedRange rangeAt(String driveId, String itemId, String sheet, String a1Address) {
        Map<String, Object> m = getJson(rangePath(driveId, itemId, sheet, a1Address) + '?$select=address,values');
        UsedRange r = new UsedRange();
        r.address = (String) m.get('address');
        r.values = new List<List<Object>>();
        for (Object row : (List<Object>) m.get('values')) {
            r.values.add((List<Object>) row);
        }
        return r;
    }

    /**
     * Download the file's bytes. Graph answers GET /content with 302 to a pre-authenticated URL, which
     * is called without the Named Credential (real mode needs a Remote Site Setting for that host, B1).
     * Used to read dropdown lists with XlsxValidations: the Graph workbook API has no data validation
     * property on ranges (checked against the v1.0 and beta workbookRange docs, 2 Dec 2026).
     * Files over 12 MB are refused before downloading (Apex callout response limit).
     */
    public Blob downloadContent(String driveId, String itemId, Long sizeBytes) {
        if (sizeBytes != null && sizeBytes > MAX_DOWNLOAD_BYTES) {
            throw newError('TOO_LARGE', null, 'The file is ' + (sizeBytes / 1048576) + ' MB; files over 12 MB cannot be downloaded by Apex.');
        }
        HttpResponse res = send('GET', BASE + itemPath(driveId, itemId) + '/content', null, null, true);
        Integer code = res.getStatusCode();
        if (code == 302 || code == 301 || code == 307) {
            String location = res.getHeader('Location');
            if (String.isBlank(location)) {
                throw newError('GRAPH_ERROR', code, 'Graph redirected the download but returned no Location.');
            }
            res = send('GET', location, null, null);
        }
        return res.getBodyAsBlob();
    }

    public String createSession(String driveId, String itemId) {
        HttpResponse res = send('POST', BASE + itemPath(driveId, itemId) + '/workbook/createSession',
            JSON.serialize(new Map<String, Object>{ 'persistChanges' => true }), null);
        return (String) parse(res).get('id');
    }

    public void closeSession(String driveId, String itemId, String sessionId) {
        send('POST', BASE + itemPath(driveId, itemId) + '/workbook/closeSession', '{}',
            new Map<String, String>{ 'workbook-session-id' => sessionId });
    }

    /** One $batch request that writes a single cell (or range) value inside a workbook session. */
    public static BatchRequest rangeWrite(String requestId, String driveId, String itemId, String sessionId,
                                          String sheet, String address, String value) {
        BatchRequest r = new BatchRequest();
        r.id = requestId;
        r.method = 'PATCH';
        r.url = rangePath(driveId, itemId, sheet, address);
        r.headers = new Map<String, String>{ 'Content-Type' => 'application/json', 'workbook-session-id' => sessionId };
        r.body = new Map<String, Object>{ 'values' => new List<List<String>>{ new List<String>{ value } } };
        return r;
    }

    /** Send up to 20 requests in one $batch call. Per-request failures come back in the responses. */
    public List<BatchResponse> batch(List<BatchRequest> requests) {
        if (requests == null || requests.isEmpty()) {
            return new List<BatchResponse>();
        }
        if (requests.size() > MAX_BATCH) {
            throw newError('BAD_REQUEST', 400, 'A Graph $batch call takes at most ' + MAX_BATCH + ' requests; got ' + requests.size() + '.');
        }
        HttpResponse res = send('POST', BASE + '/$batch', JSON.serialize(new Map<String, Object>{ 'requests' => requests }, true), null);
        List<BatchResponse> out = new List<BatchResponse>();
        for (Object o : (List<Object>) parse(res).get('responses')) {
            Map<String, Object> m = (Map<String, Object>) o;
            BatchResponse b = new BatchResponse();
            b.id = (String) m.get('id');
            b.status = (Integer) m.get('status');
            b.body = m.get('body');
            out.add(b);
        }
        return out;
    }

    // ---------- Paths ----------

    private static String itemPath(String driveId, String itemId) {
        return '/drives/' + enc(driveId) + '/items/' + enc(itemId);
    }

    private static String sheetPath(String driveId, String itemId, String sheet) {
        return itemPath(driveId, itemId) + '/workbook/worksheets/' + enc(sheet);
    }

    private static String rangePath(String driveId, String itemId, String sheet, String address) {
        return sheetPath(driveId, itemId, sheet) + '/range(address=\'' + enc(address) + '\')';
    }

    /** Path-segment encoding: spaces as %20, not +. Keeps ! ' and : readable for drive ids and addresses. */
    @TestVisible
    private static String enc(String s) {
        return EncodingUtil.urlEncode(s, 'UTF-8').replace('+', '%20').replace('%21', '!').replace('%27', '\'').replace('%3A', ':');
    }

    // ---------- HTTP ----------

    private Map<String, Object> getJson(String path) {
        return parse(send('GET', BASE + path, null, null));
    }

    private HttpResponse send(String method, String endpoint, String body, Map<String, String> headers) {
        return send(method, endpoint, body, headers, false);
    }

    /** allowRedirect: return 3xx responses to the caller instead of raising them as errors. */
    private HttpResponse send(String method, String endpoint, String body, Map<String, String> headers, Boolean allowRedirect) {
        HttpRequest req = new HttpRequest();
        req.setMethod(method);
        req.setEndpoint(endpoint);
        req.setTimeout(TIMEOUT_MS);
        req.setHeader('Accept', 'application/json');
        if (body != null) {
            req.setHeader('Content-Type', 'application/json');
            req.setBody(body);
        }
        if (headers != null) {
            for (String k : headers.keySet()) {
                req.setHeader(k, headers.get(k));
            }
        }
        HttpResponse res;
        try {
            res = fake != null ? fake.respond(req) : new Http().send(req);
        } catch (CalloutException e) {
            throw newError('NOT_CONFIGURED', null,
                'Could not reach Microsoft Graph. Check the Graph Named Credential, the GraphApp principal (client id and secret) and that the running user has the RFx Integration permission set. Detail: ' + e.getMessage());
        }
        Integer code = res.getStatusCode();
        if ((code >= 200 && code < 300) || (allowRedirect && code >= 300 && code < 400)) {
            return res;
        }
        throw toError(res);
    }

    private static Map<String, Object> parse(HttpResponse res) {
        String body = res.getBody();
        if (String.isBlank(body)) {
            return new Map<String, Object>();
        }
        return (Map<String, Object>) JSON.deserializeUntyped(body);
    }

    @TestVisible
    private static GraphException toError(HttpResponse res) {
        Integer code = res.getStatusCode();
        String detail = graphMessage(res);
        if (code == 429 || code == 503) {
            GraphException e = newError('THROTTLED', code, 'Microsoft Graph is throttling requests. The job will retry.' + detail);
            String ra = res.getHeader('Retry-After');
            e.retryAfterSeconds = String.isNotBlank(ra) && ra.isNumeric() ? Integer.valueOf(ra) : DEFAULT_RETRY_AFTER;
            return e;
        }
        if (code == 423) {
            return newError('LOCKED', code, 'The file is open or locked in SharePoint. Close it and try again.' + detail);
        }
        if (code == 404) {
            return newError('NOT_FOUND', code, 'File not found, or the Graph app has no access to it. Check the link and the Sites.Selected grant on the bid site.' + detail);
        }
        if (code == 401 || code == 403) {
            return newError('ACCESS_DENIED', code, 'Microsoft Graph refused the call. Check the Graph credential (tenant, client id, secret) and the Sites.Selected grant.' + detail);
        }
        if (code == 409) {
            return newError('CONFLICT', code, 'SharePoint reported a conflict (an item with that name may already exist).' + detail);
        }
        if (code == 400) {
            return newError('BAD_REQUEST', code, 'Microsoft Graph rejected the request.' + detail);
        }
        return newError('GRAPH_ERROR', code, 'Microsoft Graph returned HTTP ' + code + '.' + detail);
    }

    private static String graphMessage(HttpResponse res) {
        try {
            Map<String, Object> m = parse(res);
            Map<String, Object> err = (Map<String, Object>) m.get('error');
            if (err != null && err.get('message') != null) {
                return ' Graph says: ' + err.get('message');
            }
        } catch (Exception ignored) {
            // Non-JSON error body; keep the generic message.
        }
        return '';
    }

    private static GraphException newError(String code, Integer statusCode, String message) {
        GraphException e = new GraphException(message);
        e.code = code;
        e.statusCode = statusCode;
        return e;
    }

    private static DriveItem toDriveItem(Map<String, Object> m) {
        DriveItem d = new DriveItem();
        d.id = (String) m.get('id');
        d.name = (String) m.get('name');
        d.size = m.get('size') == null ? null : Long.valueOf(String.valueOf(m.get('size')));
        d.webUrl = (String) m.get('webUrl');
        Map<String, Object> parent = (Map<String, Object>) m.get('parentReference');
        if (parent != null) {
            d.driveId = (String) parent.get('driveId');
            d.parentId = (String) parent.get('id');
        }
        Map<String, Object> file = (Map<String, Object>) m.get('file');
        if (file != null && file.get('hashes') != null) {
            d.quickXorHash = (String) ((Map<String, Object>) file.get('hashes')).get('quickXorHash');
        }
        return d;
    }
}
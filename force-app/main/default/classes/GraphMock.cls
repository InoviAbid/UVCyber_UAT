/**
 * Fake Microsoft Graph for the UVC RFP POC, used in two places:
 *  - mock mode (RFx_Settings__mdt.Default.Mock_Graph__c): GraphClient sends every request here instead of
 *    calling Graph, so Read, Draft, Approve and Build run in the org before SharePoint access exists;
 *  - Apex tests: Test.setMock(HttpCalloutMock.class, new GraphMock()).
 *
 * It serves one workbook, the fictional State questionnaire: Graph-shaped JSON from the RFx_Mock_Kit
 * static resource, and the same workbook as a real .xlsx (RFx_Mock_Workbook) for GET /content, which
 * answers 302 to a download URL like Graph does. Any sharing link resolves to it. Copy returns 202
 * plus a monitor URL; $batch writes are checked and recorded in batchLog. failNext() injects errors.
 *
 * Like real Graph, there is no data validation route: dropdown lists can only be read from the file.
 */
public with sharing class GraphMock implements HttpCalloutMock {
    public static final String MONITOR_PREFIX = 'https://mock.sharepoint.invalid/_api/v2.0/monitor/';
    public static final String SESSION_ID = 'mock-session-1';
    public static final String DOWNLOAD_PREFIX = 'https://mock.sharepoint.invalid/download/';

    /** Every $batch sub-request received in this transaction, as sent. */
    public static List<Map<String, Object>> batchLog = new List<Map<String, Object>>();
    /** How many monitor polls answer inProgress before the copy completes. */
    public static Integer copyPollsBeforeDone = 0;

    /** Limits.getDmlStatements() at every request served, so a test can prove no DML happened before a callout. */
    public static List<Integer> dmlAtCall = new List<Integer>();

    /** Optional workbook/item fixture; null keeps the default kit behavior. */
    public class Fixture {
        public String fileName;
        public Long size;
        public List<String> hashes;        // one consumed per GET item or share lookup, last repeats; blank = no quickXorHash
        public List<String> sheetNames;
        public Map<String, List<List<Object>>> sheets;
        public Integer firstRow;           // sheet row where the used range starts (default 1)
        public String itemId;              // optional item id override (default: the kit's item id)
    }

    private static Fixture fixture;
    /** Optional error text for failRequest/failRoute bodies (default 'Mock failure <status>'). */
    public static String failureText;
    private static Integer hashCalls = 0;
    private static Integer requestCount = 0;
    private static Map<Integer, HttpResponse> failAtIndex = new Map<Integer, HttpResponse>();
    private static String failRouteText;
    private static HttpResponse failRouteResponse;

    private static Integer pollsSeen = 0;
    private static String lastCopyName;
    private static Map<String, Object> kitCache;
    private static List<HttpResponse> queued = new List<HttpResponse>();

    private static final Pattern ITEM_ROUTE = Pattern.compile('^/drives/([^/]+)/items/([^/]+)(.*)$');
    private static final Pattern SHEET_ROUTE = Pattern.compile('^/workbook/worksheets/([^/]+)(/.*)$');

    /** Make the next request fail with this status (and Retry-After header, if given). */
    public static void failNext(Integer statusCode, String retryAfter) {
        HttpResponse r = json(statusCode, new Map<String, Object>{
            'error' => new Map<String, Object>{ 'code' => 'mockFailure', 'message' => 'Mock failure ' + statusCode }
        });
        if (retryAfter != null) {
            r.setHeader('Retry-After', retryAfter);
        }
        queued.add(r);
    }

    public static void setFixture(Fixture f) {
        fixture = f;
        hashCalls = 0;
    }

    /** Fail the Nth HTTP request (1-based) since reset(). */
    public static void failRequest(Integer requestIndex, Integer statusCode, String retryAfter) {
        failAtIndex.put(requestIndex, failure(statusCode, retryAfter));
    }

    /** Fail the next request whose path contains the text. */
    public static void failRoute(String pathContains, Integer statusCode, String retryAfter) {
        failRouteText = pathContains;
        failRouteResponse = failure(statusCode, retryAfter);
    }

    private static HttpResponse failure(Integer statusCode, String retryAfter) {
        HttpResponse r = json(statusCode, new Map<String, Object>{
            'error' => new Map<String, Object>{ 'code' => 'mockFailure', 'message' => failureText != null ? failureText : 'Mock failure ' + statusCode }
        });
        if (retryAfter != null) {
            r.setHeader('Retry-After', retryAfter);
        }
        return r;
    }

    /** Endpoint of the most recent request (decoded), for assertions. */
    public static String lastEndpoint;

    public static String lastEndpoint() {
        return lastEndpoint;
    }

    public static void reset() {
        lastEndpoint = null;
        fixture = null;
        hashCalls = 0;
        requestCount = 0;
        failAtIndex.clear();
        failRouteText = null;
        failRouteResponse = null;
        failureText = null;
        dmlAtCall.clear();
        batchLog.clear();
        queued.clear();
        copyPollsBeforeDone = 0;
        pollsSeen = 0;
        lastCopyName = null;
    }

    public HttpResponse respond(HttpRequest req) {
        requestCount++;
        lastEndpoint = EncodingUtil.urlDecode(req.getEndpoint(), 'UTF-8');
        dmlAtCall.add(Limits.getDmlStatements());
        if (failAtIndex.containsKey(requestCount)) {
            return failAtIndex.remove(requestCount);
        }
        if (failRouteText != null && EncodingUtil.urlDecode(req.getEndpoint(), 'UTF-8').contains(failRouteText)) {
            HttpResponse fr = failRouteResponse;
            failRouteText = null;
            failRouteResponse = null;
            return fr;
        }
        if (!queued.isEmpty()) {
            return queued.remove(0);
        }
        String endpoint = req.getEndpoint();
        String method = req.getMethod();

        if (endpoint.startsWith(MONITOR_PREFIX)) {
            return monitor();
        }
        if (endpoint.startsWith(DOWNLOAD_PREFIX)) {
            return download();
        }
        if (!endpoint.startsWith(GraphClient.BASE)) {
            return notFound('No mock route for ' + endpoint);
        }
        String path = endpoint.substring(GraphClient.BASE.length()).substringBefore('?');
        path = EncodingUtil.urlDecode(path, 'UTF-8');

        if (method == 'GET' && path.startsWith('/shares/') && path.endsWith('/driveItem')) {
            // The share lookup returns the file's hashes like GET item does, so it consumes one hash too.
            return json(200, itemWithFixture(original(), true));
        }
        if (method == 'POST' && path == '/$batch') {
            return batch(req);
        }

        Matcher item = ITEM_ROUTE.matcher(path);
        if (!item.matches()) {
            return notFound('No mock route for ' + path);
        }
        String itemId = item.group(2);
        String rest = item.group(3);
        Boolean isOriginal = itemId == originalId();
        Boolean isOutput = itemId == (String) outputInfo().get('id');
        if (!isOriginal && !isOutput) {
            return notFound('Item ' + itemId + ' not found');
        }

        if (method == 'GET' && rest == '') {
            return json(200, isOutput ? outputItem() : itemWithFixture(original(), true));
        }
        if (method == 'POST' && rest == '/copy') {
            Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(req.getBody());
            lastCopyName = (String) body.get('name');
            pollsSeen = 0;
            HttpResponse r = new HttpResponse();
            r.setStatusCode(202);
            r.setHeader('Location', MONITOR_PREFIX + 'copy-1');
            return r;
        }
        if (method == 'GET' && rest == '/content') {
            HttpResponse r = new HttpResponse();
            r.setStatusCode(302);
            r.setHeader('Location', DOWNLOAD_PREFIX + itemId);
            return r;
        }
        if (method == 'GET' && rest == '/workbook/worksheets' && fixture != null && fixture.sheetNames != null) {
            List<Object> fnames = new List<Object>();
            for (String n : fixture.sheetNames) {
                fnames.add(new Map<String, Object>{ 'name' => n, 'visibility' => 'Visible' });
            }
            return json(200, new Map<String, Object>{ 'value' => fnames });
        }
        if (method == 'GET' && rest == '/workbook/worksheets') {
            List<Object> names = new List<Object>();
            for (Object o : worksheets()) {
                Map<String, Object> ws = (Map<String, Object>) o;
                names.add(new Map<String, Object>{ 'name' => ws.get('name'), 'visibility' => ws.get('visibility') });
            }
            return json(200, new Map<String, Object>{ 'value' => names });
        }
        if (method == 'POST' && rest == '/workbook/createSession') {
            return json(201, new Map<String, Object>{ 'id' => SESSION_ID, 'persistChanges' => true });
        }
        if (method == 'POST' && rest == '/workbook/closeSession') {
            HttpResponse r = new HttpResponse();
            r.setStatusCode(204);
            return r;
        }

        Matcher sheetRoute = SHEET_ROUTE.matcher(rest);
        if (sheetRoute.matches() && fixture != null && fixture.sheets != null) {
            return fixtureSheet(method, sheetRoute.group(1), normalizeTail(sheetRoute.group(2)),
                endpoint.replace('valuesOnly', '').contains('values'));
        }
        if (sheetRoute.matches()) {
            Map<String, Object> sheet = findSheet(sheetRoute.group(1));
            if (sheet == null) {
                return notFound('Worksheet ' + sheetRoute.group(1) + ' not found');
            }
            String tail = normalizeTail(sheetRoute.group(2));
            if (method == 'GET' && tail == '/usedRange') {
                return json(200, sheet.get('usedRange'));
            }
        }
        return notFound('No mock route for ' + method + ' ' + path);
    }

    // ---------- Routes ----------

    private static HttpResponse monitor() {
        pollsSeen++;
        if (pollsSeen <= copyPollsBeforeDone) {
            return json(202, new Map<String, Object>{ 'status' => 'inProgress', 'percentageComplete' => 50 });
        }
        return json(200, new Map<String, Object>{ 'status' => 'completed', 'resourceId' => outputInfo().get('id') });
    }

    private static HttpResponse download() {
        StaticResource sr = [SELECT Body FROM StaticResource WHERE Name = 'RFx_Mock_Workbook' LIMIT 1];
        HttpResponse r = new HttpResponse();
        r.setStatusCode(200);
        r.setHeader('Content-Type', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
        r.setBodyAsBlob(sr.Body);
        return r;
    }

    private static HttpResponse batch(HttpRequest req) {
        Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(req.getBody());
        List<Object> responses = new List<Object>();
        for (Object o : (List<Object>) body.get('requests')) {
            Map<String, Object> sub = (Map<String, Object>) o;
            batchLog.add(sub);
            Map<String, Object> headers = (Map<String, Object>) sub.get('headers');
            String url = (String) sub.get('url');
            Boolean valid = sub.get('method') == 'PATCH'
                && headers != null && headers.get('workbook-session-id') == SESSION_ID
                && url != null && url.contains('/range(address=');
            responses.add(new Map<String, Object>{
                'id' => sub.get('id'),
                'status' => valid ? 200 : 400,
                'body' => valid ? (Object) new Map<String, Object>{ 'address' => url.substringAfter('address=') }
                                : new Map<String, Object>{ 'error' => new Map<String, Object>{ 'code' => 'invalidRequest', 'message' => 'Mock expects PATCH range(address=...) with the workbook session header' } }
            });
        }
        return json(200, new Map<String, Object>{ 'responses' => responses });
    }

    // ---------- Fixture ----------

    private static Map<String, Object> itemWithFixture(Map<String, Object> base, Boolean consumeHash) {
        if (fixture == null) {
            return base;
        }
        Map<String, Object> m = base.clone();
        if (fixture.itemId != null) {
            m.put('id', fixture.itemId);
        }
        if (fixture.fileName != null) {
            m.put('name', fixture.fileName);
        }
        if (fixture.size != null) {
            m.put('size', fixture.size);
        }
        if (fixture.hashes != null && !fixture.hashes.isEmpty()) {
            Integer i = Math.min(hashCalls, fixture.hashes.size() - 1);
            if (consumeHash) {
                hashCalls++;
            }
            String h = fixture.hashes[i];
            Map<String, Object> file = new Map<String, Object>();
            if (String.isNotBlank(h)) {
                file.put('hashes', new Map<String, Object>{ 'quickXorHash' => h });
            }
            m.put('file', file);
        }
        return m;
    }

    /** The usedRange(valuesOnly=true) form routes the same as the plain usedRange. */
    private static String normalizeTail(String tail) {
        return tail == '/usedRange(valuesOnly=true)' ? '/usedRange' : tail;
    }

    private static HttpResponse fixtureSheet(String method, String sheetName, String tail, Boolean withValues) {
        List<List<Object>> rows = fixture.sheets.get(sheetName);
        if (method != 'GET' || rows == null) {
            return notFound('Worksheet ' + sheetName + ' not found');
        }
        Integer first = fixture.firstRow == null ? 1 : fixture.firstRow;
        Integer width = 1;
        for (List<Object> r : rows) {
            width = Math.max(width, r.size());
        }
        String prefix = '\'' + sheetName + '\'!';
        if (tail == '/usedRange') {
            Map<String, Object> body = new Map<String, Object>{
                'address' => prefix + 'A' + first + ':' + colName(width) + (first + rows.size() - 1)
            };
            if (withValues) {
                body.put('values', rows);
            }
            return json(200, body);
        }
        if (tail.startsWith('/range(address=\'')) {
            String addr = tail.substringAfter('address=\'').substringBefore('\'');
            String cells = addr.contains('!') ? addr.substringAfter('!') : addr;
            Matcher m = Pattern.compile('^([A-Z]+)(\\d+):([A-Z]+)(\\d+)$').matcher(cells);
            if (!m.matches()) {
                return notFound('Bad range ' + addr);
            }
            Integer r1 = Integer.valueOf(m.group(2));
            Integer r2 = Integer.valueOf(m.group(4));
            Integer c1 = colIndex(m.group(1));
            Integer c2 = colIndex(m.group(3));
            List<Object> out = new List<Object>();
            for (Integer r = r1; r <= r2; r++) {
                List<Object> src = r - first >= 0 && r - first < rows.size() ? rows[r - first] : new List<Object>();
                List<Object> row = new List<Object>();
                for (Integer c = c1; c <= c2; c++) {
                    row.add(c - 1 < src.size() ? src[c - 1] : '');
                }
                out.add(row);
            }
            Map<String, Object> body = new Map<String, Object>{ 'address' => prefix + cells };
            if (withValues) {
                body.put('values', out);
            }
            return json(200, body);
        }
        return notFound('No mock route for ' + method + ' ' + tail);
    }

    private static String colName(Integer n) {
        String s = '';
        while (n > 0) {
            Integer rem = Math.mod(n - 1, 26);
            s = String.fromCharArray(new List<Integer>{ 65 + rem }) + s;
            n = (n - 1) / 26;
        }
        return s;
    }

    private static Integer colIndex(String letters) {
        Integer n = 0;
        for (Integer i = 0; i < letters.length(); i++) {
            n = n * 26 + (letters.charAt(i) - 64);
        }
        return n;
    }

    // ---------- Kit ----------

    private static Map<String, Object> kit() {
        if (kitCache == null) {
            StaticResource sr = [SELECT Body FROM StaticResource WHERE Name = 'RFx_Mock_Kit' LIMIT 1];
            kitCache = (Map<String, Object>) JSON.deserializeUntyped(sr.Body.toString());
        }
        return kitCache;
    }

    private static Map<String, Object> original() {
        return (Map<String, Object>) kit().get('driveItem');
    }

    private static String originalId() {
        return fixture != null && fixture.itemId != null ? fixture.itemId : (String) original().get('id');
    }

    private static Map<String, Object> outputInfo() {
        return (Map<String, Object>) kit().get('output');
    }

    private static List<Object> worksheets() {
        return (List<Object>) kit().get('worksheets');
    }

    private static Map<String, Object> findSheet(String name) {
        for (Object o : worksheets()) {
            Map<String, Object> sheet = (Map<String, Object>) o;
            if (sheet.get('name') == name) {
                return sheet;
            }
        }
        return null;
    }

    private static Map<String, Object> outputItem() {
        Map<String, Object> m = original().clone();
        m.put('id', outputInfo().get('id'));
        m.put('webUrl', outputInfo().get('webUrl'));
        String name = (String) original().get('name');
        m.put('name', lastCopyName != null ? lastCopyName : name.removeEndIgnoreCase('.xlsx') + ' - UVC Response.xlsx');
        return m;
    }

    // ---------- Helpers ----------

    private static HttpResponse json(Integer statusCode, Object body) {
        HttpResponse r = new HttpResponse();
        r.setStatusCode(statusCode);
        r.setHeader('Content-Type', 'application/json');
        r.setBody(JSON.serialize(body));
        return r;
    }

    private static HttpResponse notFound(String message) {
        return json(404, new Map<String, Object>{
            'error' => new Map<String, Object>{ 'code' => 'itemNotFound', 'message' => message }
        });
    }
}
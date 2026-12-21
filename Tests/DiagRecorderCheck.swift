import Foundation
import JavaScriptCore

// #488: the Mac diagnostics recorder. The APK's redaction cases (DiagRecorderTest), the caps, the recorder's states
// with a fake log source, clock and uploader, the gzip (read back by /usr/bin/gzip), the PUT against a loopback
// server (shape, and no redirect followed), the report URL from the feed, and the page-side shim in JavaScriptCore.

private func check(_ ok: Bool, _ what: String) {
    if !ok {
        FileHandle.standardError.write(Data("FAIL: \(what) (#488)\n".utf8))
        exit(1)
    }
}

private func waitFor(_ what: String, _ cond: () -> Bool) {
    let end = Date().addingTimeInterval(10)
    while !cond() {
        if Date() > end { check(false, "timed out waiting for " + what) }
        Thread.sleep(forTimeInterval: 0.01)
    }
}

private func state(_ r: DiagRecorder) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(r.stateJSON().utf8))) as? [String: Any] ?? [:]
}

private func gunzip(_ gz: Data) -> String {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let f = dir.appendingPathComponent("r.gz")
    try! gz.write(to: f)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
    p.arguments = ["-dc", f.path]
    let pipe = Pipe()
    p.standardOutput = pipe
    try! p.run()
    let out = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    check(p.terminationStatus == 0, "gzip -d reads the report")
    return String(decoding: out, as: UTF8.self)
}

/// One-request-at-a-time HTTP server on 127.0.0.1: answers each request with `status`, records what it got.
private final class Loopback {
    var status = 201
    var location: String?
    private(set) var requests: [(head: String, body: Data)] = []
    private let lock = NSLock()
    let port: UInt16

    init() {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(fd, 8)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        port = UInt16(bigEndian: addr.sin_port)
        Thread.detachNewThread { [self] in
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { continue }
                serve(c)
            }
        }
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return requests.count }
    func last() -> (head: String, body: Data) { lock.lock(); defer { lock.unlock() }; return requests.last! }

    private func serve(_ c: Int32) {
        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        var head = "", body = Data(), need = -1
        while true {
            let n = read(c, &chunk, chunk.count)
            if n <= 0 { break }
            buf.append(contentsOf: chunk[0..<n])
            if need < 0, let r = buf.range(of: Data("\r\n\r\n".utf8)) {
                head = String(decoding: buf[..<r.lowerBound], as: UTF8.self)
                let cl = head.split(separator: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                need = Int(cl?.split(separator: ":")[1].trimmingCharacters(in: .whitespaces) ?? "0") ?? 0
                buf = Data(buf[r.upperBound...])
            }
            if need >= 0 && buf.count >= need { body = Data(buf.prefix(need)); break }
        }
        lock.lock(); requests.append((head, body)); lock.unlock()
        let loc = location.map { "Location: \($0)\r\n" } ?? ""
        let resp = "HTTP/1.1 \(status) X\r\n\(loc)Content-Length: 0\r\nConnection: close\r\n\r\n"
        _ = resp.withCString { write(c, $0, strlen($0)) }
        close(c)
    }
}

@main
enum DiagRecorderCheck {
    static func main() {
        redaction()
        caps()
        gzipAndURL()
        recorderStates()
        putShape()
        pageShim()
        print("PASS: diagnostics recorder redaction, caps, states, gzip, PUT shape, page shim (#488)")
    }

    static func redaction() {
        // The APK's DiagRecorderTest cases, one for one.
        check(DiagReport.redact("GET https://dl.example.invalid/v1/x?a=1 -> 200") == "GET url=REDACTED -> 200", "an https URL")
        check(DiagReport.redact("load http://host.invalid:8080/api/movie done") == "load url=REDACTED done", "an http URL")
        let cases = [
            ("token=abc123", "token=REDACTED"), ("auth: abc123", "auth: REDACTED"),
            ("X-Dobby-Key: k1", "X-Dobby-Key: REDACTED"), ("sig=deadbeef&x", "sig=REDACTED&x"),
            ("Password: hunter2", "Password: REDACTED"), ("cookie=SID=31d4", "cookie=REDACTED"),
            ("Authorization: Bearer eyJabc.def", "Authorization: REDACTED"), ("bearer=xyz", "bearer=REDACTED"),
            ("SECRET:s3", "SECRET:REDACTED"), ("refresh = r1", "refresh = REDACTED"),
            ("{\"token\":\"abc\",\"n\":1}", "{\"token\":\"REDACTED\",\"n\":1}"),
        ]
        for (input, want) in cases { check(DiagReport.redact(input) == want, "token-like: \(input)") }
        // The bearer rule on its own (no key separator, so only it applies).
        check(DiagReport.redact("sent with Bearer abc.def ok") == "sent with bearer REDACTED ok", "a bare bearer value")
        let ordinary = "10-28 12:00:01.123  4242  4250 I DobbyPlayback: DOBBY_LOAD completed pos=0 len=-1 bytes=524288"
        check(DiagReport.redact(ordinary) == ordinary, "an ordinary line passes unchanged")
        // 40-hex: redacted inside a URL and as a credential's value; a bare one is kept, as on the APK (no hash rule).
        let hex = String(repeating: "0123456789", count: 4)
        check(DiagReport.redact("open https://h.invalid/x/\(hex)/y now") == "open url=REDACTED now", "40-hex in a URL")
        check(DiagReport.redact("sig=\(hex) more") == "sig=REDACTED more", "40-hex as a sig value")
        check(DiagReport.redact("item \(hex) ready") == "item \(hex) ready", "a bare 40-hex is kept (APK parity)")
    }

    static func caps() {
        check(DiagReport.maxMs == 30 * 60_000 && DiagReport.maxBytes == 20 * 1024 * 1024, "the APK's caps")
        check(!DiagReport.shouldAutoStop(elapsedMs: DiagReport.maxMs - 1, bytes: DiagReport.maxBytes - 1), "under both caps")
        check(DiagReport.shouldAutoStop(elapsedMs: DiagReport.maxMs, bytes: 0), "the time cap")
        check(DiagReport.shouldAutoStop(elapsedMs: 0, bytes: DiagReport.maxBytes), "the size cap")
    }

    static func gzipAndURL() {
        let text = String(repeating: "line of a report\n", count: 5000) + "end"
        let gz = try! DiagReport.gzip(Data(text.utf8))
        check(gz.prefix(2) == Data([0x1f, 0x8b]), "gzip magic")
        check(gunzip(gz) == text, "gzip round trip (CRC and size checked by gzip)")
        check(DiagReport.crc32(Data("123456789".utf8)) == 0xCBF4_3926, "CRC-32 check value")
        let hex = DiagReport.hex32()
        check(hex.count == 32 && hex.allSatisfy { "0123456789abcdef".contains($0) }, "32 lowercase hex")
        let feed = URL(string: "https://updates.invalid:8443/v1/mac/appcast.xml?x=1#f")!
        check(DiagReport.reportURL(feed: feed, hex: hex)?.absoluteString == "https://updates.invalid:8443/v1/reports/\(hex).log.gz",
              "the report URL is the feed's origin plus the drop box path")
        check(DiagReport.sent(201) && DiagReport.sent(204) && !DiagReport.sent(200) && !DiagReport.sent(0), "201 and 204 only")
    }

    static func recorderStates() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var clock = Date(timeIntervalSince1970: 1_700_000_000)
        var logs: [DiagRecorder.LogLine] = []
        var status = 201
        var uploads: [(Data, String)] = []
        var pushed: [String] = []
        let lock = NSLock()
        let r = DiagRecorder(dir: dir, now: { lock.lock(); defer { lock.unlock() }; return clock },
                             logSource: { since in lock.lock(); defer { lock.unlock() }; return logs.filter { $0.date > since } },
                             uploader: { gz, hex, done in lock.lock(); uploads.append((gz, hex)); let s = status; lock.unlock(); done(s) },
                             header: { ["app test"] }, tickSeconds: nil)
        r.push = { lock.lock(); pushed.append($0); lock.unlock() }
        check(state(r)["state"] as? String == "idle", "starts idle")
        r.console("before start")
        r.stop()
        r.send()
        check(state(r)["state"] as? String == "idle", "stop and send do nothing while idle with no report")

        r.start()
        let s1 = state(r)
        check(s1["state"] as? String == "recording" && s1["startedAt"] as? Int64 == 1_700_000_000_000, "start records")
        lock.lock(); clock = clock.addingTimeInterval(5); lock.unlock()
        r.start()
        check(state(r)["startedAt"] as? Int64 == 1_700_000_000_000, "a second start keeps the recording")
        lock.lock()
        logs = [(clock.addingTimeInterval(-10), "too old"), (clock, "osl token=s3cret at https://x.invalid/a")]
        lock.unlock()
        r.console("log: page says hi")
        r.tick()
        check((state(r)["bytes"] as? Int64 ?? 0) > 0, "bytes counted")
        r.stop()
        waitFor("sent") { state(r)["state"] as? String == "sent" }
        check((state(r)["finishedAt"] as? Int64 ?? 0) > 0, "sent carries finishedAt")
        lock.lock(); let (gz, hex) = uploads.last!; lock.unlock()
        let body = gunzip(gz)
        check(body.contains("app test") && body.contains("console log: page says hi"), "header and console lines in the report")
        check(body.contains("osl token=REDACTED at url=REDACTED") && !body.contains("s3cret"), "log lines redacted")
        check(!body.contains("too old") && !body.contains("before start"), "nothing from before the start")
        check(hex.count == 32, "the upload is named by 32 hex")
        let leftover = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        check(leftover.isEmpty, "a sent report leaves no file: \(leftover)")
        lock.lock(); let sawSending = pushed.contains { $0.contains("\"state\":\"sending\"") }; lock.unlock()
        check(sawSending, "the page is told sending")

        // A failed send keeps the report; Send retries it; a fresh recorder over the same dir reads failed.
        lock.lock(); status = 500; lock.unlock()
        r.start()
        r.stop()
        waitFor("failed") { state(r)["state"] as? String == "failed" }
        let again = DiagRecorder(dir: dir, logSource: { _ in [] }, uploader: { _, _, d in d(0) }, header: { [] }, tickSeconds: nil)
        check(state(again)["state"] as? String == "failed", "an unsent report on disk reads as failed at launch")
        lock.lock(); status = 204; let before = uploads.count; lock.unlock()
        r.send()
        waitFor("resent") { state(r)["state"] as? String == "sent" }
        lock.lock(); check(uploads.count == before + 1, "send uploads once"); lock.unlock()
        r.send()
        check(state(r)["state"] as? String == "sent", "send with nothing packed does nothing")

        // The size cap: lines past it are dropped, and the next tick stops and sends.
        r.start()
        let mb = String(repeating: "x", count: 1024 * 1024)
        for _ in 0..<25 { r.console(mb) }
        let full = state(r)["bytes"] as? Int64 ?? 0
        check(full >= DiagReport.maxBytes && full < DiagReport.maxBytes + 1024 * 1024 + 64, "lines past the size cap dropped: \(full)")
        r.tick()
        waitFor("size cap stop") { state(r)["state"] as? String == "sent" }

        // The time cap.
        r.start()
        r.tick()
        check(state(r)["state"] as? String == "recording", "under the time cap keeps recording")
        lock.lock(); clock = clock.addingTimeInterval(Double(DiagReport.maxMs) / 1000); lock.unlock()
        r.tick()
        waitFor("time cap stop") { state(r)["state"] as? String == "sent" }
    }

    static func putShape() {
        let server = Loopback()
        let session = URLSession(configuration: .ephemeral)
        let hex = DiagReport.hex32()
        let url = URL(string: "http://127.0.0.1:\(server.port)" + DiagReport.reportPath(hex))!
        let gz = try! DiagReport.gzip(Data("report body".utf8))
        var got = -1
        DiagRecorder.put(gz, to: url, token: "test-token", version: "42", session: session) { got = $0 }
        waitFor("put") { got != -1 }
        check(got == 201, "the PUT is answered 201")
        let req = server.last()
        let lines = req.head.split(separator: "\r\n").map(String.init)
        check(lines.first == "PUT /v1/reports/\(hex).log.gz HTTP/1.1", "PUT to the drop box path: \(lines.first ?? "")")
        let headers = Dictionary(lines.dropFirst().compactMap { l -> (String, String)? in
            guard let i = l.firstIndex(of: ":") else { return nil }
            return (l[..<i].lowercased(), l[l.index(after: i)...].trimmingCharacters(in: .whitespaces))
        }, uniquingKeysWith: { a, _ in a })
        check(headers["x-dobby-key"] == "k1", "X-Dobby-Key")
        check(headers["authorization"] == "Bearer test-token", "the update token as a bearer")
        check(headers["x-dobby-version"] == "42", "X-Dobby-Version")
        check(headers["content-type"] == "application/gzip", "Content-Type gzip")
        check(req.body == gz, "the body is the gzip, byte for byte")

        server.status = 307
        server.location = "http://127.0.0.1:\(server.port)/elsewhere"
        let before = server.count
        got = -1
        DiagRecorder.put(gz, to: url, token: "test-token", version: "42", session: session) { got = $0 }
        waitFor("redirect") { got != -1 }
        Thread.sleep(forTimeInterval: 0.3)
        check(got == 307 && server.count == before + 1, "a redirect is not followed (got \(got), \(server.count - before) requests)")
    }

    static func pageShim() {
        check(BridgeInjection.diagnosticsShim(false).isEmpty, "off: no diagnostics members")
        check(BridgeInjection.diagnostics, "the macOS build declares the diagnostics members")
        check(BridgeInjection.script().contains("d.diagnosticsState = function"), "the page script carries the shim")
        let js = JSContext()!
        js.evaluateScript("""
          var posts = [], logged = [], listeners = {};
          var window = { addEventListener: function (n, f) { listeners[n] = f; }, fetch: function () {},
                         location: { origin: 'https://page.invalid' },
                         webkit: { messageHandlers: { dobby: { postMessage: function (m) { posts.push([m.action, m.payload]); } } } } };
          var document = { addEventListener: function () {} };
          var navigator = { userAgent: 'check' };
          var console = { log: function (m) { logged.push(m); } };
        """)
        // The whole page script, as WebContainer injects it on the Mac.
        js.exceptionHandler = { _, e in check(false, "the page script threw: \(e?.toString() ?? "?")") }
        js.evaluateScript(BridgeInjection.script())
        js.evaluateScript("posts = []; logged = [];")
        let read = { (e: String) in js.evaluateScript(e)!.toString()! }
        check(read("window.Dobby.diagnosticsState()") == DiagReport.stateJSON("idle", startedAt: 0, bytes: 0, finishedAt: 0),
              "the state reads idle before any push")
        js.evaluateScript("console.log('idle line'); window.Dobby.diagnosticsStart();")
        check(read("JSON.stringify(posts)") == "[[\"diagnosticsStart\",null]]", "start posts; console is quiet while idle")
        check(read("logged.join('|')") == "idle line", "the page's console still logs")
        js.evaluateScript("window.Dobby._setDiagnostics(\(DiagReport.stateJSON("recording", startedAt: 5, bytes: 9, finishedAt: 0)));")
        check(read("JSON.parse(window.Dobby.diagnosticsState()).startedAt") == "5", "a pushed state reads back")
        js.evaluateScript("posts = []; console.log('a', {b: 1}); listeners.error({message: 'boom', filename: 'f.js', lineno: 3});")
        check(read("JSON.stringify(posts)") == "[[\"diagnosticsConsole\",\"log: a {\\\"b\\\":1}\"],[\"diagnosticsConsole\",\"uncaught: boom at f.js:3\"]]",
              "recording: console lines and uncaught errors are posted: " + read("JSON.stringify(posts)"))
        js.evaluateScript("posts = []; window.Dobby.diagnosticsStop(); window.Dobby.diagnosticsSend();")
        check(read("JSON.stringify(posts)") == "[[\"diagnosticsStop\",null],[\"diagnosticsSend\",null]]", "stop and send post")
    }
}

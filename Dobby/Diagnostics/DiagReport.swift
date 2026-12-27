import Foundation

/// #488: the pure parts of the Mac diagnostics recorder (DiagRecorder.swift), the same rules as the APK's
/// DiagRecorder (#387): the redaction, the state JSON the Settings row reads, the caps and the report's
/// path on the update host's write-only drop box (#388). Platform-neutral so Tests/DiagRecorderCheck.swift
/// runs it without an app.
enum DiagReport {
    /// The APK's caps: a recording stops itself after 30 minutes or 20 MB of log, whichever comes first.
    static let maxMs: Int64 = 30 * 60_000
    static let maxBytes: Int64 = 20 * 1024 * 1024

    private static let url = try! NSRegularExpression(pattern: "(?i)\\bhttps?://[^\\s\"'<>]+")
    private static let keyValue = try! NSRegularExpression(pattern:
        "(?i)(token|auth|key|sig|password|cookie|authorization|bearer|secret|refresh)"
        + "([\"']?\\s*[=:]\\s*[\"']?)(?:(?:bearer|basic)\\s+)?[^\\s\"'&,;)}\\]]+")
    private static let bearer = try! NSRegularExpression(pattern: "(?i)\\bbearer\\s+[^\\s\"'&,;)}\\]]+")

    /// Every URL, and every value after a credential-ish key or a bearer, becomes REDACTED (the APK's three rules,
    /// in its order).
    static func redact(_ line: String) -> String {
        var s = replace(url, in: line, with: "url=REDACTED")
        s = replace(keyValue, in: s, with: "$1$2REDACTED")
        return replace(bearer, in: s, with: "bearer REDACTED")
    }

    private static func replace(_ re: NSRegularExpression, in s: String, with template: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }

    /// What window.Dobby.diagnosticsState() returns: the APK's {"state","startedAt","bytes","finishedAt"}.
    static func stateJSON(_ state: String, startedAt: Int64, bytes: Int64, finishedAt: Int64) -> String {
        "{\"state\":\"\(state)\",\"startedAt\":\(startedAt),\"bytes\":\(bytes),\"finishedAt\":\(finishedAt)}"
    }

    static func shouldAutoStop(elapsedMs: Int64, bytes: Int64) -> Bool {
        elapsedMs >= maxMs || bytes >= maxBytes
    }

    /// The drop box accepts only /v1/reports/<32 lowercase hex>.log.gz.
    static func reportPath(_ hex: String) -> String { "/v1/reports/" + hex + ".log.gz" }

    /// The report's URL on the update host: the origin of the build's own appcast feed (AppConfig.macUpdateConfig),
    /// so no host is named here.
    static func reportURL(feed: URL, hex: String) -> URL? {
        guard var c = URLComponents(url: feed, resolvingAgainstBaseURL: false), c.host != nil else { return nil }
        c.path = reportPath(hex)
        c.query = nil
        c.fragment = nil
        return c.url
    }

    static func hex32() -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    /// The PUT the drop box takes: the gzip body under the update host's header token, as the APK sends it.
    static func putRequest(url: URL, token: String, version: String, bodyLength: Int) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        r.httpMethod = "PUT"
        for (k, v) in AppConfig.updateHeaders(token: token, version: version) { r.setValue(v, forHTTPHeaderField: k) }
        r.setValue("application/gzip", forHTTPHeaderField: "Content-Type")
        r.setValue(String(bodyLength), forHTTPHeaderField: "Content-Length")
        return r
    }

    static func put(_ gz: Data, to url: URL, token: String, version: String, session: URLSession,
                    done: @escaping (Int) -> Void) {
        let req = putRequest(url: url, token: token, version: version, bodyLength: gz.count)
        let task = session.uploadTask(with: req, from: gz) { _, response, _ in
            done((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        task.delegate = NoRedirect.shared
        task.resume()
    }

    /// The APK's setInstanceFollowRedirects(false): the token goes to the update host only, never to a redirect.
    final class NoRedirect: NSObject, URLSessionTaskDelegate {
        static let shared = NoRedirect()
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// 201 created or 204 overwritten.
    static func sent(_ status: Int) -> Bool { status == 201 || status == 204 }

    // MARK: gzip

    /// RFC 1952 gzip of data: Foundation's zlib method is raw deflate, wrapped here in the gzip header and trailer.
    static func gzip(_ data: Data) throws -> Data {
        let deflated = try (data as NSData).compressed(using: .zlib) as Data
        var out = Data([0x1f, 0x8b, 0x08, 0, 0, 0, 0, 0, 0, 0xff])
        out.append(deflated)
        var crc = crc32(data).littleEndian
        var size = UInt32(truncatingIfNeeded: data.count).littleEndian
        withUnsafeBytes(of: &crc) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &size) { out.append(contentsOf: $0) }
        return out
    }

    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in data { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

import Foundation

/// Why a live channel does not play, in the page's words (window.dobbyTvFailed).
enum LiveFailure: String, Error {
    /// The server said no, or the stream has a key. Never worked around.
    case refused
    case offline
    case none = "no-stream"
}

/// #1250: whether a list that a page's player asked for is its live programme, and one our player may have: an ordinary stream
/// without a key, given to anybody. Addresses stay in memory: in no log line, no file and no error's text.
struct LiveStream: Equatable, Sendable {
    struct Answer: Sendable {
        let status: Int
        /// After redirects.
        let url: URL
        let text: String
    }
    /// One GET under the app's own name. Throws when there was no answer.
    typealias Get = @Sendable (_ url: URL, _ referrer: String) async throws -> Answer

    struct Version: Equatable, Sendable {
        /// Its #EXT-X-STREAM-INF line.
        let info: String
        let url: URL
        /// 0: the list does not say.
        let height: Int
        let bits: Int
    }

    let url: URL
    let referrer: String
    /// Best first. Empty: `url` is one version's own list.
    var versions: [Version] = []
    /// The main list's other lines, their addresses whole.
    var head: [String] = []
    /// How many seconds of the programme its list holds.
    var window: Double = 0

    /// Best first; empty when the list does not say.
    var heights: [Int] { Array(Set(versions.map(\.height))).filter { $0 > 0 }.sorted(by: >) }

    /// As far behind the live end as the list goes, 90 s at most: what is there already fills the buffer at once, so a server
    /// that is slow for a minute is not seen. Nil: a short list, left to the player. Never the list's oldest part, which goes first.
    var behind: Double? { window >= 40 ? min(90, window - 20) : nil }

    /// The main list for the player: the best version first, where it starts, and the smaller ones for a slow network. `top`:
    /// none higher than this. `alone`: only the best of them, so the player cannot begin with a smaller one.
    func list(top: Int?, alone: Bool = false) -> String? {
        let allowed = versions.filter { v in top.map { v.height <= $0 } ?? true }.prefix(alone ? 1 : versions.count)
        guard !allowed.isEmpty else { return nil }
        return (["#EXTM3U"] + head + allowed.flatMap { [$0.info, $0.url.absoluteString] }).joined(separator: "\n") + "\n"
    }

    // MARK: Reading

    /// Whether this request of a page is for a list. https and a public name only: nothing at home is asked.
    static func isList(_ url: URL) -> Bool {
        url.absoluteString.utf8.count <= 8192 && isPublic(url) && url.path.lowercased().contains(".m3u8")
    }

    static func isPublic(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), !host.contains(":") else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: true)
        guard labels.count > 1, let last = labels.last, last.contains(where: { $0.isLetter }), !last.hasPrefix("0x") else { return false }
        return !["localhost", "local", "lan", "internal"].contains(String(last)) && !host.hasSuffix("home.arpa")
    }

    /// 404, 408, 416 and 5xx are a server in trouble, no refusal.
    static func isRefusal(_ status: Int) -> Bool { (400..<500).contains(status) && ![404, 408, 416].contains(status) }

    static func hasKey(_ list: String) -> Bool {
        list.split(whereSeparator: \.isNewline).contains { line in
            (line.hasPrefix("#EXT-X-KEY:") || line.hasPrefix("#EXT-X-SESSION-KEY:"))
                && !unquoted(line).contains(#/[:,]\s*METHOD=NONE\s*(,|$)/#)
        }
    }

    /// Nil: a list, but no live programme (an advert, a recording). Throws `LiveFailure.refused`, or another when it could not be read.
    static func check(_ url: URL, referrer: String, get: Get) async throws -> LiveStream? {
        guard isPublic(url) else { return nil }
        let main = try await list(url, referrer, get)
        var found = LiveStream(url: url, referrer: referrer)
        var programme = main.text
        if programme.contains("#EXT-X-STREAM-INF:") {
            (found.versions, found.head) = versions(main)
            guard let best = found.versions.first, isPublic(best.url) else { return nil }
            programme = try await list(best.url, referrer, get).text // the one that is played: a key can be named only there
        }
        guard programme.contains("#EXTINF"), !programme.contains("#EXT-X-ENDLIST") else { return nil }
        found.window = programme.matches(of: #/#EXTINF:\s*(\d{1,6}(\.\d{1,9})?)/#).reduce(0) { $0 + (Double($1.1) ?? 0) }
        return found
    }

    private static func versions(_ main: Answer) -> ([Version], [String]) {
        var all: [Version] = [], head: [String] = [], info: String?
        for raw in main.text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                info = line
            } else if line.hasPrefix("#") {
                if line.hasPrefix("#EXT-X-MEDIA:") || line.hasPrefix("#EXT-X-VERSION") || line.hasPrefix("#EXT-X-INDEPENDENT") { head.append(whole(line, main.url)) }
            } else if let about = info, !line.isEmpty {
                info = nil
                guard let url = URL(string: line, relativeTo: main.url)?.absoluteURL else { continue }
                let plain = unquoted(about)
                all.append(Version(info: about, url: url,
                                   height: plain.firstMatch(of: #/[:,]\s*RESOLUTION=\d{1,5}x(\d{1,5})/#).flatMap { Int($0.1) } ?? 0,
                                   bits: plain.firstMatch(of: #/[:,]\s*BANDWIDTH=(\d{1,10})/#).flatMap { Int($0.1) } ?? 0))
            }
        }
        return (all.sorted { ($0.height, $0.bits) > ($1.height, $1.bits) }, head)
    }

    private static func whole(_ line: String, _ base: URL) -> String {
        line.replacing(#/URI=\x22([^\x22]*)\x22/#) { m in "URI=\"" + (URL(string: String(m.1), relativeTo: base)?.absoluteString ?? "") + "\"" }
    }

    private static func unquoted(_ line: some StringProtocol) -> String { String(line).replacingOccurrences(of: "\"[^\"]*\"", with: "", options: .regularExpression) }

    private static func list(_ url: URL, _ referrer: String, _ get: Get) async throws -> Answer {
        let a = try await page(url, referrer, get)
        let text = a.text.hasPrefix("\u{FEFF}") ? String(a.text.dropFirst()) : a.text
        guard text.hasPrefix("#EXTM3U") else { throw LiveFailure.none }
        if hasKey(text) { throw LiveFailure.refused }
        return Answer(status: a.status, url: a.url, text: text)
    }

    private static func page(_ url: URL, _ referrer: String, _ get: Get) async throws -> Answer {
        let a = try await get(url, referrer)
        if isRefusal(a.status) { throw LiveFailure.refused }
        guard a.status == 200 else { throw LiveFailure.none }
        return a
    }

    /// The live stream that a page, or else the first frame in it, names in its own text for everybody, so that no page has to be
    /// opened. Nil: none is named, or it is no live programme. Throws as `check`.
    static func printed(_ page: URL, get: Get) async throws -> LiveStream? {
        var a = try await Self.page(page, "", get)
        var named = address(#/[\x22\x27]([^\x22\x27<>\s]{1,2000}?\.m3u8[^\x22\x27<>\s]{0,2000})[\x22\x27]/#, a)
        if named == nil {
            guard let frame = address(#/<iframe\b[^>]{0,1000}?\ssrc=[\x22\x27]([^\x22\x27<>\s]{1,2000})[\x22\x27]/#, a) else { return nil }
            a = try await Self.page(frame, a.url.absoluteString, get)
            named = address(#/[\x22\x27]([^\x22\x27<>\s]{1,2000}?\.m3u8[^\x22\x27<>\s]{0,2000})[\x22\x27]/#, a)
        }
        guard let named else { return nil }
        return try await check(named, referrer: a.url.absoluteString, get: get)
    }

    private static func address(_ what: Regex<(Substring, Substring)>, _ page: Answer) -> URL? {
        guard let m = page.text.replacing(#/<!--(?s:.*?)-->/#, with: "").firstMatch(of: what),
              let url = URL(string: m.1.replacingOccurrences(of: "\\/", with: "/").replacingOccurrences(of: "&amp;", with: "&"), relativeTo: page.url)?.absoluteURL,
              isPublic(url) else { return nil }
        return url
    }
}

/// The web as Dobby asks it for live channels: its own name, no cookie and nothing kept.
enum LiveWeb {
    /// Dobby's own requests say who asks.
    static let name = "Dobby/" + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")
    private static let most = 4 * 1024 * 1024
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.timeoutIntervalForResource = 15
        c.httpCookieStorage = nil
        c.urlCache = nil
        return URLSession(configuration: c, delegate: PublicOnly(), delegateQueue: nil)
    }()

    static let get: LiveStream.Get = { url, referrer in
        var request = URLRequest(url: url)
        request.setValue(name, forHTTPHeaderField: "User-Agent")
        if !referrer.isEmpty { request.setValue(referrer, forHTTPHeaderField: "Referer") }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, data.count <= most else { throw LiveFailure.none }
            return LiveStream.Answer(status: http.statusCode, url: http.url ?? url, text: String(decoding: data, as: UTF8.self))
        } catch is URLError {
            throw LiveFailure.offline // the error's own text names the address
        }
    }

    private final class PublicOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url.map(LiveStream.isPublic) == true ? request : nil)
        }
    }
}

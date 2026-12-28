import CryptoKit
import Foundation
import Security

/// #1088: the playlist of the live DJ that plays on a paired TV: what the TV's /v1/live calls carry, read as
/// data (limits, unknown states dropped, wrong types never fatal), and the calls themselves over the TvLink
/// pairing. Nothing here plays a sound. Nothing here logs, and nothing shows an address, token or account
/// (guarded in Tests/run-checks.sh).
enum LiveList {
    static let textLimit = 80
    static let songLimit = 40
    static let failedLimit = 10
    static let resultLimit = 20
    static let whyLimit = 120
    static let bodyLimit = 64 * 1024
    static let callSeconds = 3.0
    static let searchSeconds = 45.0

    enum State: String { case played, now, ready, planned, recording, failed }

    struct Song: Identifiable, Equatable {
        /// The DJ's own text (digits, a name, an address): it goes back as it came.
        let key: String
        let artist: String
        let title: String
        let state: State
        /// Until a recording is likely ready.
        let seconds: Int?
        /// #1097: the reason of a failed wish, when the TV gave one.
        var why: String? = nil
        var id: String { key }
    }

    struct Show: Equatable {
        var songs: [Song] = []
        var now: String?

        var current: Song? { songs.first { $0.key == now && $0.state != .failed } ?? songs.first { $0.state == .now } }
        /// Still to be heard, in the TV's order; these and the failed ones can be removed.
        var coming: [Song] { songs.filter { [.ready, .planned, .recording].contains($0.state) && $0.key != current?.key } }
        /// #1097: wishes that could not be made. The TV drops them after a minute; they are no coming songs.
        var failed: [Song] { songs.filter { $0.state == .failed } }
        var played: [Song] { songs.filter { [.played, .now].contains($0.state) && $0.key != current?.key } }
    }

    struct Found: Identifiable, Equatable {
        let ref: String
        let artist: String
        let title: String
        let seconds: Int?
        var id: String { ref }
    }

    // MARK: The account

    /// X-Dobby-Account: lower-case hex of HMAC-SHA256, the key the link token's text, the message the email
    /// trimmed and lower-cased. nil without an email or a well-formed token: then there is no call at all.
    static func account(_ email: String, token: String) -> String? {
        let person = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !person.isEmpty, TvLink.isToken(token) else { return nil }
        let code = HMAC<SHA256>.authenticationCode(for: Data(person.utf8), using: SymmetricKey(data: Data(token.utf8)))
        return code.map { String(format: "%02x", $0) }.joined()
    }

    /// Who is signed in and the interface language, read from the page's own storage (js/03 syncSession and
    /// syncEmail, js/00 uiLang). The session stays in the page: only whether there is one comes back.
    static let pageScript = """
    (function () {
      function get(k) { try { return JSON.parse(localStorage.getItem('bp_' + k)); } catch (e) { return null; } }
      return { signedIn: !!get('sync_session'), email: String(get('sync_email') || ''),
               language: typeof uiLang === 'string' ? uiLang : '' };
    })()
    """

    struct Person: Equatable {
        let email: String
        let language: String
    }

    static func person(_ answer: Any?) -> Person? {
        guard let o = answer as? [String: Any], o["signedIn"] as? Bool == true, let email = o["email"] as? String,
              !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Person(email: email, language: o["language"] as? String ?? "")
    }

    // MARK: Parsing

    enum Answer: Equatable { case live(Show), notLive, forgotten, failed }

    /// GET /v1/live. 404 and live false are "nothing for this account", 401 a TV that forgot this phone;
    /// whatever else is not a list is a failure.
    static func live(status: Int, body: Data) -> Answer {
        switch status {
        case 404: return .notLive
        case 401: return .forgotten
        case 200: break
        default: return .failed
        }
        guard let o = object(body), let on = o["live"] as? Bool else { return .failed }
        guard on else { return .notLive }
        guard let rows = o["songs"] as? [Any] else { return .failed }
        var seen = Set<String>()
        var songs = rows.compactMap(song).filter { seen.insert($0.key).inserted }
        // Beside the songs: a failed wish takes no song's place.
        let failed = songs.filter { $0.state == .failed }.prefix(failedLimit)
        songs.removeAll { $0.state == .failed }
        // Over the limit the oldest played songs go first, so a long set never hides what is coming.
        while songs.count > songLimit, let old = songs.firstIndex(where: { $0.state == .played }) { songs.remove(at: old) }
        return .live(Show(songs: Array(songs.prefix(songLimit)) + failed, now: key(o["now"])))
    }

    static func song(_ v: Any?) -> Song? {
        guard let o = v as? [String: Any], let key = key(o["key"]),
              let state = (o["state"] as? String).flatMap(State.init) else { return nil }
        let title = clean(o["title"])
        guard !title.isEmpty else { return nil }
        let why = state == .failed ? clean(o["why"], whyLimit) : ""
        return Song(key: key, artist: clean(o["artist"]), title: title, state: state,
                    seconds: state == .recording ? length(o["seconds"]) : nil, why: why.isEmpty ? nil : why)
    }

    /// The search id the TV handed out, already escaped for the query.
    static func searchId(_ body: Data) -> String? {
        guard let id = object(body)?["id"] as? String, !id.isEmpty, id.utf8.count <= 200 else { return nil }
        return id.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
    }

    enum Search: Equatable { case waiting, done([Found]) }

    static func search(_ body: Data) -> Search? {
        guard let o = object(body), let done = o["done"] as? Bool else { return nil }
        guard done else { return .waiting }
        guard let rows = o["results"] as? [Any] else { return nil }
        var seen = Set<String>()
        return .done(Array(rows.compactMap(found).filter { seen.insert($0.ref).inserted }.prefix(resultLimit)))
    }

    /// A ref goes back to the TV as it came, so a too long one drops its row instead of being cut.
    private static func found(_ v: Any) -> Found? {
        guard let o = v as? [String: Any], let ref = o["ref"] as? String, !ref.isEmpty, ref.utf8.count <= 200 else { return nil }
        let title = clean(o["title"])
        guard !title.isEmpty else { return nil }
        return Found(ref: ref, artist: clean(o["artist"]), title: title, seconds: length(o["seconds"]))
    }

    static func object(_ body: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }

    /// A text of the network's: one line, no control or direction-changing characters, cut to the limit.
    static func clean(_ v: Any?, _ limit: Int = textLimit) -> String {
        guard let s = v as? String else { return "" }
        var out = String.UnicodeScalarView()
        for c in s.unicodeScalars {
            switch c.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: out.append(" ")
            default:
                if !c.properties.isBidiControl { out.append(c) }
            }
        }
        return String(String(out).trimmingCharacters(in: .whitespaces).prefix(limit))
    }

    /// Like a ref: whole or not at all.
    private static func key(_ v: Any?) -> String? {
        guard let s = v as? String, !s.isEmpty, s.utf8.count <= 800 else { return nil }
        return s
    }

    private static func length(_ v: Any?) -> Int? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              (0...86_400).contains(n.doubleValue) else { return nil }
        return Int(n.doubleValue)
    }

    // MARK: When to ask and when to hide

    static func wait(open: Bool) -> Double { open ? 3 : 15 }

    /// What is shown: a list stays over one or two failures, goes at the third in a row, and at once when the
    /// TV says nothing plays.
    struct Watch {
        var show: Show?
        private(set) var misses = 0

        mutating func take(_ answer: Answer) {
            switch answer {
            case .live(let next): show = next; misses = 0
            case .notLive, .forgotten: show = nil; misses = 0
            case .failed:
                misses += 1
                if misses >= 3 { show = nil }
            }
        }
    }

    // MARK: Words

    static func words(_ song: Song) -> String {
        switch song.state {
        case .played: return L("Played")
        case .now: return L("Playing on the TV now")
        case .ready: return L("Ready")
        case .planned: return L("Planned")
        case .failed: return song.why ?? noReason
        case .recording:
            guard let seconds = song.seconds else { return L("Recording") }
            let minutes = String(max(1, (seconds + 59) / 60))
            return L("Recording, about \(minutes) min")
        }
    }

    static func clock(_ seconds: Int) -> String { String(format: "%d:%02d", seconds / 60, seconds % 60) }

    /// A 409. A removal has one documented reason, so it is always in the app's words; an addition's reasons
    /// are open, so the TV's own line is shown, cleaned and cut.
    static func refusal(_ body: Data, adding: Bool) -> String {
        guard adding else { return L("Too late to remove it: the song is playing or about to play.") }
        let why = clean(object(body)?["why"], whyLimit)
        return why.isEmpty ? noReason : why
    }

    private static var noReason: String { L("The DJ could not take this song.") }

    // MARK: Calls

    /// A redirect would carry the token and the account elsewhere: refused, the 3xx itself is the answer.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = callSeconds
        config.timeoutIntervalForResource = callSeconds
        config.allowsCellularAccess = false
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    /// One call; nil when the TV did not answer in time or answered more than bodyLimit.
    static func call(_ path: String, _ body: [String: Any]? = nil, at: TvLink.Address, token: String,
                     account: String) async -> (status: Int, body: Data)? {
        guard TvLink.isToken(token), let url = TvLink.url(at, path: path) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: callSeconds)
        request.setValue(token, forHTTPHeaderField: "X-Dobby-Link")
        request.setValue(account, forHTTPHeaderField: "X-Dobby-Account")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        guard let (bytes, response) = try? await session.bytes(for: request) else { return nil }
        guard let http = response as? HTTPURLResponse, http.expectedContentLength <= Int64(bodyLimit) else {
            bytes.task.cancel()
            return nil
        }
        var data = Data()
        do {
            for try await byte in bytes {
                guard data.count < bodyLimit else {
                    bytes.task.cancel()
                    return nil
                }
                data.append(byte)
            }
        } catch { return nil }
        return (http.statusCode, data)
    }

    /// Whether this device holds a pairing at all, by name only. Without one nothing browses, so the Local
    /// Network question never comes up for somebody who has no TV.
    static func anyPairing() -> Bool {
        var query = SettingsMirrorStore.everyItem
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess else { return false }
        return (items as? [[String: Any]] ?? []).contains { ($0[kSecAttrAccount as String] as? String)?.hasPrefix("tv-link/") == true }
    }
}

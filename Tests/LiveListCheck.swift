import Foundation
import JavaScriptCore
import Network
import Security

/// #1088, the live DJ's playlist: the account header, reading the TV's answers, when a list is asked for and
/// hidden, a song's state in words, and the calls and the model against a fake TV on loopback. Invented songs,
/// a token of 64 'a', an example.com account.
@main
enum LiveListCheck {
    static func main() async {
        let checks: [(String, () async -> Void)] = [
            ("accountIsTheKeyedHashOfTheTidiedEmail", accountIsTheKeyedHashOfTheTidiedEmail),
            ("thePageSaysWhoIsSignedIn", thePageSaysWhoIsSignedIn),
            ("aListIsReadAsData", aListIsReadAsData),
            ("aFailedWishIsShownApartWithItsReason", aFailedWishIsShownApartWithItsReason),
            ("limitsHold", limitsHold),
            ("wrongTypesNeverCrash", wrongTypesNeverCrash),
            ("aListHidesAtTheThirdMissOrAtOnce", aListHidesAtTheThirdMissOrAtOnce),
            ("statesInWords", statesInWords),
            ("refusalsAreShortLines", refusalsAreShortLines),
            ("callsCarryTheHeadersAndRefuseTheRest", callsCarryTheHeadersAndRefuseTheRest),
            ("theModelShowsAddsRemovesAndHides", theModelShowsAddsRemovesAndHides),
            ("nobodySignedInMakesNoCall", nobodySignedInMakesNoCall),
            ("aForgottenPairingIsDropped", aForgottenPairingIsDropped),
            ("nothingIsAskedInTheBackground", nothingIsAskedInTheBackground),
        ]
        for (name, run) in checks {
            running = name
            await run()
        }
        print("LiveListCheck: all \(checks.count) checks passed")
    }

    nonisolated(unsafe) static var running = ""

    static func check(_ condition: Bool, _ what: String) {
        guard condition else {
            FileHandle.standardError.write(Data("FAIL: \(running): \(what) (#1088)\n".utf8))
            exit(1)
        }
    }

    static let token = String(repeating: "a", count: 64)
    static let email = "viewer@example.com"
    /// printf viewer@example.com | openssl dgst -sha256 -hmac aaaa(64)
    static let account = "3b5ce975f86a0fe3071ff51ca82a68cbfd094130e920f71570c319ddaa347d70"

    static func live(_ json: String, _ status: Int = 200) -> LiveList.Answer { LiveList.live(status: status, body: Data(json.utf8)) }

    static func show(_ json: String) -> LiveList.Show {
        guard case .live(let s) = live(json) else { check(false, "not a list: \(json)"); fatalError() }
        return s
    }

    static func accountIsTheKeyedHashOfTheTidiedEmail() async {
        check(LiveList.account(email, token: token) == account, "the header must equal the openssl HMAC-SHA256 vector")
        check(LiveList.account("  Viewer@Example.COM\n", token: token) == account, "the email is trimmed and lower-cased first")
        check(LiveList.account("  ", token: token) == nil, "no email, no header")
        check(LiveList.account(email, token: "short") == nil, "a malformed token gives no header")
    }

    static func thePageSaysWhoIsSignedIn() async {
        func ask(_ storage: String, _ before: String = "") -> LiveList.Person? {
            let js = JSContext()!
            js.evaluateScript("var store = \(storage); var localStorage = { getItem: function (k) { return k in store ? store[k] : null; } };" + before)
            let answer = js.evaluateScript(LiveList.pageScript)?.toObject()
            check(!"\(answer ?? "")".contains("SESSION"), "the session must stay in the page")
            return LiveList.person(answer)
        }
        let both = #"{"bp_sync_session": "\"SESSION\"", "bp_sync_email": "\"viewer@example.com\""}"#
        check(ask(both, "let uiLang = 'bg';") == .init(email: email, language: "bg"), "a signed-in page gives the email and the language")
        check(ask(both) == .init(email: email, language: ""), "a page without uiLang still gives the email")
        check(ask(#"{"bp_sync_email": "\"viewer@example.com\""}"#) == nil, "an email without a session is signed out")
        check(ask(#"{"bp_sync_session": "\"SESSION\""}"#) == nil, "a session without an email is nobody")
        check(ask(#"{"bp_sync_session": "{", "bp_sync_email": "{"}"#) == nil, "broken storage is nobody")
        check(LiveList.person(nil) == nil && LiveList.person("x") == nil, "no answer is nobody")
    }

    static let list = """
    {"live":true,"now":"12","songs":[
     {"key":"11","artist":"Old Kettle","title":"First Steam","state":"played"},
     {"key":"12","artist":"Paper Boats","title":"Low Tide","state":"now"},
     {"key":"song:track:4cO","artist":"Tin Garden","title":"Rust and Rain","state":"ready"},
     {"key":"14","artist":"Night Tram","title":"Last Stop","state":"recording","seconds":240},
     {"key":"15","artist":"Glass Owl","title":"Quiet Hour","state":"planned","seconds":99},
     {"key":"16","artist":"X","title":"Y","state":"dancing"},
     {"key":"w1","artist":"Tin Garden","title":"Cold Kettle","state":"failed","why":"no kettle"}]}
    """

    static func aListIsReadAsData() async {
        let s = show(list)
        check(s.current?.key == "12", "the current song is the one now names")
        check(s.coming.map(\.key) == ["song:track:4cO", "14", "15"], "the coming ones keep the TV's order")
        check(s.played.map(\.key) == ["11"], "the played ones are apart")
        check(s.songs.count == 6 && !s.songs.contains { $0.key == "16" }, "an unknown state is ignored")
        check(s.songs.first { $0.key == "14" }?.seconds == 240 && s.songs.first { $0.key == "15" }?.seconds == nil, "seconds only with recording")
        check(show(#"{"live":true,"songs":[]}"#).songs.isEmpty, "an empty live list is still live")
        check(live(#"{"live":false}"#) == .notLive && live("", 404) == .notLive, "live false and 404 are nothing playing")
        check(live("{}", 401) == .forgotten, "401 is a forgotten phone")
        check(live("{}", 302) == .failed && live("{}", 429) == .failed && live("{}", 500) == .failed, "any other status is a failure")
    }

    /// #1097
    static func aFailedWishIsShownApartWithItsReason() async {
        let s = show(#"{"live":true,"now":"w1","songs":[{"key":"w1","artist":"Tin Garden","title":"Rust","state":"failed","why":"The kettle\nis cold","seconds":9},{"key":"12","title":"Low Tide","state":"now"},{"key":"w2","title":"T","state":"failed"},{"key":"w3","title":"T","state":"failed","why":7},{"key":"15","title":"Quiet Hour","state":"planned","why":"not shown"}]}"#)
        check(s.songs.map(\.key) == ["12", "15", "w1", "w2", "w3"], "failed wishes are read and come after the others")
        check(s.failed.map(\.key) == ["w1", "w2", "w3"], "they are a group of their own")
        check(s.coming.map(\.key) == ["15"] && s.played.isEmpty, "they count nowhere as coming or played")
        check(s.current?.key == "12", "a failed wish is never the current song")
        check(LiveList.words(s.failed[0]) == "The kettle is cold" && s.failed[0].seconds == nil, "the reason stands for the state")
        check(s.failed[1...].allSatisfy { LiveList.words($0) == "The DJ could not take this song." }, "without a reason our own words")
        check(LiveList.words(s.coming[0]) == "Planned" && s.coming[0].why == nil, "only a failed wish has a reason")
        let long = LiveList.song(["key": "1", "title": "T", "state": "failed", "why": String(repeating: "w", count: 300)])
        check(long?.why?.count == 120, "a reason is cut at 120")
        let ready = (0..<40).map { #"{"key":"\#($0)","title":"T","state":"ready"}"# }
        let wishes = (0..<30).map { #"{"key":"w\#($0)","title":"T","state":"failed"}"# }
        let full = show(#"{"live":true,"songs":[\#((wishes + ready).joined(separator: ","))]}"#)
        check(full.coming.count == 40 && full.failed.count == 10, "a failed wish takes no song's place, and at most 10 are kept")
    }

    static func limitsHold() async {
        func row(_ k: Int, _ state: String) -> String { #"{"key":"\#(k)","artist":"A","title":"T\#(k)","state":"\#(state)"}"# }
        let many = (0..<30).map { row($0, "played") } + (30..<60).map { row($0, "ready") }
        let s = show(#"{"live":true,"songs":[\#(many.joined(separator: ","))]}"#)
        check(s.songs.count == 40 && s.coming.count == 30, "at most 40 songs, and the played ones go first")
        let coming = show(#"{"live":true,"songs":[\#((0..<60).map { row($0, "ready") }.joined(separator: ","))]}"#)
        check(coming.songs.map(\.key) == (0..<40).map(String.init), "at most 40 coming songs, the nearest ones")
        let long = String(repeating: "x", count: 500)
        let cut = LiveList.song(["key": "1", "title": long, "artist": "a\n\u{7}b\u{202E}c", "state": "ready"])
        check(cut?.title.count == 80, "a title is cut at 80")
        check(cut?.artist == "a  bc", "control and direction characters go")
        let found = (0..<50).map { #"{"ref":"r\#($0)","artist":"A","title":"T","seconds":61}"# }.joined(separator: ",")
        guard case .done(let results)? = LiveList.search(Data(#"{"done":true,"results":[\#(found)]}"#.utf8)) else { return check(false, "results") }
        check(results.count == 20, "at most 20 results")
        check(show(#"{"live":true,"songs":[\#(row(1, "ready")),\#(row(1, "ready"))]}"#).songs.count == 1, "a key counts once")
    }

    static func wrongTypesNeverCrash() async {
        for bad in ["", "[]", "7", "null", "{", #"{"live":"yes"}"#, #"{"live":true}"#, #"{"live":true,"songs":{}}"#] {
            check(live(bad) == .failed, "not a list: \(bad)")
        }
        let odd = show(#"{"live":true,"now":12,"songs":[7,null,[],{},{"key":true,"title":"T","state":"ready"},{"key":1.5,"title":"T","state":"ready"},{"key":7,"title":"T","state":"ready"},{"key":"","title":"T","state":"ready"},{"key":"2","title":3,"state":"ready"},{"key":"3","title":"T","state":4},{"key":"4","title":"T","artist":9,"state":"recording","seconds":1e300}]}"#)
        check(odd.songs == [.init(key: "4", artist: "", title: "T", state: .recording, seconds: nil)] && odd.now == nil, "only the usable row is left")
        for bad in ["", "[]", "{}", #"{"done":1.5}"#, #"{"done":true}"#, #"{"done":true,"results":7}"#] {
            check(LiveList.search(Data(bad.utf8)) == nil, "not a search state: \(bad)")
        }
        check(LiveList.search(Data(#"{"done":true,"results":[1,{"ref":5},{"ref":"","title":"T"}]}"#.utf8)) == .done([]), "bad results are dropped")
        check(LiveList.searchId(Data(#"{"id":"a b&c=/"}"#.utf8)) == "a%20b%26c%3D%2F", "an id is escaped for the query")
        check(LiveList.searchId(Data(#"{"id":7}"#.utf8)) == nil, "an id that is no text is refused")
    }

    static func aListHidesAtTheThirdMissOrAtOnce() async {
        var w = LiveList.Watch()
        let s = show(list)
        w.take(.live(s)); w.take(.failed); w.take(.failed)
        check(w.show == s, "two failures keep the list")
        w.take(.live(s)); w.take(.failed); w.take(.failed)
        check(w.show == s, "a good answer starts the count again")
        w.take(.failed)
        check(w.show == nil, "the third failure in a row hides it")
        w.take(.live(s)); w.take(.notLive)
        check(w.show == nil, "live false hides it at once")
        check(LiveList.wait(open: false) == 15 && LiveList.wait(open: true) == 3, "every 15 s, every 3 s with the panel open")
    }

    static func statesInWords() async {
        func words(_ state: LiveList.State, _ seconds: Int? = nil) -> String {
            LiveList.words(.init(key: "1", artist: "", title: "T", state: state, seconds: seconds))
        }
        check(words(.ready) == "Ready" && words(.planned) == "Planned" && words(.recording) == "Recording", "plain states")
        check(words(.recording, 240) == "Recording, about 4 min", "240 s is 4 min, got \(words(.recording, 240))")
        check(words(.recording, 241) == "Recording, about 5 min" && words(.recording, 0) == "Recording, about 1 min", "minutes round up, at least 1")
        check(LiveList.clock(61) == "1:01", "a length is m:ss")
    }

    static func refusalsAreShortLines() async {
        let body = Data((#"{"why":"\n"# .replacingOccurrences(of: "\n", with: "\\n") + String(repeating: "w", count: 300) + #""}"#).utf8)
        check(LiveList.refusal(body, adding: true) == String(repeating: "w", count: 120), "a reason is one line of at most 120")
        check(LiveList.refusal(Data("{}".utf8), adding: true) == "The DJ could not take this song.", "no reason has our own words")
        check(!LiveList.refusal(body, adding: false).contains("www"), "a removal is always in our own words")
    }

    // MARK: A fake TV

    struct Call { let line: String; let headers: [String: String]; let body: String }

    /// One answer per connection; `answer` returns the raw response, "" to never answer.
    final class FakeTv: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [Call] = []
        private var running = 0, most = 0
        private var reply: (Call) -> String
        private let listener = try! NWListener(using: .tcp, on: .any)
        private let queue = DispatchQueue(label: "fake-tv", attributes: .concurrent)

        init(_ reply: @escaping (Call) -> String) { self.reply = reply }
        var calls: [Call] { lock.withLock { seen } }
        var mostAtOnce: Int { lock.withLock { most } }
        func answers(_ next: @escaping (Call) -> String) { lock.withLock { reply = next } }

        func start() async -> TvLink.Address {
            listener.newConnectionHandler = { [self] c in c.start(queue: queue); read(c, Data()) }
            await withCheckedContinuation { (up: CheckedContinuation<Void, Never>) in
                listener.stateUpdateHandler = { if case .ready = $0 { up.resume() } }
                listener.start(queue: queue)
            }
            return .init(host: .ipv4(.loopback), port: listener.port!)
        }

        private func read(_ c: NWConnection, _ had: Data) {
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, end, error in
                let all = had + (data ?? Data())
                let text = String(decoding: all, as: UTF8.self)
                guard let cut = text.range(of: "\r\n\r\n") else {
                    if end || error != nil { c.cancel() } else { read(c, all) }
                    return
                }
                let head = text[..<cut.lowerBound].components(separatedBy: "\r\n")
                let headers = Dictionary(head.dropFirst().map { l -> (String, String) in
                    let p = l.split(separator: ":", maxSplits: 1).map(String.init)
                    return (p[0].lowercased(), p[1].trimmingCharacters(in: .whitespaces))
                }, uniquingKeysWith: { a, _ in a })
                let body = String(text[cut.upperBound...])
                guard body.utf8.count >= Int(headers["content-length"] ?? "0")! else { return read(c, all) }
                let call = Call(line: head[0], headers: headers, body: body)
                let answer = lock.withLock { () -> (Call) -> String in
                    seen.append(call); running += 1; most = max(most, running)
                    return reply
                }(call)
                // Held a moment, so calls that overlap are seen.
                queue.asyncAfter(deadline: .now() + 0.05) { [self] in
                    lock.withLock { running -= 1 }
                    guard !answer.isEmpty else { return }
                    c.send(content: Data(answer.utf8), completion: .contentProcessed { _ in c.cancel() })
                }
            }
        }
    }

    static func http(_ status: Int, _ body: String, _ more: String = "") -> String {
        "HTTP/1.1 \(status) X\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\(more)\r\n\(body)"
    }

    static func callsCarryTheHeadersAndRefuseTheRest() async {
        let tv = FakeTv { _ in http(200, list) }
        let at = await tv.start()
        func ask() async -> (status: Int, body: Data)? { await LiveList.call("/v1/live", at: at, token: token, account: account) }
        check(await ask()?.status == 200, "the list comes")
        check(tv.calls[0].line == "GET /v1/live HTTP/1.1" && tv.calls[0].headers["x-dobby-link"] == token
              && tv.calls[0].headers["x-dobby-account"] == account, "the token and the account go in their headers")
        check(!tv.calls.contains { "\($0)".contains("example.com") }, "the email never leaves the phone")
        tv.answers { $0.line.contains("/elsewhere") ? http(200, list) : http(302, "", "Location: /elsewhere\r\n") }
        check(await ask()?.status == 302 && tv.calls.count == 2, "a redirect is not followed")
        tv.answers { _ in http(200, String(repeating: " ", count: 64 * 1024 + 1)) }
        check(await ask() == nil, "an announced body over 64 KB is refused")
        tv.answers { _ in "HTTP/1.1 200 X\r\nConnection: close\r\n\r\n" + String(repeating: " ", count: 64 * 1024 + 1) }
        check(await ask() == nil, "an unannounced body over 64 KB is refused")
        tv.answers { _ in http(200, String(repeating: " ", count: 64 * 1024)) }
        check(await ask()?.body.count == 64 * 1024, "64 KB itself is read")
        tv.answers { _ in "" }
        let from = Date()
        check(await ask() == nil && (2...5).contains(Date().timeIntervalSince(from)), "a silent TV is given up after 3 s")
    }

    final class Keys: @unchecked Sendable {
        var held: [String: Data] = ["Living room": Data(token.utf8)]
        var store: TvLinkStore {
            TvLinkStore(read: { n in self.held[n].map { ($0, errSecSuccess) } ?? (nil, errSecItemNotFound) },
                        save: { _, _ in errSecSuccess }, drop: { self.held[$0] = nil; return errSecSuccess },
                        readKey: { _ in (nil, errSecItemNotFound) }, saveKey: { _, _ in errSecSuccess }, dropKey: { _ in errSecSuccess })
        }
    }

    @MainActor static func model(_ at: TvLink.Address, _ keys: Keys, page: @escaping @MainActor () -> Any?) -> LiveListModel {
        let m = LiveListModel()
        m.outside = .init(page: { page() }, anyPairing: { true }, resolve: { _ in at }, store: keys.store, browses: false)
        return m
    }

    /// Two TVs in sight, one of them paired.
    static let sight: [(name: String, endpoint: NWEndpoint)] = [
        ("Kitchen", .hostPort(host: .ipv4(.loopback), port: 9)), ("Living room", .hostPort(host: .ipv4(.loopback), port: 9))]
    static let signedIn: [String: Any] = ["signedIn": true, "email": email, "language": ""]

    @MainActor static func until(_ what: String, _ seconds: Double = 8, _ ok: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !ok(), Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
        check(ok(), what)
    }

    @MainActor static func theModelShowsAddsRemovesAndHides() async {
        let tv = FakeTv { c in
            if c.line.hasPrefix("GET /v1/live ") { return http(200, list) }
            if c.line.hasPrefix("POST /v1/live/search ") { return http(200, #"{"id":"s1"}"#) }
            if c.line.hasPrefix("GET /v1/live/search?id=s1 ") {
                return http(200, #"{"done":true,"results":[{"ref":"r1","artist":"Moss Choir","title":"Green Bell","seconds":200},{"ref":"r2","artist":"Moss Choir","title":"Grey Bell","seconds":201}]}"#)
            }
            if c.line.hasPrefix("POST /v1/live/add ") {
                return c.body.contains("r1") ? http(200, #"{"key":"20","artist":"Moss Choir","title":"Green Bell","state":"planned"}"#)
                                             : http(409, #"{"why":"no room"}"#)
            }
            return http([#"{"key":"song:track:4cO"}"#, #"{"key":"w1"}"#].contains(c.body) ? 200 : 409, #"{"ok":true}"#)
        }
        let at = await tv.start()
        let m = model(at, Keys()) { signedIn }
        m.start()
        m.tvs = sight
        await until("the list is shown") { m.show?.current?.key == "12" }
        m.open = true
        m.search("bell")
        await until("the results come") { m.results?.count == 2 && !m.searching }
        let before = tv.calls.count
        m.add(m.results![0]); m.add(m.results![0])
        await until("the row says added") { m.marks["r1"] == .added }
        check(m.show?.coming.last?.key == "20", "the added song is in the list at once")
        m.add(m.results![1])
        await until("a refusal is a line and the row can be tapped again") { m.note == "no room" && m.marks["r2"] == nil }
        m.remove(m.show!.coming[0])
        await until("a removal ends") { m.removing.isEmpty }
        m.remove(m.show!.coming.first { $0.key == "14" }!)
        await until("a refused removal says so") { m.note?.hasPrefix("Too late") == true }
        m.remove(m.show!.failed[0])
        await until("a failed wish goes too") { m.removing.isEmpty && m.note == nil }
        check(tv.calls.contains { $0.line.contains("/remove") && $0.body.contains("w1") }, "its key goes to the TV")
        let adds = tv.calls.dropFirst(before).filter { $0.line.contains("/add") }
        check(adds.count == 2, "a double tap adds once, got \(adds.count)")
        check(tv.mostAtOnce == 1, "one request at a time, got \(tv.mostAtOnce)")
        check(tv.calls.allSatisfy { $0.headers["x-dobby-account"] == account }, "every call carries the account")
        tv.answers { _ in http(200, #"{"live":false}"#) }
        await until("live false closes the panel with a line") { m.show == nil && !m.open && m.ended }
        m.stop()
    }

    @MainActor static func nobodySignedInMakesNoCall() async {
        let tv = FakeTv { _ in http(200, list) }
        let at = await tv.start()
        var who: Any? = nil
        let m = model(at, Keys()) { who }
        m.start()
        m.tvs = sight
        try? await Task.sleep(nanoseconds: 500_000_000)
        check(tv.calls.isEmpty && m.show == nil, "signed out: no call, nothing shown")
        who = signedIn
        m.tvs = sight
        await until("signed in: the list comes") { m.show != nil }
        who = nil
        let made = tv.calls.count
        m.open = true
        await until("signed out again: hidden") { m.show == nil }
        check(tv.calls.count == made, "a sign-out makes no further call")
        m.stop()
    }

    @MainActor static func aForgottenPairingIsDropped() async {
        let tv = FakeTv { _ in http(401, #"{"error":"token"}"#) }
        let at = await tv.start()
        let keys = Keys()
        let m = model(at, keys) { signedIn }
        m.start()
        m.tvs = sight
        await until("a 401 drops the pairing, as TvLink does") { keys.held.isEmpty }
        m.tvs = sight
        try? await Task.sleep(nanoseconds: 300_000_000)
        check(tv.calls.count == 1 && m.show == nil, "a dropped pairing is not asked again")
        m.stop()
    }

    @MainActor static func nothingIsAskedInTheBackground() async {
        let tv = FakeTv { _ in http(200, list) }
        let at = await tv.start()
        let m = model(at, Keys()) { signedIn }
        m.start()
        m.tvs = sight
        await until("the list is shown") { m.show != nil }
        m.open = true
        try? await Task.sleep(nanoseconds: 300_000_000)
        m.stop()
        let made = tv.calls.count
        try? await Task.sleep(nanoseconds: 3_500_000_000)
        check(tv.calls.count == made && m.show != nil && m.open, "a stopped model asks nothing and keeps what it shows")
        m.start()
        await until("the front asks at once", 2) { tv.calls.count > made }
        m.stop()
    }
}

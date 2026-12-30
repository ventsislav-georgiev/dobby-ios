import Foundation
import Network

/// #709 Mac share: the Range math, the request head parser, the key check, the listing (finished
/// videos only) and the refusal of every path outside a listed file, against a scratch Offline folder;
/// then the real listener on loopback (206 bytes, HEAD, 401, the awake hold around a file body only)
/// and the announce against a stub TV. Fake values only: a key of 64 'b', a token of 64 'a'.
@main
enum MacShareCheck {
    static func main() {
        let checks: [(String, () -> Void)] = [
            ("spanTakesOneByteRange", spanTakesOneByteRange),
            ("requestParsesOnlyAnHttpHead", requestParsesOnlyAnHttpHead),
            ("everyRequestNeedsTheKeyHeader", everyRequestNeedsTheKeyHeader),
            ("listingHasFinishedVideosOnly", listingHasFinishedVideosOnly),
            ("fileAnswersCarryRangeHeaders", fileAnswersCarryRangeHeaders),
            ("nothingOutsideAListedFileIsServed", nothingOutsideAListedFileIsServed),
            ("theListenerServesRangesOverLoopback", theListenerServesRangesOverLoopback),
            ("theListenerStreamsBigBodiesExactly", theListenerStreamsBigBodiesExactly),
            ("announcePostsPortAndKeyWithTheLinkToken", announcePostsPortAndKeyWithTheLinkToken),
            ("aSettledPairingIsAnnouncedAtOnceAndOnce", aSettledPairingIsAnnouncedAtOnceAndOnce),
        ]
        let only = Set(CommandLine.arguments.dropFirst())
        for (name, run) in checks where only.isEmpty || only.contains(name) {
            running = name
            run()
        }
        try? FileManager.default.removeItem(at: scratch)
        print("MacShareCheck: all checks passed")
    }

    static var running = ""
    static func check(_ condition: Bool, _ what: String) {
        if !condition {
            FileHandle.standardError.write(Data(("FAIL [" + running + "]: " + what + " (#709)\n").utf8))
            exit(1)
        }
    }

    static let key = String(repeating: "b", count: 64)
    static let token = String(repeating: "a", count: 64)

    // MARK: Range

    static func spanTakesOneByteRange() {
        let n: UInt64 = 1000
        for ignored in [nil, "", "items=0-1", "bytes=", "bytes=-", "bytes=a-b", "bytes=5-2", "bytes=0-1,4-5",
                        "bytes=1-x", "bytes=99999999999999999999999-", "bytes=+1-2", "bytes= -", "bytes=--5"] {
            check(MacShare.span(ignored, size: n) == .whole, "an unparsable or multi range is ignored: " + (ignored ?? "nil"))
        }
        check(MacShare.span("bytes=0-0", size: n) == .part(0, 0), "first byte")
        check(MacShare.span("bytes=0-499", size: n) == .part(0, 499), "closed range")
        check(MacShare.span("bytes=500-", size: n) == .part(500, 999), "open-ended range runs to the last byte")
        check(MacShare.span("bytes=999-", size: n) == .part(999, 999), "open-ended from the last byte")
        check(MacShare.span("bytes=900-5000", size: n) == .part(900, 999), "a last past the end is clamped")
        check(MacShare.span("bytes=-100", size: n) == .part(900, 999), "suffix range is the last n bytes")
        check(MacShare.span("bytes=-5000", size: n) == .part(0, 999), "a suffix longer than the file is the whole file")
        check(MacShare.span("bytes=1000-", size: n) == .unsatisfiable, "a first at the end is unsatisfiable")
        check(MacShare.span("bytes=2000-3000", size: n) == .unsatisfiable, "a first past the end is unsatisfiable")
        check(MacShare.span("bytes=-0", size: n) == .unsatisfiable, "a zero suffix is unsatisfiable")
        check(MacShare.span("bytes=0-", size: 0) == .unsatisfiable, "any range of an empty file is unsatisfiable")
        let big: UInt64 = 45_000_000_000
        check(MacShare.span("bytes=44999999000-", size: big) == .part(44_999_999_000, big - 1), "offsets past 32 bits")
    }

    // MARK: Request

    static func requestParsesOnlyAnHttpHead() {
        let r = MacShare.request(Data("GET /v1/share/list HTTP/1.1\r\nHost: x\r\nX-Dobby-Share:  k \r\nRange: bytes=0-".utf8))
        check(r == MacShare.Request(method: "GET", target: "/v1/share/list",
                                    headers: ["host": "x", "x-dobby-share": "k", "range": "bytes=0-"]),
              "a head parses with lower-cased names and trimmed values")
        for bad in ["", "\r\n", "GET /x", "GET x HTTP/1.1", "GET /x HTTP/2", "GET /x HTTP/1.1\r\nno colon", "GET  /x HTTP/1.1"] {
            check(MacShare.request(Data(bad.utf8)) == nil, "a malformed head is nil: " + bad.debugDescription)
        }
        check(MacShare.request(Data([0x47, 0xff, 0xfe])) == nil, "a head that is not UTF-8 is nil")
        check(MacShare.answer(nil, key: key, root: scratch).status == 400, "a malformed head is a 400")
    }

    static func get(_ target: String, key: String? = MacShareCheck.key, method: String = "GET", range: String? = nil) -> MacShare.Answer {
        var headers: [String: String] = [:]
        if let key { headers["x-dobby-share"] = key }
        if let range { headers["range"] = range }
        return MacShare.answer(MacShare.Request(method: method, target: target, headers: headers), key: Self.key, root: root)
    }

    static func everyRequestNeedsTheKeyHeader() {
        check(get(MacShare.listPath).status == 200, "the key opens the listing")
        check(get(MacShare.listPath, key: nil).status == 401, "no key is a 401")
        check(get(MacShare.listPath, key: String(repeating: "c", count: 64)).status == 401, "a wrong key is a 401")
        check(get(MacShare.listPath, key: String(key.dropLast())).status == 401, "a key prefix is a 401")
        check(get(MacShare.listPath, key: "").status == 401, "an empty key is a 401")
        check(get(MacShare.listPath + "?key=" + key, key: nil).status == 401, "a key in the query string is not accepted")
        check(get("/v1/share/file/movie1/video.mkv", key: nil).status == 401, "a file needs the key too")
        check(get("/nothing-here", key: nil).status == 401, "the key is checked before the route, so a 404 tells nothing")
        check(MacShare.answer(MacShare.Request(method: "GET", target: MacShare.listPath, headers: ["x-dobby-share": ""]),
                              key: "", root: root).status == 401, "a server with an empty key refuses everything")
        let post = get(MacShare.listPath, method: "POST")
        check(post.status == 405 && post.headers.contains(where: { $0 == ("Allow", "GET, HEAD") }), "only GET and HEAD")
        check(MacShare.sameKey(key, key) && !MacShare.sameKey("", ""), "sameKey")
        let fresh = MacShare.newKey()
        check(fresh.map(TvLink.isToken) == true && fresh != MacShare.newKey(), "a new key is 64 lower-case hex, fresh each time")
    }

    // MARK: Listing and files

    static let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("mac-share-check-" + UUID().uuidString)
    static let root: URL = {
        let fm = FileManager.default
        let root = scratch.appendingPathComponent("Offline", isDirectory: true)
        func file(_ path: String, _ bytes: Int) {
            let url = root.appendingPathComponent(path)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: Data((0..<bytes).map { UInt8($0 % 251) }))
        }
        file("movie1/video.mkv", 3000)
        file("movie1/sub-1.srt", 20)
        file("movie2/video.mp4", 10)       // still downloading: no path in its entry
        file("movie3/video.mp4", 10)       // failed
        file("book1/ch1.mp3", 10)          // a book
        file("../secret.txt", 7)            // beside Offline
        file("movie5/video.mp4", 10)       // path escapes its folder
        try? fm.createDirectory(at: root.appendingPathComponent("movie4"), withIntermediateDirectories: true)
        try? fm.createSymbolicLink(at: root.appendingPathComponent("movie4/video.mp4"), withDestinationURL: scratch.appendingPathComponent("secret.txt"))
        // The stored paths carry a stale container, as OfflineStore's do after an update (#125).
        let stale = "/old/container/Documents/Offline/"
        func entry(_ id: String, _ kind: String, _ status: String, _ path: String?, subs: [[String: String]] = []) -> [String: Any] {
            var e: [String: Any] = ["videoId": id, "kind": kind, "title": "Title " + id, "subs": subs, "bytes": 0, "total": 0, "status": status]
            if let path { e["path"] = stale + path }
            return e
        }
        let index: [String: Any] = [
            "movie1": entry("movie1", "video", "complete", "movie1/video.mkv",
                            subs: [["path": stale + "movie1/sub-1.srt", "lang": "en", "label": "English"],
                                   ["path": stale + "movie1/../../secret.txt", "lang": "xx", "label": "Escape"]]),
            "movie2": entry("movie2", "video", "downloading", nil),
            "movie3": entry("movie3", "video", "error", "movie3/video.mp4"),
            "movie4": entry("movie4", "video", "complete", "movie4/video.mp4"),
            "movie5": entry("movie5", "video", "complete", "movie5/../movie1/video.mkv"),
            "movie6": entry("movie6", "video", "complete", "movie6/gone.mp4"),
            "book1": entry("book1", "book", "complete", "book1/ch1.mp3"),
            "..": entry("..", "video", "complete", "../secret.txt"),
        ]
        try? JSONSerialization.data(withJSONObject: index).write(to: root.appendingPathComponent("index.json"))
        return root
    }()

    static func listingHasFinishedVideosOnly() {
        let list = get(MacShare.listPath)
        check(list.headers.contains(where: { $0 == ("Content-Type", "application/json") }), "the listing is JSON")
        let items = ((try? JSONSerialization.jsonObject(with: list.body)) as? [String: Any])?["items"] as? [[String: Any]] ?? []
        check(items.map { $0["id"] as? String } == ["movie1"],
              "only the complete video with its file inside its folder is listed (not downloading, failed, book, symlink, escaping or missing)")
        let item = items.first ?? [:]
        check(item["title"] as? String == "Title movie1" && item["size"] as? Int == 3000 && item["mime"] as? String == "video/x-matroska"
              && item["url"] as? String == "/v1/share/file/movie1/video.mkv", "the item carries title, size, mime and its file path")
        let subs = item["subs"] as? [[String: Any]] ?? []
        check(subs.count == 1 && subs[0]["lang"] as? String == "en" && subs[0]["label"] as? String == "English"
              && subs[0]["url"] as? String == "/v1/share/file/movie1/sub-1.srt" && subs[0]["mime"] as? String == "application/x-subrip"
              && subs[0]["size"] as? Int == 20, "a sidecar inside the folder is listed, one escaping it is not")
        check(MacShare.fileURL("tt1:2 3", URL(fileURLWithPath: "/x/a b.srt")) == "/v1/share/file/tt1%3A2%203/a%20b.srt",
              "ids and names are percent-encoded as one segment each")
        check(get(MacShare.listPath, method: "HEAD").body.isEmpty, "HEAD has no body")
    }

    static func fileAnswersCarryRangeHeaders() {
        func has(_ a: MacShare.Answer, _ name: String, _ value: String) -> Bool { a.headers.contains(where: { $0 == (name, value) }) }
        let path = "/v1/share/file/movie1/video.mkv"
        let whole = get(path)
        check(whole.status == 200 && has(whole, "Content-Length", "3000") && has(whole, "Accept-Ranges", "bytes")
              && has(whole, "Content-Type", "video/x-matroska") && whole.file?.offset == 0 && whole.file?.length == 3000, "200 sends the whole file")
        let part = get(path, range: "bytes=100-199")
        check(part.status == 206 && has(part, "Content-Range", "bytes 100-199/3000") && has(part, "Content-Length", "100")
              && part.file?.offset == 100 && part.file?.length == 100, "206 sends the range with Content-Range and its length")
        let open = get(path, range: "bytes=2990-")
        check(open.status == 206 && has(open, "Content-Range", "bytes 2990-2999/3000") && open.file?.length == 10, "open-ended 206")
        let suffix = get(path, range: "bytes=-1")
        check(suffix.status == 206 && has(suffix, "Content-Range", "bytes 2999-2999/3000") && suffix.file?.offset == 2999, "suffix 206")
        let past = get(path, range: "bytes=3000-")
        check(past.status == 416 && has(past, "Content-Range", "bytes */3000") && past.file == nil, "416 names the size and sends nothing")
        let head = get(path, method: "HEAD", range: "bytes=0-9")
        check(head.status == 206 && has(head, "Content-Length", "10") && head.file == nil, "HEAD has the GET's headers and no body")
        let text = String(decoding: MacShare.head(past), as: UTF8.self)
        check(text.hasPrefix("HTTP/1.1 416 Range Not Satisfiable\r\n") && text.contains("\r\nContent-Length: 0\r\n")
              && text.hasSuffix("\r\nConnection: close\r\n\r\n"), "the head has a status line, a zero length and closes")
        check(get("/v1/share/file/movie1/sub-1.srt").status == 200, "a listed sidecar is served")
    }

    static func nothingOutsideAListedFileIsServed() {
        for target in ["/v1/share/file/movie1/..%2F..%2Fsecret.txt", "/v1/share/file/movie1/../../secret.txt",
                       "/v1/share/file/..%2Fsecret.txt/x", "/v1/share/file/../secret.txt", "/v1/share/file/%2E%2E/secret.txt",
                       "/v1/share/file/movie1/index.json", "/v1/share/file/movie1", "/v1/share/file/movie1/video.mkv/x",
                       "/v1/share/file/movie2/video.mp4", "/v1/share/file/movie3/video.mp4", "/v1/share/file/movie4/video.mp4",
                       "/v1/share/file/movie5/video.mkv", "/v1/share/file/book1/ch1.mp3", "/v1/share/file/movie1/secret.txt",
                       "/v1/share/file/movie1/%00", "/index.json", "/v1/share/file//video.mkv", "/v1/share/filemovie1/video.mkv"] {
            check(get(target).status == 404, "refused: " + target)
        }
    }

    // MARK: Loopback

    static func fetch(_ request: URLRequest) -> (Int, Data, HTTPURLResponse?) {
        let done = DispatchSemaphore(value: 0)
        var out: (Int, Data, HTTPURLResponse?) = (0, Data(), nil)
        URLSession(configuration: .ephemeral).dataTask(with: request) { data, response, _ in
            let http = response as? HTTPURLResponse
            out = (http?.statusCode ?? 0, data ?? Data(), http)
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 10)
        return out
    }

    static func theListenerServesRangesOverLoopback() {
        let holds = NSMutableArray()
        let server = MacShareServer(root: root, key: key, advertise: false, awake: { holds.add($0) })
        let up = DispatchSemaphore(value: 0)
        var port: UInt16 = 0
        server.ready = { p, _ in port = p; up.signal() }
        do { try server.start() } catch { check(false, "the listener starts") }
        check(up.wait(timeout: .now() + 5) == .success && port > 0, "the listener comes up")
        func request(_ path: String, key: String? = MacShareCheck.key, method: String = "GET", range: String? = nil) -> URLRequest {
            var r = URLRequest(url: URL(string: "http://127.0.0.1:" + String(port) + path)!)
            r.httpMethod = method
            if let key { r.setValue(key, forHTTPHeaderField: "X-Dobby-Share") }
            if let range { r.setValue(range, forHTTPHeaderField: "Range") }
            return r
        }
        let expected = Data((0..<3000).map { UInt8($0 % 251) })
        let (s1, b1, h1) = fetch(request("/v1/share/file/movie1/video.mkv", range: "bytes=1000-2999"))
        check(s1 == 206 && b1 == expected[1000..<3000] && h1?.value(forHTTPHeaderField: "Content-Range") == "bytes 1000-2999/3000",
              "a 206 over the socket carries exactly the range")
        let (s2, b2, _) = fetch(request("/v1/share/file/movie1/video.mkv"))
        check(s2 == 200 && b2 == expected, "a 200 carries the whole file")
        let (s3, b3, h3) = fetch(request("/v1/share/file/movie1/video.mkv", method: "HEAD"))
        check(s3 == 200 && b3.isEmpty && h3?.value(forHTTPHeaderField: "Content-Length") == "3000", "HEAD over the socket")
        let (s4, _, _) = fetch(request(MacShare.listPath, key: nil))
        check(s4 == 401, "no key over the socket is a 401")
        let (s5, _, _) = fetch(request(MacShare.listPath))
        check(s5 == 200, "the listing over the socket")
        Thread.sleep(forTimeInterval: 0.2)
        check(holds as? [Bool] == [true, false, true, false],
              "the Mac is held awake around each file body only, never for HEAD, a refusal or the listing")
        server.stop()
    }

    /// #739, #742: a body of several 4 MiB chunks (each read once the last is taken) goes out byte-exact whole, as
    /// a closed range across chunk edges and as an open-ended range, with one awake hold per body.
    static func theListenerStreamsBigBodiesExactly() {
        let fm = FileManager.default
        let big = scratch.appendingPathComponent("Big", isDirectory: true)
        try? fm.createDirectory(at: big.appendingPathComponent("m"), withIntermediateDirectories: true)
        var bytes = Data(count: 21 << 20 + 3)
        bytes.withUnsafeMutableBytes { raw in for i in 0..<raw.count { raw[i] = UInt8(truncatingIfNeeded: i &* 7 &+ i >> 13) } }
        fm.createFile(atPath: big.appendingPathComponent("m/video.mkv").path, contents: bytes)
        let entry: [String: Any] = ["videoId": "m", "kind": "video", "title": "Big", "subs": [], "bytes": 0, "total": 0,
                                    "status": "complete", "path": "/old/container/Documents/Offline/m/video.mkv"]
        fm.createFile(atPath: big.appendingPathComponent("index.json").path, contents: try! JSONSerialization.data(withJSONObject: ["m": entry]))
        let holds = NSMutableArray()
        let server = MacShareServer(root: big, key: key, advertise: false, awake: { holds.add($0) })
        let up = DispatchSemaphore(value: 0)
        var port: UInt16 = 0
        server.ready = { p, _ in port = p; up.signal() }
        do { try server.start() } catch { check(false, "the listener starts") }
        check(up.wait(timeout: .now() + 5) == .success && port > 0, "the listener comes up")
        func get(_ range: String?) -> (Int, Data, HTTPURLResponse?) {
            var r = URLRequest(url: URL(string: "http://127.0.0.1:" + String(port) + "/v1/share/file/m/video.mkv")!)
            r.setValue(key, forHTTPHeaderField: "X-Dobby-Share")
            if let range { r.setValue(range, forHTTPHeaderField: "Range") }
            return fetch(r)
        }
        let (s1, b1, _) = get(nil)
        check(s1 == 200 && b1 == bytes, "a whole big body is byte-exact")
        let (s2, b2, h2) = get("bytes=4194300-17825797")
        check(s2 == 206 && b2 == bytes[4194300...17825797] && h2?.value(forHTTPHeaderField: "Content-Length") == "13631498",
              "a closed range across chunk edges is byte-exact")
        let (s3, b3, _) = get("bytes=16777217-")
        check(s3 == 206 && b3 == bytes[16777217...], "an open-ended range runs byte-exact to the end")
        Thread.sleep(forTimeInterval: 0.2)
        check(holds as? [Bool] == [true, false, true, false, true, false], "one awake hold per big body, each ended")
        server.stop()
    }

    // MARK: Announce

    /// A stub TV: one connection, the whole request kept, then the given status.
    static func stubTv(_ status: Int, _ got: @escaping (String) -> Void) -> (NWListener, UInt16) {
        let listener = try! NWListener(using: .tcp)
        let queue = DispatchQueue(label: "stub-tv")
        let up = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { up.signal() } }
        listener.newConnectionHandler = { c in
            c.start(queue: queue)
            var buffer = Data()
            func more() {
                c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, end, _ in
                    if let data { buffer.append(data) }
                    let text = String(decoding: buffer, as: UTF8.self)
                    if let blank = text.range(of: "\r\n\r\n"), text[blank.upperBound...].hasSuffix("}") || end {
                        got(text)
                        let reply = "HTTP/1.1 " + String(status) + " X\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        c.send(content: Data(reply.utf8), isComplete: true, completion: .contentProcessed { _ in c.cancel() })
                    } else { more() }
                }
            }
            more()
        }
        listener.start(queue: queue)
        _ = up.wait(timeout: .now() + 5)
        return (listener, listener.port?.rawValue ?? 0)
    }

    static func announce(_ port: UInt16, token: String = MacShareCheck.token, key: String = MacShareCheck.key) -> Int? {
        let done = DispatchSemaphore(value: 0)
        var status: Int?
        Task.detached {
            status = await MacShare.announce(at: TvLink.Address(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!),
                                             token: token, port: 4321, key: key, service: "Mac")
            done.signal()
        }
        _ = done.wait(timeout: .now() + 15)
        return status
    }

    /// #1146: what MacShareHost asks at a change of the list and right after a pairing; `paired` is forget and due.
    static func aSettledPairingIsAnnouncedAtOnceAndOnce() {
        let other = String(repeating: "c", count: 64)
        var told = MacShareTold(), saved: [String: String] = [:]
        func due(_ tvs: [String]) -> [String] { told.due(tvs) { saved[$0] }.map { $0.tv + " " + $0.token.prefix(1) } }
        check(due(["TV", "Attic"]).isEmpty, "a TV that is not paired hears nothing")
        saved["TV"] = token
        told.forget("TV")
        check(due(["TV", "Attic"]) == ["TV a"], "paired: told now, and only that TV")
        check(due(["TV", "Attic"]).isEmpty, "the list changes at the same moment: not told twice")
        saved["TV"] = other
        check(!told.replaced("TV", token), "the answer to the last announce counts")
        told.forget("TV")
        check(due(["TV"]) == ["TV c"] && told.replaced("TV", token) && !told.replaced("TV", other), "paired anew: told again, and the answer to the old token says nothing")
        saved["Attic"] = token
        told.forget("Attic")
        check(due(["TV"]).isEmpty && due(["TV", "Attic"]) == ["Attic a"], "a TV the browser has not seen yet is told when it has")
        check(due([]).isEmpty && !told.replaced("TV", other) && due(["TV"]) == ["TV c"], "gone and back: told again")
        told.forget("TV")
        check(due(["TV"]) == ["TV c"], "an announce without an answer: again at the next change")
    }

    static func announcePostsPortAndKeyWithTheLinkToken() {
        var seen = ""
        let (tv, port) = stubTv(200) { seen = $0 }
        check(announce(port) == 200, "the stub TV's 200 comes back")
        let lines = seen.components(separatedBy: "\r\n")
        check(lines.first == "POST /v1/share HTTP/1.1", "POST /v1/share")
        check(lines.contains(where: { $0.lowercased() == "x-dobby-link: " + token }), "the link token rides in X-Dobby-Link")
        let body = seen.components(separatedBy: "\r\n\r\n").last ?? ""
        let json = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:]
        check(json["port"] as? Int == 4321 && json["key"] as? String == key && json["service"] as? String == "Mac" && json.count == 3,
              "the body is the share port, key and DNS-SD name, nothing else")
        tv.cancel()
        var other = ""
        let (forgot, port2) = stubTv(401) { other = $0 }
        check(announce(port2) == 401 && !other.isEmpty, "a TV that forgot this device answers 401")
        forgot.cancel()
        check(announce(port2, token: "nope") == nil && announce(port2, key: "short") == nil, "a malformed token or key sends nothing")
    }
}

import Foundation
import Network

// #977: the loopback range server's request handling (range math, unknown path 404, methods, non-loopback peers),
// a disc file read across its segments, the ffconcat script text, the payload's disc pick, and one end-to-end run:
// the fixture's FE image through DiscPlay.prepare onto a real listener, every served byte compared with the disc's.

@main
enum DiscServerCheck {
    static var failures = 0

    static func check(_ condition: Bool, _ what: String) {
        if !condition {
            FileHandle.standardError.write(Data("FAIL: \(what)\n".utf8))
            failures += 1
        }
    }

    struct Fixture: Decodable {
        struct Image: Decodable { let size: Int; let sectors: [String: String] }
        let images: [String: Image]
    }

    static func image(_ i: Fixture.Image) -> Data {
        var d = Data(count: i.size)
        for (n, b64) in i.sectors {
            let bytes = Data(base64Encoded: b64)!
            let at = Int(n)! * 2048
            d.replaceSubrange(at..<at + bytes.count, with: bytes)
        }
        return d
    }

    static func main() async {
        rangeMath()
        parsing()
        loopback()
        concat()
        payload()
        await fileReads()
        await responses()
        await endToEnd()
        concatStreams()
        await titlesBridge()
        if failures > 0 {
            FileHandle.standardError.write(Data("DiscServerCheck: \(failures) failure(s)\n".utf8))
            exit(1)
        }
        print("DiscServerCheck: all checks passed")
    }

    static func rangeMath() {
        typealias R = DiscHTTP.Range
        check(DiscHTTP.range(nil, size: 100) == .whole, "no Range header is the whole file")
        check(DiscHTTP.range("bytes=0-9", size: 100) == .part(first: 0, last: 9), "bytes=0-9")
        check(DiscHTTP.range("bytes=10-", size: 100) == .part(first: 10, last: 99), "an open range runs to the end")
        check(DiscHTTP.range("bytes=90-500", size: 100) == .part(first: 90, last: 99), "a last past the end is clamped")
        check(DiscHTTP.range("bytes=-30", size: 100) == .part(first: 70, last: 99), "a suffix range is the last n bytes")
        check(DiscHTTP.range("bytes=-300", size: 100) == .part(first: 0, last: 99), "a suffix over the size is the file")
        check(DiscHTTP.range("bytes=-0", size: 100) == .unsatisfiable, "an empty suffix is 416")
        check(DiscHTTP.range("bytes=100-", size: 100) == .unsatisfiable, "a first at the size is 416")
        check(DiscHTTP.range("bytes=99-99", size: 100) == .part(first: 99, last: 99), "the last byte alone")
        check(DiscHTTP.range("bytes=9-3", size: 100) == .whole, "last before first is ignored")
        check(DiscHTTP.range("bytes=0-1,5-6", size: 100) == .whole, "several ranges are ignored")
        check(DiscHTTP.range("items=0-9", size: 100) == .whole, "another unit is ignored")
        check(DiscHTTP.range("bytes=x-9", size: 100) == .whole, "a malformed range is ignored")
        check(DiscHTTP.range("Bytes=5-6", size: 100) == .part(first: 5, last: 6), "the unit is case-insensitive")
    }

    static func parsing() {
        let r = DiscHTTP.parse("GET /a/00001.m2ts HTTP/1.1\r\nHost: x\r\nRANGE: bytes=5-\r\nUser-Agent: y")
        check(r == DiscHTTP.Request(method: "GET", path: "/a/00001.m2ts", range: "bytes=5-"), "request line and Range parsed (\(String(describing: r)))")
        check(DiscHTTP.parse("GET /a HTTP/1.1")?.range == nil, "no Range header")
        check(DiscHTTP.parse("GET /a") == nil, "a request line without a version is malformed")
        check(DiscHTTP.parse("garbage") == nil, "garbage is malformed")
    }

    static func loopback() {
        check(DiscHTTP.isLoopback(.ipv4(.loopback)), "IPv4 loopback is answered")
        check(DiscHTTP.isLoopback(.ipv6(.loopback)), "IPv6 loopback is answered")
        check(DiscHTTP.isLoopback(.name("localhost", nil)), "localhost is answered")
        check(!DiscHTTP.isLoopback(.ipv4(.any)), "the any address is refused")
        check(!DiscHTTP.isLoopback(.ipv4(.broadcast)), "broadcast is refused")
        check(!DiscHTTP.isLoopback(.name("example.invalid", nil)), "a named host is refused")
        check(!DiscHTTP.isLoopback(.ipv6(.any)), "the IPv6 any address is refused")
        check(DiscHTTP.admits(.hostPort(host: .ipv4(.loopback), port: 50000)), "a loopback peer is admitted")
        check(!DiscHTTP.admits(.hostPort(host: .name("example.invalid", nil), port: 50000)), "a named peer is refused")
        check(!DiscHTTP.admits(.service(name: "x", type: "_http._tcp", domain: "local", interface: nil)), "a service endpoint is refused")
        check(!DiscHTTP.admits(.unix(path: "/x")), "a unix endpoint is refused")
    }

    static func concat() {
        let u = ["00001": URL(string: "http://127.0.0.1:9/p/00001.m2ts")!, "00002": URL(string: "http://127.0.0.1:9/q/00002.m2ts")!]
        let cuts = [BDMV.Plan.Cut(clip: "00001", inSeconds: 0, outSeconds: 600),
                    BDMV.Plan.Cut(clip: "00002", inSeconds: 1.5, outSeconds: 2.25),
                    BDMV.Plan.Cut(clip: "00001", inSeconds: 600, outSeconds: 600)]
        let want = """
        ffconcat version 1.0
        file 'http://127.0.0.1:9/p/00001.m2ts'
        inpoint 0.000000
        outpoint 600.000000
        duration 600.000000
        file 'http://127.0.0.1:9/q/00002.m2ts'
        inpoint 1.500000
        outpoint 2.250000
        duration 0.750000
        file 'http://127.0.0.1:9/p/00001.m2ts'
        inpoint 600.000000

        """
        let got = DiscConcat.script(cuts, urls: u)
        check(got == want, "concat script text:\n\(got ?? "nil")")
        check(DiscConcat.script([], urls: u) == nil, "no cuts, no script")
        check(DiscConcat.script([BDMV.Plan.Cut(clip: "00003", inSeconds: 0, outSeconds: 1)], urls: u) == nil,
              "a cut whose clip has no URL fails the script")
        let q = DiscConcat.script([BDMV.Plan.Cut(clip: "x", inSeconds: 0, outSeconds: 1)], urls: ["x": URL(string: "http://h/it's")!])
        check(q?.contains("file 'http://h/it'\\''s'") == true, "a quote in a URL is escaped (\(q ?? "nil"))")
    }

    static func payload() {
        typealias Q = DiscPlay.Request
        check(Q(isoUrl: "https://h/d.iso", isoFiles: nil, isoMode: nil, isoPlaylist: nil).isDisc, "an image link is a disc")
        check(Q(isoUrl: nil, isoFiles: [:], isoMode: nil, isoPlaylist: nil).isDisc, "a folder map is a disc")
        check(!Q(isoUrl: "file:///d.iso", isoFiles: nil, isoMode: nil, isoPlaylist: nil).isDisc, "a file link is not a disc")
        check(!Q(isoUrl: "ftp://h/d.iso", isoFiles: nil, isoMode: nil, isoPlaylist: nil).isDisc, "only http(s) image links are discs")
        check(!Q(isoUrl: nil, isoFiles: nil, isoMode: "largest", isoPlaylist: 1).isDisc, "no image and no folder is not a disc")
        check(Q(isoUrl: "https://h/d", isoFiles: nil, isoMode: nil, isoPlaylist: nil).mode == .main, "no pick is the main title")
        check(Q(isoUrl: "https://h/d", isoFiles: nil, isoMode: "title", isoPlaylist: 7).mode == .title(7), "Title N")
        check(Q(isoUrl: "https://h/d", isoFiles: nil, isoMode: "largest", isoPlaylist: 7).mode == .largest, "Largest")
    }

    // A file in three runs on a volume, out of order, and one embedded.
    static let volume = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) })
    static let split = DiscFile(size: 300, segments: [DiscSegment(volume: 0, offset: 2000, length: 100),
                                                      DiscSegment(volume: 0, offset: 100, length: 50),
                                                      DiscSegment(volume: 0, offset: 3000, length: 150)], embedded: nil)
    static var splitBytes: Data { Data(volume[2000..<2100]) + Data(volume[100..<150]) + Data(volume[3000..<3150]) }

    static func fileReads() async {
        let src = MemorySource(volumes: [volume])
        let all = try? await split.read(src, offset: 0, length: 300)
        check(all == splitBytes, "a whole read joins the runs in order")
        for (o, n) in [(0, 1), (99, 2), (100, 50), (120, 100), (149, 1), (150, 150), (299, 1), (250, 999), (0, 300)] {
            let got = try? await split.read(src, offset: Int64(o), length: n)
            let want = splitBytes[o..<min(300, o + n)]
            check(got == Data(want), "read \(o)+\(n) across runs")
        }
        check((try? await split.read(src, offset: 300, length: 5)) == Data(), "a read at the end is empty")
        let emb = DiscFile(size: 4, segments: [], embedded: [1, 2, 3, 4])
        check((try? await emb.read(src, offset: 1, length: 2)) == Data([2, 3]), "an embedded file reads its bytes")
        let short = DiscFile(size: 300, segments: [DiscSegment(volume: 0, offset: 4000, length: 300)], embedded: nil)
        var threw = false
        do { _ = try await short.read(src, offset: 0, length: 300) } catch { threw = true }
        check(threw, "a short read from the volume is an error, not a short body")
    }

    static func responses() async {
        let s = DiscRangeServer()
        let urls = try! await s.serve(["00001": split], source: MemorySource(volumes: [volume]))
        let path = urls["00001"]!.path
        check(urls["00001"]!.host == "127.0.0.1", "clip URLs are on loopback")
        check(path.hasSuffix("/00001.m2ts") && path.split(separator: "/").first!.count == 36, "clip path is a random id and the clip name (\(path))")
        let urls2 = try! await s.serve(["00001": split], source: MemorySource(volumes: [volume]))
        check(urls2["00001"]!.path != path, "each serve picks a new id")
        check(s.respond(DiscHTTP.Request(method: "GET", path: path, range: nil)).status == 404, "an earlier play's path is gone (404)")
        let p = urls2["00001"]!.path
        func h(_ r: DiscRangeServer.Response, _ k: String) -> String? { r.headers.first { $0.0 == k }?.1 }
        let whole = s.respond(DiscHTTP.Request(method: "GET", path: p, range: nil))
        check(whole.status == 200 && h(whole, "Content-Length") == "300" && whole.body?.offset == 0 && whole.body?.length == 300, "GET whole: 200, 300 bytes")
        check(h(whole, "Accept-Ranges") == "bytes", "ranges advertised")
        let part = s.respond(DiscHTTP.Request(method: "GET", path: p, range: "bytes=120-"))
        check(part.status == 206 && h(part, "Content-Range") == "bytes 120-299/300" && h(part, "Content-Length") == "180"
              && part.body?.offset == 120 && part.body?.length == 180, "GET range: 206 with its span")
        let head = s.respond(DiscHTTP.Request(method: "HEAD", path: p, range: "bytes=0-9"))
        check(head.status == 206 && head.body == nil && h(head, "Content-Length") == "10", "HEAD: the head, no body")
        let bad = s.respond(DiscHTTP.Request(method: "GET", path: p, range: "bytes=300-"))
        check(bad.status == 416 && h(bad, "Content-Range") == "bytes */300" && bad.body == nil, "a range past the end is 416")
        check(s.respond(DiscHTTP.Request(method: "GET", path: "/nope/00001.m2ts", range: nil)).status == 404, "an unknown id is 404")
        check(s.respond(DiscHTTP.Request(method: "GET", path: p + "x", range: nil)).status == 404, "a path one byte off is 404")
        check(s.respond(DiscHTTP.Request(method: "POST", path: p, range: nil)).status == 405, "POST is 405")
        check(s.respond(nil).status == 400, "a malformed request is 400")
        let text = DiscRangeServer.headText(bad)
        check(text.hasPrefix("HTTP/1.1 416 ") && text.contains("Content-Length: 0\r\n") && text.hasSuffix("Connection: close\r\n\r\n"), "head text of a body-less answer")
        s.clear()
        check(s.respond(DiscHTTP.Request(method: "GET", path: p, range: nil)).status == 404, "after clear every path is 404")
    }

    static func fetch(_ u: URL, range: String?) async -> (Int, Data)? {
        var req = URLRequest(url: u)
        if let range { req.setValue(range, forHTTPHeaderField: "Range") }
        guard let (d, r) = try? await URLSession.shared.data(for: req) else { return nil }
        return ((r as? HTTPURLResponse)?.statusCode ?? 0, d)
    }

    static func endToEnd() async {
        let fx = try! JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/bd-fixture.json")))
        let src = MemorySource(volumes: [image(fx.images["fe"]!)])
        let folder = FileManager.default.temporaryDirectory
        let server = DiscRangeServer()
        let req = DiscPlay.Request(isoUrl: "https://disc.invalid/d.iso", isoFiles: nil, isoMode: nil, isoPlaylist: nil)
        guard let url = try? await DiscPlay.prepare(req, server: server, folder: folder, makeSource: { _ in src }) else {
            check(false, "end to end: the FE image prepares"); return
        }
        check(url.isFileURL && url.pathExtension == "ffconcat", "the main title plays an ffconcat script")
        let script = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(at: url)
        check(script.hasPrefix("ffconcat version 1.0\n"), "script header")
        let links = script.split(separator: "\n").filter { $0.hasPrefix("file '") }.map { URL(string: String($0.dropFirst(6).dropLast()))! }
        check(!links.isEmpty, "the script names clip URLs")
        let disc = try! await UDFImage.open(src)
        // P3: the main title's STN streams and chapters are in the script (DiscPlay.prepare passes the plan's).
        let plan = try! await BDMV.plan(disc, mode: .main)
        let declared = script.split(separator: "\n").filter { !$0.hasPrefix("file ") && !$0.hasPrefix("inpoint") && !$0.hasPrefix("outpoint") && !$0.hasPrefix("duration") }
        check(!plan.streams.video.isEmpty && script.contains("exact_stream_id \(plan.streams.video[0])\n")
              && declared.filter { $0.hasPrefix("chapter ") }.count == plan.chapters.count
              && declared.filter { $0 == "stream" }.count == plan.streams.video.count + plan.streams.audio.count + plan.streams.subs.count,
              "the prepared script declares the plan's streams and chapters: \(declared)")
        for link in Set(links) {
            let clip = link.lastPathComponent.uppercased()
            let f = try! await disc.file("BDMV/STREAM/\(clip)")!
            let want = Data(try! await disc.read(f, max: 1 << 26))
            let whole = await fetch(link, range: nil)
            check(whole?.0 == 200 && whole?.1 == want, "served \(clip) whole matches the disc (\(whole?.0 ?? -1), \(whole?.1.count ?? -1) of \(want.count))")
            let mid = Int(f.size / 3)
            let part = await fetch(link, range: "bytes=\(mid)-\(mid + 4999)")
            check(part?.0 == 206 && part?.1 == want[mid..<min(want.count, mid + 5000)], "served \(clip) range matches the disc")
            let past = await fetch(link, range: "bytes=\(f.size)-")
            check(past?.0 == 416, "served \(clip) past its end is 416")
            var bogus = URLComponents(url: link, resolvingAgainstBaseURL: false)!
            bogus.path = "/" + UUID().uuidString.lowercased() + "/" + link.lastPathComponent
            check(await fetch(bogus.url!, range: nil)?.0 == 404, "an unknown id on the live server is 404")
        }
        let largest = DiscPlay.Request(isoUrl: "https://disc.invalid/d.iso", isoFiles: nil, isoMode: "largest", isoPlaylist: nil)
        let lu = try? await DiscPlay.prepare(largest, server: server, folder: folder, makeSource: { _ in src })
        check(lu?.scheme == "http" && lu?.host == "127.0.0.1" && lu?.pathExtension == "m2ts", "Largest plays its clip's loopback URL")
        for l in Set(links) { check(await fetch(l, range: nil)?.0 == 404, "the main title's clips are gone once Largest is served") }
        var threw = false
        do { _ = try await DiscPlay.prepare(req, server: server, folder: folder, makeSource: { _ in MemorySource(volumes: [Data(count: 1 << 20)]) }) } catch { threw = true }
        check(threw, "a blank image cannot be prepared (the play ends ISO_UNSUPPORTED)")
        let none = DiscPlay.Request(isoUrl: nil, isoFiles: ["x/y.m2ts": FolderDisc.Entry(url: "https://h/y", size: 1)], isoMode: nil, isoPlaylist: nil)
        threw = false
        do { _ = try await DiscPlay.prepare(none, server: server, folder: folder, makeSource: { _ in src }) } catch { threw = (error as? DiscError)?.reason == "folder-no-index" }
        check(threw, "a folder without BDMV/index.bdmv is folder-no-index")
        check(DiscPlay.errorCode == "ISO_UNSUPPORTED", "the end report's code is the one the page handles")
    }

    // MARK: P3

    static func concatStreams() {
        let u = ["00001": URL(string: "http://127.0.0.1:9/p/00001.m2ts")!]
        let cut = [BDMV.Plan.Cut(clip: "00001", inSeconds: 1, outSeconds: 3)]
        var st = BDMV.Streams()
        st.video = [0x1011]
        st.audio = [.init(pid: 0x1101, coding: 0x81, lang: "deu"), .init(pid: 0x1100, coding: 0x83, lang: "eng")]
        st.subs = [.init(pid: 0x1200, coding: 0x90, lang: "und"), .init(pid: 0x1201, coding: 0x90, lang: "fra")]
        let want = """
        ffconcat version 1.0
        stream
        exact_stream_id 4113
        stream
        exact_stream_id 4353
        stream_meta language deu
        stream
        exact_stream_id 4352
        stream_meta language eng
        stream
        exact_stream_id 4608
        stream
        exact_stream_id 4609
        stream_meta language fra
        chapter 0 0.000000 1.500000
        chapter 1 1.500000 2.000000
        file 'http://127.0.0.1:9/p/00001.m2ts'
        inpoint 1.000000
        outpoint 3.000000
        duration 2.000000

        """
        let got = DiscConcat.script(cut, urls: u, streams: st, chapters: [0, 1500, 2000], durationMs: 2000)
        check(got == want, "concat with streams (STN order, und without a language) and chapters (one of no length left out):\n\(got ?? "nil")")
        var noVideo = st
        noVideo.video = []
        let nv = DiscConcat.script(cut, urls: u, streams: noVideo) ?? ""
        check(!nv.contains("stream") && nv.contains("file '"), "no STN video: no stream list, every stream of the clip plays")
    }

    static func titlesBridge() async {
        for ok in ["window._discTitlesCallbacks.d1", "window._discTitlesCallbacks.d123456789"] {
            check(DiscTitlesBridge.callbackOK(ok), "callback \(ok) is the page's form")
        }
        for bad: Any? in [nil, 7, "", "window._discTitlesCallbacks.d", "window._discTitlesCallbacks.d1234567890",
                          "window._discTitlesCallbacks.d1;alert(1)", "alert(1)//window._discTitlesCallbacks.d1",
                          "window._discTitlesCallbacks.x1", "window.other.d1", "window._discTitlesCallbacks.d1\n"] {
            check(!DiscTitlesBridge.callbackOK(bad), "callback \(String(describing: bad)) is refused")
        }
        let a = BDMV.TitlesAnswer(titles: [.init(playlist: 800, durationMs: 5000, chapters: 2, clips: 1, main: true)],
                                  hdmvMenu: false, bdj: false, error: nil)
        let js = DiscTitlesBridge.script(callback: "window._discTitlesCallbacks.d4", answer: a) ?? ""
        check(js.hasPrefix("typeof window._discTitlesCallbacks.d4 === 'function' && window._discTitlesCallbacks.d4(\"")
              && js.hasSuffix("\");"), "the answer goes to the callback as one string argument: \(js)")
        let arg = String(js.dropFirst(js.distance(from: js.startIndex, to: js.firstIndex(of: "(")!) + 1).dropLast(2))
        let inner = (try? JSONSerialization.jsonObject(with: Data("[\(arg)]".utf8))) as? [String]
        let obj = inner?.first.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
        check(obj?["hdmvMenu"] as? Bool == false && obj?["bdj"] as? Bool == false && obj?["error"] == nil
              && (obj?["titles"] as? [[String: Any]])?.first?["playlist"] as? Int == 800, "the string is the Android-shape answer")
        check(DiscTitlesBridge.script(callback: "alert(1)", answer: a) == nil, "no script for a name not of the page's form")

        let fx = try! JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/bd-fixture.json")))
        let src = MemorySource(volumes: [image(fx.images["fe"]!)])
        let got = await DiscTitlesBridge.answer(DiscTitlesBridge.imageRequest("https://disc.invalid/d.iso")) { _ in src }
        let want = await BDMV.titles(try! await UDFImage.open(src))
        check(got == want && !got.titles.isEmpty && got.error == nil, "discTitles answers the image's titles")
        let notWeb = await DiscTitlesBridge.answer(DiscTitlesBridge.imageRequest("file:///d.iso")) { _ in src }
        check(notWeb.titles.isEmpty && notWeb.error == "not-a-disc", "a link that is not http(s) answers the error form")
        let blank = await DiscTitlesBridge.answer(DiscTitlesBridge.imageRequest("https://disc.invalid/d.iso")) { _ in MemorySource(volumes: [Data(count: 1 << 20)]) }
        check(blank.titles.isEmpty && blank.error != nil, "an unreadable image answers the error form")
        let folder = DiscTitlesBridge.folderRequest(#"{"BDMV/index.bdmv":{"url":"https://h/i","size":12},"BDMV/x":{"url":5},"BDMV/y":3}"#)
        check(folder.isoFiles?["BDMV/index.bdmv"]?.url == "https://h/i" && folder.isoFiles?["BDMV/index.bdmv"]?.size == 12
              && folder.isoFiles?["BDMV/x"]?.url == nil && folder.isoFiles?["BDMV/y"] == nil, "the folder map is read entry by entry")
        let junk = await DiscTitlesBridge.answer(DiscTitlesBridge.folderRequest("{not json")) { _ in src }
        check(junk.error == "folder-no-index", "unreadable folder JSON is an empty map: folder-no-index")
    }
}

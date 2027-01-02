import Foundation

// #1250: finding a live stream, what is refused, when a play is looked for again, and what the page is told. Invented names.
struct Fail: Error {}
func expect(_ ok: Bool, _ what: String) { if !ok { print("FAIL: \(what) (#1250)"); exit(1) } }
func url(_ s: String) -> URL { URL(string: s)! }

let seg = (0..<20).map { "#EXTINF:6.0,\nseg\($0).ts" }.joined(separator: "\n")
let live = "#EXTM3U\n#EXT-X-TARGETDURATION:6\n" + seg
let mainList = """
#EXTM3U
#EXT-X-VERSION:4
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",URI="sound/a.m3u8"
#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=1,URI="i.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=1024x576,AUDIO="a"
low.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=3400000,NAME="RESOLUTION=1x9999",RESOLUTION=1920x1080,AUDIO="a"
/top/high.m3u8?k=1
#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720,AUDIO="a"
mid.m3u8
"""
let key = "#EXT-X-KEY:METHOD=AES-128,URI=\"k\"\n"

actor Web {
    var answers: [String: (Int, String)]
    var asked: [String] = []
    init(_ a: [String: (Int, String)]) { answers = a }
    func set(_ u: String, _ a: (Int, String)) { answers[u] = a }
    func get(_ u: URL, _ r: String) throws -> LiveStream.Answer {
        asked.append(u.absoluteString + (r.isEmpty ? "" : " from " + r))
        guard let a = answers[u.absoluteString] else { throw LiveFailure.offline }
        return LiveStream.Answer(status: a.0, url: u, text: a.1)
    }
    func clear() { asked = [] }
}
@MainActor final class FakePage: LiveFind.Page { var closed = false; func close() { closed = true } }

@main struct Check {
    static func result(_ u: String, _ answers: [String: (Int, String)]) async -> String {
        let web = Web(answers)
        do {
            guard let s = try await LiveStream.check(url(u), referrer: "https://page.example.test/", get: { try await web.get($0, $1) }) else { return "nil" }
            return "live \(s.heights)"
        } catch { return (error as? LiveFailure)?.rawValue ?? "?" }
    }

    @MainActor static func search(_ web: Web, printed: Bool = false, remembered: Bool = true, opens: Bool = true, act: @escaping (LiveFind) -> Void) async -> String {
        let page = opens ? FakePage() : nil; return await withCheckedContinuation { c in
            var find: LiveFind?
            let channel = TvLane.Channel(id: "lamp", title: "Lamp TV", page: url("https://lamp.example.test/live"), printed: printed)
            find = LiveFind(channel, get: { try await web.get($0, $1) }, times: .init(deadline: 0.6, single: 0.2), open: { f in
                if page != nil { DispatchQueue.main.async { act(f) } }
                return page
            }, done: { r in
                switch r {
                case .success(let s): c.resume(returning: s.url.absoluteString + " closed=\(page?.closed ?? false)")
                case .failure(let w): c.resume(returning: w.rawValue + " closed=\(page?.closed ?? false)")
                }
                find = nil
            })
            find!.start(remembered: remembered)
        }
    }

    @MainActor static func main() async {
        let m = "https://cdn.example.test/live/main.m3u8", high = "https://cdn.example.test/top/high.m3u8?k=1", low = "https://cdn.example.test/live/low.m3u8"
        // What may be played
        let good: [String: (Int, String)] = [m: (200, mainList), high: (200, live)]
        let web = Web(good)
        let s = try! await LiveStream.check(url(m), referrer: "https://page.example.test/", get: { try await web.get($0, $1) })!
        expect(s.heights == [1080, 720, 576] && s.versions[0].url.absoluteString == high, "the best version is first, by its own RESOLUTION")
        let asked = await web.asked
        expect(asked == [m, high].map { $0 + " from https://page.example.test/" }, "the main list and the best version's are read, with the page as the Referer")
        expect(s.window == 120 && s.behind == 90, "90 s behind live where the list is long enough")
        var short = s; short.window = 60
        expect(short.behind == 40, "never in the list's oldest 20 s"); short.window = 30
        expect(short.behind == nil, "a short list is left to the player")
        let all = s.list(top: nil)!.split(separator: "\n").map(String.init)
        expect(all.filter { $0.hasPrefix("https:") } == [high, "https://cdn.example.test/live/mid.m3u8", low], "best first, whole addresses")
        expect(all.contains { $0.contains("GROUP-ID=\"a\",URI=\"https://cdn.example.test/live/sound/a.m3u8\"") }, "the sound's address is whole")
        expect(!all.contains { $0.contains("I-FRAME") }, "no picture lists for seeking")
        expect(s.list(top: 720, alone: true)!.split(separator: "\n").filter { $0.hasSuffix(".m3u8") } == ["https://cdn.example.test/live/mid.m3u8"], "one version alone, the best allowed")
        expect(s.list(top: 720)!.contains("mid.m3u8") && !s.list(top: 720)!.contains("high.m3u8"), "a picked quality is the highest one")

        // What is refused
        let cases: [(String, [String: (Int, String)], String)] = [
            ("a recording", [m: (200, live + "\n#EXT-X-ENDLIST")], "nil"),
            ("a list of one version", [m: (200, live)], "live []"),
            ("a key in the version", [m: (200, mainList), high: (200, live.replacingOccurrences(of: "#EXTINF:6.0,\nseg3", with: key + "#EXTINF:6.0,\nseg3"))], "refused"),
            ("a key for the session", [m: (200, mainList + "\n#EXT-X-SESSION-KEY:METHOD=SAMPLE-AES,URI=\"x\"")], "refused"),
            ("no key, said so", [m: (200, "#EXTM3U\n#EXT-X-KEY:METHOD=NONE\n" + seg)], "live []"),
            ("NONE only inside the quotes", [m: (200, "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"a,METHOD=NONE\"\n" + seg)], "refused"),
            ("403", [m: (403, "")], "refused"), ("451", [m: (451, "")], "refused"), ("404", [m: (404, "")], "no-stream"), ("503", [m: (503, "")], "no-stream"),
            ("403 of the version", [m: (200, mainList), high: (403, "")], "refused"),
            ("no answer", [:], "offline"), ("no list", [m: (200, "<html>")], "no-stream"),
        ]
        for (what, answers, want) in cases { let got = await result(m, answers); expect(got == want, "\(what): \(got), not \(want)") }
        for no in ["http://cdn.example.test/a.m3u8", "https://192.168.1.4/a.m3u8", "https://0x7f.1/a.m3u8", "https://[::1]/a.m3u8", "https://nas/a.m3u8", "https://nas.local/a.m3u8", "https://cdn.example.test/a.mp4?x=.m3u8"] {
            expect(!LiveStream.isList(url(no)), "\(no) must not be asked for")
        }
        expect(LiveStream.isList(url("https://cdn.example.test/A.M3U8/x?y")), "a list by its path")

        // Named in the page's own text
        let page = "https://lamp.example.test/live", frame = "https://play.example.test/f?a=1&b=2"
        let inFrame = Web([page: (200, "<!-- \"https://old.example.test/x.m3u8\" --><iframe class=x src=\"//play.example.test/f?a=1&amp;b=2\"></iframe>"),
                           frame: (200, "src: 'https:\\/\\/cdn.example.test\\/live\\/main.m3u8'"), m: (200, mainList), high: (200, live)])
        let printed = try? await LiveStream.printed(url(page), get: { try await inFrame.get($0, $1) })
        expect(printed?.url.absoluteString == m && printed?.referrer == frame, "a stream named in the page's first frame")

        // The search
        func run(_ web: Web, printed: Bool = false, remembered: Bool = false, _ act: @escaping (LiveFind) -> Void = { _ in }) async -> String {
            await search(web, printed: printed, remembered: remembered, act: act)
        }
        let w = Web([m: (200, mainList), high: (200, live), low: (200, live), "https://ad.example.test/ad.m3u8": (200, live + "\n#EXT-X-ENDLIST"), "https://cdn.example.test/no.m3u8": (403, "")])
        var got = await run(w) { f in
            f.asked(url("https://ad.example.test/ad.m3u8"), referrer: ""); f.asked(url(low), referrer: ""); f.asked(url(m), referrer: ""); f.asked(url(m), referrer: "")
        }
        expect(got == m + " closed=true", "an advert is passed over, a main list wins over one version's, the page is closed: \(got)")
        let times = await w.asked.filter { $0 == m }.count
        expect(times == 1, "an address is asked once")
        got = await run(w) { $0.asked(url(low), referrer: "") }
        expect(got == low + " closed=true", "one version's list when nothing better comes: \(got)")
        got = await run(w) { $0.asked(url("https://cdn.example.test/no.m3u8"), referrer: "") }
        expect(got == "refused closed=true", "a refusal ends it: \(got)")
        got = await run(w) { _ in }
        expect(got == "no-stream closed=true", "a page that asks for none ends at the deadline: \(got)")
        for (status, want) in [(0, "offline"), (403, "refused"), (500, "no-stream")] {
            got = await run(w) { $0.pageFailed(status) }
            expect(got == want + " closed=true", "the page's \(status): \(got)")
        }
        // Remembered: no page at all; refused since: the page, once
        _ = await run(w) { $0.asked(url(m), referrer: "") }
        got = await search(w, opens: false) { _ in }
        expect(got == m + " closed=false", "the address used last, without the page: \(got)")
        await w.set(m, (403, ""))
        got = await search(w) { $0.asked(url(low), referrer: "") }
        expect(got == low + " closed=true", "an address refused since: the page is opened: \(got)")
        got = await search(Web([page: (403, "")]), printed: true, remembered: false, opens: false) { _ in }
        expect(got == "refused closed=false", "a page that refuses its text is not opened after it: \(got)")
        got = await search(inFrame, printed: true, remembered: false, opens: false) { _ in }
        expect(got == m + " closed=false", "a stream in the text opens no page: \(got)")
        // Stopped midway: silence
        var said = false
        let late = LiveFind(TvLane.Channel(id: "oak", title: "", page: url(page), printed: false), get: { try await w.get($0, $1) }, times: .init(deadline: 0.1, single: 0.1),
                            open: { _ in FakePage() }, done: { _ in said = true })
        late.start(); late.asked(url(low), referrer: ""); late.stop(); late.pageFailed(0)
        try? await Task.sleep(nanoseconds: 300_000_000)
        expect(!said, "a search that was left says nothing")

        // Looked for again
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func after(_ s: Double) -> Date { t0.addingTimeInterval(s) }
        var r = LiveRetry()
        expect(r.failed(.none, at: t0) == .again(remembered: true, after: 0), "first: the same address")
        expect(r.failed(.none, at: after(10)) == .again(remembered: false, after: 0), "second: the page")
        expect(r.failed(.none, at: after(20)) == .end(.none), "third: the end")
        r = LiveRetry(); _ = r.failed(.none, at: t0); _ = r.failed(.none, at: after(5))
        expect(r.failed(.none, at: after(300)) == .again(remembered: true, after: 0), "old trouble is forgotten")
        expect(r.failed(.refused, at: after(301)) == .end(.refused), "a refusal is never tried again")
        r = LiveRetry()
        expect(r.failed(.offline, at: t0) == .again(remembered: true, after: 5) && r.failed(.offline, at: after(60)) == .again(remembered: true, after: 5), "a network that is gone is waited for")
        expect(r.failed(.offline, at: after(95)) == .end(.offline), "and not for ever")

        // What is on
        let shows = [TvLane.Show(title: "Mill", from: t0), TvLane.Show(title: "Lamp", from: after(600), to: after(900)), TvLane.Show(title: "Boats", from: after(1200))]
        func names(_ d: Date) -> [String?] { let o = LiveProgramme.on(shows, at: d); return [o.now?.title, o.next?.title] }
        expect(names(after(599)) == ["Mill", "Lamp"] && names(after(600)) == ["Lamp", "Boats"] && names(after(1000)) == [nil, "Boats"]
               && names(after(-1)) == [nil, "Mill"] && names(after(1300)) == ["Boats", nil], "what is on at a minute")
        let json = LiveProgramme.json("lamp", shows, at: after(1))!
        let o = (try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: [String: Any]])["lamp"]!
        expect(o["now"] as? String == "Mill" && o["next"] as? String == "Lamp" && (o["coming"] as? [[Any]])?.count == 2
               && ((o["coming"] as? [[Any]])?[0][0] as? NSNumber)?.doubleValue == after(600).timeIntervalSince1970 * 1000, "the page's form of it: \(json)")
        expect(LiveProgramme.json("lamp", shows, at: after(1000)) == nil && LiveProgramme.json("lamp", [], at: t0) == nil, "nothing on: nothing said")
        expect(LiveProgramme.script("f", "a\"'</script>\u{2028}\\") == "window.f && window.f.apply(window, [\"a\\\"'<\\/script>\\u2028\\\\\"]);", "a title cannot leave its string: \(LiveProgramme.script("f", "a\"'</script>\u{2028}\\"))")
        print("PASS: a live stream is found, refused, looked for again and told to the page as it should be (#1250)")
        exit(0)
    }
}

import Foundation

// #1078: the record of slow starts and buffering (PlayRecord), its files, its report and the rules of sending it (PlayLog),
// and the page's numbers (PlayNativePayload.Timing). Every time, address and token here is invented.
// Built and run by Tests/run-checks.sh.

private func check(_ ok: Bool, _ what: String, line: UInt = #line) {
    guard ok else {
        FileHandle.standardError.write(Data("FAIL (line \(line)): \(what) (#1078)\n".utf8))
        exit(1)
    }
}

private func object(_ json: String) -> [String: Any] {
    guard let o = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { check(false, "not JSON: \(json)"); return [:] }
    return o
}

/// A play on a clock of the test's own. `run` samples it ten times a second, as KSPlayer's timer does.
private final class Play {
    static let wall: Int64 = 1_700_000_000_000
    var ms: Int64 = 0
    var pos: Int64 = 0
    var link: PlayRecord.Link? = .wifi
    var bytes: UInt32 = 0
    var record: PlayRecord!

    init(_ link: PlayRecord.Link? = .wifi) {
        self.link = link
        record = PlayRecord(env: .init(now: { [self] in ms }, wall: { [self] in Self.wall + ms }, received: { [self] in bytes },
                                       link: { [self] in self.link }), kind: .direct, app: 7, platform: "ios", device: "iPhone16,1 \"x\"/y")
    }

    func run(_ length: Int64, ready: Bool = true, wants: Bool = true, seeking: Bool = false, picture: Bool = true) {
        for _ in 0..<(length / 100) {
            ms += 100
            if ready, wants, !seeking { pos += 100 }
            record.sample(ready: ready, wants: wants, seeking: seeking, picture: picture && ready, posMs: pos)
        }
    }

    /// A film that started after `start` and plays.
    static func going(_ start: Int64 = 2_000) -> Play {
        let p = Play()
        p.run(start, ready: false)
        p.run(1_000)
        return p
    }

    func seek(to: Int64, wait: Int64) {
        pos = to
        run(wait, ready: false, seeking: true)
        pos -= 3_000   // it lands on a keyframe before its target
        run(2_000)
    }

    var json: [String: Any] { object(record.json(.closed)) }
    var waits: [[String: Any]] { json["waits"] as? [[String: Any]] ?? [] }
    func int(_ key: String) -> Int { json[key] as? Int ?? -99 }
}

@main
enum PlayRecordCheck {
    static func main() {
        limits()
        viewerWaits()
        start()
        fields()
        clock()
        files()
        sender()
        report()
        print("PASS: the record of slow starts: each limit, the viewer's own seeks and pauses, the page's times, the last 20 plays on disk, sending and its limits, no address or token (#1078)")
    }

    static func limits() {
        func paged(_ resolve: Int64) -> [String] {
            let p = Play()
            check(p.record.page(pressedAt: Play.wall - resolve, searchMs: 0, resolveMs: resolve, tries: 3, sizeMb: 0, lostNetwork: false), "the page's times")
            p.run(1_000)
            return p.record.bad
        }
        check(paged(20_000) == [] && paged(20_001) == ["resolve"], "resolve over 20 s")
        // The first sample after the start shows the picture.
        check(Play.going(29_900).record.bad == [] && Play.going(30_000).record.bad == ["picture"], "picture over 30 s")
        let never = Play()
        never.run(31_000, ready: false)
        check(never.record.bad == ["picture"] && never.int("pictureMs") == -1, "a picture that never came")

        func waited(_ each: Int64, _ times: Int) -> Play {
            let p = Play.going()
            for _ in 0..<times { p.run(each, ready: false); p.run(5_000) }
            return p
        }
        // A wait lasts from its first sample to the first of the play again: `each` itself.
        check(waited(15_000, 1).record.bad == [] && waited(15_100, 1).record.bad == ["wait"], "one wait over 15 s")
        check(waited(10_000, 6).record.bad == [] && waited(10_100, 6).record.bad == ["total"], "waits over 60 s in all")
        let p = waited(4_000, 2)
        check(p.int("waitCount") == 2 && p.int("waitMs") == 8_000 && p.int("longestWaitMs") == 4_000, "the sums")
        check(p.waits.allSatisfy { $0["why"] as? String == "bytes" }, "waits for bytes")
        let open = Play.going()
        open.run(16_000, ready: false)
        check(open.record.bad == ["wait"] && open.waits.count == 1, "a wait still going on counts")
        check(waited(300, 40).waits.count == PlayRecord.maxWaits && waited(300, 40).int("waitCount") == 40, "the longest are kept, all are counted")
        check(waited(100, 3).int("waitCount") == 0, "a wait nobody sees")
        let off = Play.going()
        off.run(2_000, ready: false)
        off.link = nil
        _ = off.record.tick()
        off.run(30_000, ready: false)
        check(off.record.bad == [] && off.waits.first?["why"] as? String == "network", "no network is not held against the play")
    }

    static func viewerWaits() {
        let short = Play.going()
        for i in 1...20 { short.seek(to: Int64(i) * 100_000, wait: 4_000) }
        check(short.record.bad == [] && short.int("waitCount") == 20, "a person who seeks a lot: \(short.record.bad) \(short.int("waitCount"))")
        check(short.waits.allSatisfy { $0["why"] as? String == "seek" }, "each is the seek's")
        let long = Play.going()
        long.seek(to: 900_000, wait: 16_000)
        check(long.record.bad == ["wait"], "a seek that takes too long counts")
        // Two seeks in a row, the second before the first is there: two waits, neither long.
        let twice = Play.going()
        twice.pos = 500_000
        twice.run(4_000, ready: false, seeking: true)
        twice.seek(to: 900_000, wait: 4_000)
        check(twice.waits.compactMap { $0["ms"] as? Int }.allSatisfy { $0 < 5_000 } && twice.int("waitCount") == 2, "each seek has its own wait")
        // The seek is there, on a keyframe before its target, and the bytes are not: still the one wait.
        let landed = Play.going()
        landed.pos = 900_000
        landed.run(9_000, ready: false, seeking: true)
        landed.pos -= 3_000
        landed.run(9_000, ready: false)
        landed.run(1_000)
        check(landed.int("waitCount") == 1 && landed.record.bad == ["wait"], "a seek that lands goes on waiting: \(landed.waits)")
        // The player told of the wait first.
        let late = Play.going()
        late.run(100, ready: false)
        late.seek(to: 700_000, wait: 4_000)
        check(late.waits.count == 1 && late.waits[0]["why"] as? String == "seek", "a seek told after its wait")
        // Bytes that run out later are not the seek's.
        let after = Play.going()
        after.seek(to: 700_000, wait: 1_000)
        after.run(5_000)
        after.run(3_000, ready: false)
        check(after.waits.last?["why"] as? String == "bytes", "a wait long after a seek")
        let quality = Play.going()
        quality.record.reopened()
        quality.run(4_000, ready: false)
        check(quality.waits.first?["why"] as? String == "seek", "another quality is the viewer's choice")

        let paused = Play.going()
        paused.run(2_000, ready: false)
        paused.run(60_000, ready: false, wants: false)
        paused.run(2_000, ready: false)
        paused.run(1_000)
        check(paused.record.bad == [] && abs(paused.int("waitMs") - 4_000) <= 200, "a pause within a wait: \(paused.int("waitMs"))")
        let rested = Play.going()
        rested.run(600_000, wants: false)
        check(rested.record.bad == [] && rested.int("waitCount") == 0, "a pause alone")
        let early = Play()
        early.run(5_000, ready: false)
        early.run(60_000, ready: false, wants: false)
        early.run(5_000, ready: false)
        early.run(1_000)
        check(early.record.bad == [] && abs(early.int("pictureMs") - 10_000) <= 200, "a pause before the first picture")
    }

    static func start() {
        // The film resumes far in: the way there is no seek of the viewer's.
        let resumed = Play()
        resumed.run(2_000, ready: false)
        resumed.pos = 3_000_000
        resumed.run(200)
        resumed.run(4_000, ready: false)
        check(resumed.waits.first?["why"] as? String == "bytes", "a resumed film's first wait")

        func page(pressed: Int64, search: Int64 = 1_000, resolve: Int64 = 2_000, back: Int64 = 0) -> Bool {
            Play().record.page(pressedAt: pressed, searchMs: search, resolveMs: resolve, tries: 0, sizeMb: 0, lostNetwork: false, backSince: back)
        }
        check(page(pressed: Play.wall - 3_100), "a play just pressed")
        check(!page(pressed: Play.wall - 3_100 - PlayRecord.handoverMs), "one opened again much later")
        check(!page(pressed: Play.wall - 2_900) && !page(pressed: Play.wall + 5) && !page(pressed: 0), "times that do not fit")
        check(!page(pressed: Play.wall - 3_100, search: -1) && !page(pressed: 1, search: .max, resolve: .max), "numbers that are none")
        check(!page(pressed: Play.wall - 3_100, back: Play.wall - 1_000), "the app was away in between: the page's clock ran on")
        let p = Play()
        check(p.record.page(pressedAt: Play.wall - 25_000, searchMs: 1_000, resolveMs: 24_000, tries: 4, sizeMb: 0, lostNetwork: true), "lost")
        p.run(10_000, ready: false)
        p.run(1_000)
        check(p.record.bad == [] && p.json["startWithoutNetwork"] as? Bool == true, "a start without network")
        check(p.int("openedMs") == 25_000 && abs(p.int("pictureMs") - 35_100) <= 100, "all from the press")
    }

    static func fields() {
        let p = Play()
        _ = p.record.page(pressedAt: Play.wall - 3_000, searchMs: 1_000, resolveMs: 2_000, tries: 4, sizeMb: 6_000, lostNetwork: false)
        p.record.duration(7_200_000)
        p.run(1_000, ready: false)
        p.run(1_000)
        p.bytes = .max - 499   // the count goes over its end within the wait
        p.run(100, ready: false)
        p.bytes = 250_000 - 500
        p.run(900, ready: false)
        p.run(500)
        p.record.retry()
        let line = p.record.json(.error, error: PlayRecord.errorCode("NSURLErrorDomain", -1001))
        let o = object(line)
        let want: Set = ["v", "pressedAt", "platform", "app", "device", "source", "end", "error", "bad", "searchMs", "resolveMs", "resolveTries", "openedMs",
                         "pictureMs", "totalMs", "waitCount", "waitMs", "longestWaitMs", "waits", "retries", "network", "sizeMb", "averageKbps"]
        check(Set(o.keys) == want, "the fields: \(Set(o.keys).symmetricDifference(want))")
        check(o["pressedAt"] as? Int64 == Play.wall - 3_000 && o["platform"] as? String == "ios" && o["app"] as? Int == 7, "who and when")
        check(o["device"] as? String == "iPhone16,1 xy", "the device's name keeps no quote: \(o["device"] ?? "")")
        check(o["end"] as? String == "error" && o["error"] as? String == "NSURLErrorDomain -1001" && o["retries"] as? Int == 1, "the end")
        check(o["averageKbps"] as? Int == 6_990 && o["network"] as? String == "wifi" && o["resolveTries"] as? Int == 4, "size and network")
        check(p.waits.first?["kbps"] as? Int == 2_000, "250000 bytes in a second, over the count's end: \(p.waits)")
        check(!line.contains("\n") && DiagReport.redact(line) == line, "the redaction leaves the record whole")
        check(PlayRecord.errorCode("https://host.example.invalid/a?token=invented", 3) == "OTHER", "an error's own words never pass")
        check(object(p.record.json(.unresolved))["openedMs"] == nil, "a source that never opened has no opening")

        // #1106: a start without a picture tells how far the player came; one with a picture does not.
        let stuck = Play()
        stuck.bytes = .max - 1_023   // the count goes over its end
        stuck.record = PlayRecord(env: .init(now: { stuck.ms }, wall: { Play.wall + stuck.ms }, received: { stuck.bytes }, link: { .wifi }),
                                  kind: .direct, app: 7, platform: "mac", device: "x")
        check(stuck.json["state"] == nil && stuck.json["receivedKb"] == nil, "no player came up")
        stuck.record.reached(.preparing, engine: .system, step: nil)
        check(stuck.json["engine"] as? String == "system" && stuck.json["step"] == nil, "the system's engine tells no step")
        stuck.record.reached(.preparing, engine: .ffmpeg, step: .opened)
        stuck.bytes = 2_048
        stuck.run(48_000, ready: false)
        check(stuck.json["state"] as? String == "preparing" && stuck.json["engine"] as? String == "ffmpeg"
            && stuck.json["step"] as? String == "opened" && stuck.int("receivedKb") == 3, "where it stood: \(stuck.json)")
        let told = stuck.record.json(.closed)
        check(DiagReport.redact(told) == told, "the redaction leaves it whole")
        stuck.run(1_000)
        check(["state", "engine", "step", "receivedKb"].allSatisfy { stuck.json[$0] == nil }, "a picture came")

        func kind(_ url: String?, _ mime: String? = nil, dub: Bool = false, disc: Bool = false) -> PlayRecord.Kind {
            PlayRecord.kind(youtube: false, trailer: false, dub: dub, disc: disc, url: url, mime: mime)
        }
        check(kind("https://host.example.invalid/a.mkv") == .direct && kind("https://host.example.invalid/a.m3u8?b=1") == .list
              && kind("https://host.example.invalid/a", "application/x-mpegURL") == .list && kind("file:///a.mkv") == .download
              && kind("https://host.example.invalid/a.m3u8", dub: true) == .dub && kind(nil, disc: true) == .disc && kind(nil) == .unknown, "the kinds")

        let payload = PlayNativePayload.decode(#"{"ref":"r","kind":"trailer","play":{"pressedAt":1700000000000,"searchMs":12,"resolveMs":3.6,"tries":2,"sizeMb":"x","lostNetwork":true,"title":"Invented"}}"#)
        check(payload?.play?.pressedAt == 1_700_000_000_000 && payload?.play?.resolveMs == 4 && payload?.play?.sizeMb == nil && payload?.play?.lostNetwork == true, "the page's numbers")
        for odd in ["7", "\"x\"", "[]", "{\"pressedAt\":1e300}"] {
            let p = PlayNativePayload.decode("{\"ref\":\"r\",\"play\":\(odd)}")
            check(p != nil && p?.play?.pressedAt == nil, "an odd `play` costs no playback: \(odd)")
        }
        check(PlayNativePayload.decode("{\"ref\":\"r\"}")?.play == nil, "an older page")
    }

    static func clock() {
        var raw: Int64 = 500
        let c = AwakeClock { raw }
        raw += 1_000
        check(c.now() == 1_000, "it runs")
        raw += 3_600_000
        check(c.now() == 1_000, "not while the app is suspended")
        raw += AwakeClock.longestGapMs
        check(c.now() == 11_000, "and on again")
    }

    // MARK: files and sending

    /// A log on a folder of its own; the uploads wait in `asked` for the test's answer.
    private final class Bench {
        let dir: URL
        var ms: Int64 = 1_000_000_000
        var asked: [(gz: Data, hex: String, done: (Int) -> Void)] = []
        var log: PlayLog!

        init(_ dir: URL? = nil, sends: Bool = true) {
            self.dir = dir ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            log = PlayLog(dir: self.dir, now: { [self] in ms }, head: { ["app 1.2 (7)", "device x token=invented"] },
                          uploader: sends ? { [self] in asked.append(($0, $1, $2)) } : nil)
            log.sync()
        }
        func play(_ n: Int, bad: Bool) { log.began(); log.finished("{\"n\":\(n)}", bad: bad); log.sync() }
        func answer(_ status: Int) { asked.last!.done(status); log.sync() }
        func text(_ name: String) -> String { (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        var plays: [String] { text(PlayLog.file).split(separator: "\n").map(String.init) }
    }

    static func files() {
        let b = Bench(sends: false)
        for i in 1...25 { b.play(i, bad: i == 24) }
        check(b.plays.count == PlayLog.keep && b.plays.first == "-{\"n\":6}" && b.plays[18] == "!{\"n\":24}", "the last 20: \(b.plays)")
        check(b.asked.isEmpty, "a build without a token sends nothing and keeps its plays")

        // Killed in the middle of a bad play: the next start has it.
        b.log.began()
        b.log.save("{\"n\":26}", bad: true)
        b.log.save("{\"n\":27}", bad: true, wait: true)
        check(b.text(PlayLog.current) == "!{\"n\":27}\n", "the play going on, once")
        let next = Bench(b.dir)
        check(next.plays.last == "!{\"n\":27}" && next.plays.count == 20 && next.text(PlayLog.current).isEmpty, "a killed app's play joins the list")
        next.log.send(); next.log.sync()
        check(next.asked.count == 1, "and is sent at the start")

        let c = Bench()
        c.log.began()
        c.log.save("{\"n\":1}", bad: true)
        c.log.finished("{\"n\":1,\"end\":1}", bad: false)
        c.log.sync()
        check(c.plays == ["-{\"n\":1,\"end\":1}"] && c.text(PlayLog.current).isEmpty, "a play that ended is there once")
        try! Data("!{\"n\":1}\n!{\"n\":".utf8).write(to: c.dir.appendingPathComponent(PlayLog.file))
        c.play(2, bad: false)
        check(c.plays == ["!{\"n\":1}", "-{\"n\":2}"], "a torn line is left out")

        // No folder can be made: nothing breaks.
        let blocked = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! Data().write(to: blocked)
        let d = Bench(blocked)
        d.play(1, bad: true)
        check(d.asked.isEmpty, "a disk that takes nothing")
    }

    static func sender() {
        let b = Bench()
        b.play(1, bad: false)
        b.log.send(); b.log.sync()
        check(b.asked.isEmpty, "a good play is not sent")
        b.play(2, bad: true)
        check(b.asked.count == 1 && b.asked[0].hex.count == 32, "a bad one goes when it ends")
        b.play(3, bad: true)
        check(b.asked.count == 1, "one at a time")
        b.answer(201)
        check(b.plays == ["-{\"n\":1}", "-{\"n\":2}", "!{\"n\":3}"], "only what the report carried is done: \(b.plays)")
        check(b.asked.count == 1, "65 s apart")
        b.ms += PlayLog.spacingMs - 1
        b.log.send(); b.log.sync()
        check(b.asked.count == 1, "not a moment sooner")
        b.ms += 1
        b.log.began()
        b.log.send(); b.log.sync()
        check(b.asked.count == 1, "never while a film plays")
        b.log.finished("{\"n\":4}", bad: false, played: false); b.log.sync()
        check(b.asked.count == 1, "nor when another source did not open meanwhile")
        b.log.dropped(); b.log.send(); b.log.sync()
        check(b.asked.count == 2, "then it goes")
        for bad in [0, 200, 403, 500] {
            b.answer(bad)
            check(b.plays.contains("!{\"n\":3}"), "kept after \(bad)")
            b.log.send(); b.log.sync()
            b.ms += PlayLog.spacingMs
            b.log.send(); b.log.sync()
        }
        check(b.asked.count == 6, "a failed send is tried again, 65 s apart too: \(b.asked.count)")
        b.answer(204)
        check(!b.plays.contains { $0.hasPrefix("!") }, "204 is done")
        b.ms += PlayLog.spacingMs
        b.play(5, bad: true); b.answer(201)
        b.ms += PlayLog.spacingMs
        b.play(6, bad: true)
        check(b.asked.count == 7, "three an hour")
        let again = Bench(b.dir)
        again.ms = b.ms
        again.log.send(); again.log.sync()
        check(again.asked.isEmpty, "a new start does not lift the limit")
        again.ms += PlayLog.hourMs
        again.log.send(); again.log.sync()
        check(again.asked.count == 1, "an hour does")
    }

    static func report() {
        let text = PlayLog.report(head: ["app 1.2 (7)", "x https://host.example.invalid/a token=invented"], lines: ["-{\"n\":1}", "!{\"n\":2}"])
        check(text == "dobby slow play report (automatic, #1078)\napp 1.2 (7)\nx url=REDACTED token=REDACTED\n"
              + "DOBBY_PLAY_RECORD {\"n\":1}\nDOBBY_PLAY_RECORD {\"n\":2}\n", "the report, each line redacted: \(text)")
        let b = Bench()
        b.play(1, bad: true)
        check(b.asked[0].gz.prefix(2) == Data([0x1f, 0x8b]), "it goes as gzip")
        let raw = b.asked[0].gz.dropFirst(10).dropLast(8)
        let body = String(decoding: try! (Data(raw) as NSData).decompressed(using: .zlib) as Data, as: UTF8.self)
        check(body == PlayLog.report(head: ["app 1.2 (7)", "device x token=invented"], lines: ["!{\"n\":1}"]) && !body.contains("invented"), "with its head: \(body)")

        let t = PlayLog.target(conf: "OTHER=a\nurl=https://updates.example.invalid/feed/x.json\r\ntoken=invented=1 \n")
        check(t?.feed.absoluteString == "https://updates.example.invalid/feed/x.json" && t?.token == "invented=1", "the bundled settings")
        for conf in ["", "url=https://updates.example.invalid/x", "url=https://updates.example.invalid/x\ntoken= ", "token=invented", "url=http://updates.example.invalid/x\ntoken=invented", "url=\ntoken=invented"] {
            check(PlayLog.target(conf: conf) == nil, "no address or no token: nothing is sent")
        }
    }
}

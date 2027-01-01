import Combine
import Foundation

// #1172: the speed numbers: the day's counts (SpeedDay), their file and their way out (SpeedLog, PlayLog), and the presses the
// app handles itself (SpeedWatch). Every title, address and time here is invented.
// Built and run by Tests/run-checks.sh, with the page's js folder as the argument.

private func check(_ ok: Bool, _ what: String, line: UInt = #line) {
    guard ok else {
        FileHandle.standardError.write(Data("FAIL (line \(line)): \(what) (#1172)\n".utf8))
        exit(1)
    }
}

private func object(_ json: String) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]) ?? [:] }

private func day(_ date: String, _ presses: Int = 0) -> SpeedDay {
    var d = SpeedDay(day: date)
    for _ in 0..<presses { page(&d, #"[{"s":"home","a":"right","first":20,"done":20,"stuck":20}]"#) }
    return d
}
private func page(_ d: inout SpeedDay, _ json: String) { for i in SpeedDay.items(json) { d.add(i) } }
private func act(_ d: SpeedDay, _ s: String, _ a: String) -> SpeedDay.Act? { d.acts.first { $0.s == s && $0.a == a } }

@main
@MainActor
enum SpeedCheck {
    static func main() {
        buckets()
        names()
        secrets()
        caps()
        disk()
        lane()
        presses()
        seeks()
        elsewhere()
        print("PASS: the speed numbers: buckets, days, names, the lane after the plays, and the player's presses (#1172)")
    }

    // MARK: SpeedDay

    static func buckets() {
        let ms: [Int64] = [0, 16, 17, 33, 50, 51, 100, 200, 300, 500, 1000, 2000, 5000, 10000, 10001]
        check(ms.map(SpeedDay.bucket) == [0, 0, 1, 1, 2, 3, 3, 4, 5, 6, 7, 8, 9, 10, 11], "an edge belongs to its bucket")
        var d = day("2027-01-01")
        page(&d, #"[{"s":"home","a":"ok","first":40,"done":900,"stuck":860,"f":[10,2,70]},"#
             + #"{"s":"home","a":"ok","first":40,"done":null,"cut":true,"f":[5,0,20]},{"s":"home","a":"ok","none":true}]"#)
        let a = act(d, "home", "ok")!
        check(a.first == [0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0] && a.done == [0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0], "a cut press has no times")
        check((a.n, a.none, a.cut) == (3, 1, 1) && d.presses == 3, "it is counted")
        check(d.frames.count == 1 && (d.frames[0].n, d.frames[0].late, d.frames[0].worst) == (15, 2, 70), "frames add up")
        page(&d, #"[{"s":"home","first":null,"none":false,"cut":false,"f":[40,3,90]}]"#)
        check(d.presses == 3 && d.acts.count == 1 && d.frames[0].n == 55, "a list moved by the finger is no press")

        let line = object(d.json)
        check(Set(line.keys) == ["v", "day", "app", "page", "device", "sdk", "lane", "skin", "hz", "presses", "acts", "frames", "worst"], "the line: \(line.keys)")
        check(Set((line["acts"] as! [[String: Any]])[0].keys) == ["s", "a", "n", "none", "cut", "first", "done", "stuck"], "an act of it")

        for bad in ["", "{", "null", "[[]]", #"[1,"x",null]"#, #"{"s":"#] { check(SpeedDay.items(bad).isEmpty, "bad JSON: \(bad)") }
        var c = day("2027-01-01")
        page(&c, #"[{"s":"home","a":"ok","first":-5,"done":1e300,"stuck":"x","net":1e12,"f":[1e18,1e18,1e18]}]"#)
        let w = c.worst[0]
        check((w.first, w.done, w.stuck, w.net) == (-1, 600_000, -1, 999) && c.frames[0].n == 100_000, "numbers are clamped")
        let many = "[" + [String](repeating: #"{"s":"home","a":"ok"}"#, count: 500).joined(separator: ",") + "]"
        check(SpeedDay.items(many).count == SpeedDay.maxBatch, "a batch has an end")
        check(SpeedDay.items("[" + String(repeating: " ", count: SpeedDay.maxChars) + "]").isEmpty, "and a size")
    }

    /// The app's lists against the page it ships with.
    static func names() {
        for a in ["right+", "type", "ok:play", "ok+:title.open", "sheet:chapters", "start:cold", "seek+"] { check(SpeedDay.act(a) == a, a) }
        check(SpeedDay.page(html: #"<div id="app-version" class="app-version">v2.016</div>"#) == "v2.016" && SpeedDay.page(html: "v2") == "", "the page's version")
        check(SpeedDay.device("Apple iPhone16,1\n\"ж\"") == "Apple iPhone16,1", "the device")
        guard CommandLine.arguments.count > 1 else { return print("SKIP: the page's own names, no dobby checkout (#1172)") }
        func read(_ name: String) -> String { (try? String(contentsOfFile: CommandLine.arguments[1] + "/" + name, encoding: .utf8)) ?? "" }
        func all(_ pattern: String, _ s: String) -> [[String]] {
            let re = try! NSRegularExpression(pattern: pattern, options: .anchorsMatchLines)
            return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { m in (1..<m.numberOfRanges).map { String(s[Range(m.range(at: $0), in: s)!]) } }
        }
        let actions = all(#"^\s+a\('([a-zA-Z.-]+)'"#, read("25-actions.js"))
        // One of the page's names is left out of the lists on purpose; a second one was forgotten.
        var unknown = Set(actions.map { $0[0] }.filter { SpeedDay.act("ok:" + $0) != "ok:" + $0 }.map { String($0.prefix { $0 != "." }) })
        let router = read("00-router.js")
        let from = router.range(of: "var ROUTER_LEGACY_NAMES"), to = router.range(of: "var ROUTER_PRIORITY")
        check(from != nil && to != nil, "the page's list of views")
        let views = all("'([a-z-]+)': '([a-z-]+)'", String(router[from!.lowerBound..<to!.lowerBound])).flatMap { $0 }
        unknown.formUnion(views.filter { SpeedDay.screen($0) != $0 })
        check(unknown.count <= 1, "names of the page that are not known: \(unknown.count) of them, one may be")
        check(actions.count > 200 && views.count > 30, "the page's names were read: \(actions.count), \(views.count)")
    }

    static func secrets() {
        for v in ["The Lantern Keeper", "lanternkeeper", "tt7654321", "https://films.example.com/a?token=abc", "films.example.com", "192.168.1.77",
                  "ok:lanternkeeper", "ok:films.example.com", "tap:The Lantern Keeper", "ok:title.tt7654321", "anna@example.com", "type:lantern",
                  "ok\nlantern", "21:04 lantern", "/storage/Films/lantern.mkv"] {
            var d = day("2027-01-01")
            var o: [String: Any] = [:]
            for k in ["s", "a", "at", "first", "done", "stuck", "block", "none", "cut", "net", "f", "title"] { o[k] = v }
            let worst: [String: Any] = ["s": v, "a": "ok", "at": v, "first": 5000, "done": 9000, "f": [v, v, v], "title": v]
            page(&d, String(decoding: try! JSONSerialization.data(withJSONObject: [o, worst]), as: UTF8.self))
            check(d.presses == 2 && d.worst.count == 1, "both counted")
            d.skin = SpeedDay.skin("x " + v)
            var file = object(d.json)
            for k in ["page", "lane"] { file[k] = v }
            file["skin"] = "x " + v
            file["worst"] = [["s": v, "a": v, "at": v, "first": 5000, "done": 9000, "stuck": 1, "block": 1, "net": 1, "lowMem": false] as [String: Any]]
            let back = SpeedDay.parse(String(decoding: try! JSONSerialization.data(withJSONObject: file), as: UTF8.self))
            check(back != nil, "the file is read")
            for line in [d.json, back!.json] {
                for word in v.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted) where word.count > 4 && word != "title" {
                    check(!line.lowercased().contains(word), "\(v) in \(line)")
                }
            }
        }
    }

    static func caps() {
        var d = day("2027-01-01")
        for s in ["home", "detail", "browse", "book", "cache", "years"] {
            for a in ["up", "down", "left", "right", "ok", "back", "menu", "info", "play", "pause", "tap", "click"] {
                for held in ["", "+"] { page(&d, "[{\"s\":\"\(s)\",\"a\":\"\(a)\(held)\",\"first\":20}]") }
            }
        }
        check(d.acts.count == 120 && act(d, "other", "other")?.n == 144 - 119, "the 120th act is the rest: \(d.acts.count)")
        check(SpeedDay.parse(d.json)?.json == d.json, "over a restart too")

        var w = day("2027-01-01")
        for i in 1...15 { page(&w, "[{\"s\":\"detail\",\"a\":\"ok\",\"first\":50,\"done\":\(1000 + i * 100)}]") }
        page(&w, #"[{"s":"home","a":"left","first":400,"done":400},{"s":"home","a":"ok","first":90,"done":990}]"#)
        check(w.worst.count == 10 && w.worst[0].a == "left" && w.worst[1].done == 2500 && w.worst[9].done == 1700, "the ten worst by how far over their limit")
    }

    // MARK: the files and the lane

    private final class Bench {
        let dir: URL
        var ms: Int64 = 1_000_000_000
        var today = "2027-01-01"
        var asked: [(text: String, done: (Int) -> Void)] = []
        var log: PlayLog!

        init(_ dir: URL? = nil) {
            self.dir = dir ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            start()
        }
        func start() {
            log = PlayLog(dir: dir, now: { [self] in ms }, head: { [] }, uploader: { [self] gz, _, done in
                let raw = try! (Data(gz.dropFirst(10).dropLast(8)) as NSData).decompressed(using: .zlib) as Data
                asked.append((String(decoding: raw, as: UTF8.self), done))
            }, speed: .init(day: { [self] in today }, clock: { "21:04" }, lowMemory: { false }, head: { $0.lane = "ios"; $0.app = 7 }))
            log.sync()
        }
        func presses(_ n: Int) {
            log.speed(page: "[" + [String](repeating: #"{"s":"home","a":"ok","first":20,"done":20,"stuck":20}"#, count: n).joined(separator: ",") + "]", skin: "simple")
            log.sync()
        }
        func send() { log.send(); log.sync() }
        func answer(_ status: Int) { asked.last!.done(status); log.sync() }
        func text(_ name: String) -> String { (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        var now: SpeedDay? { SpeedDay.parse(text(SpeedLog.now)) }
    }

    static func disk() {
        let b = Bench()
        b.presses(29)
        check(b.now?.presses == 29 && b.now?.lane == "ios" && b.now?.app == 7 && b.now?.skin == "simple", "on disk with its head: \(b.text(SpeedLog.now))")
        b.start()
        b.today = "2027-01-02"
        b.send()
        check(b.asked.isEmpty && b.text(SpeedLog.ready).isEmpty, "under 30 presses a day is not sent")
        b.presses(1)
        check(b.now?.day == "2027-01-02" && b.now?.presses == 30, "it joins the next")
        b.send()
        check(b.asked.isEmpty, "the same day goes on")
        b.start()
        b.today = "2027-01-03"
        b.send()
        check(b.asked.count == 1 && b.now?.presses == 0, "the day is over")
        let lines = b.asked[0].text.split(separator: "\n").map(String.init)
        check(lines.count == 2 && lines[0] == "dobby speed report (automatic, #1169)" && lines[1].hasPrefix("speed {"), "the report: \(lines)")
        check(object(String(lines[1].dropFirst(6)))["presses"] as? Int == 30, "with its presses")
        b.answer(503)
        check(!b.text(SpeedLog.ready).isEmpty, "kept until the host has it")
        b.ms += PlayLog.spacingMs
        b.send()
        b.today = "2027-01-04"
        b.presses(30)   // another day's press while the report is on its way
        b.today = "2027-01-05"
        b.presses(1)
        b.answer(201)
        check(b.text(SpeedLog.ready).split(separator: "\n").count == 1 && b.text(SpeedLog.ready).contains("2027-01-04"), "a day that ended meanwhile stays")
        b.ms += 1000
        b.start()
        b.send()
        check(b.asked.count == 2, "65 s apart over a restart too")
        b.ms += PlayLog.spacingMs
        b.send()
        b.answer(204)
        b.ms += PlayLog.spacingMs
        b.send()
        check(b.asked.count == 3 && b.text(SpeedLog.ready).isEmpty, "sent once")

        let c = Bench()
        for i in 1...9 {
            c.today = "2027-02-0\(i)"
            c.presses(30)
        }
        check(c.text(SpeedLog.ready).split(separator: "\n").count == 7 && !c.text(SpeedLog.ready).contains("2027-02-01"), "seven days at most")
        c.log.speed(SpeedDay.items(#"[{"s":"player","a":"bar","first":20,"done":20}]"#)[0])
        c.log.sync()
        check(c.now?.presses == 30, "a press of the player waits in memory")
        c.log.keepSpeed()
        check(c.now?.presses == 31, "and is written before the app goes")
        try! Data(#"{"day":"2027-02-09","ac"#.utf8).write(to: c.dir.appendingPathComponent(SpeedLog.now))
        c.start()
        c.presses(1)
        check(c.now?.presses == 1, "a torn file is a new day")

        let blocked = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! Data().write(to: blocked)
        let d = Bench(blocked)
        d.presses(40)
        d.today = "2027-03-01"
        d.send()
        check(d.asked.isEmpty, "a disk that takes nothing ends the measuring, nothing else")
    }

    static func lane() {
        let b = Bench()
        b.presses(30)
        b.today = "2027-01-02"
        b.log.began()
        b.send()
        check(b.asked.isEmpty, "never while a film plays")
        b.log.finished(#"{"n":1}"#, bad: true)
        b.log.sync()
        check(b.asked.count == 1 && b.asked[0].text.hasPrefix("dobby slow play report"), "a slow play goes first")
        b.answer(0)
        b.ms += PlayLog.spacingMs
        b.send()
        check(b.asked.count == 2 && b.asked[1].text.hasPrefix("dobby slow play report"), "also when it did not go the first time")
        b.answer(201)
        b.send()
        check(b.asked.count == 2, "65 s after it")
        b.ms += PlayLog.spacingMs
        b.send()
        check(b.asked.count == 3 && b.asked[2].text.hasPrefix("dobby speed report"), "then the speed numbers")
        b.log.finished(#"{"n":2}"#, bad: true)   // while they are on their way
        b.log.sync()
        b.answer(201)
        check(b.asked.count == 3 && b.text(PlayLog.sentFile).split(separator: "\n").count == 1, "they take no place of a slow play's three an hour")
        b.ms += PlayLog.spacingMs
        b.send()
        check(b.asked.count == 4 && b.asked[3].text.contains(#"{"n":2}"#), "and push none out")
    }

    // MARK: SpeedWatch

    @MainActor
    private final class Player {
        var ms = 100_000.0, on = false, links = 0
        var items: [SpeedDay.Item] = []
        var turn: [@MainActor () -> Void] = []
        var pages: [@MainActor () -> Void] = []
        let changes = ObservableObjectPublisher()
        var watch: SpeedWatch!

        init() {
            watch = SpeedWatch(env: .init(now: { [unowned self] in ms }, later: { [unowned self] in turn.append($0) },
                                          frames: { [unowned self] in on = $0; if $0 { links += 1 } }, add: { [unowned self] in items.append($0) }))
            watch.pageDrawn = { [unowned self] in pages.append($0) }
        }
        @discardableResult
        func key(_ name: String, ago: Double = 0, held: Bool = false, handled: Bool = true, _ work: () -> Void = {}) -> Bool {
            watch.key(name, at: ms - ago, held: held, changes: changes) { work(); return handled }
        }
        func endTurn() { let t = turn; turn = []; t.forEach { $0() } }
        func page() { let p = pages; pages = []; p.forEach { $0() } }
        /// A 60 Hz display; `gap`: the main thread was busy so long before the first of them.
        func frames(_ n: Int, gap: Double = 0) {
            ms += gap
            for _ in 0..<n where on { ms += 16; watch.frame(at: ms, next: ms + 16) }
        }
        func settle() { frames(40); items.removeAll() }
        var acts: [SpeedDay.Item] { items.filter { $0.a != nil } }
        var last: SpeedDay.Item { acts.last ?? SpeedDay.Item() }
    }

    static func presses() {
        let p = Player()
        check(!p.on, "nothing runs at rest")
        check(p.key("ok", ago: 40) { p.watch.act("bar"); p.watch.act("pause"); p.ms += 10 }, "the router's answer")
        check(p.on, "frames from the press")
        p.frames(1)
        check((p.last.s, p.last.a!, p.last.first, p.last.done, p.last.block) == ("player", "bar", 82, 82, 40), "the first word holds, from the key's own time: \(p.last)")
        p.frames(3, gap: 80)
        p.frames(10)
        check(p.on, "300 ms more")
        p.frames(2)
        let f = p.items.last!
        check(!p.on && f.a == nil && !f.press && f.late == 1 && f.longest == 96, "then no frame runs; one was late: \(f)")
        check(f.frames == 14, "the frames: \(f.frames)")

        p.items = []
        check(!p.key("key", handled: false) { p.changes.send() } && p.items.isEmpty && !p.on, "a key that is not the player's goes on unmeasured")
        p.key("up")
        check(p.last.none && p.last.a == "up" && !p.on, "a press that changes nothing")
        p.key("down", held: true) { p.changes.send() }
        p.frames(1)
        check(p.last.a == "down+" && p.last.first == 32 && !p.last.none, "a held key, something is drawn: \(p.last)")
        p.settle()

        p.key("ok") { p.watch.act("sheet:audio") }
        p.key("down") { p.changes.send() }
        check(p.last.cut && p.last.a == "sheet:audio" && p.links == 3, "a press ends the one before, one link runs")
        p.frames(1)
        check(p.last.a == "down" && !p.last.cut, "and has its own numbers")
        p.settle()

        // A frame whose time is before the press was routed cannot show it.
        p.key("space") { p.watch.act("pause") }
        p.watch.frame(at: p.ms - 5, next: p.ms + 11)
        check(p.items.isEmpty, "not yet")
        p.settle()

        // The link's window went in the middle of a press.
        let links = p.links
        p.key("space") { p.watch.act("pause") }
        p.ms += 500
        p.key("space") { p.watch.act("pause") }
        check(p.links == links + 1, "one link")
        p.ms += 1500
        p.key("space") { p.watch.act("pause") }
        check(p.links == links + 2, "a silent link is made anew")
        p.settle()

        // A tap: the action comes after the touch.
        p.watch.act("bar")
        check(p.turn.isEmpty && !p.on, "without a press it is none: a page's call, a countdown")
        p.watch.tapped(at: p.ms)
        p.ms += 300
        p.watch.act("bar")
        p.watch.act("sheet:more")
        p.endTurn()
        p.frames(1)
        check(p.acts.count == 1 && p.last.a == "bar" && p.last.first == 332, "from the finger's own time: \(p.last)")
        p.watch.act("bar")
        check(p.turn.isEmpty, "one tap, one act")
        p.settle()
        p.watch.tapped(at: p.ms)
        p.ms += SpeedWatch.tapMs + 1
        p.watch.act("bar")
        check(p.turn.isEmpty, "an old touch is not its press")
    }

    static func seeks() {
        let p = Player()
        var moves = false, n = 0
        p.watch.picture = { moves }
        p.key("right", held: true) { n = p.watch.seek() }
        p.frames(10)
        check(p.items.isEmpty, "a seek is done with its picture")
        moves = true
        p.frames(1)
        check(p.items.isEmpty, "the old place's picture is not it")
        moves = false
        p.watch.landed(n, true)
        p.frames(3)
        moves = true
        p.frames(1)
        check(p.last.a == "seek+" && p.last.first == 32 && p.last.done == 240 && p.last.stuck == 208, "the new one is: \(p.last)")
        p.settle()

        var older = 0
        p.key("right") { older = p.watch.seek() }
        p.key("right") { n = p.watch.seek() }
        p.watch.landed(older, true)
        p.frames(3)
        check(p.acts.count == 1 && p.last.cut, "the older seek's end is not the newer's")
        p.watch.landed(n, false)
        p.frames(700)
        check(p.acts.count == 2 && p.last.done < 100 && !p.on, "a seek the player did not take")
        p.settle()
        p.key("left") { _ = p.watch.seek() }
        p.frames(700)
        check(p.last.done >= 10_000 && p.last.done < 10_020 && !p.on, "10 s at most, then no frame runs: \(p.last)")
        p.items = []
        _ = p.watch.seek()
        p.endTurn()
        check(p.items.isEmpty && !p.on, "an automatic skip is no press")
    }

    static func elsewhere() {
        let p = Player()
        p.key("back") { p.watch.act("close") }
        p.frames(2)
        check(p.acts.isEmpty, "closed when the page is there")
        p.ms += 200
        p.page()
        check(p.last.a == "close" && p.last.first == 32 && p.last.done == 232 && p.last.press, "and answers: \(p.last)")
        p.settle()

        p.key("ok") { p.watch.act("next") }
        p.frames(2)
        p.ms += 3000
        p.watch.opened(sincePress: nil)
        check(p.acts.count == 1 && p.last.a == "next" && p.last.done == 3032, "Next ends with the next film's picture: \(p.last)")
        p.watch.opened(sincePress: 2500)
        check(p.last.a == "open" && p.last.done == 2500 && !p.last.press && p.last.stuck == -1, "a play from the page: \(p.last)")
        p.settle()
        p.key("ok") { p.watch.act("next") }
        p.ms += SpeedWatch.handoffMs + 1
        p.watch.opened(sincePress: nil)
        check(p.acts.isEmpty, "a picture long after is another press's")
        p.settle()

        p.watch.started(process: p.ms - 900)
        p.ms += 100
        p.endTurn()
        p.ms += 1000
        p.watch.startShown()
        p.page()
        check(p.last.s == "app" && p.last.a == "start:cold" && p.last.first == 1000 && p.last.done == 2000 && !p.last.press, "a cold start: \(p.last)")
        p.watch.startShown()
        check(p.pages.isEmpty, "once")
        for made in [nil, p.ms - 20_000] as [Double?] {
            p.watch.started(process: made)
            p.ms += 700
            p.watch.startShown()
            p.page()
            check(p.last.a == "start:warm" && p.last.done == 700, "a process the system made ahead: \(p.last)")
        }
        p.items = []
        p.watch.returned()
        p.ms += 120
        p.page()
        check(p.last.a == "return" && p.last.done == 120 && p.last.s == "app", "a return")
        p.items = []

        // To the back in the middle of each: nothing of it is counted later.
        p.watch.returned()
        p.key("back") { p.watch.act("close") }
        p.watch.left()
        check(!p.on, "no frames in the back")
        p.page()
        p.watch.started(process: nil)
        p.watch.left()
        p.watch.startShown()
        p.page()
        p.frames(5)
        check(p.acts.isEmpty, "what waited has no end: \(p.acts)")
    }
}

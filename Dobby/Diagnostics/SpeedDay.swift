import Foundation

/// #1172: the speed numbers of one day of use: counts per bucket, so that days and devices add up. Its JSON is the report's
/// line and the file on disk, the APK's SpeedDay (#1169). Names come from the fixed lists here; what is not in them is
/// "other", so nothing that names a title, a search or an address gets through.
struct SpeedDay: Codable {
    /// Upper edges in ms; one more bucket for what is above.
    static let edges: [Int64] = [16, 33, 50, 100, 200, 300, 500, 1000, 2000, 5000, 10000]
    static let maxActs = 120, maxWorst = 10, minPresses = 30, maxBatch = 200
    static let maxMs: Int64 = 600_000
    static let maxChars = 128 * 1024
    /// What the worst list holds: over one of these.
    static let firstMs = 100.0, arrowMs = 50.0, doneMs = 1000.0
    static let other = "other"

    private static func names(_ s: String) -> Set<String> { Set(s.split(whereSeparator: \.isWhitespace).map(String.init)) }

    /// The page's views (js/00-router.js, both names of each; Tests/run-checks.sh holds the two together) and the app's own.
    /// One of the page's names is left out on purpose and counts as "other".
    private static let screens = names("""
        app player home settings help search video-player image-gallery imdb-list-modal title-actions rating-picker source-picker
        trailer-picker book cache tv tv-channel tv-show tv-programme tv-football tv-own tv-search movie-detail smarttube-channel-detail smarttube-channels smarttube-search smarttube-feed
        smarttube titles years gallery library images dlg-list dlg-actions dlg-rating dlg-sources dlg-trailers detail st-channel
        st-channels st-search st-feed st-home browse book-library music offline person shortcuts resume error
        """)
    private static let keys = names("""
        up down left right ok enter back escape backspace menu info search settings space tab home end pageup pagedown play pause
        playpause stop next previous rewind forward captions comma period slash tap click type scroll key start return open close
        bar sheet seek
        """)
    private static let targets = names("""
        cold warm disc subtitles audio aspect quality style delay more keys speed chapters play card tile tab button link item row
        field chip menu close season episode source back trailer bookmark
        """)
    /// js/25-actions.js: what its ids start with.
    private static let spaces = names("""
        account book browse cache episode help home images input library lists mode music nav offline person playback player
        playOn rating recent remote search season series settings smarttube sources title titleActions trailers tv
        """)
    private static let actForm = try! NSRegularExpression(pattern: #"^([a-z]{2,10})(\+?)(?::([a-zA-Z.]{1,40})(\+?))?\z"#)
    private static let actionForm = try! NSRegularExpression(pattern: #"^([a-zA-Z]{2,16})(\.[a-z][a-zA-Z]{0,23}){1,2}\z"#)

    /// One finished press, or other act; times in ms, -1 when there is none.
    struct Item: Codable {
        var s = SpeedDay.other
        var a: String?               // nil: frames only
        var first: Int64 = -1, done: Int64 = -1, stuck: Int64 = -1, block: Int64 = -1
        var net = 0
        var at: String?
        var lowMem = false
        var press = true             // counts among the day's presses and may be one of its worst
        var none = false, cut = false
        var frames = 0, late = 0
        var longest: Int64 = 0

        /// As one of the day's worst.
        private enum CodingKeys: String, CodingKey { case s, a, first, done, stuck, block, net, at, lowMem }
    }

    struct Act: Codable {
        var s: String, a: String
        var n = 0, none = 0, cut = 0
        var first = Act.zero, done = Act.zero, stuck = Act.zero
        static let zero = [Int](repeating: 0, count: SpeedDay.edges.count + 1)
    }

    struct Frames: Codable {
        var s: String
        var n = 0, late = 0
        var worst: Int64 = 0
    }

    var v = 1
    var day: String
    var app = 0, page = "", device = "", sdk = 0, lane = "", skin = "", hz = 0, presses = 0
    private(set) var acts: [Act] = [], frames: [Frames] = [], worst: [Item] = []   // the worst first

    init(day: String) { self.day = day }

    // MARK: names and numbers from outside

    static func screen(_ s: String?) -> String { s.flatMap { screens.contains($0) ? $0 : nil } ?? other }

    /// A key's name, with "+" when held, and what it pressed: "right+", "ok:play", "tap:browse.watchlist".
    static func act(_ a: String?) -> String {
        guard let a, let m = groups(actForm, a), keys.contains(m[1]) else { return other }
        let key = m[1] + m[2]
        guard !m[3].isEmpty else { return key }
        let known = targets.contains(m[3]) || groups(actionForm, m[3]).map { spaces.contains($0[1]) } == true
        return key + ":" + (known ? m[3] : other) + m[4]
    }

    private static func groups(_ re: NSRegularExpression, _ s: String) -> [String]? {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).map { m in
            (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
        }
    }

    private static func fits(_ s: String, _ pattern: String) -> Bool { s.range(of: "^(?:" + pattern + ")\\z", options: .regularExpression) != nil }

    static func bucket(_ ms: Int64) -> Int { edges.firstIndex { ms <= $0 } ?? edges.count }

    static func skin(_ s: String) -> String { fits(s, "[a-z]{1,16}") ? s : "" }

    /// The comma is in Apple's own model names.
    static func device(_ s: String) -> String {
        String(s.unicodeScalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || " ,._-".unicodeScalars.contains($0)) }.map(Character.init).prefix(40))
    }

    /// The page's version out of the shell's index.html, "" when it is not there.
    static func page(html: String) -> String {
        guard let r = html.range(of: #"id="app-version"[^>]*>v[0-9.]{1,10}<"#, options: .regularExpression) else { return "" }
        return String(html[r].dropLast().split(separator: ">").last ?? "")
    }

    /// The page's batch, an array of items; bad JSON is dropped.
    static func items(_ json: String) -> [Item] {
        guard json.utf8.count <= maxChars, let all = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any] else { return [] }
        return all.prefix(maxBatch).compactMap { ($0 as? [String: Any]).map(item) }
    }

    private static func item(_ o: [String: Any]) -> Item {
        func ms(_ key: String) -> Int64 {
            guard let v = (o[key] as? NSNumber)?.doubleValue, v >= 0 else { return -1 }
            return Int64(min(v, Double(maxMs)))
        }
        func count(_ v: Any?, _ max: Double) -> Int {
            guard let v = (v as? NSNumber)?.doubleValue, v > 0 else { return 0 }
            return Int(min(v, max))
        }
        var i = Item()
        i.press = o["a"] != nil   // without one: a list moved by the finger, frames only
        i.s = screen(o["s"] as? String)
        i.a = i.press ? act(o["a"] as? String) : nil
        i.first = ms("first")
        i.done = ms("done")
        i.stuck = ms("stuck")
        i.block = ms("block")
        i.none = count(o["none"], 1) > 0
        i.cut = count(o["cut"], 1) > 0
        i.net = count(o["net"], 999)
        i.at = (o["at"] as? String).flatMap(clock)
        if let f = o["f"] as? [Any], f.count == 3 {
            i.frames = count(f[0], 100_000)
            i.late = min(i.frames, count(f[1], 100_000))
            i.longest = Int64(count(f[2], Double(maxMs)))
        }
        return i
    }

    private static func clock(_ s: String) -> String? { fits(s, "([01][0-9]|2[0-3]):[0-5][0-9]") ? s : nil }

    // MARK: adding up

    mutating func add(_ i: Item) {
        if i.frames > 0 { addFrames(Frames(s: i.s, n: i.frames, late: i.late, worst: i.longest)) }
        guard let a = i.a else { return }
        if i.press { presses += 1 }
        let at = index(i.s, a)
        acts[at].n += 1
        if i.cut {   // its times so far say nothing
            acts[at].cut += 1
            return
        }
        if i.none { acts[at].none += 1 }
        if i.first >= 0 { acts[at].first[Self.bucket(i.first)] += 1 }
        if i.done >= 0 { acts[at].done[Self.bucket(i.done)] += 1 }
        if i.stuck >= 0 { acts[at].stuck[Self.bucket(i.stuck)] += 1 }
        if i.press, Self.over(i) > 1 { addWorst(i) }
    }

    /// The act's place, a new one when it has none; the last place is the rest's.
    private mutating func index(_ s: String, _ a: String) -> Int {
        if let i = acts.firstIndex(where: { $0.s == s && $0.a == a }) { return i }
        if acts.count >= Self.maxActs - 1, (s, a) != (Self.other, Self.other) { return index(Self.other, Self.other) }
        acts.append(Act(s: s, a: a))
        return acts.count - 1
    }

    private mutating func addFrames(_ f: Frames) {
        guard let i = frames.firstIndex(where: { $0.s == f.s }) else { return frames.append(f) }   // s is from a fixed list
        frames[i].n += f.n
        frames[i].late += f.late
        frames[i].worst = max(frames[i].worst, f.worst)
    }

    private mutating func addWorst(_ i: Item) {
        worst.insert(i, at: worst.firstIndex { Self.over($0) < Self.over(i) } ?? worst.count)
        if worst.count > Self.maxWorst { worst.removeLast() }
    }

    /// How many times over its limit, the worse of the two; 1 and below is within both.
    private static func over(_ i: Item) -> Double {
        let arrow = ["up", "down", "left", "right"].contains(i.a?.replacingOccurrences(of: "+", with: "") ?? "")
        return max(Double(i.first) / (arrow ? arrowMs : firstMs), Double(i.done) / doneMs)
    }

    // MARK: the line

    var json: String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// The day a file holds, its names checked as the page's are; nil when it is none.
    static func parse(_ json: String) -> SpeedDay? {
        guard let o = try? JSONDecoder().decode(SpeedDay.self, from: Data(json.utf8)), fits(o.day, "[0-9]{4}-[0-9]{2}-[0-9]{2}") else { return nil }
        var d = SpeedDay(day: o.day)
        d.presses = max(0, o.presses)
        (d.app, d.sdk, d.hz) = (o.app, o.sdk, o.hz)
        d.page = fits(o.page, "v[0-9.]{1,10}") ? o.page : ""
        d.device = device(o.device)
        d.lane = ["ios", "mac"].contains(o.lane) ? o.lane : ""
        d.skin = skin(o.skin)
        for a in o.acts {
            guard [a.first, a.done, a.stuck].allSatisfy({ $0.count == edges.count + 1 }) else { return nil }
            let i = d.index(screen(a.s), act(a.a))
            d.acts[i].n += a.n
            d.acts[i].none += a.none
            d.acts[i].cut += a.cut
            d.acts[i].first = zip(d.acts[i].first, a.first).map(+)
            d.acts[i].done = zip(d.acts[i].done, a.done).map(+)
            d.acts[i].stuck = zip(d.acts[i].stuck, a.stuck).map(+)
        }
        for f in o.frames { d.addFrames(Frames(s: screen(f.s), n: f.n, late: f.late, worst: f.worst)) }
        for var w in o.worst {
            (w.s, w.a, w.at) = (screen(w.s), act(w.a), w.at.flatMap(clock))
            d.addWorst(w)
        }
        return d
    }
}

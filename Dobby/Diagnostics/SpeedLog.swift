import Foundation

/// #1172: the day's SpeedDay on disk and its way out, in PlayLog's folder and over its lane. Finished days wait in a file of
/// their own, so a speed report never stands in the place of a bad play. Everything here runs on PlayLog's queue; a disk that
/// takes nothing ends the measuring until the next start and nothing else.
final class SpeedLog {
    static let now = "speed-now.json"      // the day going on
    static let ready = "speed-ready.log"   // finished days, a line each
    static let sent = "speed-sent"         // when the last one went
    static let maxReady = 7
    static let saveMs = 30_000

    struct Env {
        /// The local date and time, "2027-01-01" and "21:04".
        var day: () -> String
        var clock: () -> String
        var lowMemory: () -> Bool
        /// Writes the app, page, device, sdk, lane and hz into the line.
        var head: (inout SpeedDay) -> Void
    }

    private let dir: URL, env: Env
    private var day: SpeedDay?
    private var unsaved = false
    private(set) var off = false

    init(dir: URL, env: Env) {
        self.dir = dir
        self.env = env
    }

    /// `skin`: the page's, when it sent them. True: `keep` is due within saveMs.
    func add(_ items: [SpeedDay.Item], skin: String? = nil) -> Bool {
        guard !items.isEmpty, roll() else { return false }
        let low = env.lowMemory(), at = env.clock()
        for var i in items {
            i.lowMem = low
            if i.at == nil { i.at = at }
            day?.add(i)
        }
        if let skin { day?.skin = SpeedDay.skin(skin) }
        defer { unsaved = true }
        return !unsaved
    }

    /// What is counted is on disk should the app be killed.
    func keep() {
        guard !off, unsaved, var d = day else { return }
        unsaved = false
        env.head(&d)
        day = d
        write(Self.now, [d.json])
    }

    /// Ends an earlier day: it joins the finished and a new one starts; with few presses it goes on as today's. Any other
    /// date counts, not only a later one: a clock can be set back.
    @discardableResult
    func roll() -> Bool {
        guard !off else { return false }
        let today = env.day()
        var d = day ?? lines(Self.now).first.flatMap(SpeedDay.parse) ?? SpeedDay(day: today)
        if d.day != today {
            if d.presses < SpeedDay.minPresses {
                d.day = today
            } else {
                if unsaved { env.head(&d) }
                let line = "speed " + d.json
                // Killed between the two writes: the line is there already.
                write(Self.ready, (lines(Self.ready).filter { $0 != line } + [line]).suffix(Self.maxReady))
                d = SpeedDay(day: today)
                write(Self.now, [d.json])
                unsaved = false
            }
        }
        day = d
        return !off
    }

    /// The finished days, whole lines only.
    var finished: [String] { lines(Self.ready).filter { $0.hasPrefix("speed {") && $0.hasSuffix("}") } }

    static func report(_ lines: [String]) -> String { (["dobby speed report (automatic, #1169)"] + lines).map { $0 + "\n" }.joined() }

    /// The host has them. A day that ended meanwhile stays.
    func went(_ carried: [String], at: Int64) {
        write(Self.sent, [String(at)])   // not in the plays' own list: it takes none of their places an hour
        let left = finished.filter { !carried.contains($0) }
        if left.isEmpty { try? FileManager.default.removeItem(at: dir.appendingPathComponent(Self.ready)) } else { write(Self.ready, left) }
    }

    var lastSent: Int64? { lines(Self.sent).first.flatMap(Int64.init) }

    private func lines(_ name: String) -> [String] {
        ((try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private func write(_ name: String, _ lines: [String]) {
        do {
            try PlayLog.write(lines, to: dir.appendingPathComponent(name))
        } catch {
            off = true
            NSLog("%@", "Dobby: speed numbers off until the next start: \((error as NSError).code)")
        }
    }
}

import Foundation

/// #1078: the last `keep` PlayRecords on the device, and their report. One line each: a mark (`unsent`: a bad play no
/// report has carried yet) and the record. After a bad play, and at the next start or return to the app, the kept plays go
/// to the update host's drop box as one gzip text; they stay marked until it answers 201 or 204. Never while a film plays.
/// All state and files are touched on one serial queue.
final class PlayLog {
    static let file = "plays.log"
    static let current = "play-now.log"   // the play going on, as it would read if the app were killed now
    static let sentFile = "sent"
    static let keep = 20
    static let line = "DOBBY_PLAY_RECORD "
    static let maxPerHour = 3
    static let hourMs: Int64 = 3_600_000
    static let spacingMs: Int64 = 65_000   // the host takes one PUT a minute
    private static let unsent: Character = "!", done: Character = "-"

    /// Sends the gzip body named hex; answers the HTTP status, 0 when nothing was sent.
    typealias Uploader = (_ gz: Data, _ hex: String, _ done: @escaping (Int) -> Void) -> Void

    private let q = DispatchQueue(label: "dobby.plays", qos: .utility)
    private let dir: URL
    /// #1172: the speed numbers, on the same queue and lane; they go when no bad play waits.
    private let speed: SpeedLog?
    private let now: () -> Int64
    private let head: () -> [String]
    private let uploader: Uploader?
    private var playing = false, sending = false, timed = false
    private var lastTry: Int64?

    /// `uploader` nil: this build sends nothing.
    init(dir: URL, now: @escaping () -> Int64, head: @escaping () -> [String], uploader: Uploader?, speed: SpeedLog.Env? = nil) {
        self.dir = dir
        self.speed = speed.map { SpeedLog(dir: dir, env: $0) }
        self.now = now
        self.head = head
        self.uploader = uploader
        q.async { self.fold() }
    }

    // MARK: the play

    func began() { q.async { self.playing = true } }

    /// The play goes badly, or the app goes to the back: what is known is on disk should the app be killed.
    /// `wait`: before the app is suspended or quits; one small write.
    func save(_ json: String, bad: Bool, wait: Bool = false) {
        let work = { () -> Void in self.write(Self.current, [Self.marked(json, bad)]) }
        if wait { q.sync(execute: work) } else { q.async(execute: work) }
    }

    /// `played` false: a source that never opened, which ends no play.
    func finished(_ json: String, bad: Bool, played: Bool = true) {
        q.async {
            self.add(Self.marked(json, bad))
            if played {
                self.playing = false
                try? FileManager.default.removeItem(at: self.url(Self.current))
            }
            self.flush()
        }
    }

    /// The play turned out to be none that is recorded.
    func dropped() {
        q.async {
            self.playing = false
            try? FileManager.default.removeItem(at: self.url(Self.current))
        }
    }

    /// At the start of the app, and when it comes back to the front.
    func send() {
        q.async {
            self.speed?.roll()
            self.flush()
        }
    }

    /// #1172: a press or another act of the app; written within SpeedLog.saveMs.
    func speed(_ item: SpeedDay.Item) {
        q.async {
            guard let speed = self.speed, speed.add([item]) else { return }
            self.q.asyncAfter(deadline: .now() + .milliseconds(SpeedLog.saveMs)) { speed.keep() }
        }
    }

    /// #1172: the page's batch (js/00-speed.js).
    func speed(page json: String, skin: String) {
        q.async {
            _ = self.speed?.add(SpeedDay.items(json), skin: skin)
            self.speed?.keep()
        }
    }

    /// Before the app is suspended or quits; one small write.
    func keepSpeed() { q.sync { self.speed?.keep() } }

    /// Runs after everything asked for so far.
    func sync() { q.sync { } }

    // MARK: on q

    private static func marked(_ json: String, _ bad: Bool) -> String { String(bad ? unsent : done) + json }

    private func url(_ name: String) -> URL { dir.appendingPathComponent(name) }

    /// The kept lines with their marks, oldest first. A torn one is left out.
    private func read(_ name: String) -> [String] {
        ((try? String(contentsOf: url(name), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            .filter { ($0.first == Self.unsent || $0.first == Self.done) && $0.hasSuffix("}") }
    }

    @discardableResult
    private func write(_ name: String, _ lines: [String]) -> Bool {
        do {
            try Self.write(lines, to: url(name))
            return true
        } catch {
            NSLog("%@", "Dobby: plays not kept: \((error as NSError).code)")   // the code only: the text has the path
            return false
        }
    }

    static func write(_ lines: [String], to file: URL) throws {
        var dir = file.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var v = URLResourceValues()
            v.isExcludedFromBackup = true
            try? dir.setResourceValues(v)
        }
        try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: file, options: .atomic)
    }

    @discardableResult
    private func add(_ line: String) -> Bool { write(Self.file, (read(Self.file) + [line]).suffix(Self.keep)) }

    /// The play a killed app left behind joins the list.
    private func fold() {
        for l in read(Self.current) where !add(l) { return }
        try? FileManager.default.removeItem(at: url(Self.current))
    }

    private func flush() {
        guard let uploader, !playing, !sending else { return }
        let lines = read(Self.file)
        guard lines.contains(where: { $0.first == Self.unsent }) else { return flushSpeed(uploader) }
        let at = now()
        let wait = Self.waitMs(sent: sent(at), lastTry: tried(at), now: at)
        guard wait == 0 else { return later(wait) }
        guard let gz = try? DiagReport.gzip(Data(Self.report(head: head(), lines: lines).utf8)) else { return }
        sending = true
        lastTry = at
        uploader(gz, DiagReport.hex32()) { status in self.q.async { self.answered(status, lines) } }
    }

    /// The last PUT, a speed report of an earlier run included.
    private func tried(_ now: Int64) -> Int64? { [lastTry, speed?.lastSent].compactMap { $0 }.filter { $0 <= now }.max() }

    /// #1172: the finished days of speed numbers, when no bad play waits. They take none of the plays' places an hour.
    private func flushSpeed(_ uploader: Uploader) {
        guard let speed, case let lines = speed.finished, !lines.isEmpty else { return }
        let at = now()
        let wait = Self.waitMs(sent: sent(at), lastTry: tried(at), now: at)
        guard wait == 0 else { return later(wait) }
        guard let gz = try? DiagReport.gzip(Data(SpeedLog.report(lines).utf8)) else { return }
        sending = true
        lastTry = at
        uploader(gz, DiagReport.hex32()) { status in
            self.q.async {
                self.sending = false
                NSLog("%@", "Dobby: speed report http=\(status)")
                if DiagReport.sent(status) { speed.went(lines, at: at) }
                // A bad play that ended meanwhile. Numbers that did not go wait for the next start or return.
                if self.read(Self.file).contains(where: { $0.first == Self.unsent }) { self.flush() }
            }
        }
    }

    private func answered(_ status: Int, _ carried: [String]) {
        sending = false
        NSLog("%@", "Dobby: slow play report http=\(status)")
        guard DiagReport.sent(status) else { return }   // the next bad play, start or return to the app tries again
        let at = now()
        write(Self.sentFile, (sent(at) + [at]).map(String.init))
        let gone = Set(carried)
        guard write(Self.file, read(Self.file).map({ gone.contains($0) ? String(Self.done) + $0.dropFirst() : $0 })) else { return }
        flush()   // a bad play that ended meanwhile; it waits for its turn
    }

    /// Once more when the limit lifts, while the app lives.
    private func later(_ ms: Int64) {
        guard !timed else { return }
        timed = true
        q.asyncAfter(deadline: .now() + .milliseconds(Int(ms) + 1000)) {
            self.timed = false
            self.flush()
        }
    }

    /// The send times within the hour before `now`, oldest first.
    private func sent(_ now: Int64) -> [Int64] {
        ((try? String(contentsOf: url(Self.sentFile), encoding: .utf8)) ?? "").split(separator: "\n")
            .compactMap { Int64($0) }.filter { $0 <= now && now - $0 < Self.hourMs }
    }

    // MARK: pure

    /// 0 when a send may go now, else ms to wait: spacingMs after the last send or try, maxPerHour an hour.
    static func waitMs(sent: [Int64], lastTry: Int64?, now: Int64) -> Int64 {
        var wait: Int64 = 0
        for last in [sent.last, lastTry].compactMap({ $0 }) where last <= now { wait = max(wait, last + spacingMs - now) }
        if sent.count >= maxPerHour { wait = max(wait, sent[sent.count - maxPerHour] + hourMs - now) }
        return wait
    }

    /// The report's text: the head and the kept plays, each line redacted.
    static func report(head: [String], lines: [String]) -> String {
        (["dobby slow play report (automatic, #1078)"] + head + lines.map { line + $0.dropFirst() })
            .map { DiagReport.redact($0) + "\n" }.joined()
    }

    /// The feed and the token out of the bundled settings (their `url` and `token` lines), nil without both or not https.
    static func target(conf: String) -> (feed: URL, token: String)? {
        func value(_ key: String) -> String {
            conf.split(whereSeparator: \.isNewline).first { $0.hasPrefix(key + "=") }
                .map { $0.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces) } ?? ""
        }
        guard let feed = URL(string: value("url")), feed.scheme == "https", feed.host != nil, !value("token").isEmpty else { return nil }
        return (feed, value("token"))
    }
}

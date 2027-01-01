import Foundation

/// #1078: what one play cost the person in waiting, so a slow start or buffering can be explained afterwards. The fields,
/// units and limits of the APK's PlayRecord (#1074). It holds numbers and the constants below only: nothing that names a
/// title, an address or an account can be handed in. PlayWatch feeds it on the main thread.
final class PlayRecord {
    // What makes a play bad: the only place for these limits.
    static let badResolveMs: Int64 = 20_000
    static let badPictureMs: Int64 = 30_000
    static let badWaitMs: Int64 = 15_000
    static let badTotalMs: Int64 = 60_000
    /// A wait after the person's own seek is not held against the play below this.
    static let ownSeekMs: Int64 = 5_000

    /// The longest waits are kept one by one; the count and the total cover all of them.
    static let maxWaits = 24
    /// A shorter wait is not seen by anyone (a seek inside the buffer).
    static let seenMs: Int64 = 200
    /// A smaller jump of the position is no seek.
    static let ownJumpMs: Int64 = 1_000
    /// The player tells of a seek and of the wait it makes within this.
    static let seekTellsMs: Int64 = 1_000
    /// A play that waits this long is written while it goes on, at most every saveEveryMs.
    static let saveWaitMs: Int64 = 5_000
    static let saveEveryMs: Int64 = 15_000
    /// The page hands over at once; numbers older than this are not of this press.
    static let handoverMs: Int64 = 60_000

    enum Kind: String { case direct, list, disc, dub, download, youtube, trailer, unknown }
    enum End: String { case ended, closed, error, stopped, killed, unresolved }
    enum Why: String { case start, seek, bytes, network }
    enum Link: String { case wifi, ethernet, other }
    /// #1106: how far a start came: KSPlayerState's names, the engine, and what FFmpeg has done with the file.
    enum State: String { case initialized, preparing, readyToPlay, buffering, bufferFinished, paused, playedToTheEnd, error }
    enum Engine: String { case system, ffmpeg }
    enum Step: String { case opening, opened, probed }

    struct Env {
        /// Milliseconds that only go forward (AwakeClock).
        var now: () -> Int64
        var wall: () -> Int64
        /// Bytes received, counted modulo 2^32; nil when they cannot be read.
        var received: () -> UInt32?
        /// nil: there is no network.
        var link: () -> Link?
    }

    private struct Wait {
        let posMs: Int64, startMs: Int64, received: UInt32?
        var why: Why
        var ms: Int64 = 0
        var since: Int64?   // running since; nil = the person paused
        var kbps: Int64?

        func ms(at now: Int64) -> Int64 { ms + (since.map { now - $0 } ?? 0) }
        func counts(_ length: Int64) -> Bool { why != .network && !(why == .seek && length < PlayRecord.ownSeekMs) }
    }

    private let env: Env, kind: Kind, app: Int, platform: String, device: String
    private let openedMs: Int64, openedWall: Int64
    private var pressMs: Int64
    private var searchMs: Int64?, resolveMs: Int64?, tries: Int64 = 0
    private var sizeMb: Int64 = 0, durationMs: Int64 = 0
    private var pictureMs: Int64?       // press to first picture, without the person's pauses
    private var pausedMs: Int64 = 0     // before the first picture
    private var pausedSince: Int64?
    private var startLostNetwork = false
    private var start: (state: State, engine: Engine, step: Step?)?
    private let openedReceived: UInt32?
    private var wants = true, ready = false, ended = false, everReady = false, seeking = false
    private var lastPos: (pos: Int64, at: Int64)?
    private var wait: Wait?
    private var seekAt: Int64?
    private var waits: [Wait] = []
    private var waitCount = 0
    private var waitMs: Int64 = 0, longestMs: Int64 = 0, countedMs: Int64 = 0, longestCountedMs: Int64 = 0
    private var retries = 0
    private var link: Link?
    private var savedMs: Int64
    private var unsaved = false

    init(env: Env, kind: Kind, app: Int, platform: String, device: String) {
        self.env = env
        self.kind = kind
        self.app = app
        self.platform = platform
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 ,._-")
        self.device = String(device.filter(allowed.contains).prefix(40))
        openedMs = env.now()
        openedWall = env.wall()
        pressMs = openedMs
        savedMs = openedMs
        openedReceived = env.received()
        look()
    }

    /// What the page measured before the player opened. False: not of this press, and only the size is taken.
    /// `backSince`: when the app last came back to the front or woke; the page's clock ran on while it stood still.
    @discardableResult
    func page(pressedAt: Int64, searchMs: Int64, resolveMs: Int64, tries: Int64, sizeMb: Int64, lostNetwork: Bool,
              backSince: Int64 = 0) -> Bool {
        self.sizeMb = min(max(0, sizeMb), 1 << 30)
        // Bounded first: the numbers come from the page, and an absurd one must not overflow below.
        guard pressedAt > 0, pressedAt > backSince, pressedAt <= openedWall,
              (0...openedWall).contains(searchMs), (0...openedWall).contains(resolveMs) else { return false }
        let lag = openedWall - pressedAt - searchMs - resolveMs
        guard (0...Self.handoverMs).contains(lag) else { return false }
        self.searchMs = searchMs
        self.resolveMs = resolveMs
        self.tries = max(0, tries)
        if lostNetwork { startLostNetwork = true }
        pressMs = openedMs - (openedWall - pressedAt)
        return true
    }

    /// The player as it is now, several times a second and at each of its changes. `ready`: it plays or could.
    /// `picture`: something is on the screen (or there is only sound). `seeking`: the engine is on its way to another place.
    func sample(ready: Bool, ended: Bool = false, wants: Bool, seeking: Bool, picture: Bool, posMs: Int64, rate: Double = 1) {
        let now = env.now()
        setWants(wants, now)
        if pictureMs == nil, picture {
            pictureMs = sinceStart(now)
            pausedSince = nil
            lastPos = nil   // the way to the place it resumes at is no seek
        }
        if jumped(to: posMs, rate: rate, seeking: seeking, now: now) { seek(now) }
        self.seeking = seeking
        lastPos = (posMs, now)
        self.ready = ready && !seeking
        self.ended = ended
        update(posMs, now)
    }

    /// #1106: where the player stands. Only a play that never got a picture tells of it.
    func reached(_ state: State, engine: Engine, step: Step?) { start = (state, engine, step) }

    /// The viewer had the film opened again at its place (another quality): the wait is of their making, as a seek's.
    func reopened() { if pictureMs != nil { seek(env.now()) } }

    /// The second engine took over after an error of the first.
    func retry() { retries += 1 }

    func duration(_ ms: Int64) { if ms > 0 { durationMs = ms } }

    /// #1172: from the press on the page to the first picture; nil before it, or when the page told of no press.
    var pressToPictureMs: Int64? { searchMs == nil ? nil : pictureMs }
    var hasPicture: Bool { pictureMs != nil }

    /// Once a second while the player is up. True: write `json(.killed)` now, the play goes badly.
    func tick() -> Bool {
        let now = env.now()
        let waited = wait?.ms(at: now) ?? (pictureMs == nil && wants ? sinceStart(now) : 0)
        if waited > 0 { look() }
        if waited >= Self.saveWaitMs { unsaved = true }
        guard unsaved, now - savedMs >= Self.saveEveryMs else { return false }
        unsaved = false
        savedMs = now
        return true
    }

    /// What was bad; empty for a good play.
    var bad: [String] {
        let now = env.now()
        let open = wait.map { $0.counts($0.ms(at: now)) ? $0.ms(at: now) : 0 } ?? 0
        var b: [String] = []
        if !startLostNetwork, let resolveMs, resolveMs > Self.badResolveMs { b.append("resolve") }
        if !startLostNetwork, pictureMs ?? sinceStart(now) > Self.badPictureMs { b.append("picture") }
        if max(longestCountedMs, open) > Self.badWaitMs { b.append("wait") }
        if countedMs + open > Self.badTotalMs { b.append("total") }
        return b
    }

    /// The record as one line of JSON, a wait still going on included. `error`: from errorCode(_:_:).
    func json(_ end: End, error: String? = nil) -> String {
        let now = env.now()
        var all = waits
        var open: Int64 = 0
        if var w = wait, w.ms(at: now) >= Self.seenMs {
            open = w.ms(at: now)
            w.kbps = speed(w, now)
            w.ms = open
            all.append(w)
        }
        var f: [String] = ["\"v\":1"]
        func num(_ key: String, _ value: Int64) { f.append("\"\(key)\":\(value)") }
        func text(_ key: String, _ value: String) { f.append("\"\(key)\":\"\(value)\"") }
        num("pressedAt", openedWall - (openedMs - pressMs))
        text("platform", platform)
        num("app", Int64(app))
        text("device", device)
        text("source", kind.rawValue)
        text("end", end.rawValue)
        if let error { text("error", error) }
        f.append("\"bad\":[" + bad.map { "\"\($0)\"" }.joined(separator: ",") + "]")
        if let searchMs, let resolveMs {
            num("searchMs", searchMs)
            num("resolveMs", resolveMs)
            num("resolveTries", tries)
        }
        if end != .unresolved { num("openedMs", openedMs - pressMs) }
        num("pictureMs", pictureMs ?? -1)
        if pictureMs == nil, let start {
            text("state", start.state.rawValue)
            text("engine", start.engine.rawValue)
            if let step = start.step { text("step", step.rawValue) }
            // All apps together, as kbps.
            if let before = openedReceived, let after = env.received() { num("receivedKb", Int64(after &- before) / 1024) }
        }
        num("totalMs", now - pressMs)
        if startLostNetwork { f.append("\"startWithoutNetwork\":true") }
        num("waitCount", Int64(waitCount + (open > 0 ? 1 : 0)))
        num("waitMs", waitMs + open)
        num("longestWaitMs", max(longestMs, open))
        f.append("\"waits\":[" + all.map { w in
            "{\"posMs\":\(w.posMs),\"ms\":\(w.ms),\"why\":\"\(w.why.rawValue)\"" + (w.kbps.map { ",\"kbps\":\($0)" } ?? "") + "}"
        }.joined(separator: ",") + "]")
        num("retries", Int64(retries))
        if let link { text("network", link.rawValue) }
        if sizeMb > 0 {
            num("sizeMb", sizeMb)
            if durationMs > 0 { num("averageKbps", sizeMb * 8 * 1024 * 1024 / durationMs) }
        }
        return "{" + f.joined(separator: ",") + "}"
    }

    static func kind(youtube: Bool, trailer: Bool, dub: Bool, disc: Bool, url: String?, mime: String?) -> Kind {
        if youtube { return .youtube }
        if trailer { return .trailer }
        if dub { return .dub }
        if disc { return .disc }
        guard let url, let at = URL(string: url), let scheme = at.scheme?.lowercased() else { return .unknown }
        guard scheme == "http" || scheme == "https" else { return .download }
        let mime = (mime ?? "").lowercased()
        return mime.contains("mpegurl") || mime.contains("dash") || ["m3u8", "mpd"].contains(at.pathExtension.lowercased()) ? .list : .direct
    }

    /// An error as its domain, one of the system's or the player's own, and its number; never its text, which can name an address.
    static func errorCode(_ domain: String, _ code: Int) -> String {
        let known = ["NSURLErrorDomain", "NSPOSIXErrorDomain", "NSOSStatusErrorDomain", "AVFoundationErrorDomain",
                     "CoreMediaErrorDomain", "KSPlayerErrorDomain"]
        return known.contains(domain) ? "\(domain) \(code)" : "OTHER"
    }

    // MARK: Internals

    /// A pause before the first picture is not start time.
    private func setWants(_ wants: Bool, _ now: Int64) {
        guard wants != self.wants else { return }
        self.wants = wants
        guard pictureMs == nil else { return }
        if !wants { pausedSince = now } else if let since = pausedSince {
            pausedMs += now - since
            pausedSince = nil
        }
    }

    /// Whether the position moved in a way playing does not explain, or a seek began. A seek that lands (on a keyframe
    /// near its target) belongs to the wait it made.
    private func jumped(to pos: Int64, rate: Double, seeking: Bool, now: Int64) -> Bool {
        guard pictureMs != nil, let last = lastPos else { return false }
        if seeking, !self.seeking { return true }
        if !seeking, self.seeking || wait?.why == .seek { return false }
        let most = Int64(Double(now - last.at) * max(1, rate.isFinite ? rate : 1)) + Self.ownJumpMs
        return pos - last.pos > most || last.pos - pos > Self.ownJumpMs
    }

    private func seek(_ now: Int64) {
        if let w = wait, now - w.startMs < Self.seenMs {   // the player told of the wait first
            if w.why != .network { wait?.why = .seek }
            return
        }
        close(now)   // each seek has its own wait
        seekAt = now
    }

    /// Opens, stops, resumes or closes the wait after a change.
    private func update(_ posMs: Int64, _ now: Int64) {
        if ready || ended { return close(now) }
        guard pictureMs != nil else { return }   // the start is one time of its own
        if wait == nil {
            guard wants else { return }
            let own = seekAt.map { now - $0 < Self.seekTellsMs } ?? false
            wait = Wait(posMs: posMs, startMs: now, received: env.received(), why: own ? .seek : everReady ? .bytes : .start)
            look()
        }
        if wants, wait?.since == nil { wait?.since = now } else if !wants, let since = wait?.since {
            wait?.ms += now - since
            wait?.since = nil
        }
    }

    private func close(_ now: Int64) {
        if pictureMs != nil, ready { everReady = true }
        guard var w = wait else { return }
        wait = nil
        let ms = w.ms(at: now)
        guard ms >= Self.seenMs else { return }
        w.kbps = speed(w, now)
        w.ms = ms
        w.since = nil
        waitCount += 1
        waitMs += ms
        longestMs = max(longestMs, ms)
        if w.counts(ms) {
            countedMs += ms
            longestCountedMs = max(longestCountedMs, ms)
        }
        if ms >= Self.saveWaitMs { unsaved = true }
        waits.append(w)
        if waits.count > Self.maxWaits, let shortest = waits.indices.min(by: { waits[$0].ms < waits[$1].ms }) {
            waits.remove(at: shortest)
        }
    }

    private func look() {
        if let now = env.link() { link = now } else if wait != nil { wait?.why = .network } else if pictureMs == nil { startLostNetwork = true }
    }

    private func sinceStart(_ now: Int64) -> Int64 {
        now - pressMs - pausedMs - (pausedSince.map { now - $0 } ?? 0)
    }

    private func speed(_ w: Wait, _ now: Int64) -> Int64? {
        guard now > w.startMs, let before = w.received, let after = env.received() else { return nil }
        return Int64(after &- before) * 8 / (now - w.startMs)
    }
}

/// A clock for PlayRecord without the time the app was suspended: PlayWatch reads it at least once a second while a play is
/// up, so a longer gap is time in which nothing ran.
final class AwakeClock {
    static let longestGapMs: Int64 = 10_000
    private let raw: () -> Int64
    private var last: Int64, sum: Int64 = 0

    init(_ raw: @escaping () -> Int64) {
        self.raw = raw
        last = raw()
    }

    func now() -> Int64 {
        let r = raw()
        let gap = r - last
        last = r
        if gap <= Self.longestGapMs { sum += max(0, gap) }
        return sum
    }
}

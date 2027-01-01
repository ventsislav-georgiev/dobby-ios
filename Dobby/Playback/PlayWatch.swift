import AVFoundation
import Foundation
import KSPlayer
import Network
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// #1078: feeds a PlayRecord from KSPlayer and hands it to PlayLog. PlaybackCoordinator tells of a play's start, its
/// changes and its end; the rest is read here. No text on the screen, no setting, nothing that names what plays.
@MainActor
final class PlayWatch {
    private let log: PlayLog
    /// #1172: the speed numbers go the same way.
    let speed: SpeedWatch
    private let display = SpeedDisplay()
    private let clock = AwakeClock { Int64(ProcessInfo.processInfo.systemUptime * 1000) }
    private let network = NWPathMonitor()
    private var link: PlayRecord.Link? = .other   // until the monitor's first word
    private var backSince: Int64 = 0
    private var record: PlayRecord?
    private var layer: () -> KSPlayerLayer? = { nil }
    private var timer: Timer?
    private var opened = false      // this play's own readyToPlay came: before it the layer can still hold the last film
    private var engine: ObjectIdentifier?

    init() {
        log = PlayLog(dir: Self.dir, now: Self.wall, head: Self.head, uploader: Self.uploader, speed: Self.speedEnv(hz: SpeedDisplay.hz))
        speed = SpeedWatch(env: .init(now: SpeedDisplay.now, later: { work in DispatchQueue.main.async { MainActor.assumeIsolated(work) } },
                                      frames: { [display] in display.run($0) }, add: { [log] in log.speed($0) }))
        display.onFrame = { [speed] in speed.frame(at: $0, next: $1) }
        network.pathUpdateHandler = { [weak self] path in
            let now: PlayRecord.Link? = path.status != .satisfied ? nil : path.usesInterfaceType(.wifi) ? .wifi
                : path.usesInterfaceType(.wiredEthernet) ? .ethernet : .other
            MainActor.assumeIsolated { self?.link = now }
        }
        network.start(queue: .main)
        #if os(iOS)
        observe(.default, UIApplication.didEnterBackgroundNotification) { $0.save(.killed, wait: true) }
        observe(.default, UIApplication.willEnterForegroundNotification) {
            $0.backSince = Self.wall()
            $0.log.send()
            if $0.record == nil { $0.speed.returned() }   // else the player is on screen, not the page
        }
        observe(.default, UIApplication.didEnterBackgroundNotification) { $0.leave() }
        #else
        observe(.default, NSApplication.willTerminateNotification) { $0.save(.closed, wait: true) }
        observe(.default, NSApplication.willTerminateNotification) { $0.leave() }
        observe(.default, NSApplication.didHideNotification) { $0.leave() }
        observe(.default, NSApplication.willUnhideNotification) { if $0.record == nil { $0.speed.returned() } }
        observe(.default, NSApplication.didBecomeActiveNotification) { $0.log.send() }   // it runs for days: a new one starts here
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { $0.backSince = Self.wall() }
        #endif
        log.send()   // what an earlier run could not send
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ then: @escaping @MainActor (PlayWatch) -> Void) {
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { then(self) } }
        }
    }

    /// #1172: the numbers are on disk before the app is suspended, hidden or quits.
    private func leave() {
        speed.left()
        log.keepSpeed()
    }

    /// #1172: the page's finished presses, { items, skin } as BridgeInjection posts them.
    func speedPage(_ payload: Any?) {
        guard let p = payload as? [String: Any], let items = p["items"] as? String, items.utf8.count <= SpeedDay.maxChars else { return }
        log.speed(page: items, skin: p["skin"] as? String ?? "")
    }

    // MARK: the play

    func start(_ req: PlayNativePayload, disc: Bool, layer: @escaping () -> KSPlayerLayer?) {
        end(.stopped)   // the play this one takes over from
        let r = make(PlayRecord.kind(youtube: req.playbackKind == "smarttube", trailer: req.kind == "trailer", dub: req.dub == true, disc: disc,
                           url: req.url ?? req.videoUrl, mime: req.mimeType))
        if let play = req.play { page(play, r) }
        record = r
        self.layer = layer
        opened = false
        engine = nil
        log.began()
        // On its own, beside KSPlayer's: that one rests before the stream opens and in a pause.
        timer = .scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let r = self.record else { return }
                self.sample()
                if r.tick() { self.save(.killed) }
            }
        }
    }

    /// A disc's menu waits for the viewer, so it has no record.
    func drop() {
        guard record != nil else { return }
        stop()
        log.dropped()
    }

    func end(_ how: PlayRecord.End, error: String? = nil) {
        guard let r = record else { return }
        stop()
        finish(r, how, error, played: true)
    }

    func end(_ error: Error) {
        let e = error as NSError
        end(.error, error: PlayRecord.errorCode(e.domain, e.code))
    }

    /// The page could not open the source, so no player came up. Dropped when the page's times are not of this press.
    func unresolved(_ json: String) {
        guard let play = try? JSONDecoder().decode(PlayNativePayload.Timing.self, from: Data(json.utf8)) else { return }
        let r = make(.unknown)
        if page(play, r) { finish(r, .unresolved, nil, played: false) }
    }

    func reopened() { record?.reopened() }

    /// `state`: the new one inside KSPlayer's callback, where the layer still has the old.
    func sample(_ state: KSPlayerState? = nil) {
        guard let r = record, let layer = layer() else { return }
        let pictured = r.hasPicture
        defer { if !pictured, r.hasPicture { speed.opened(sincePress: r.pressToPictureMs) } }
        let p = layer.player, state = state ?? layer.state
        if state == .readyToPlay {
            opened = true
            let now = ObjectIdentifier(type(of: p))
            if now != ObjectIdentifier(KSOptions.firstPlayerType), engine != now { r.retry() }
            engine = now
        }
        if let at = PlayRecord.State(rawValue: state.description) {
            let ffmpeg = p is KSMEPlayer
            r.reached(at, engine: ffmpeg ? .ffmpeg : .system, step: ffmpeg ? Self.step(layer.options) : nil)
        }
        guard opened else { return r.sample(ready: false, wants: state != .paused, seeking: false, picture: false, posMs: 0) }
        let at = p.currentPlaybackTime, seeking = p.playbackState == .seeking
        if p.duration.isFinite, p.duration < 1e6 { r.duration(Int64(p.duration * 1000)) }
        r.sample(ready: state == .bufferFinished, ended: state == .playedToTheEnd, wants: state != .paused, seeking: seeking,
                 picture: state == .bufferFinished && !seeking && Self.shows(p),
                 posMs: at.isFinite && abs(at) < 1e6 ? Int64(at * 1000) : 0, rate: Double(p.playbackRate))
    }

    // MARK: Internals

    private func make(_ kind: PlayRecord.Kind) -> PlayRecord {
        let env = PlayRecord.Env(now: clock.now, wall: Self.wall, received: Self.received,
                                 link: { [weak self] in MainActor.assumeIsolated { self?.link } })
        return PlayRecord(env: env, kind: kind, app: Int(Self.build) ?? 0, platform: Self.platform, device: Self.model)
    }

    @discardableResult
    private func page(_ t: PlayNativePayload.Timing, _ r: PlayRecord) -> Bool {
        r.page(pressedAt: t.pressedAt ?? 0, searchMs: t.searchMs ?? -1, resolveMs: t.resolveMs ?? -1, tries: t.tries ?? 0,
               sizeMb: t.sizeMb ?? 0, lostNetwork: t.lostNetwork, backSince: backSince)
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        record = nil
        layer = { nil }
    }

    private func save(_ end: PlayRecord.End, wait: Bool = false) {
        guard let r = record else { return }
        log.save(r.json(end), bad: !r.bad.isEmpty, wait: wait)
    }

    private func finish(_ r: PlayRecord, _ how: PlayRecord.End, _ error: String?, played: Bool) {
        let json = r.json(how, error: error)
        NSLog("%@", DiagReport.redact(PlayLog.line + json))
        log.finished(json, bad: !r.bad.isEmpty, played: played)
    }

    /// #1106: KSPlayer's options outlive a play, and its other engine writes these times too: only those after this
    /// engine's own start count.
    private static func step(_ o: KSOptions) -> PlayRecord.Step {
        o.openTime < o.prepareTime ? .opening : o.findTime < o.prepareTime ? .opened : .probed
    }

    /// Whether a picture is up. Without a video track (sound alone, or parked in the background) the sound is the play.
    private static func shows(_ p: MediaPlayerProtocol) -> Bool {
        if let me = p as? KSMEPlayer, me.videoOutput?.pixelBuffer != nil { return true }
        #if os(iOS)
        if UIApplication.shared.applicationState == .background { return true }
        #endif
        if let view = (p as? KSAVPlayer)?.view, let l = view.layer as CALayer?, let picture = l as? AVPlayerLayer {
            return picture.isReadyForDisplay
        }
        return !p.tracks(mediaType: .video).contains { $0.isEnabled }
    }

    /// What the network cards took in, all apps together, modulo 2^32: the one count that covers both engines.
    private static func received() -> UInt32? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return nil }
        defer { freeifaddrs(first) }
        var sum: UInt32 = 0
        for i in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let name = String(cString: i.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("pdp_ip"), i.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
                  let data = i.pointee.ifa_data else { continue }
            sum &+= data.assumingMemoryBound(to: if_data.self).pointee.ifi_ibytes
        }
        return sum
    }

    // MARK: the app and the update host

    private nonisolated static func wall() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
    private nonisolated static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }

    #if os(iOS)
    private nonisolated static let platform = "ios"
    private nonisolated static let modelKey = "hw.machine"
    #else
    private nonisolated static let platform = "mac"
    private nonisolated static let modelKey = "hw.model"
    #endif

    private nonisolated static var model: String {
        var size = 0
        guard sysctlbyname(modelKey, nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var name = [CChar](repeating: 0, count: size)
        return sysctlbyname(modelKey, &name, &size, nil, 0) == 0 ? String(cString: name) : "unknown"
    }

    private nonisolated static func head() -> [String] {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        return ["app \(version) (\(build))", "platform \(platform)", "device \(model)",
                "os \(ProcessInfo.processInfo.operatingSystemVersionString)"]
    }

    /// #1172: the line's own head, no more than the plays' report has.
    private nonisolated static func speedEnv(hz: Int) -> SpeedLog.Env {
        func part(_ c: Set<Calendar.Component>) -> DateComponents { Calendar(identifier: .gregorian).dateComponents(c, from: Date()) }
        return SpeedLog.Env(
            day: { let d = part([.year, .month, .day]); return String(format: "%04d-%02d-%02d", d.year ?? 0, d.month ?? 0, d.day ?? 0) },
            clock: { let d = part([.hour, .minute]); return String(format: "%02d:%02d", d.hour ?? 0, d.minute ?? 0) },
            lowMemory: SpeedDisplay.lowMemory,
            head: { d in
                d.app = Int(build) ?? 0
                d.page = pageVersion
                d.device = SpeedDay.device("Apple " + model)
                d.sdk = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
                d.lane = platform
                d.hz = hz
            })
    }

    /// Read once, on PlayLog's queue.
    private nonisolated static let pageVersion = BundledShell.root
        .flatMap { try? String(contentsOf: $0.appendingPathComponent("index.html"), encoding: .utf8) }.map(SpeedDay.page(html:)) ?? ""

    private nonisolated static var dir: URL {
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("Dobby/Plays", isDirectory: true)
    }

    /// Where reports go: on the Mac the update settings the diagnostics use, on iPhone and iPad the bundled ones that also
    /// fetch a list from the same host. nil, so nothing is sent: a debug build, the simulator, a headless run, no token.
    private nonisolated static let uploader: PlayLog.Uploader? = {
        #if DEBUG || targetEnvironment(simulator)
        return nil
        #else
        guard ProcessInfo.processInfo.environment["DOBBY_SELFTEST_URL"] == nil else { return nil }
        #if os(macOS)
        let target = AppConfig.macUpdateConfig(Bundle.main.infoDictionary ?? [:])
        #else
        let target = Bundle.main.url(forResource: "dub", withExtension: "conf")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }.flatMap(PlayLog.target(conf:))
        #endif
        guard let target else { return nil }
        return { gz, hex, done in
            guard let url = DiagReport.reportURL(feed: target.feed, hex: hex) else { return done(0) }
            DiagReport.put(gz, to: url, token: target.token, version: build, session: .shared, done: done)
        }
        #endif
    }()
}

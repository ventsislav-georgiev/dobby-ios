#if os(macOS)
import AppKit
import Combine
import CoreAudio
import Foundation
import MusicKit
import Network
import Security
import SystemConfiguration

/// #1112: the sound of a music player on this Mac, live, for a paired TV's Music screen. One more route of the share server
/// (`GET /v1/sound`, an upgrade). The contract is MAC-SHARE-CONTRACT.md, "Music sound". Two sources: a music app that is
/// installed here, steered by the TV over the service's own interface, or Dobby itself with the system's MusicKit.
///
/// Only sound that is played out through the system's public process tap, in memory for at most two seconds, never written
/// anywhere. Everything from the network is taken as hostile. Nothing here logs anything.
enum SoundWire {
    static let version = 1
    static let largest = 64 << 10
    static let bytesPerSample = 3

    enum Asked: Equatable { case fits, otherVersion, malformed }

    static func asked(_ header: String?) -> Asked {
        guard let first = header?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces), first.hasPrefix("v="),
              let v = Int(first.dropFirst(2)) else { return .malformed }
        return v == version ? .fits : .otherVersion
    }

    struct Malformed: Error {}

    enum Message: Equatable {
        case app(String)
        case own(String)
        case list(kind: String, id: String, start: String?)
        case songs([String], start: String?)
        case act(String)
        case seek(Int)
        case heard
    }

    /// nil: an unknown type, which is skipped. A payload that does not fit its type throws, and the connection ends.
    static func message(_ type: UInt8, _ payload: Data) throws -> Message? {
        guard (1...4).contains(type) else { return nil }
        guard let o = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else { throw Malformed() }
        func id(_ v: Any?) throws -> String {
            guard let s = v as? String, plain(s) else { throw Malformed() }
            return s
        }
        switch type {
        case 1:
            if o["own"] as? Bool == true {
                guard let token = o["token"] as? String, !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Malformed() }
                return .own(token)
            }
            return .app(try id(o["app"]))
        case 2:
            if let songs = o["songs"] {
                guard let songs = songs as? [Any], (1...500).contains(songs.count) else { throw Malformed() }
                return .songs(try songs.map(id), start: try o["start"].map(id))
            }
            guard let kind = o["kind"] as? String, ["song", "album", "playlist"].contains(kind) else { throw Malformed() }
            return .list(kind: kind, id: try id(o["id"]), start: try o["start"].map(id))
        case 3:
            if let seek = o["seek"] {
                guard let ms = seek as? Int, (0...86_400_000).contains(ms) else { throw Malformed() }
                return .seek(ms)
            }
            guard let act = o["do"] as? String, ["play", "pause", "next", "previous"].contains(act) else { throw Malformed() }
            return .act(act)
        default:
            guard let ms = o["delay"] as? Int, (0...60_000).contains(ms) else { throw Malformed() }
            return .heard
        }
    }

    /// A bundle id, or an id of the catalogue: letters, digits, dot, dash, underscore.
    static func plain(_ s: String) -> Bool {
        (1...200).contains(s.utf8.count) && s.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) }
    }

    private static func bytes<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }
    static func framed(_ type: UInt8, _ payload: Data) -> Data { Data([type]) + bytes(UInt32(payload.count)) + payload }
    static func format(rate: UInt32, channels: UInt8) -> Data { framed(129, bytes(rate) + Data([channels, UInt8(bytesPerSample)])) }
    static func sound(first: UInt64, _ pcm: Data) -> Data { framed(130, bytes(first) + pcm) }
    static func json(_ type: UInt8, _ o: [String: Any]) -> Data {
        framed(type, (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data("{}".utf8))
    }
}

/// Sound on its way from one output device: the ring the system's callback fills, and what must be undone at the end.
final class SoundTap {
    let ring: UnsafeMutablePointer<SoundRing>, rate: UInt32, device: String
    private let follows: ([AudioObjectID]) -> Bool, undo: () -> Void
    private var room: [UInt8]
    static let most: UInt32 = 8192

    /// `next`: the number of its first frame, so that a new tap in the same session counts on.
    init?(rate: Double, channels: UInt32, next: UInt64, device: String, follows: @escaping ([AudioObjectID]) -> Bool,
          open: (UnsafeMutablePointer<SoundRing>) -> (() -> Void)?) {
        guard rate >= 8000, rate <= 768_000, (1...64).contains(channels), let ring = sound_ring_make(rate, channels, 512, next) else { return nil }
        guard let undo = open(ring) else { sound_ring_free(ring); return nil }
        self.ring = ring; self.rate = UInt32(rate.rounded()); self.device = device; self.follows = follows; self.undo = undo
        room = [UInt8](repeating: 0, count: Int(Self.most * ring.pointee.channels) * SoundWire.bytesPerSample)
    }
    /// The callback is gone before its memory is.
    deinit { undo(); sound_ring_free(ring) }

    var channels: Int { Int(ring.pointee.channels) }
    var next: UInt64 { sound_ring_next(ring) }
    var runs: Bool { sound_ring_calls(ring) > 0 }
    /// Other processes from now on; false when the system refuses.
    func follow(_ ids: [AudioObjectID]) -> Bool { follows(ids) }

    /// The next piece without a hole in it.
    func take() -> (first: UInt64, pcm: Data, loud: Bool)? {
        var first: UInt64 = 0, loud = false
        let n = sound_ring_take(ring, &room, Self.most, &first, &loud)
        return n == 0 ? nil : (first, Data(room[0..<Int(n) * channels * SoundWire.bytesPerSample]), loud)
    }
}

struct SoundState: Equatable {
    var playing = false, id = "", position = 0, duration = 0, title = "", artist = "", album = "", index = 0, count = 0, variant = "unknown"
}
enum SoundSaid: Equatable { case state(SoundState), problem(String) }

/// Dobby's own player. Called on the server's queue; it tells from any thread.
protocol SoundPlayer: AnyObject {
    func begin(_ token: String, _ tell: @escaping (SoundSaid) -> Void)
    func take(_ message: SoundWire.Message)
    func end()
}

enum SoundSource: Equatable { case app(URL), own }

/// The Mac around a session; the checks put their own in its place. All but `player` are called on MacSound's work queue.
struct SoundWorld {
    var find: (String) -> URL? = SoundSystem.find
    var taken: () -> Bool = { SoundSystem.taken(UserDefaults.standard.string(forKey: "MusicTakenFile")) }
    var open: (URL) -> Void = SoundSystem.open
    var alive: (URL) -> Bool = SoundSystem.alive
    var processes: (SoundSource) -> [AudioObjectID] = SoundSystem.processes
    var device: () -> (uid: String, rate: Double)? = SoundSystem.device
    var tap: ([AudioObjectID], UInt64) -> SoundTap? = { SoundSystem.tap($0, next: $1) }
    var watch: (DispatchQueue, @escaping () -> Void) -> AnyCancellable = SoundSystem.watch
    var player: () -> SoundPlayer = { OwnPlayer() }
}

/// The route's owner: the menu switch, one session at a time, and the sound of the last one until its app is silent.
final class MacSound: ObservableObject, MacShareUpgrade {
    static let onKey = "macSoundOn"
    static let shared = MacSound()

    @Published var on: Bool {
        didSet { UserDefaults.standard.set(on, forKey: Self.onKey); if !on { stop() } }
    }
    private let refusal: () -> String?, awake: (Bool) -> Void, world: SoundWorld
    /// Core Audio, signatures and the system's question can take long: never on the server's queue.
    private let work = DispatchQueue(label: "mac-sound", qos: .userInitiated)
    private let lock = NSLock()
    private var session: SoundSession?
    private let muted: SoundMute

    init(refusal: @escaping () -> String? = MacSound.refusal, awake: @escaping (Bool) -> Void = MacSound.holdAwake, world: SoundWorld = SoundWorld(),
         silence: Double = 2, longest: Double = 60) {
        on = UserDefaults.standard.object(forKey: Self.onKey) as? Bool ?? true
        self.refusal = refusal
        self.awake = awake
        self.world = world
        muted = SoundMute(work, silence: silence, longest: longest)
    }

    static func refusal() -> String? {
        if !(UserDefaults.standard.object(forKey: onKey) as? Bool ?? true) { return "off" }
        guard #available(macOS 14.4, *) else { return "cannot" } // no process taps before
        return MacShare.onBattery() ? "battery" : nil
    }

    private static var activity: NSObjectProtocol?
    /// No idle sleep while there is sound; the display may sleep. Called on the server's queue.
    static func holdAwake(_ on: Bool) {
        if let held = activity { ProcessInfo.processInfo.endActivity(held); activity = nil }
        if on { activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Playing music for a TV") }
    }

    var busy: Bool { lock.withLock { session != nil } }
    /// An app of an ended session is still kept silent on this Mac.
    var mutes: Bool { work.sync { muted.tap != nil } }

    func take(_ connection: NWConnection, _ request: MacShare.Request, _ rest: Data, on queue: DispatchQueue) {
        guard MacShare.upgrades(request, to: "dobby-sound") else { MacShare.refuse(connection, 400); return }
        switch SoundWire.asked(request.headers["x-sound"]) {
        case .malformed: MacShare.refuse(connection, 400); return
        case .otherVersion: MacShare.refuse(connection, 409, "cannot"); return
        case .fits: break
        }
        if let why = refusal() { MacShare.refuse(connection, 409, why); return }
        let session = SoundSession(connection, world: world, muted: muted, queue: queue, work: work, awake: awake, refusal: refusal) { [weak self] ended in
            self?.lock.withLock { if self?.session === ended { self?.session = nil } }
        }
        let free = lock.withLock { () -> Bool in
            guard self.session == nil else { return false }
            self.session = session
            return true
        }
        guard free else { MacShare.refuse(connection, 409, "busy"); return }
        session.open(rest)
    }

    func stop() { lock.withLock { session }?.stop() }
}

/// The tap of a session that is over. The app may still play: it is not let loose on the Mac's loudspeakers before it was
/// silent for 2 s, or 60 s have passed. On the work queue.
private final class SoundMute {
    private(set) var tap: SoundTap?
    private let queue: DispatchQueue, silence: Double, longest: Double
    private var clock: DispatchSourceTimer?

    init(_ queue: DispatchQueue, silence: Double, longest: Double) { self.queue = queue; self.silence = silence; self.longest = longest }

    func keep(_ tap: SoundTap) {
        drop()
        self.tap = tap
        let began = DispatchTime.now()
        var loud = began
        let clock = DispatchSource.makeTimerSource(queue: queue)
        clock.schedule(deadline: .now() + 0.1, repeating: 0.1)
        clock.setEventHandler { [weak self] in
            guard let self, let tap = self.tap else { return }
            while let piece = tap.take() { if piece.loud { loud = .now() } }
            if SoundSession.since(loud) >= self.silence || SoundSession.since(began) >= self.longest { self.drop() }
        }
        clock.resume()
        self.clock = clock
    }

    func drop() { clock?.cancel(); clock = nil; tap = nil }
}

/// One TV's session. Its state lives on the server's queue; what can take long goes through `work`.
private final class SoundSession {
    private let connection: NWConnection, world: SoundWorld, muted: SoundMute, queue: DispatchQueue, work: DispatchQueue
    private let awake: (Bool) -> Void, refusal: () -> String?, freed: (SoundSession) -> Void
    private var frames = MacShareFrames(largest: SoundWire.largest)
    private var over = false
    private var waiting: [Data] = [], sending = false, unsent = 0
    /// The last words are on their way; then the end.
    private var leaving = false
    private var clock: DispatchSourceTimer?, pump: DispatchSourceTimer?, ticks = 0, heard = DispatchTime.now()
    private var asked: DispatchTime?, tap: SoundTap?, player: SoundPlayer?
    private var lastLoud: DispatchTime?, sounding = false, told: Set<String> = []
    /// The number after the last frame for the TV; what silence of our own moved the tap's numbers on; when and where that sound was.
    private var sent: UInt64 = 0, shift: UInt64 = 0, lastPiece: (at: DispatchTime, next: UInt64)?
    // on `work`
    private var source: SoundSource?, tapped: SoundTap?, followed: [AudioObjectID] = [], watch: AnyCancellable?, seen = false, ended = false

    init(_ connection: NWConnection, world: SoundWorld, muted: SoundMute, queue: DispatchQueue, work: DispatchQueue, awake: @escaping (Bool) -> Void,
         refusal: @escaping () -> String?, freed: @escaping (SoundSession) -> Void) {
        self.connection = connection; self.world = world; self.muted = muted; self.queue = queue; self.work = work
        self.awake = awake; self.refusal = refusal; self.freed = freed
    }

    static func since(_ t: DispatchTime) -> Double { Double(DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1e9 }

    func stop() { queue.async { self.end() } }

    func open(_ rest: Data) {
        let name = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
        let plain = name.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? "Mac"
        let head = ["HTTP/1.1 101 Switching Protocols", "Connection: Upgrade", "Upgrade: dobby-sound", "X-Sound: v=1;name=" + plain, "", ""]
        send(Data(head.joined(separator: "\r\n").utf8))
        clock = every(0.5) { [weak self] in self?.tick() }
        frames.feed(rest)
        listen()
    }

    private func every(_ seconds: Double, _ run: @escaping () -> Void) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + seconds, repeating: seconds, leeway: .milliseconds(1))
        timer.setEventHandler(handler: run)
        timer.resume()
        return timer
    }

    private func listen() {
        do {
            while !over, let (type, payload) = try frames.next() {
                if let message = try SoundWire.message(type, payload) { try took(message) }
            }
        } catch { end(); return }
        guard !over else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [self] data, _, last, error in
            if let data, !data.isEmpty { heard = .now(); frames.feed(data) }
            if last || error != nil { end() } else { listen() }
        }
    }

    private func took(_ message: SoundWire.Message) throws {
        switch message {
        case .app(let id):
            try begin()
            work.async { [self] in
                guard !ended else { return }
                if leaves() { return }
                guard let url = world.find(id) else { problem("cannot"); return }
                if !world.alive(url) { world.open(url) }
                hear(.app(url))
            }
        case .own(let token):
            try begin()
            let player = world.player()
            self.player = player
            // the tap first: nothing of it is heard here
            work.async { [self] in
                guard !ended else { return }
                hear(.own)
                queue.async { [self] in
                    if !over { player.begin(token) { [weak self] said in self?.queue.async { self?.said(said) } } }
                }
            }
        case .heard: break
        default: player?.take(message)
        }
    }

    /// One source for a connection.
    private func begin() throws {
        guard asked == nil else { throw SoundWire.Malformed() }
        asked = .now()
    }

    private func said(_ said: SoundSaid) {
        switch said {
        case .problem(let why): problem(why)
        case .state(let s):
            send(SoundWire.json(131, ["playing": s.playing, "id": s.id, "position": s.position, "duration": s.duration, "title": s.title, "artist": s.artist,
                                      "album": s.album, "index": s.index, "count": s.count, "frame": max(sent, (tap?.next ?? 0) + shift), "variant": s.variant]))
        }
    }

    /// Another program on this Mac needs the app: told, and the session ends without a hold on the app. On `work`.
    private func leaves() -> Bool {
        guard world.taken() else { return false }
        ended = true
        watch?.cancel()
        watch = nil
        tapped = nil
        queue.async { [self] in
            tap = nil
            problem("taken")
            queue.async { [self] in leaving = true; next() }
        }
        return true
    }

    /// Each problem is told once.
    private func problem(_ why: String) {
        queue.async { [self] in if told.insert(why).inserted { send(SoundWire.json(132, ["why": why])) } }
    }

    // MARK: The tap, on `work`

    private func hear(_ source: SoundSource) {
        self.source = source
        watch = world.watch(work) { [weak self] in self?.follow() }
        follow()
    }

    /// The source's processes at the device that plays. A new tap when the device or its rate is another one, before the old
    /// one goes, so that nothing is heard here between.
    private func follow() {
        guard !ended, let source else { return }
        let ids = world.processes(source).sorted(), device = world.device()
        if let tapped, let device, device.uid == tapped.device, UInt32(device.rate.rounded()) == tapped.rate {
            if ids == followed || tapped.follow(ids) { followed = ids; return }
        }
        guard let tap = world.tap(ids, tapped?.next ?? 0) else { problem(tapped == nil ? "permission" : "lost"); return }
        tapped = tap
        followed = ids
        muted.drop()
        queue.async { [self] in
            guard !over else { return } // `end` keeps it silent
            self.tap = tap
            send(SoundWire.format(rate: tap.rate, channels: UInt8(tap.channels)))
            if pump == nil { pump = every(0.01) { [weak self] in self?.drain() } }
        }
    }

    // MARK: The sound, on the server's queue

    private func drain() {
        guard let tap else { return }
        let frame = tap.channels * SoundWire.bytesPerSample
        func put(_ first: UInt64, _ pcm: Data) {
            if unsent < Int(tap.rate) * frame { send(SoundWire.sound(first: first, pcm)) } // a TV that does not keep up gets a hole
            sent = first + UInt64(pcm.count / frame)
        }
        while let piece = tap.take() {
            if piece.loud { lastLoud = .now() }
            if piece.first + shift < sent { shift = sent - piece.first } // sound is never left out for our silence
            put(piece.first + shift, piece.pcm)
            lastPiece = (.now(), sent)
        }
        // no call from the system for a while, as at a change of the device: the TV hears silence, not nothing
        if let (at, next) = lastPiece, Self.since(at) > 0.1 {
            let due = next + UInt64((Self.since(at) - 0.05) * Double(tap.rate))
            if due > sent { put(sent, Data(count: Int(min(due - sent, UInt64(tap.rate))) * frame)) }
        }
        let now = lastLoud.map { Self.since($0) < 0.5 } ?? false
        guard now != sounding else { return }
        sounding = now
        awake(now)
        if player == nil { send(SoundWire.json(131, ["playing": now, "changed": true])) }
    }

    /// Twice a second. A TV that lost its power never closes: 3 s without a byte end the session.
    private func tick() {
        ticks += 1
        if Self.since(heard) > 3 || (ticks % 4 == 0 && refusal() != nil) { end(); return }
        // the system's question is still open, or the answer was no: the callback never runs
        if let asked, Self.since(asked) > 3, tap?.runs != true, !told.contains("cannot") { problem("permission") }
        guard ticks % 2 == 0 else { return }
        let paused = ticks % 10 == 0 && !sounding
        work.async { [self] in
            guard !ended, case .app(let url)? = source else { return }
            let alive = world.alive(url)
            if seen, !alive { problem("closed") }
            seen = seen || alive
            if paused { _ = leaves() }
        }
    }

    private func send(_ message: Data) {
        guard !over else { return }
        waiting.append(message)
        unsent += message.count
        next()
    }

    /// One send in flight (#742).
    private func next() {
        if leaving, !sending, !over, waiting.isEmpty { end(); return }
        guard !sending, !over, !waiting.isEmpty else { return }
        sending = true
        let message = waiting.removeFirst()
        connection.send(content: message, isComplete: true, completion: .contentProcessed { [self] error in
            sending = false
            unsent -= message.count
            if error != nil { end() } else { next() }
        })
    }

    /// The end, once. The tap stays, its sound thrown away, until the app is silent.
    private func end() {
        guard !over else { return }
        over = true
        waiting = []
        clock?.cancel(); clock = nil
        pump?.cancel(); pump = nil
        connection.cancel()
        player?.end()
        player = nil
        tap = nil
        if sounding { sounding = false; awake(false) }
        work.async { [self] in
            ended = true
            watch?.cancel()
            watch = nil
            if let tapped { self.tapped = nil; muted.keep(tapped) }
        }
        freed(self)
    }
}

/// The real Mac: Launch Services, code signatures and Core Audio's public process taps.
enum SoundSystem {
    /// The app with this bundle id, when it is a music app with a signature that holds.
    static func find(_ id: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).flatMap { music($0) ? $0.resolvingSymlinksInPath() : nil }
    }

    static func music(_ app: URL) -> Bool {
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              info["LSApplicationCategoryType"] as? String == "public.app-category.music" else { return false }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        return SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess
    }

    /// Whether the program whose file this is runs: the file names a port of this Mac, and somebody answers there. It is
    /// asked for 300 ms at most, and nothing is said to it.
    static func taken(_ file: String?) -> Bool {
        guard let file, let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
              let port = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["port"] as? Int, (1...65535).contains(port) else { return false }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        var at = sockaddr_in()
        at.sin_family = sa_family_t(AF_INET); at.sin_port = in_port_t(port).bigEndian; at.sin_addr.s_addr = inet_addr("127.0.0.1")
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let now = withUnsafePointer(to: &at) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) } }
        if now == 0 { return true }
        var wait = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0), wrong: Int32 = 0, length = socklen_t(4)
        guard errno == EINPROGRESS, poll(&wait, 1, 300) == 1 else { return false }
        return getsockopt(fd, SOL_SOCKET, SO_ERROR, &wrong, &length) == 0 && wrong == 0
    }

    /// Hidden, and what is in front stays there.
    static func open(_ app: URL) {
        let how = NSWorkspace.OpenConfiguration()
        how.activates = false
        how.hides = true
        how.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: app, configuration: how)
    }

    static func alive(_ app: URL) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.resolvingSymlinksInPath().path == app.path }
    }

    // MARK: Core Audio

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    private static func get<T: BitwiseCopyable>(_ id: AudioObjectID, _ s: AudioObjectPropertySelector, _ none: T) -> T {
        var at = address(s), size = UInt32(MemoryLayout<T>.size), value = none
        return AudioObjectGetPropertyData(id, &at, 0, nil, &size, &value) == noErr ? value : none
    }
    private static func text(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> String {
        var at = address(s), size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size), value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(id, &at, 0, nil, &size, &value) == noErr else { return "" }
        return value?.takeRetainedValue() as String? ?? ""
    }
    private static func all() -> [AudioObjectID] {
        var at = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &at, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &at, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// MusicKit plays in a service of the system, one for each app that uses it. Ours is the first that was not there before.
    private static let service = "com.apple.MediaPlayer.RemotePlayerService"
    private static var strangers: Set<AudioObjectID>?, ours: AudioObjectID?

    /// An app's processes are those that run from inside its bundle: a name alone proves nothing.
    static func processes(_ source: SoundSource) -> [AudioObjectID] {
        switch source {
        case .app(let app):
            return all().filter { id in
                var path = [CChar](repeating: 0, count: 4096)
                guard proc_pidpath(get(id, kAudioProcessPropertyPID, pid_t(0)), &path, UInt32(path.count)) > 0 else { return false }
                return URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath().path.hasPrefix(app.path + "/")
            }
        case .own:
            let services = all().filter { text($0, kAudioProcessPropertyBundleID) == service }
            if let mine = ours, services.contains(mine) { return [mine] }
            guard let others = strangers else { strangers = Set(services); return [] }
            ours = services.first { !others.contains($0) }
            return ours.map { [$0] } ?? []
        }
    }

    private static func output() -> AudioObjectID { get(system, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)) }

    static func device() -> (uid: String, rate: Double)? {
        let id = output(), uid = text(id, kAudioDevicePropertyDeviceUID)
        return uid.isEmpty ? nil : (uid, get(id, kAudioDevicePropertyNominalSampleRate, Float64(0)))
    }

    /// Taken at the output device in its own format, as a plain mixdown would convert the rate. A device of the tap alone:
    /// the output device's own inputs, a microphone perhaps, are never opened.
    static func tap(_ ids: [AudioObjectID], next: UInt64) -> SoundTap? {
        guard #available(macOS 14.4, *), let (uid, _) = device() else { return nil }
        let about = CATapDescription(processes: ids, deviceUID: uid, stream: 0)
        about.isPrivate = true
        about.muteBehavior = .mutedWhenTapped
        var tap = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(about, &tap) == noErr else { return nil }
        let id = tap
        let format = get(id, kAudioTapPropertyFormat, AudioStreamBasicDescription())
        let float = format.mFormatID == kAudioFormatLinearPCM && format.mBitsPerChannel == 32
            && format.mFormatFlags & (kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved) == kAudioFormatFlagIsFloat
        let made = !float ? nil : SoundTap(rate: format.mSampleRate, channels: format.mChannelsPerFrame, next: next, device: uid, follows: { ids in
            about.processes = ids
            var at = address(kAudioTapPropertyDescription), value = Unmanaged.passUnretained(about)
            return AudioObjectSetPropertyData(id, &at, 0, nil, UInt32(MemoryLayout.size(ofValue: value)), &value) == noErr
        }, open: { ring in
            var device = AudioObjectID(kAudioObjectUnknown), runner: AudioDeviceIOProcID?
            guard AudioHardwareCreateAggregateDevice([
                kAudioAggregateDeviceNameKey: "Dobby", kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceTapAutoStartKey: false,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: about.uuid.uuidString, kAudioSubTapDriftCompensationKey: false]],
            ] as CFDictionary, &device) == noErr else { return nil }
            let made = device
            let started = AudioDeviceCreateIOProcID(made, sound_ring_proc, ring, &runner) == noErr && AudioDeviceStart(made, runner) == noErr
            let proc = runner
            let close = {
                if let proc { AudioDeviceStop(made, proc); AudioDeviceDestroyIOProcID(made, proc) }
                AudioHardwareDestroyAggregateDevice(made)
                if started { AudioHardwareDestroyProcessTap(id) }
            }
            if !started { close() }
            return started ? { _ = close() } : nil
        })
        if made == nil { AudioHardwareDestroyProcessTap(id) }
        return made
    }

    /// Calls on `queue` when a process begins or ends to use sound, and when the output device or its rate is another one.
    static func watch(_ queue: DispatchQueue, _ changed: @escaping () -> Void) -> AnyCancellable {
        var device = output(), rate = address(kAudioDevicePropertyNominalSampleRate)
        var list = address(kAudioHardwarePropertyProcessObjectList), which = address(kAudioHardwarePropertyDefaultOutputDevice)
        let plain: AudioObjectPropertyListenerBlock = { _, _ in changed() }
        let moved: AudioObjectPropertyListenerBlock = { _, _ in
            AudioObjectRemovePropertyListenerBlock(device, &rate, queue, plain)
            device = output()
            AudioObjectAddPropertyListenerBlock(device, &rate, queue, plain)
            changed()
        }
        AudioObjectAddPropertyListenerBlock(system, &list, queue, plain)
        AudioObjectAddPropertyListenerBlock(system, &which, queue, moved)
        AudioObjectAddPropertyListenerBlock(device, &rate, queue, plain)
        return AnyCancellable {
            AudioObjectRemovePropertyListenerBlock(system, &list, queue, plain)
            AudioObjectRemovePropertyListenerBlock(system, &which, queue, moved)
            AudioObjectRemovePropertyListenerBlock(device, &rate, queue, plain)
        }
    }
}

/// Dobby plays by itself, as the person signed in on this Mac.
private final class OwnPlayer: SoundPlayer, @unchecked Sendable {
    /// The TV brings the signed developer token; it is held in memory only.
    private final class Token: MusicUserTokenProvider, MusicDeveloperTokenProvider, @unchecked Sendable {
        let token: String
        init(_ token: String) { self.token = token; super.init() }
        func developerToken(options: MusicTokenRequestOptions) async throws -> String { token }
    }

    // on the main actor
    private var tell: (SoundSaid) -> Void = { _ in }
    private var ready = false, over = false, wanted: SoundWire.Message?, turn = 0
    private var ids: [String] = [], stateChanges: AnyCancellable?, queueChanges: AnyCancellable?, clock: Timer?, last: SoundState?

    func begin(_ token: String, _ tell: @escaping (SoundSaid) -> Void) {
        Task { @MainActor [self] in
            guard !self.over else { return }
            self.tell = tell
            MusicDataRequest.tokenProvider = Token(token)
            if MusicAuthorization.currentStatus != .authorized {
                tell(.problem("permission"))
                guard await MusicAuthorization.request() == .authorized else { return }
            }
            do {
                guard try await MusicSubscription.current.canPlayCatalogContent else { tell(.problem("subscription")); return }
            } catch { tell(.problem(Self.why(error))); return }
            guard !self.over else { return }
            self.ready = true
            self.stateChanges = ApplicationMusicPlayer.shared.state.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.say(false) }
            self.clock = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.say(true) }
            if let wanted = self.wanted { self.wanted = nil; self.start(wanted) }
        }
    }

    func take(_ message: SoundWire.Message) {
        Task { @MainActor [self] in
            switch message {
            case .list, .songs: if self.ready { self.start(message) } else { self.wanted = message }
            default: if self.ready { await self.act(message) }
            }
        }
    }

    func end() {
        Task { @MainActor [self] in
            self.over = true
            self.turn += 1
            self.stateChanges = nil
            self.queueChanges = nil
            self.clock?.invalidate()
            if self.ready { ApplicationMusicPlayer.shared.stop() }
        }
    }

    @MainActor private func start(_ message: SoundWire.Message) {
        turn += 1
        let mine = turn
        Task { @MainActor [self] in
            do {
                let (tracks, first) = try await Self.tracks(message)
                guard mine == self.turn else { return } // a newer wish, or the end
                guard !tracks.isEmpty else { self.tell(.problem("missing")); return }
                self.ids = tracks.map(\.id.rawValue)
                let player = ApplicationMusicPlayer.shared
                player.queue = ApplicationMusicPlayer.Queue(for: tracks, startingAt: tracks.first { $0.id.rawValue == first })
                self.queueChanges = player.queue.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.say(false) }
                try await player.play()
                if self.over { player.stop() } else { self.say(true) }
            } catch { if mine == self.turn { self.tell(.problem(Self.why(error))) } }
        }
    }

    private static func tracks(_ message: SoundWire.Message) async throws -> ([Track], String?) {
        func songs(_ ids: [String]) async throws -> [Track] {
            var found: [String: Song] = [:]
            for at in stride(from: 0, to: ids.count, by: 100) {
                let some = ids[at..<min(at + 100, ids.count)].map { MusicItemID($0) }
                for song in try await MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: some).response().items { found[song.id.rawValue] = song }
            }
            return ids.compactMap { found[$0] }.map { .song($0) }
        }
        func whole(_ first: MusicItemCollection<Track>?) async throws -> [Track] {
            guard var page = first else { return [] }
            var all = Array(page)
            while all.count < 500, let more = try await page.nextBatch() { all += Array(more); page = more }
            return all
        }
        switch message {
        case .songs(let ids, let start): return (try await songs(ids), start)
        case .list("song", let id, _): return (try await songs([id]), nil)
        case .list("album", let id, let start):
            var ask = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(id))
            ask.properties = [.tracks]
            return (try await whole(ask.response().items.first?.tracks), start)
        case .list(_, let id, let start):
            var ask = MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: MusicItemID(id))
            ask.properties = [.tracks]
            return (try await whole(ask.response().items.first?.tracks), start)
        default: return ([], nil)
        }
    }

    @MainActor private func act(_ message: SoundWire.Message) async {
        let player = ApplicationMusicPlayer.shared
        do {
            switch message {
            case .act("play"): try await player.play()
            case .act("pause"): player.pause()
            case .act("next"): try await player.skipToNextEntry()
            case .act("previous"): try await player.skipToPreviousEntry()
            case .seek(let ms): player.playbackTime = Double(ms) / 1000
            default: break
            }
            if over { player.stop() } else { say(true) }
        } catch { if !over { tell(.problem(Self.why(error))) } }
    }

    /// `always`: also when only the position is another one.
    private func say(_ always: Bool) {
        guard !over, ready else { return }
        let player = ApplicationMusicPlayer.shared
        var s = SoundState()
        s.playing = player.state.playbackStatus == .playing
        s.position = max(0, Int(player.playbackTime * 1000))
        s.count = ids.count
        if case .song(let song)? = player.queue.currentEntry?.item {
            s.id = song.id.rawValue
            s.duration = Int((song.duration ?? 0) * 1000)
            s.title = song.title
            s.artist = song.artistName
            s.album = song.albumTitle ?? ""
            s.index = ids.firstIndex(of: s.id) ?? 0
        }
        // the end of the list
        if !s.playing, player.state.playbackStatus == .stopped || (s.index == s.count - 1 && s.duration > 0 && s.position > s.duration - 1000) { s.position = 0 }
        switch player.state.audioVariant {
        case .lossless?: s.variant = "lossless"
        case .highResolutionLossless?: s.variant = "hires"
        case nil: s.variant = "unknown" // on macOS 27 the system never said
        default: s.variant = "lossy"
        }
        var same = s
        same.position = last?.position ?? 0
        guard always || same != last else { return }
        last = s
        tell(.state(s))
    }

    private static func why(_ error: Error) -> String {
        switch error {
        case MusicTokenRequestError.permissionDenied, MusicSubscription.Error.permissionDenied: return "permission"
        case MusicTokenRequestError.userNotSignedIn, MusicTokenRequestError.userTokenRevoked, MusicTokenRequestError.privacyAcknowledgementRequired,
             MusicSubscription.Error.privacyAcknowledgementRequired: return "login"
        case let e as MusicDataRequest.Error where e.status == 404: return "missing"
        case let e as MusicDataRequest.Error where e.status == 401 || e.status == 403: return "login"
        default: return "cannot"
        }
    }
}
#endif

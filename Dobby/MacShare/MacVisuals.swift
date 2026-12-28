#if os(macOS)
import Combine
import Foundation
import ImageIO
import IOKit.ps
import Network

/// #1099: music visuals drawn by the Mac for a paired TV. One more route of the share server
/// (`GET /v1/visuals`, an upgrade): the TV sends loudness levels, effects and textures, the Mac
/// answers each levels message with one picture of a video. The contract is MAC-SHARE-CONTRACT.md,
/// "Music visuals"; this file is its words and one session's life, VisualsDrawer.mm draws and encodes.
///
/// Everything from the network is taken as hostile: every length is checked before it is used, a
/// texture's name is one plain picture file name inside the session's own folder, and an effect's
/// text goes into projectM as text only. Nothing here logs anything.
enum VisualsWire {
    static let version = 1
    static let largest = 8 << 20
    static let levelBytes = 32
    static let bitrates = 8_000_000...40_000_000

    struct Offer: Equatable {
        var width: Int, height: Int, fps: Int, codecs: [String]

        /// The header's value for what will be sent.
        func answer(_ codec: String) -> String {
            "v=" + String(VisualsWire.version) + ";w=" + String(width) + ";h=" + String(height) + ";fps=" + String(fps) + ";codec=" + codec + ";words=1"
        }
    }

    enum Asked: Equatable { case offer(Offer), otherVersion, malformed }

    /// The TV's `X-Visuals`: what it takes, brought down to what the Mac draws (2560x1440 at 60/s).
    static func asked(_ header: String?) -> Asked {
        guard let header else { return .malformed }
        var fields: [String: String] = [:]
        for part in header.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { return .malformed }
            fields[pair[0].trimmingCharacters(in: .whitespaces)] = pair[1].trimmingCharacters(in: .whitespaces)
        }
        guard let v = fields["v"].flatMap(Int.init) else { return .malformed }
        guard v == version else { return .otherVersion }
        guard let w = fields["w"].flatMap(Int.init), let h = fields["h"].flatMap(Int.init), let fps = fields["fps"].flatMap(Int.init),
              (320...8192).contains(w), (180...8192).contains(h), (24...240).contains(fps) else { return .malformed }
        let codecs = (fields["codecs"] ?? "").split(separator: ",").map(String.init).filter { $0 == "hevc" || $0 == "h264" }
        guard !codecs.isEmpty else { return .malformed }
        let scale = min(1, 2560 / Double(w), 1440 / Double(h))
        func side(_ n: Int) -> Int { max(2, Int((Double(n) * scale).rounded()) & ~1) }
        return .offer(Offer(width: side(w), height: side(h), fps: min(fps, 60), codecs: codecs))
    }

    struct Malformed: Error {}

    enum Message: Equatable {
        case texture(String, Data)
        case effect(UInt32, Float, Data)
        case levels(UInt32, Data)
        case key
        case late(Int)
        case pulse(UInt8)
        case words(String)
    }

    private static func number(_ data: Data) -> UInt32 { data.reduce(0) { $0 << 8 | UInt32($1) } }
    private static func bytes(_ v: UInt32) -> Data { Data([UInt8(v >> 24), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)]) }

    /// Cuts the TV's bytes into messages: type (1), length (4, big endian), payload.
    struct Reader {
        private var buffer = Data()

        mutating func feed(_ data: Data) { buffer.append(data) }

        /// The next whole message; nil until more bytes are there. Unknown types are skipped; a payload
        /// over 8 MB, or one that does not fit its type, throws, and the connection ends.
        mutating func next() throws -> Message? {
            while buffer.count >= 5 {
                let start = buffer.startIndex
                let type = buffer[start], length = Int(number(buffer[start + 1..<start + 5]))
                guard length <= largest else { throw Malformed() }
                guard buffer.count >= 5 + length else { return nil }
                let payload = Data(buffer[start + 5..<start + 5 + length])
                buffer = buffer.count == 5 + length ? Data() : Data(buffer[(start + 5 + length)...])
                if let message = try VisualsWire.message(type, payload) { return message }
            }
            return nil
        }
    }

    static func message(_ type: UInt8, _ p: Data) throws -> Message? {
        switch type {
        case 1:
            guard let n = p.first.map(Int.init), n > 0, p.count > 1 + n, let name = String(data: p[1..<1 + n], encoding: .utf8) else { throw Malformed() }
            return .texture(name, Data(p[(1 + n)...]))
        case 2:
            guard p.count > 8, p.count <= 8 + 1 << 20 else { throw Malformed() }
            let blend = Float(bitPattern: number(p[4..<8]))
            guard blend.isFinite, (0...30).contains(blend) else { throw Malformed() }
            return .effect(number(p[0..<4]), blend, Data(p[8...]))
        case 3:
            guard p.count == 12 + levelBytes else { throw Malformed() }
            return .levels(number(p[0..<4]), Data(p[12...]))
        case 4:
            return .key
        case 5:
            guard p.count == 2 else { throw Malformed() }
            return .late(Int(number(p)))
        case 6:
            guard p.count == 1 else { throw Malformed() }
            return .pulse(p[p.startIndex])
        case 7:
            // #1109: one that is no line of text is left out, the connection stays
            guard p.count <= 500, let line = String(data: p, encoding: .utf8), !line.contains(where: \.isNewline) else { return nil }
            return .words(String(String.UnicodeScalarView(line.unicodeScalars.filter { $0.properties.generalCategory != .control })).trimmingCharacters(in: .whitespaces))
        default:
            return nil
        }
    }

    /// A texture's name as the TV may give it: one plain picture file name, nothing hidden, no path part.
    static func plainName(_ name: String) -> Bool {
        let kinds: Set = ["jpg", "jpeg", "dds", "png", "tga", "bmp", "dib"]
        return !name.hasPrefix(".") && name.utf8.count <= 200 && kinds.contains((name as NSString).pathExtension.lowercased())
            && !name.unicodeScalars.contains(where: { "/\\:".unicodeScalars.contains($0) || $0.value < 32 || $0.value == 127 })
    }

    static func picture(seq: UInt32, effect: UInt32, key: Bool, settings: Data, data: Data) -> Data {
        var out = Data(capacity: 16 + settings.count + data.count)
        out.append(129)
        out.append(bytes(UInt32(11 + settings.count + data.count)))
        out.append(bytes(seq))
        out.append(bytes(effect))
        out.append(key ? 1 : 0)
        out.append(bytes(UInt32(settings.count)).suffix(2))
        out.append(settings)
        out.append(data)
        return out
    }

    static func effect(_ id: UInt32, ok: Bool) -> Data { Data([130, 0, 0, 0, 5]) + bytes(id) + Data([ok ? 1 : 0]) }

    /// The next bitrate: down by a third when pictures had to be left out or the TV's p95 (ms from levels
    /// to picture) is late, up by a tenth of the most when the TV says it is well. p95 nil: no word from the TV.
    static func bitrate(_ now: Int, p95: Int?, leftOut: Int) -> Int {
        if leftOut > 2 || (p95 ?? 0) > 150 { return max(bitrates.lowerBound, now * 2 / 3) }
        if let p95, p95 <= 135, leftOut == 0 { return min(bitrates.upperBound, now + bitrates.upperBound / 10) }
        return now
    }
}

/// The route's owner: the menu switch, one session at a time.
final class MacVisuals: ObservableObject, MacShareVisuals {
    static let onKey = "macVisualsOn"
    static let shared = MacVisuals()

    @Published var on: Bool {
        didSet { UserDefaults.standard.set(on, forKey: Self.onKey); if !on { stop() } }
    }
    private let refusal: () -> String?
    private let awake: (Bool) -> Void
    private let folder: URL
    private let lock = NSLock()
    /// The one session, from its request until everything it had is freed.
    private var session: VisualsSession?

    init(refusal: @escaping () -> String? = MacVisuals.refusal, awake: @escaping (Bool) -> Void = MacVisuals.holdAwake,
         folder: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("eu.illegible.dobbyios.visuals", isDirectory: true)) {
        on = UserDefaults.standard.object(forKey: Self.onKey) as? Bool ?? true
        self.refusal = refusal
        self.awake = awake
        self.folder = folder
    }

    /// Why the Mac does not draw now: the switch is off, or it runs on its battery.
    static func refusal() -> String? {
        if !(UserDefaults.standard.object(forKey: onKey) as? Bool ?? true) { return "off" }
        let source = IOPSCopyPowerSourcesInfo().map { $0.takeRetainedValue() }
        let kind = source.flatMap { IOPSGetProvidingPowerSourceType($0) }.map { $0.takeUnretainedValue() as String }
        return kind == kIOPMBatteryPowerKey ? "battery" : nil
    }

    private static var activity: NSObjectProtocol?
    /// Out of App Nap and no idle sleep while drawing; the display may sleep. Called on one session's work queue.
    static func holdAwake(_ on: Bool) {
        if let held = activity { ProcessInfo.processInfo.endActivity(held); activity = nil }
        if on { activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Drawing music visuals for a TV") }
    }

    var busy: Bool { lock.withLock { session != nil } }

    /// On the server's queue: the key is right and the route is ours.
    func take(_ connection: NWConnection, _ request: MacShare.Request, _ rest: Data, on queue: DispatchQueue) {
        guard request.headers["upgrade"]?.lowercased() == "dobby-visuals",
              request.headers["connection"]?.lowercased().contains("upgrade") == true else { refuse(connection, 400); return }
        let offer: VisualsWire.Offer
        switch VisualsWire.asked(request.headers["x-visuals"]) {
        case .malformed: refuse(connection, 400); return
        case .otherVersion: refuse(connection, 409, "cannot"); return
        case .offer(let o): offer = o
        }
        if let why = refusal() { refuse(connection, 409, why); return }
        let session = VisualsSession(connection, offer, folder: folder, queue: queue, awake: awake, refusal: refusal) { [weak self] ended in
            self?.lock.withLock { if self?.session === ended { self?.session = nil } }
        }
        let free = lock.withLock { () -> Bool in
            guard self.session == nil else { return false }
            self.session = session
            return true
        }
        guard free else { refuse(connection, 409, "busy"); return }
        session.open(rest)
    }

    func stop() { lock.withLock { session }?.stop() }

    private func refuse(_ connection: NWConnection, _ status: Int, _ why: String? = nil) { Self.refuse(connection, status, why) }

    fileprivate static func refuse(_ connection: NWConnection, _ status: Int, _ why: String?) {
        var answer = MacShare.Answer(status: status)
        if let why {
            answer.body = Data(("{\"why\":\"" + why + "\"}").utf8)
            answer.headers = [("Content-Type", "application/json")]
        }
        connection.send(content: MacShare.head(answer) + answer.body, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }
}

/// One TV's session. Its state lives on the server's queue; opening, textures, effects and the
/// freeing go through `work`, so a slow one never holds a picture back.
private final class VisualsSession {
    private let connection: NWConnection, offer: VisualsWire.Offer, folder: URL, queue: DispatchQueue
    private let awake: (Bool) -> Void, refusal: () -> String?, freed: (VisualsSession) -> Void
    private let work = DispatchQueue(label: "mac-visuals", qos: .userInitiated)
    private var drawer: VisualsDrawer?
    private var reader = VisualsWire.Reader()
    private var over = false
    /// Messages waiting for the one send in flight (#742: never a second one), and their bytes with it.
    private var waiting: [Data] = [], sending = false, unsent = 0
    private var clock: DispatchSourceTimer?, ticks = 0, heard = DispatchTime.now()
    private var bitrate = VisualsWire.bitrates.upperBound, leftOut = 0
    // on `work`
    private var textures = 0, textureBytes = 0

    init(_ connection: NWConnection, _ offer: VisualsWire.Offer, folder: URL, queue: DispatchQueue, awake: @escaping (Bool) -> Void,
         refusal: @escaping () -> String?, freed: @escaping (VisualsSession) -> Void) {
        self.connection = connection; self.offer = offer; self.folder = folder; self.queue = queue
        self.awake = awake; self.refusal = refusal; self.freed = freed
    }

    func stop() { queue.async { self.end() } }

    func open(_ rest: Data) {
        work.async {
            try? FileManager.default.removeItem(at: self.folder)
            try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
            var made: (VisualsDrawer, String)?
            for codec in self.offer.codecs where made == nil {
                made = VisualsDrawer(width: Int32(self.offer.width), height: Int32(self.offer.height), fps: Int32(self.offer.fps), hevc: codec == "hevc",
                                     bitrate: Int32(self.bitrate), textures: self.folder.path).map { ($0, codec) }
            }
            if made != nil { self.awake(true) }
            self.queue.async { self.opened(made, rest) }
        }
    }

    private func opened(_ made: (VisualsDrawer, String)?, _ rest: Data) {
        guard let (drawer, codec) = made else {
            if !over { over = true; MacVisuals.refuse(connection, 409, "cannot"); free(nil) }
            return
        }
        guard !over else { free(drawer); return }
        self.drawer = drawer
        drawer.picture = { [weak self] seq, effect, key, settings, data in
            let message = VisualsWire.picture(seq: seq, effect: effect, key: key, settings: settings, data: data)
            self?.queue.async { self?.send(message) }
        }
        drawer.effect = { [weak self] id, ok in self?.queue.async { self?.send(VisualsWire.effect(id, ok: ok)) } }
        drawer.failed = { [weak self] in self?.stop() }
        let head = ["HTTP/1.1 101 Switching Protocols", "Connection: Upgrade", "Upgrade: dobby-visuals", "X-Visuals: " + offer.answer(codec), "", ""]
        send(Data(head.joined(separator: "\r\n").utf8))
        let clock = DispatchSource.makeTimerSource(queue: queue)
        clock.schedule(deadline: .now() + 0.5, repeating: 0.5)
        clock.setEventHandler { [weak self] in self?.tick() }
        clock.resume()
        self.clock = clock
        heard = .now()
        reader.feed(rest)
        listen()
    }

    /// Reads what is there, then the next bytes.
    private func listen() {
        do {
            while !over, let message = try reader.next() { took(message) }
        } catch { end(); return }
        guard !over else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { [self] data, _, last, error in
            if let data, !data.isEmpty { heard = .now(); reader.feed(data) }
            if last || error != nil { end() } else { listen() }
        }
    }

    private func took(_ message: VisualsWire.Message) {
        guard let drawer else { return }
        switch message {
        case .texture(let name, let data): work.async { self.keep(name, data) }
        case .effect(let id, let blend, let text): work.async { drawer.load(text, effect: id, blend: blend) } // behind the textures
        case .levels(let seq, let levels):
            let tcp = connection.metadata(definition: NWProtocolTCP.definition) as? NWProtocolTCP.Metadata
            drawer.levels(levels, seq: seq, unsent: unsent + Int(tcp?.availableSendBuffer ?? 0))
        case .key: drawer.wantKey()
        case .late(let p95): pace(p95)
        case .pulse(let hard): drawer.pulse(Float(hard) / 255)
        case .words(let line): drawer.words(line)
        }
    }

    /// A texture into the session's folder, on `work`. One that is refused is left out; the effect draws without it.
    private func keep(_ name: String, _ data: Data) {
        guard VisualsWire.plainName(name), textures < 1000, textureBytes + data.count <= 256 << 20,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let about = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = about[kCGImagePropertyPixelWidth] as? Int, let h = about[kCGImagePropertyPixelHeight] as? Int,
              (1...4096).contains(w), (1...4096).contains(h) else { return }
        textures += 1
        textureBytes += data.count
        try? data.write(to: folder.appendingPathComponent(name, isDirectory: false))
    }

    private func pace(_ p95: Int?) {
        guard let drawer else { return }
        let missed = drawer.leftOut - leftOut
        let next = VisualsWire.bitrate(bitrate, p95: p95, leftOut: missed)
        if p95 != nil || missed > 2 { leftOut += missed }
        if next != bitrate { bitrate = next; drawer.setBitrate(Int32(next)) }
    }

    /// Twice a second. A TV that lost its power never closes: 3 s without a byte end the session.
    private func tick() {
        ticks += 1
        if DispatchTime.now().uptimeNanoseconds - heard.uptimeNanoseconds > 3_000_000_000 || (ticks % 4 == 0 && refusal() != nil) { end(); return }
        pace(nil)
    }

    private func send(_ message: Data) {
        guard !over else { return }
        waiting.append(message)
        unsent += message.count
        next()
    }

    private func next() {
        guard !sending, !over, !waiting.isEmpty else { return }
        sending = true
        let message = waiting.removeFirst()
        connection.send(content: message, isComplete: true, completion: .contentProcessed { [self] error in
            sending = false
            unsent -= message.count
            if error != nil { end() } else { next() }
        })
    }

    /// The end, once: the connection, then everything the session had.
    private func end() {
        guard !over else { return }
        over = true
        waiting = []
        clock?.cancel()
        clock = nil
        connection.cancel()
        if let drawer { self.drawer = nil; free(drawer) } // still opening: opened() frees
    }

    private func free(_ drawer: VisualsDrawer?) {
        work.async { [self] in
            if let drawer { drawer.close(); awake(false) }
            try? FileManager.default.removeItem(at: folder)
            freed(self)
        }
    }
}
#endif

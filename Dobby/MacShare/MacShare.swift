#if os(macOS)
import Combine
import Foundation
import IOKit.ps
import Network
import os
import Security

/// #709 Mac share: the Mac app serves its finished video downloads (Documents/Offline, OfflineStore)
/// and their subtitle sidecars to Dobby on a TV over the home network, so a big film plays from the
/// Mac's disk instead of the remote source. HTTP/1.1 with Range, one request per connection, every
/// request carrying the share key in a header. Advertised over DNS-SD; the key reaches a TV only
/// through the TV link pairing (TvLink): the Mac announces its port and key to every TV it holds a
/// link token for. The contract the TV follows is MAC-SHARE-CONTRACT.md at the repository root.
///
/// What is served comes from index.json, never from the request path: only a complete video entry's
/// file and its subtitle files, each a regular file directly inside its Offline/<id>/ folder after
/// symlinks are resolved. Nothing here logs or shows an address, port, key or token: the one Logger
/// takes plain literals only and the module has no string interpolation (guarded in run-checks.sh).
enum MacShare {
    static let serviceType = "_dobby-share._tcp"
    /// UserDefaults key of the macOS menu toggle; sharing is on until the owner turns it off.
    static let onKey = "macShareOn"

    fileprivate static let log = Logger(subsystem: "eu.illegible.dobbyios", category: "mac-share")
    private static let session = URLSession(configuration: .ephemeral)

    /// A fresh share key, the TV link token's shape (TvLink.isToken): 64 lower-case hex digits.
    static func newKey() -> String? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Equal without an early exit on the first differing byte.
    static func sameKey(_ given: String, _ key: String) -> Bool {
        let a = Array(given.utf8), b = Array(key.utf8)
        guard a.count == b.count, !b.isEmpty else { return false }
        return zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    // MARK: Range

    enum Span: Equatable { case whole, part(UInt64, UInt64), unsatisfiable }

    /// RFC 9110 single byte range: "bytes=a-b", "bytes=a-" and the suffix "bytes=-n". A header that
    /// does not parse, a multi-range or a last before first is ignored (the whole file); a first at or
    /// past the end, a zero suffix or any range of an empty file is unsatisfiable (416).
    static func span(_ header: String?, size: UInt64) -> Span {
        guard let header, header.hasPrefix("bytes=") else { return .whole }
        let spec = header.dropFirst(6).trimmingCharacters(in: .whitespaces)
        guard !spec.contains(","), let dash = spec.firstIndex(of: "-") else { return .whole }
        func number(_ s: Substring) -> UInt64? {
            s.isEmpty || !s.utf8.allSatisfy({ (48...57).contains($0) }) ? nil : UInt64(s)
        }
        let first = spec[..<dash], last = spec[spec.index(after: dash)...]
        if first.isEmpty {
            guard let n = number(last) else { return .whole }
            guard n > 0, size > 0 else { return .unsatisfiable }
            return .part(size - min(n, size), size - 1)
        }
        guard let start = number(first) else { return .whole }
        var end = UInt64.max
        if !last.isEmpty {
            guard let e = number(last), e >= start else { return .whole }
            end = e
        }
        guard start < size else { return .unsatisfiable }
        return .part(start, min(end, size - 1))
    }

    // MARK: Request and answer

    struct Request: Equatable {
        let method: String
        let target: String
        let headers: [String: String]
    }

    /// The request head (everything before the blank line). nil for anything that is not
    /// "METHOD /target HTTP/1.x" followed by name: value lines, an empty head included.
    static func request(_ head: Data) -> Request? {
        guard let text = String(data: head, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[1].hasPrefix("/"), parts[2].hasPrefix("HTTP/1.") else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return Request(method: String(parts[0]), target: String(parts[1]), headers: headers)
    }

    struct Answer {
        var status: Int
        var headers: [(String, String)] = []
        var body = Data()
        /// The file bytes to send after the head: offset and length.
        var file: (url: URL, offset: UInt64, length: UInt64)?
    }

    static let listPath = "/v1/share/list"
    static let filePrefix = "/v1/share/file/"
    /// #1099: an upgrade; answer() says 101 and the server hands the connection to its `visuals` (MacVisuals.swift).
    static let visualsPath = "/v1/visuals"
    /// #1112: the same for the sound of the Mac's music (MacSound.swift).
    static let soundPath = "/v1/sound"

    /// The whole server, minus the socket: method, key, route, then the file's span.
    static func answer(_ request: Request?, key: String, root: URL) -> Answer {
        guard let request else { return Answer(status: 400) }
        guard request.method == "GET" || request.method == "HEAD" else {
            return Answer(status: 405, headers: [("Allow", "GET, HEAD")])
        }
        guard let given = request.headers["x-dobby-share"], sameKey(given, key) else { return Answer(status: 401) }
        var answer = route(request, root: root)
        if request.method == "HEAD" { answer.body = Data(); answer.file = nil }
        return answer
    }

    private static func route(_ request: Request, root: URL) -> Answer {
        let path = request.target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]
        if path == listPath {
            let body = (try? JSONSerialization.data(withJSONObject: ["items": items(root).map(\.json)], options: [.sortedKeys])) ?? Data()
            return Answer(status: 200, headers: [("Content-Type", "application/json"), ("Content-Length", String(body.count)),
                                                 ("Cache-Control", "no-store")], body: body)
        }
        if path == visualsPath || path == soundPath, request.method == "GET" { return Answer(status: 101) }
        guard path.hasPrefix(filePrefix) else { return Answer(status: 404) }
        let segments = path.dropFirst(filePrefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count == 2, let id = segments[0].removingPercentEncoding, let name = segments[1].removingPercentEncoding,
              let item = items(root).first(where: { $0.id == id }),
              let file = ([item.video] + item.subs.map(\.file)).first(where: { $0.lastPathComponent == name }),
              let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(UInt64.init) else {
            return Answer(status: 404)
        }
        var headers = [("Content-Type", mime(file)), ("Accept-Ranges", "bytes")]
        switch span(request.headers["range"], size: size) {
        case .whole:
            headers.append(("Content-Length", String(size)))
            return Answer(status: 200, headers: headers, file: (file, 0, size))
        case .part(let first, let last):
            headers += [("Content-Range", "bytes " + String(first) + "-" + String(last) + "/" + String(size)),
                        ("Content-Length", String(last - first + 1))]
            return Answer(status: 206, headers: headers, file: (file, first, last - first + 1))
        case .unsatisfiable:
            return Answer(status: 416, headers: [("Content-Range", "bytes */" + String(size))])
        }
    }

    /// The status line and headers. Every answer closes its connection; an answer with no file and no
    /// body says Content-Length 0.
    static func head(_ answer: Answer) -> Data {
        var lines = ["HTTP/1.1 " + String(answer.status) + " " + reason(answer.status)]
        lines += answer.headers.map { $0.0 + ": " + $0.1 }
        if !answer.headers.contains(where: { $0.0 == "Content-Length" }) { lines.append("Content-Length: " + String(answer.body.count)) }
        lines += ["Connection: close", "", ""]
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 206: return "Partial Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 409: return "Conflict"
        case 416: return "Range Not Satisfiable"
        default: return "Error"
        }
    }

    static func mime(_ file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "mp4", "m4v": return "video/mp4"
        case "mkv": return "video/x-matroska"
        case "webm": return "video/webm"
        case "mov": return "video/quicktime"
        case "ts": return "video/mp2t"
        case "srt": return "application/x-subrip"
        case "vtt": return "text/vtt"
        case "ass", "ssa": return "text/x-ssa"
        default: return "application/octet-stream"
        }
    }

    // MARK: Listing

    struct Item {
        let id: String
        let title: String
        let video: URL
        let subs: [(file: URL, lang: String, label: String)]

        var json: [String: Any] {
            func file(_ url: URL) -> [String: Any] {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                return ["url": MacShare.fileURL(id, url), "mime": MacShare.mime(url), "size": size]
            }
            var video = file(self.video)
            video["id"] = id
            video["title"] = title
            video["subs"] = subs.map { s -> [String: Any] in
                var row = file(s.file)
                row["lang"] = s.lang
                row["label"] = s.label
                return row
            }
            return video
        }
    }

    /// The path of a shared file: the id and the file name, each percent-encoded as one segment.
    static func fileURL(_ id: String, _ file: URL) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func segment(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" }
        return filePrefix + segment(id) + "/" + segment(file.lastPathComponent)
    }

    /// OfflineStore's index.json entry, the fields the share reads (its Entry is private to it).
    private struct Stored: Decodable {
        struct Sub: Decodable { let path: String; let lang: String; let label: String }
        let videoId: String
        let kind: String
        let title: String
        let path: String?
        let subs: [Sub]
        let status: String
    }

    /// Finished videos only: kind video, status complete, a file on disk. A download in flight (its
    /// bytes still in the session's own temp file), a failed one or a book is not listed. Read from
    /// disk on every request, so the share needs nothing from the main actor.
    static func items(_ root: URL) -> [Item] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("index.json")),
              let index = try? JSONDecoder().decode([String: Stored].self, from: data) else { return [] }
        return index.values.compactMap { e -> Item? in
            guard e.kind == "video", e.status == "complete", let path = e.path,
                  let video = inside(root, id: e.videoId, path) else { return nil }
            let subs = e.subs.compactMap { s in inside(root, id: e.videoId, s.path).map { (file: $0, lang: s.lang, label: s.label) } }
            return Item(id: e.videoId, title: e.title, video: video, subs: subs)
        }.sorted { $0.id < $1.id }
    }

    /// The stored path re-anchored onto the current container (#125), only when it is a regular file
    /// directly inside Offline/<id>/ with symlinks resolved, and <id> is a single folder under root.
    static func inside(_ root: URL, id: String, _ stored: String) -> URL? {
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let folder = base.appendingPathComponent(id, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let file = URL(fileURLWithPath: anchorOfflinePath(stored, root: root)).resolvingSymlinksInPath().standardizedFileURL
        guard !id.isEmpty, !id.contains("/"), folder.deletingLastPathComponent().path == base.path,
              file.deletingLastPathComponent().path == folder.path,
              (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return file
    }

    // MARK: Announce

    /// POST /v1/share on a paired TV with its link token: the Mac's share port, key and DNS-SD name.
    /// The TV takes the Mac's address from the connection. The HTTP status, nil when the TV did not
    /// answer; a 401 means the TV forgot this device (TvLink.answered drops the token).
    static func announce(at: TvLink.Address, token: String, port: UInt16, key: String, service: String?) async -> Int? {
        guard TvLink.isToken(token), TvLink.isToken(key), let url = TvLink.url(at, path: "/v1/share") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue(token, forHTTPHeaderField: "X-Dobby-Link")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["port": Int(port), "key": key]
        if let service { body["service"] = service }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        return http.statusCode
    }
}

/// #1099, #1112: what the visuals and the sound share: the question for an upgrade, the refusal, the battery.
extension MacShare {
    static func upgrades(_ request: Request, to name: String) -> Bool {
        request.headers["upgrade"]?.lowercased() == name && request.headers["connection"]?.lowercased().contains("upgrade") == true
    }

    static func refuse(_ connection: NWConnection, _ status: Int, _ why: String? = nil) {
        var answer = Answer(status: status)
        if let why {
            answer.body = Data(("{\"why\":\"" + why + "\"}").utf8)
            answer.headers = [("Content-Type", "application/json")]
        }
        connection.send(content: head(answer) + answer.body, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }

    static func onBattery() -> Bool {
        let source = IOPSCopyPowerSourcesInfo().map { $0.takeRetainedValue() }
        let kind = source.flatMap { IOPSGetProvidingPowerSourceType($0) }.map { $0.takeUnretainedValue() as String }
        return kind == kIOPMBatteryPowerKey
    }
}

/// Cuts the bytes of an upgraded connection into messages: type (1), length (4, big endian), payload.
struct MacShareFrames {
    struct TooLarge: Error {}
    let largest: Int
    private var buffer = Data()

    init(largest: Int) { self.largest = largest }

    mutating func feed(_ data: Data) { buffer.append(data) }

    /// The next whole message; nil until more bytes are there. A payload over the largest throws before it has come.
    mutating func next() throws -> (UInt8, Data)? {
        guard buffer.count >= 5 else { return nil }
        let start = buffer.startIndex
        let type = buffer[start], length = Int(buffer[start + 1..<start + 5].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        guard length <= largest else { throw TooLarge() }
        guard buffer.count >= 5 + length else { return nil }
        let payload = Data(buffer[start + 5..<start + 5 + length])
        buffer = buffer.count == 5 + length ? Data() : Data(buffer[(start + 5 + length)...])
        return (type, payload)
    }
}

/// #1099: what takes a connection whose request asked for an upgrade, key already checked.
protocol MacShareUpgrade: AnyObject {
    /// On the server's queue, which the connection runs on. `rest`: bytes that came behind the head.
    func take(_ connection: NWConnection, _ request: MacShare.Request, _ rest: Data, on queue: DispatchQueue)
    func stop()
}

/// The listener. One request per connection; a file body goes out in 4 MiB reads, one send handed to
/// the connection at a time, the next read once that one is taken. #742: under a network content
/// filter a second send in flight is reported taken before the reader has it, so a pipelined pump
/// read the whole file into memory and pinned the connection's thread in the filter; with one send
/// in flight the completion waits for the socket, so a slow reader holds back the disk reads and a
/// body never buffers past one chunk.
/// From start() to stop() the app is out of App Nap, so a backgrounded app answers a TV's next request
/// (a seek is a new connection) at full speed; while any file body is in flight the Mac does not
/// idle-sleep either (`awake(true)`), and that hold ends with the last body.
final class MacShareServer {
    let key: String
    private let root: URL
    private let advertise: Bool
    private let awake: (Bool) -> Void
    private let queue = DispatchQueue(label: "mac-share", qos: .userInitiated)
    private var listener: NWListener?
    /// #739: App Nap off while the listener runs (throttled timers, I/O and CPU slowed a TV's start,
    /// seeks and stream when the app sat in the background). Idle sleep stays allowed here.
    private var napHold: NSObjectProtocol?
    /// The connections sending a file body; the Mac is held awake while this is not empty.
    private var streaming: [ObjectIdentifier: NWConnection] = [:]
    /// On the server's queue once the listener is up: its port, then the DNS-SD name when registered.
    var ready: ((UInt16, String?) -> Void)?
    /// Set before start(); without one the route is a 404.
    weak var visuals: MacShareUpgrade?
    /// #1112
    weak var sound: MacShareUpgrade?

    init(root: URL, key: String, advertise: Bool = true, awake: @escaping (Bool) -> Void = MacShareServer.holdAwake) {
        self.root = root
        self.key = key
        self.advertise = advertise
        self.awake = awake
    }

    private static var activity: NSObjectProtocol?
    static func holdAwake(_ on: Bool) {
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Sharing a download with a TV")
        } else if !on, let held = activity {
            ProcessInfo.processInfo.endActivity(held)
            activity = nil
        }
    }

    func start() throws {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true // #1099: a picture's last bytes do not wait for the TV's acknowledgement
        let listener = try NWListener(using: NWParameters(tls: nil, tcp: tcp))
        if advertise { listener.service = NWListener.Service(type: MacShare.serviceType) }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .ready:
                if self?.advertise == false, let port = listener?.port?.rawValue { self?.ready?(port, nil) }
            case .failed:
                MacShare.log.error("mac share listener failed")
                listener?.cancel()
            default:
                break
            }
        }
        listener.serviceRegistrationUpdateHandler = { [weak self, weak listener] change in
            if case .add(.service(let name, _, _, _)) = change, let port = listener?.port?.rawValue { self?.ready?(port, name) }
        }
        listener.start(queue: queue)
        self.listener = listener
        if napHold == nil {
            napHold = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Sharing downloads with a TV")
        }
    }

    /// Stops listening and cuts every file body in flight, which ends the awake hold; App Nap may
    /// come back.
    func stop() {
        visuals?.stop()
        sound?.stop()
        listener?.cancel()
        listener = nil
        if let held = napHold {
            ProcessInfo.processInfo.endActivity(held)
            napHold = nil
        }
        queue.async {
            let cut = self.streaming.values
            self.streaming = [:]
            cut.forEach { $0.cancel() }
            if !cut.isEmpty { self.awake(false) }
        }
    }

    /// A connection's head state, for the 10 s guard that closes one that never sent a head.
    private final class Pending { var heard = false }

    private func accept(_ connection: NWConnection) {
        let pending = Pending()
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { [weak connection] in
            if !pending.heard { connection?.cancel() }
        }
        read(connection, Data(), pending)
    }

    private func read(_ connection: NWConnection, _ buffer: Data, _ pending: Pending) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, end, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            if let blank = buffer.range(of: Data("\r\n\r\n".utf8)) {
                pending.heard = true
                let request = MacShare.request(buffer[..<blank.lowerBound])
                let answer = MacShare.answer(request, key: self.key, root: self.root)
                guard answer.status == 101 else { self.respond(connection, answer); return }
                guard let request, let taker = request.target.hasPrefix(MacShare.soundPath) ? self.sound : self.visuals else { self.respond(connection, MacShare.Answer(status: 404)); return }
                taker.take(connection, request, Data(buffer[blank.upperBound...]), on: self.queue)
            } else if buffer.count > 16384 {
                pending.heard = true
                self.respond(connection, MacShare.Answer(status: 400))
            } else if end || error != nil {
                connection.cancel()
            } else {
                self.read(connection, buffer, pending)
            }
        }
    }

    /// One file body in flight: the bytes not yet read and whether it is over (the handle closes once).
    private final class Body {
        let handle: FileHandle
        var left: UInt64
        var over = false
        init(_ handle: FileHandle, _ left: UInt64) { self.handle = handle; self.left = left }
    }
    private static let chunk = 4 << 20

    private func respond(_ connection: NWConnection, _ answer: MacShare.Answer) {
        var handle: FileHandle?
        if let file = answer.file, file.length > 0 {
            handle = try? FileHandle(forReadingFrom: file.url)
            do { try handle?.seek(toOffset: file.offset) } catch { handle = nil }
            guard handle != nil else { send(connection, MacShare.Answer(status: 404)); return }
        }
        guard let handle, let length = answer.file?.length else { send(connection, answer); return }
        streaming[ObjectIdentifier(connection)] = connection
        if streaming.count == 1 { awake(true) }
        let body = Body(handle, length)
        connection.send(content: MacShare.head(answer), completion: .contentProcessed { error in
            if error != nil { self.ended(connection, body) } else { self.pump(connection, body) }
        })
    }

    /// A head and its small body, then the close.
    private func send(_ connection: NWConnection, _ answer: MacShare.Answer) {
        connection.send(content: MacShare.head(answer) + answer.body, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }

    /// Reads one chunk and hands it over; its completion reads the next. The last chunk carries the
    /// final message and its completion ends the body. Every send is complete: an incomplete one is
    /// held back by the connection and the body stalls. #742: never a second send in flight (a
    /// network content filter reports queued sends taken early, and the pump ran unbounded).
    private func pump(_ connection: NWConnection, _ body: Body) {
        guard !body.over, body.left > 0 else { return }
        guard let chunk = try? body.handle.read(upToCount: Int(min(body.left, UInt64(Self.chunk)))), !chunk.isEmpty else {
            ended(connection, body); return
        }
        body.left -= UInt64(chunk.count)
        let last = body.left == 0
        connection.send(content: chunk, contentContext: last ? .finalMessage : .defaultMessage, isComplete: true,
                        completion: .contentProcessed { error in
            if error != nil || last { self.ended(connection, body) } else { self.pump(connection, body) }
        })
    }

    /// A file body is over: its last byte, a send error, a file that came up short, or stop().
    /// Only the first call counts (later chunks of a failed body call back too). The hold ends with
    /// the last body still streaming; one stop() already cut is not counted twice.
    private func ended(_ connection: NWConnection, _ body: Body) {
        guard !body.over else { return }
        body.over = true
        try? body.handle.close()
        connection.cancel()
        if streaming.removeValue(forKey: ObjectIdentifier(connection)) != nil, streaming.isEmpty { awake(false) }
    }
}

/// Which TVs on the network heard the announce, and with which token. A token that could not be told is asked for again
/// when the list of TVs changes, never by itself.
struct MacShareTold {
    private var tokens: [String: String] = [:]

    /// The TVs to tell now, each counted as told at once: a second call for the same reason finds nothing.
    mutating func due(_ tvs: [String], token: (String) -> String?) -> [(tv: String, token: String)] {
        tokens = tokens.filter { tvs.contains($0.key) }
        return tvs.compactMap { tv in
            guard tokens[tv] == nil, let token = token(tv) else { return nil }
            tokens[tv] = token
            return (tv, token)
        }
    }

    mutating func forget(_ tv: String) { tokens[tv] = nil }

    /// #1146: the TV was paired anew while an announce with its old token was on the way: that answer says nothing now.
    func replaced(_ tv: String, _ token: String) -> Bool { tokens[tv].map { $0 != token } ?? false }
}

/// The app side: the menu toggle, the server over Documents/Offline, and the announce to every TV
/// that shows up on the network and has a saved link token. A key lives for one run of the server;
/// a TV that shows up later (a TV advertises only while Dobby is in front) is announced to then.
/// #741: a new listener (a new port and key) announces again from `ready`, and so does a change of
/// the Mac's own network path (cable to Wi-Fi gives the Mac a new address, which the TV reads from
/// the announce's connection), so a TV playing from the share can move to the new address.
final class MacShareHost: ObservableObject {
    static let shared = MacShareHost()

    @Published var on: Bool {
        didSet { UserDefaults.standard.set(on, forKey: MacShare.onKey); apply() }
    }
    /// #1099: set once at launch, before start().
    weak var visuals: MacShareUpgrade?
    /// #1112
    weak var sound: MacShareUpgrade?
    private var server: MacShareServer?
    private var share: (port: UInt16, service: String?)?
    private let browser = TvLinkBrowser()
    private var watch: AnyCancellable?
    private var announced = MacShareTold()
    private var network: NWPathMonitor?
    private var path: NWPath?

    private init() {
        on = UserDefaults.standard.object(forKey: MacShare.onKey) as? Bool ?? true
    }

    func start() { apply() }

    private func apply() {
        server?.stop()
        server = nil
        share = nil
        announced = MacShareTold()
        watch = nil
        browser.stop()
        network?.cancel()
        network = nil
        path = nil
        guard on else { return }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let key = MacShare.newKey() else { MacShare.log.error("mac share key unavailable"); return }
        let server = MacShareServer(root: docs.appendingPathComponent("Offline", isDirectory: true), key: key)
        server.visuals = visuals
        server.sound = sound
        server.ready = { [weak self, weak server] port, service in
            DispatchQueue.main.async {
                guard let self, let server, self.server === server else { return }
                self.share = (port, service)
                self.announced = MacShareTold()
                self.announce(self.browser.tvs)
            }
        }
        do { try server.start() } catch { MacShare.log.error("mac share listener refused"); return }
        self.server = server
        watch = browser.$tvs.sink { [weak self] tvs in self?.announce(tvs) }
        browser.start()
        let network = NWPathMonitor()
        network.pathUpdateHandler = { [weak self] now in self?.moved(now) }
        network.start(queue: .main)
        self.network = network
    }

    /// #741: every TV hears the announce again once the Mac's path changes (the first update is the
    /// path the listener started on).
    private func moved(_ now: NWPath) {
        defer { path = now }
        guard let was = path, was != now else { return }
        announced = MacShareTold()
        announce(browser.tvs)
    }

    /// #1146: a pairing settled (its token is saved): the TV hears of the share now, not when it shows up the next time. One that
    /// this browser has not seen yet hears it when it has, and without a listener `ready` tells it.
    func paired(_ tv: String) {
        announced.forget(tv)
        announce(browser.tvs)
    }

    private func announce(_ tvs: [TvLinkBrowser.Tv]) {
        guard let share, let key = server?.key else { return }
        let due = announced.due(tvs.map(\.name)) { name in
            guard case .token(let token, _) = TvLink.saved(TvLink.store.read(name), key: TvLink.store.readKey(name)) else { return nil }
            return token
        }
        for (name, token) in due {
            guard let tv = tvs.first(where: { $0.name == name }) else { continue }
            Task { @MainActor in
                var status: Int?
                if let at = await TvLink.resolve(tv.endpoint) {
                    status = await MacShare.announce(at: at, token: token, port: share.port, key: key, service: share.service)
                }
                guard !self.announced.replaced(name, token) else { return }
                guard let status else { self.announced.forget(name); return }
                _ = TvLink.answered(status, tv: name, store: TvLink.store)
            }
        }
    }
}
#endif

#if os(macOS)
import Foundation
import OSLog

/// #488: the Mac's Settings > Diagnostics recorder, the APK's DiagRecorder (#387) for the DMG build. Start writes a
/// short device header, then this process's unified log (OSLogStore, read once a second) and the page's console lines
/// (BridgeInjection's console hook, posted only while recording); every line is redacted (DiagReport.redact) before it
/// is written. Stop packs the file to gzip and PUTs it to the update host's report drop box under the update token,
/// both taken from the build's own update settings (AppConfig.macUpdateConfig); a build with none fails the send.
/// Send retries a failed send. The page reads the state through window.Dobby.diagnosticsState, pushed by `push`.
///
/// All state lives on one serial queue. A packed report left by an earlier run reads as failed, so Send retries it.
final class DiagRecorder {
    typealias LogLine = (date: Date, line: String)
    /// Lines of this process's log after the given date, oldest first.
    typealias LogSource = (Date) -> [LogLine]
    /// Sends the gzip body named hex; answers the HTTP status, 0 when nothing was sent.
    typealias Uploader = (_ gz: Data, _ hex: String, _ done: @escaping (Int) -> Void) -> Void

    static let shared = DiagRecorder(dir: defaultDir(), logSource: osLogLines, uploader: updateHostUploader,
                                     header: deviceHeader, tickSeconds: 1)

    static let raw = "report.log"

    /// Receives the state JSON for window.Dobby._setDiagnostics, on any thread.
    var push: ((String) -> Void)? { didSet { repush() } }

    /// Re-sends the state, for a page that just attached.
    func repush() { q.async { self.publish() } }

    private let q = DispatchQueue(label: "dobby.diagnostics")
    private let dir: URL
    private let now: () -> Date
    private let logSource: LogSource
    private let uploader: Uploader
    private let header: () -> [String]
    private let tickSeconds: Double?

    private var state = "idle"
    private var startedAt: Int64 = 0
    private var bytes: Int64 = 0
    private var finishedAt: Int64 = 0
    private var out: FileHandle?
    private var lastLog = Date.distantPast
    private var timer: DispatchSourceTimer?
    private let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        return f
    }()

    /// tickSeconds nil: no timer; the owner calls tick() (Tests/DiagRecorderCheck.swift).
    init(dir: URL, now: @escaping () -> Date = Date.init, logSource: @escaping LogSource,
         uploader: @escaping Uploader, header: @escaping () -> [String], tickSeconds: Double?) {
        self.dir = dir
        self.now = now
        self.logSource = logSource
        self.uploader = uploader
        self.header = header
        self.tickSeconds = tickSeconds
        q.async { if self.packed() != nil { self.state = "failed" } }
    }

    // MARK: bridge

    func stateJSON() -> String { q.sync { json() } }

    func start() {
        q.async {
            guard self.state != "recording", self.state != "sending" else { return }
            self.startedAt = self.millis(self.now())
            self.finishedAt = 0
            self.bytes = 0
            self.state = "recording"
            self.open()
            self.publish()
        }
    }

    func stop() {
        q.async {
            guard self.state == "recording" else { return }
            self.state = "sending"
            self.publish()
            self.finish()
        }
    }

    func send() {
        q.async {
            guard self.state != "recording", self.state != "sending", self.packed() != nil else { return }
            self.state = "sending"
            self.publish()
            self.uploadPacked()
        }
    }

    /// One page console line from the bridge; dropped unless recording (line() writes only to an open report).
    func console(_ text: String) {
        q.async {
            self.line(self.stamp.string(from: self.now()) + " console " + text)
        }
    }

    /// Once a second while recording: the log lines since the last one, then the caps.
    func tick() {
        q.async {
            guard self.state == "recording" else { return }
            for l in self.logSource(self.lastLog) {
                self.line(l.line)
                if l.date > self.lastLog { self.lastLog = l.date }
            }
            self.publish()
            if DiagReport.shouldAutoStop(elapsedMs: self.millis(self.now()) - self.startedAt, bytes: self.bytes) {
                self.state = "sending"
                self.publish()
                self.finish()
            }
        }
    }

    // MARK: on q

    private func json() -> String {
        DiagReport.stateJSON(state, startedAt: startedAt, bytes: bytes, finishedAt: finishedAt)
    }

    private func publish() { push?(json()) }

    private func millis(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }

    private var rawURL: URL { dir.appendingPathComponent(Self.raw) }

    /// The one packed report, <32 hex>.log.gz, or nil.
    private func packed() -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.first { $0.hasSuffix(".log.gz") }.map { dir.appendingPathComponent($0) }
    }

    private func open() {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: rawURL.path, contents: nil)
            out = try FileHandle(forWritingTo: rawURL)
        } catch {
            out = nil
            finishedAt = millis(now())
            state = "failed"
            return
        }
        lastLog = Date(timeIntervalSince1970: Double(startedAt) / 1000)
        line("dobby diagnostics report, started " + stamp.string(from: lastLog))
        for h in header() { line(h) }
        line("---- this process's unified log and the page's console lines follow ----")
        if let s = tickSeconds {
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now() + s, repeating: s)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    /// Redacts and appends one line; drops it once the report is full.
    private func line(_ s: String) {
        guard let out, bytes < DiagReport.maxBytes else { return }
        let b = Data((DiagReport.redact(s) + "\n").utf8)
        out.write(b)
        bytes += Int64(b.count)
    }

    private func finish() {
        timer?.cancel()
        timer = nil
        try? out?.close()
        out = nil
        if let old = packed() { try? FileManager.default.removeItem(at: old) }
        let gz = dir.appendingPathComponent(DiagReport.hex32() + ".log.gz")
        do {
            try DiagReport.gzip(Data(contentsOf: rawURL)).write(to: gz)
        } catch {
            try? FileManager.default.removeItem(at: gz)
            finishedAt = millis(now())
            state = "failed"
            publish()
            return
        }
        try? FileManager.default.removeItem(at: rawURL)
        uploadPacked()
    }

    private func uploadPacked() {
        guard let gz = packed(), let data = try? Data(contentsOf: gz) else { return done(0, nil) }
        uploader(data, String(gz.lastPathComponent.prefix(32))) { status in
            self.q.async { self.done(status, gz) }
        }
    }

    private func done(_ status: Int, _ gz: URL?) {
        let ok = DiagReport.sent(status)
        if ok, let gz { try? FileManager.default.removeItem(at: gz) }
        NSLog("%@", "Dobby: diagnostics send \(ok ? "done" : "failed") http=\(status)")
        finishedAt = millis(now())
        state = ok ? "sent" : "failed"
        publish()
    }

    // MARK: the app's sources

    static func defaultDir() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Dobby/Diagnostics", isDirectory: true)
    }

    /// This process's unified log after since: OSLogStore, current process scope.
    static func osLogLines(since: Date) -> [LogLine] {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier),
              let entries = try? store.getEntries(at: store.position(date: since)) else { return [] }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        var out: [LogLine] = []
        for case let e as OSLogEntryLog in entries where e.date > since {
            let level: String
            switch e.level {
            case .debug: level = "D"
            case .info: level = "I"
            case .error: level = "E"
            case .fault: level = "F"
            default: level = "N"
            }
            out.append((e.date, "\(f.string(from: e.date)) \(level) \(e.subsystem) \(e.category): \(e.composedMessage)"))
        }
        return out
    }

    static func deviceHeader() -> [String] {
        let info = Bundle.main.infoDictionary ?? [:]
        var model = [CChar](repeating: 0, count: 64)
        var size = model.count
        let hw = sysctlbyname("hw.model", &model, &size, nil, 0) == 0 ? String(cString: model) : "unknown"
        let p = ProcessInfo.processInfo
        return ["app \(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))",
                "os macOS \(p.operatingSystemVersionString)",
                "device \(hw) cpus=\(p.activeProcessorCount) memory=\(p.physicalMemory) thermal=\(p.thermalState.rawValue)"]
    }

    /// The PUT to the update host: the origin of the build's appcast feed and its update token. A build without
    /// update settings (every build but scripts/mac-release.sh's) sends nothing and the send reads as failed.
    static func updateHostUploader(_ gz: Data, _ hex: String, _ done: @escaping (Int) -> Void) {
        guard let config = AppConfig.macUpdateConfig(Bundle.main.infoDictionary ?? [:]),
              let url = DiagReport.reportURL(feed: config.feed, hex: hex) else { return done(0) }
        let vc = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        put(gz, to: url, token: config.token, version: vc, session: .shared, done: done)
    }

    static func put(_ gz: Data, to url: URL, token: String, version: String, session: URLSession,
                    done: @escaping (Int) -> Void) {
        let req = DiagReport.putRequest(url: url, token: token, version: version, bodyLength: gz.count)
        let task = session.uploadTask(with: req, from: gz) { _, response, _ in
            done((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        task.delegate = NoRedirect.shared
        task.resume()
    }

    /// The APK's setInstanceFollowRedirects(false): the token goes to the update host only, never to a redirect.
    final class NoRedirect: NSObject, URLSessionTaskDelegate {
        static let shared = NoRedirect()
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
#endif

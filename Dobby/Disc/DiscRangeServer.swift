import Foundation
import Network

// #977: a Blu-ray disc's clip files reach FFmpeg as http URLs on a loopback server inside the app. Each clip of the
// current play gets a random path; its bytes come from the disc's byte source (an image's UDF extents, or a folder
// file's own link) through DiscFile.read below, so FFmpeg range-reads and seeks as on any http file. The request
// handling (DiscHTTP, DiscRangeServer.respond) is plain Foundation so Tests/DiscServerCheck.swift drives it directly.

extension DiscFile {
    /// `length` bytes of the file from `offset` (fewer at its end), across its segments or from its embedded bytes.
    func read(_ source: DiscByteSource, offset: Int64, length: Int) async throws -> Data {
        guard offset >= 0, length >= 0 else { throw DiscError("bad-read") }
        let end = min(size, offset + Int64(length))
        guard offset < end else { return Data() }
        if let e = embedded {
            let from = Int(min(offset, Int64(e.count))), to = Int(min(end, Int64(e.count)))
            return Data(e[from..<to])
        }
        var out = Data()
        var at: Int64 = 0
        for s in segments {
            let lo = max(offset, at), hi = min(end, at + s.length)
            if lo < hi {
                let part = try await source.read(volume: s.volume, offset: s.offset + (lo - at), length: Int(hi - lo))
                out.append(part)
            }
            at += s.length
            if at >= end { break }
        }
        guard out.count == Int(end - offset) else { throw DiscError("short-read") }
        return out
    }
}

enum DiscHTTP {
    struct Request: Equatable {
        let method: String
        let path: String
        let range: String?
    }

    /// The request line and the Range header of a request head (the bytes before the blank line); nil when malformed.
    static func parse(_ head: String) -> Request? {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { return nil }
        var range: String?
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            if line[..<colon].trimmingCharacters(in: .whitespaces).lowercased() == "range" {
                range = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return Request(method: String(parts[0]), path: String(parts[1]), range: range)
    }

    enum Range: Equatable {
        case whole
        case part(first: Int64, last: Int64)
        case unsatisfiable
    }

    /// RFC 9110 single byte ranges: `a-b`, `a-`, `-n`. A header that is absent, malformed or asks for several
    /// ranges is ignored (the whole file, 200), as the RFC allows; a range starting past the end is 416.
    static func range(_ header: String?, size: Int64) -> Range {
        guard let header, header.lowercased().hasPrefix("bytes=") else { return .whole }
        let spec = header.dropFirst(6).trimmingCharacters(in: .whitespaces)
        guard let dash = spec.firstIndex(of: "-") else { return .whole }
        let a = spec[..<dash], b = spec[spec.index(after: dash)...]
        if a.isEmpty {
            guard let n = Int64(b), n >= 0 else { return .whole }
            if n == 0 || size == 0 { return .unsatisfiable }
            return .part(first: max(0, size - n), last: size - 1)
        }
        guard let first = Int64(a), first >= 0 else { return .whole }
        var last = size - 1
        if !b.isEmpty {
            guard let l = Int64(b), l >= first else { return .whole }
            last = min(l, size - 1)
        }
        return first < size ? .part(first: first, last: last) : .unsatisfiable
    }

    /// A connection is answered only from a loopback host and port (the listener is bound to loopback too).
    static func admits(_ peer: NWEndpoint) -> Bool {
        if case .hostPort(let host, _) = peer { return isLoopback(host) }
        return false
    }

    /// Only loopback peers are answered (the listener is bound to loopback too).
    static func isLoopback(_ host: NWEndpoint.Host) -> Bool {
        switch host {
        case .ipv4(let a): return a.isLoopback
        case .ipv6(let a): return a.isLoopback || a.asIPv4?.isLoopback == true
        case .name(let n, _): return n.lowercased() == "localhost"
        @unknown default: return false
        }
    }
}

/// The loopback range server. One per app; `serve` replaces the routes, so only the current play's clips answer.
final class DiscRangeServer: @unchecked Sendable {
    struct Response {
        let status: Int
        let headers: [(String, String)]
        /// The file and the byte span to send after the head (nil: no body).
        let body: (file: DiscFile, offset: Int64, length: Int64)?
    }

    static let shared = DiscRangeServer()
    static let chunk = 256 << 10

    private let lock = NSLock()
    private var routes: [String: DiscFile] = [:]
    private var source: DiscByteSource?
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "dobby.disc-server")

    /// Serves `clips` (clip name -> file) from `source` and answers their URLs, clip name -> URL. Earlier routes are
    /// dropped. Starts the listener on first use.
    func serve(_ clips: [String: DiscFile], source: DiscByteSource) async throws -> [String: URL] {
        let port = try await start()
        var fresh: [String: DiscFile] = [:]
        var urls: [String: URL] = [:]
        for (clip, file) in clips {
            let path = "/\(UUID().uuidString.lowercased())/\(clip).m2ts"
            fresh[path] = file
            urls[clip] = URL(string: "http://127.0.0.1:\(port)\(path)")
        }
        lock.withLock { routes = fresh; self.source = source }
        return urls
    }

    /// Drops every route (the play ended); the listener stays for the next disc.
    func clear() { lock.withLock { routes = [:]; source = nil } }

    /// The answer to one request, by its route table. Testable without a socket.
    func respond(_ req: DiscHTTP.Request?) -> Response {
        guard let req else { return Response(status: 400, headers: [], body: nil) }
        guard req.method == "GET" || req.method == "HEAD" else {
            return Response(status: 405, headers: [("Allow", "GET, HEAD")], body: nil)
        }
        guard let file = lock.withLock({ routes[req.path] }) else { return Response(status: 404, headers: [], body: nil) }
        let base = [("Accept-Ranges", "bytes"), ("Content-Type", "video/mp2t")]
        let head = req.method == "HEAD"
        switch DiscHTTP.range(req.range, size: file.size) {
        case .unsatisfiable:
            return Response(status: 416, headers: base + [("Content-Range", "bytes */\(file.size)")], body: nil)
        case .whole:
            return Response(status: 200, headers: base + [("Content-Length", "\(file.size)")],
                            body: head ? nil : (file, 0, file.size))
        case .part(let first, let last):
            let n = last - first + 1
            return Response(status: 206, headers: base + [("Content-Length", "\(n)"),
                                                          ("Content-Range", "bytes \(first)-\(last)/\(file.size)")],
                            body: head ? nil : (file, first, n))
        }
    }

    static func headText(_ r: Response) -> String {
        let reason = [200: "OK", 206: "Partial Content", 400: "Bad Request", 403: "Forbidden", 404: "Not Found",
                      405: "Method Not Allowed", 416: "Range Not Satisfiable"][r.status] ?? "Error"
        var lines = ["HTTP/1.1 \(r.status) \(reason)"]
        lines += r.headers.map { "\($0.0): \($0.1)" }
        if !r.headers.contains(where: { $0.0 == "Content-Length" }) { lines.append("Content-Length: 0") }
        lines.append("Connection: close")
        return lines.joined(separator: "\r\n") + "\r\n\r\n"
    }

    // MARK: Network

    private func start() async throws -> UInt16 {
        if let p = lock.withLock({ listener?.port?.rawValue }), p != 0 { return p }
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.acceptLocalOnly = true
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let l = try NWListener(using: params)
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        return try await withCheckedThrowingContinuation { (k: CheckedContinuation<UInt16, Error>) in
            // The handler resumes once: it removes itself (it runs on the listener's serial queue).
            l.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    l.stateUpdateHandler = nil
                    k.resume(returning: l.port?.rawValue ?? 0)
                case .failed(let e):
                    l.stateUpdateHandler = nil
                    self?.lock.withLock { self?.listener = nil }
                    k.resume(throwing: e)
                default: break
                }
            }
            lock.withLock { listener = l }
            l.start(queue: queue)
        }
    }

    private func accept(_ c: NWConnection) {
        guard DiscHTTP.admits(c.endpoint) else {
            c.cancel()
            return
        }
        c.start(queue: queue)
        receiveHead(c, Data())
    }

    private func receiveHead(_ c: NWConnection, _ got: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16 << 10) { [weak self] data, _, end, error in
            guard let self else { c.cancel(); return }
            var buf = got
            if let data { buf.append(data) }
            if let r = buf.range(of: Data("\r\n\r\n".utf8)) {
                let req = DiscHTTP.parse(String(decoding: buf[..<r.lowerBound], as: UTF8.self))
                Task { await self.answer(c, self.respond(req)) }
            } else if error != nil || end || buf.count > 32 << 10 {
                c.cancel()
            } else {
                self.receiveHead(c, buf)
            }
        }
    }

    private func send(_ c: NWConnection, _ data: Data) async -> Bool {
        await withCheckedContinuation { k in
            c.send(content: data, completion: .contentProcessed { k.resume(returning: $0 == nil) })
        }
    }

    private func answer(_ c: NWConnection, _ r: Response) async {
        defer { c.cancel() }
        guard await send(c, Data(Self.headText(r).utf8)), let body = r.body,
              let source = lock.withLock({ self.source }) else { return }
        var at = body.offset
        let end = body.offset + body.length
        while at < end {
            let n = Int(min(Int64(Self.chunk), end - at))
            guard let data = try? await body.file.read(source, offset: at, length: n), !data.isEmpty,
                  await send(c, data) else { return }
            at += Int64(data.count)
        }
    }
}

/// #977: the ffconcat script that plays a disc playlist: one `file` per play item, cut to the item by `inpoint`
/// and `outpoint` (seconds into the clip file, BDMV.plan) with its `duration`, so the total length is known up
/// front. KSMEPlayer opens it with the concat demuxer's `safe` option at 0 (its http entries are not "safe" names).
enum DiscConcat {
    static func seconds(_ s: Double) -> String { String(format: "%.6f", s) }

    /// P3: `streams` declares the output tracks by PID (`exact_stream_id`, the TS stream id) in STN order, each audio
    /// and subtitle one with its STN language (`stream_meta language`), as Linux names mpv's tracks (apply_disc_langs):
    /// an m2ts carries none, and the page's language preference and the track sheets read the track's language. Only
    /// when the STN has a video PID: a declared list drops every other stream, so no list without the picture. A PID
    /// the clip lacks becomes a stream of unknown type the player leaves out. `chapters` (ms into the playlist) become
    /// `chapter` entries, which the player lists as its chapters; each ends at the next or at `durationMs`.
    static func script(_ cuts: [BDMV.Plan.Cut], urls: [String: URL], streams: BDMV.Streams = .init(),
                       chapters: [Int] = [], durationMs: Int = 0) -> String? {
        var lines = ["ffconcat version 1.0"]
        if !streams.video.isEmpty {
            for pid in streams.video { lines += ["stream", "exact_stream_id \(pid)"] }
            for s in streams.audio + streams.subs {
                lines += ["stream", "exact_stream_id \(s.pid)"]
                if s.lang != "und" { lines.append("stream_meta language \(s.lang)") }
            }
        }
        for (i, start) in chapters.enumerated() {
            let end = i + 1 < chapters.count ? chapters[i + 1] : durationMs
            if end > start { lines.append("chapter \(i) \(seconds(Double(start) / 1000)) \(seconds(Double(end) / 1000))") }
        }
        for c in cuts {
            guard let u = urls[c.clip] else { return nil }
            lines.append("file '\(u.absoluteString.replacingOccurrences(of: "'", with: "'\\''"))'")
            lines.append("inpoint \(seconds(c.inSeconds))")
            if c.outSeconds > c.inSeconds {
                lines.append("outpoint \(seconds(c.outSeconds))")
                lines.append("duration \(seconds(c.outSeconds - c.inSeconds))")
            }
        }
        return cuts.isEmpty ? nil : lines.joined(separator: "\n") + "\n"
    }
}

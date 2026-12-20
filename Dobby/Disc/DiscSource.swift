import Foundation

// #977: the Blu-ray disc reader's byte layer: a range-read source over one or more volumes (an image is one
// volume; a BDMV folder is one volume per file), the HTTP one, and the shared little/big-endian readers.
// Foundation only, so Tests/DiscReaderCheck.swift builds it with swiftc and no simulator.

/// Why a disc cannot be read: a short code for the log and the end report, never a URL or a name.
struct DiscError: Error, Equatable, CustomStringConvertible {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var description: String { reason }
}

/// Range reads over numbered volumes.
protocol DiscByteSource: Sendable {
    func read(volume: Int, offset: Int64, length: Int) async throws -> Data
}

/// A disc byte source over HTTP: one URL per volume, each read a single `Range` request. A server that ignores
/// the range (200) is accepted only for a read from offset 0 (its prefix), so a full multi-GB body is never
/// taken for a read in the middle.
final class HTTPRangeSource: DiscByteSource, @unchecked Sendable {
    let urls: [URL]
    let headers: [String: String]
    let session: URLSession

    init(urls: [URL], headers: [String: String] = [:], session: URLSession = .shared) {
        self.urls = urls
        self.headers = headers
        self.session = session
    }

    func read(volume: Int, offset: Int64, length: Int) async throws -> Data {
        guard urls.indices.contains(volume), offset >= 0, length >= 0 else { throw DiscError("bad-read") }
        if length == 0 { return Data() }
        var req = URLRequest(url: urls[volume])
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("bytes=\(offset)-\(offset + Int64(length) - 1)", forHTTPHeaderField: "Range")
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 206: return data.prefix(length)
        case 200 where offset == 0: return data.prefix(length)
        case 200: throw DiscError("http-no-range")
        default: throw DiscError("http-\(status)")
        }
    }
}

/// A byte source over memory (one Data per volume), for the checks and the folder map's tests.
struct MemorySource: DiscByteSource {
    let volumes: [Data]
    func read(volume: Int, offset: Int64, length: Int) async throws -> Data {
        guard volumes.indices.contains(volume), offset >= 0, length >= 0 else { throw DiscError("bad-read") }
        let v = volumes[volume]
        let start = Int(min(offset, Int64(v.count)))
        let end = min(v.count, start + length)
        return v.subdata(in: start..<end)
    }
}

/// Bounds-safe integer readers: a byte past the end reads as 0, so a short or hostile file cannot trap.
enum Bytes {
    @inline(__always) static func u8(_ b: [UInt8], _ at: Int) -> Int { at >= 0 && at < b.count ? Int(b[at]) : 0 }
    static func le16(_ b: [UInt8], _ at: Int) -> Int { u8(b, at) | u8(b, at + 1) << 8 }
    static func le32(_ b: [UInt8], _ at: Int) -> Int { le16(b, at) | le16(b, at + 2) << 16 }
    static func le64(_ b: [UInt8], _ at: Int) -> Int { le32(b, at) | le32(b, at + 4) << 32 }
    static func be16(_ b: [UInt8], _ at: Int) -> Int { u8(b, at) << 8 | u8(b, at + 1) }
    static func be32(_ b: [UInt8], _ at: Int) -> Int { be16(b, at) << 16 | be16(b, at + 2) }
    /// Latin-1 text of b[from..<to], clamped to the buffer.
    static func latin1(_ b: [UInt8], _ from: Int, _ to: Int) -> String {
        let lo = max(0, min(from, b.count)), hi = max(lo, min(to, b.count))
        return String(b[lo..<hi].map { Character(Unicode.Scalar($0)) })
    }
    static func slice(_ b: [UInt8], _ from: Int, _ to: Int) -> [UInt8] {
        let lo = max(0, min(from, b.count)), hi = max(lo, min(to, b.count))
        return Array(b[lo..<hi])
    }
}

/// One run of a file's bytes on a volume.
struct DiscSegment: Equatable {
    let volume: Int
    let offset: Int64
    let length: Int64
}

/// A file on the disc: its size and where its bytes are (or the bytes themselves, for a UDF entry that embeds them).
struct DiscFile {
    let size: Int64
    let segments: [DiscSegment]
    let embedded: [UInt8]?
}

/// A disc's file tree, paths from the folder holding BDMV ("BDMV/PLAYLIST/00001.MPLS"), case-insensitive.
protocol DiscFileSystem: Sendable {
    var source: DiscByteSource { get }
    /// The names (upper-cased) in a directory, in directory order; empty when it is missing.
    func list(_ dir: String) async throws -> [String]
    func file(_ path: String) async throws -> DiscFile?
}

extension DiscFileSystem {
    /// The whole file, refused over `max` bytes (playlists and clip info are small; a clip is never read whole).
    func read(_ f: DiscFile, max: Int) async throws -> [UInt8] {
        guard f.size <= Int64(max) else { throw DiscError("file-too-big") }
        if let e = f.embedded { return Array(e.prefix(Int(f.size))) }
        var out: [UInt8] = []
        out.reserveCapacity(Int(f.size))
        for s in f.segments { out += try await source.read(volume: s.volume, offset: s.offset, length: Int(s.length)) }
        guard out.count == Int(f.size) else { throw DiscError("short-read") }
        return out
    }
}

/// #977: a BDMV folder from its file map (the page's isoFiles: relative path -> { url, size }), the Linux
/// folderDisc: the root is the folder holding BDMV/index.bdmv, paths below it upper-cased, one volume per file
/// with an http(s) link and a known size, volumes in path order.
struct FolderDisc: DiscFileSystem {
    struct Entry: Decodable { let url: String?; let size: Int64? }

    let source: DiscByteSource
    let paths: [String]
    let sizes: [Int64]
    let urls: [URL]

    /// nil when the map holds no BDMV/index.bdmv. `makeSource` turns the volume URLs into a source (HTTP in the app).
    init?(files: [String: Entry], makeSource: ([URL]) -> DiscByteSource) {
        let norm = files.map { ($0.key.replacingOccurrences(of: "\\", with: "/"), $0.value) }
        let marker = "BDMV/INDEX.BDMV"
        let roots = norm.map { $0.0 }.filter { p in
            let u = p.uppercased()
            return u.hasSuffix(marker) && (u.count == marker.count || u.dropLast(marker.count).hasSuffix("/"))
        }
        // The shallowest index (then the first by path) when a map holds more than one.
        guard let index = roots.min(by: { ($0.count, $0) < ($1.count, $1) }) else { return nil }
        let prefix = String(index.dropLast(marker.count))
        var byPath: [String: (URL, Int64)] = [:]
        for (p, v) in norm {
            guard p.hasPrefix(prefix), let s = v.url, let size = v.size, size >= 0, let url = URL(string: s),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { continue }
            byPath[String(p.dropFirst(prefix.count)).uppercased()] = (url, size)
        }
        let sorted = byPath.keys.sorted()
        paths = sorted
        sizes = sorted.map { byPath[$0]!.1 }
        urls = sorted.map { byPath[$0]!.0 }
        source = makeSource(urls)
    }

    func list(_ dir: String) async throws -> [String] {
        var d = dir.uppercased()
        while d.hasSuffix("/") { d.removeLast() }
        d += "/"
        return paths.filter { $0.hasPrefix(d) && !$0.dropFirst(d.count).contains("/") }.map { String($0.dropFirst(d.count)) }
    }

    func file(_ path: String) async throws -> DiscFile? {
        guard let v = paths.firstIndex(of: path.uppercased()) else { return nil }
        return DiscFile(size: sizes[v], segments: [DiscSegment(volume: v, offset: 0, length: sizes[v])], embedded: nil)
    }
}

import Foundation

// #977: a UDF 2.50 volume (a Blu-ray image) over range reads of volume 0, the Linux disc.js openUdf: partitions
// (type 1 and the metadata partition of BD masters), file entries (FE 261 and EFE 266) with short, long or
// embedded data, and directories. A file's bytes are a list of image extents, so a clip is never read whole.
actor UDFImage: DiscFileSystem {
    static let sector = 2048
    static let maxDirBytes = 4 << 20

    struct ICB: Equatable { let ref: Int; let lbn: Int }
    private struct PartitionMap {
        var start: Int?
        var metaOf: Int?
        var metaFile: Int?
        var extents: [(lbn: Int, blocks: Int)] = []
    }
    private struct AD { let ref: Int; let lbn: Int; let length: Int; let sparse: Bool }
    private struct Entry { let fileType: Int; let size: Int; let ads: [AD]; let embedded: [UInt8]? }
    struct DirItem: Equatable { let name: String; let icb: ICB; let isDir: Bool }

    nonisolated let source: DiscByteSource
    private var cache: [Int: [UInt8]] = [:]
    private var maps: [PartitionMap] = []
    private var root = ICB(ref: 0, lbn: 0)

    private init(source: DiscByteSource) { self.source = source }

    /// Opens the volume, or throws a DiscError ("udf-…") when the image is not one this reads.
    static func open(_ source: DiscByteSource) async throws -> UDFImage {
        let image = UDFImage(source: source)
        try await image.load()
        return image
    }

    private func sector(_ n: Int) async throws -> [UInt8] {
        if let hit = cache[n] { return hit }
        let data = try await source.read(volume: 0, offset: Int64(n) * Int64(Self.sector), length: Self.sector)
        guard data.count >= Self.sector else { throw DiscError("udf-short") }
        let bytes = [UInt8](data)
        cache[n] = bytes
        return bytes
    }

    private static func tag(_ b: [UInt8]) -> Int { Bytes.le16(b, 0) }

    private func load() async throws {
        let avdp = try await sector(256)
        guard Self.tag(avdp) == 2 else { throw DiscError("udf-no-avdp") }
        let vdsLen = Bytes.le32(avdp, 16)
        let vdsLoc = Bytes.le32(avdp, 20)
        var parts: [Int: Int] = [:]
        var lvd: [UInt8]?
        for i in 0..<min(64, (vdsLen + Self.sector - 1) / Self.sector) {
            let d = try await sector(vdsLoc + i)
            let t = Self.tag(d)
            if t == 5 { parts[Bytes.le16(d, 22)] = Bytes.le32(d, 188) }
            else if t == 6, lvd == nil { lvd = d }
            else if t == 8 { break }
        }
        guard let lvd, !parts.isEmpty else { throw DiscError("udf-no-volume") }
        guard Bytes.le32(lvd, 212) == Self.sector else { throw DiscError("udf-block-size") }
        var at = 440
        var i = 0
        let count = Bytes.le32(lvd, 268)
        while i < count, at + 2 <= lvd.count {
            let type = Int(lvd[at]), len = Int(lvd[at + 1])
            if type == 1 {
                maps.append(PartitionMap(start: parts[Bytes.le16(lvd, at + 4)]))
            } else if type == 2, Bytes.latin1(lvd, at + 5, at + 28).hasPrefix("*UDF Metadata Partition") {
                maps.append(PartitionMap(start: nil, metaOf: Bytes.le16(lvd, at + 38), metaFile: Bytes.le32(lvd, at + 40)))
            } else {
                maps.append(PartitionMap(start: nil))
            }
            at += len == 0 ? 6 : len
            i += 1
        }
        guard maps.contains(where: { $0.start != nil }) else { throw DiscError("udf-no-partition") }
        for k in maps.indices where maps[k].metaOf != nil {
            guard let start = parts[maps[k].metaOf!] else { throw DiscError("udf-no-partition") }
            maps[k].start = start
        }
        // The metadata partition is the metadata file's data: its extents map metadata blocks to physical sectors.
        if let metaRef = maps.firstIndex(where: { $0.metaFile != nil }) {
            let fe = try await readEntry(ICB(ref: physRef(of: metaRef), lbn: maps[metaRef].metaFile!))
            maps[metaRef].extents = fe.ads.map { (lbn: $0.lbn, blocks: ($0.length + Self.sector - 1) / Self.sector) }
        }
        let fsd = try await sector(blockSector(ref: Bytes.le16(lvd, 256), lbn: Bytes.le32(lvd, 252)))
        guard Self.tag(fsd) == 256 else { throw DiscError("udf-no-fsd") }
        root = ICB(ref: Bytes.le16(fsd, 408), lbn: Bytes.le32(fsd, 404))
    }

    /// The physical map a metadata map sits on (-1 when none).
    private func physRef(of ref: Int) -> Int {
        let start = maps[ref].start
        return maps.firstIndex(where: { $0.metaFile == nil && $0.start == start }) ?? -1
    }

    private func blockSector(ref: Int, lbn: Int) throws -> Int {
        guard maps.indices.contains(ref), let start = maps[ref].start else { throw DiscError("udf-bad-ref") }
        if maps[ref].metaFile == nil { return start + lbn }
        var left = lbn
        for e in maps[ref].extents {
            if left < e.blocks { return start + e.lbn + left }
            left -= e.blocks
        }
        throw DiscError("udf-meta-range")
    }

    /// A file entry. Short ADs of an entry in the metadata partition address the physical partition it sits on
    /// (BD file data is never inside the metadata file); a directory's stay in the metadata partition.
    private func readEntry(_ icb: ICB) async throws -> Entry {
        let b = try await sector(blockSector(ref: icb.ref, lbn: icb.lbn))
        let t = Self.tag(b)
        guard t == 261 || t == 266 else { throw DiscError("udf-no-entry") }
        let fe = t == 261
        let fileType = Bytes.u8(b, 27)
        let adType = Bytes.le16(b, 34) & 7
        let size = Bytes.le64(b, 56)
        let lEa = Bytes.le32(b, fe ? 168 : 208)
        let lAd = Bytes.le32(b, fe ? 172 : 212)
        let start = (fe ? 176 : 216) + lEa
        guard start + lAd <= Self.sector else { throw DiscError("udf-entry-size") }
        if adType == 3 { return Entry(fileType: fileType, size: size, ads: [], embedded: Bytes.slice(b, start, start + lAd)) }
        let inMeta = maps.indices.contains(icb.ref) && maps[icb.ref].metaFile != nil
        let shortRef = inMeta && fileType != 4 ? physRef(of: icb.ref) : icb.ref
        var ads: [AD] = []
        var p = start
        let end = start + lAd
        var guardCount = 0
        while p < end, guardCount < 10_000 {
            guardCount += 1
            var length: Int
            let ref: Int, lbn: Int
            switch adType {
            case 0: length = Bytes.le32(b, p); ref = shortRef; lbn = Bytes.le32(b, p + 4); p += 8
            case 1: length = Bytes.le32(b, p); ref = Bytes.le16(b, p + 8); lbn = Bytes.le32(b, p + 4); p += 16
            default: throw DiscError("udf-ad-type")
            }
            let kind = length >> 30
            length &= 0x3fff_ffff
            if length == 0 { break }
            if kind == 3 { throw DiscError("udf-ad-chain") } // continuation extents: not met on BD masters
            ads.append(AD(ref: ref, lbn: lbn, length: length, sparse: kind != 0))
        }
        return Entry(fileType: fileType, size: size, ads: ads, embedded: nil)
    }

    private func extents(of entry: Entry) throws -> [DiscSegment] {
        var out: [DiscSegment] = []
        var left = entry.size
        for ad in entry.ads {
            if left <= 0 { break }
            let length = min(ad.length, left)
            if ad.sparse { throw DiscError("udf-sparse") }
            out.append(DiscSegment(volume: 0, offset: Int64(try blockSector(ref: ad.ref, lbn: ad.lbn)) * Int64(Self.sector), length: Int64(length)))
            left -= length
        }
        if left > 0 { throw DiscError("udf-extents-short") }
        return out
    }

    private func items(_ icb: ICB) async throws -> [DirItem] {
        let dir = try await readEntry(icb)
        let file = DiscFile(size: Int64(dir.size), segments: dir.embedded == nil ? try extents(of: dir) : [], embedded: dir.embedded)
        return Self.fids(try await read(file, max: Self.maxDirBytes))
    }

    /// A directory's file identifiers: named children; the parent entry (characteristic 8) and nameless ones left out.
    static func fids(_ data: [UInt8]) -> [DirItem] {
        var out: [DirItem] = []
        var p = 0
        while p + 38 <= data.count {
            if Bytes.le16(data, p) != 257 { break }
            let chars = Bytes.u8(data, p + 18)
            let lFi = Bytes.u8(data, p + 19)
            let child = ICB(ref: Bytes.le16(data, p + 28), lbn: Bytes.le32(data, p + 24))
            let lIu = Bytes.le16(data, p + 36)
            let nameAt = p + 38 + lIu
            if chars & 8 == 0, lFi > 0 {
                out.append(DirItem(name: Self.name(Bytes.slice(data, nameAt, nameAt + lFi)).uppercased(), icb: child, isDir: chars & 2 != 0))
            }
            p += (38 + lIu + lFi + 3) & ~3
        }
        return out
    }

    /// A file identifier's name: compression id 16 is UTF-16BE, 8 one byte per character.
    static func name(_ b: [UInt8]) -> String {
        guard let kind = b.first else { return "" }
        if kind == 16 {
            var units: [UInt16] = []
            var i = 1
            while i + 1 < b.count { units.append(UInt16(b[i]) << 8 | UInt16(b[i + 1])); i += 2 }
            return String(decoding: units, as: UTF16.self)
        }
        return Bytes.latin1(b, 1, b.count)
    }

    private func walk(_ path: String) async throws -> ICB? {
        var icb = root
        for part in path.split(separator: "/") where !part.isEmpty {
            guard let hit = try await items(icb).first(where: { $0.name == part.uppercased() }) else { return nil }
            icb = hit.icb
        }
        return icb
    }

    func list(_ dir: String) async throws -> [String] {
        guard let icb = try await walk(dir) else { return [] }
        return try await items(icb).map(\.name)
    }

    func file(_ path: String) async throws -> DiscFile? {
        guard let icb = try await walk(path) else { return nil }
        let entry = try await readEntry(icb)
        if let e = entry.embedded { return DiscFile(size: Int64(entry.size), segments: [], embedded: e) }
        return DiscFile(size: Int64(entry.size), segments: try extents(of: entry), embedded: nil)
    }
}

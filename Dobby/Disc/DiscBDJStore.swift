import CryptoKit
import Foundation

// #984: the per-disc BD-J store in the app container, Caches/bdj/<disc id>/: libbluray's BD-J persistent root and cache
// root (persistent/, cache/) and the layer's copy of the disc's BD-J files (copy/, the dobby.bdj.copy.root the Android
// layer patches 0007 and 0014-0017 read). The disc id hashes the UDF volume name and index.bdmv, so a second open of the
// same disc reuses its folder. Each open marks its folder used and prunes the least recently used other discs until
// the store fits its cap. Pure Foundation: Tests/run-checks.sh runs it on the Mac.
struct DiscBDJStore {
    let root: URL
    let cap: Int64

    static let defaultCap: Int64 = 1 << 30

    /// The app's store, Caches/bdj.
    static func app() -> DiscBDJStore? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            .map { DiscBDJStore(root: $0.appendingPathComponent("bdj", isDirectory: true), cap: defaultCap) }
    }

    struct Disc { let folder: URL; let persistent: URL; let cache: URL; let copy: URL }

    static func discId(index: Data, volumeId: String?) -> String {
        var h = SHA256()
        h.update(data: Data((volumeId ?? "").utf8))
        h.update(data: Data([0]))
        h.update(data: index)
        return "d" + h.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The BD-J host is in the app: the layer (scripts/copy-bdj-layer.sh, <App>/bdj) and the Java runtime image at
    /// <App>/lib (java.home on iOS is the executable's folder plus /lib; the modules image is lib/lib/modules).
    static func hostPresent(app: URL) -> Bool {
        let files = ["bdj/layer-native.jar", "bdj/jvm-ios.args", "bdj/bdj-host.jar", "lib/lib/modules"]
        return files.allSatisfy { FileManager.default.fileExists(atPath: app.appendingPathComponent($0).path) }
    }

    /// Makes the disc's folders, marks it used now and prunes the other discs to the cap.
    func open(_ id: String) throws -> Disc {
        let fm = FileManager.default
        let folder = root.appendingPathComponent(id, isDirectory: true)
        let d = Disc(folder: folder, persistent: folder.appendingPathComponent("persistent", isDirectory: true),
                     cache: folder.appendingPathComponent("cache", isDirectory: true),
                     copy: folder.appendingPathComponent("copy", isDirectory: true))
        for u in [d.persistent, d.cache, d.copy] { try fm.createDirectory(at: u, withIntermediateDirectories: true) }
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
        prune(keep: id)
        return d
    }

    /// Drops whole disc folders, least recently used first, until the store is within the cap; never `keep`.
    func prune(keep: String) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return }
        var discs: [(name: String, used: Date, size: Int64)] = names.map { n in
            let u = root.appendingPathComponent(n)
            let used = (try? fm.attributesOfItem(atPath: u.path)[.modificationDate] as? Date) ?? .distantPast
            return (n, used, Self.size(u))
        }
        var total = discs.reduce(0) { $0 + $1.size }
        discs.sort { $0.used < $1.used }
        for d in discs where total > cap && d.name != keep {
            if (try? fm.removeItem(at: root.appendingPathComponent(d.name))) != nil { total -= d.size }
        }
    }

    static func size(_ u: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var n: Int64 = 0
        for case let f as URL in e { n += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return n
    }
}

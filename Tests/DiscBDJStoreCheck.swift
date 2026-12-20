import Foundation

// #984: the per-disc BD-J store (Dobby/Disc/DiscBDJStore.swift): the disc id, the folders an open makes, the LRU
// prune to the cap that never drops the disc being opened, and the host presence check.
@main
enum DiscBDJStoreCheck {
    static var failed = 0
    static func check(_ ok: Bool, _ what: String) { print(ok ? "PASS \(what)" : "FAIL \(what)"); if !ok { failed += 1 } }

    static func write(_ u: URL, _ n: Int) throws {
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: n).write(to: u)
    }

    static func main() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("bdj-store-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        let idx = Data("INDX0200".utf8)
        let a = DiscBDJStore.discId(index: idx, volumeId: "VOL")
        check(a == DiscBDJStore.discId(index: idx, volumeId: "VOL"), "id: stable for the same disc")
        check(a != DiscBDJStore.discId(index: idx, volumeId: "OTHER"), "id: the volume name counts")
        check(a != DiscBDJStore.discId(index: Data("INDX0300".utf8), volumeId: "VOL"), "id: the index counts")
        check(a.count == 33 && a.allSatisfy { "0123456789abcdef".contains($0) || $0 == "d" }, "id: a safe folder name")

        let store = DiscBDJStore(root: tmp.appendingPathComponent("bdj"), cap: 3000)
        let d1 = try store.open("d1")
        check([d1.persistent, d1.cache, d1.copy].allSatisfy { fm.fileExists(atPath: $0.path) }, "open: persistent, cache, copy")
        check(d1.copy.path.hasPrefix(store.root.appendingPathComponent("d1").path), "open: every root under bdj/<disc id>")
        try write(d1.copy.appendingPathComponent("a.jar"), 1000)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -300)], ofItemAtPath: d1.folder.path)
        let d2 = try store.open("d2")
        try write(d2.cache.appendingPathComponent("b"), 1000)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -200)], ofItemAtPath: d2.folder.path)
        _ = try store.open("d3")
        check(fm.fileExists(atPath: d1.folder.path) && fm.fileExists(atPath: d2.folder.path), "prune: within the cap keeps all")
        try write(store.root.appendingPathComponent("d3/persistent/c"), 1500)
        _ = try store.open("d3")
        check(!fm.fileExists(atPath: d1.folder.path), "prune: over the cap drops the least recently used")
        check(fm.fileExists(atPath: d2.folder.path), "prune: stops once within the cap")
        let big = DiscBDJStore(root: store.root, cap: 10)
        _ = try big.open("d3")
        check(fm.fileExists(atPath: store.root.appendingPathComponent("d3").path), "prune: never the disc being opened")
        check(!fm.fileExists(atPath: d2.folder.path), "prune: a small cap drops every other disc")

        let app = tmp.appendingPathComponent("App.app")
        for f in ["bdj/layer-native.jar", "bdj/jvm-ios.args", "bdj/bdj-host.jar"] { try write(app.appendingPathComponent(f), 1) }
        check(!DiscBDJStore.hostPresent(app: app), "host: no runtime image, no BD-J")
        try write(app.appendingPathComponent("lib/lib/modules"), 1)
        check(DiscBDJStore.hostPresent(app: app), "host: layer and runtime image")
        try fm.removeItem(at: app.appendingPathComponent("bdj/jvm-ios.args"))
        check(!DiscBDJStore.hostPresent(app: app), "host: a missing layer file, no BD-J")

        print(failed == 0 ? "DiscBDJStoreCheck: all checks passed" : "DiscBDJStoreCheck: \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}

#if canImport(Bluray) && DOBBY_BDJ
import Bluray
import Foundation

// #984 (BD-J on iOS, P5): the app's BD-J host for DiscMenuSession. The JVM (OpenJDK Zero, ZeroJDK.xcframework, linked
// into the iOS app) is created once per process by BDJHost/native/bdj_host.c and handed to libbluray with
// bd_set_bdj_host_vm, which then runs the disc's Xlets on it; their graphics come back through the ARGB overlay
// callback DiscMenuSession already draws. DOBBY_BDJ is set for iOS builds only (project.yml).
enum DiscBDJ {
    static var appURL: URL { Bundle.main.bundleURL }

    /// The layer and the runtime image are in the bundle.
    static let available = DiscBDJStore.hostPresent(app: appURL)

    /// Player profile 1.1 (PSR31): BD-J with local storage, no BD-Live; libbluray's default, profile 2.0, has network.
    static let profile: UInt32 = (0x01 << 16) | 0x0110

    private static let lock = NSLock()
    private static var attached: Bool?

    /// Creates the VM once and hands it to libbluray; false when the host is missing or the VM cannot start.
    static func attach() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let attached { return attached }
        // BDJGate off (until #985): no BD-J, and no JVM is ever created
        guard BDJGate.enabled, available else { attached = false; return false }
        var vm: UnsafeMutableRawPointer?, loader: UnsafeMutableRawPointer?
        var err = [CChar](repeating: 0, count: 256)
        let rc = dobby_bdj_shared_vm(appURL.appendingPathComponent("bdj").path, &vm, &loader, &err, err.count)
        let ok = rc == JNI_OK && vm != nil
        if ok { bd_set_bdj_host_vm(vm, loader) } else { NSLog("bdj: no VM: %@", String(cString: err)) }
        attached = ok
        return ok
    }

    /// Before bd_play of a BD-J disc: BD-Live off and the disc's store (DiscBDJStore) as every root the Xlets write
    /// under. False when the store cannot be made.
    static func prepare(_ bd: OpaquePointer) -> Bool {
        guard let store = DiscBDJStore.app() else { return false }
        var data: UnsafeMutableRawPointer?
        var size: Int64 = 0
        guard bd_read_file(bd, "BDMV/index.bdmv", &data, &size) != 0, let data else { return false }
        let index = Data(bytes: data, count: Int(size))
        free(data)
        let volume = bd_get_disc_info(bd)?.pointee.udf_volume_id.map { String(cString: $0) }
        guard let disc = try? store.open(DiscBDJStore.discId(index: index, volumeId: volume)) else { return false }
        _ = bd_set_player_setting(bd, UInt32(BLURAY_PLAYER_SETTING_PLAYER_PROFILE.rawValue), profile)
        guard bd_set_player_setting_str(bd, UInt32(BLURAY_PLAYER_PERSISTENT_ROOT.rawValue), disc.persistent.path) != 0,
              bd_set_player_setting_str(bd, UInt32(BLURAY_PLAYER_CACHE_ROOT.rawValue), disc.cache.path) != 0 else { return false }
        _ = dobby_bdj_set_property("dobby.bdj.copy.root", disc.copy.path)
        // a BDMV folder (no UDF volume): the layer copies its small files ahead (patch 0017)
        _ = dobby_bdj_set_property("dobby.bdj.disc.folder", volume == nil ? "true" : nil)
        // #985: the disc's code reads and writes only in this disc's store (libbluray hands the disc itself to the
        // layer through its own reads); no store confinement, no BD-J
        return dobby_bdj_confine(disc.folder.path, nil) == JNI_OK
    }
}
#endif

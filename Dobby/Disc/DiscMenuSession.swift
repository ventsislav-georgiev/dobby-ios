#if canImport(Bluray)
import Bluray
import CoreGraphics
import Darwin
import Foundation

// #978: an HDMV disc menu through libbluray (Vendor/Bluray.xcframework, iOS only). libbluray opens the disc through
// bd_open_files over DiscMenuFiles (images and BDMV folders alike, through the existing Disc readers), plays from
// first play (bd_play), and its TS goes into a FIFO in the temp folder that KSMEPlayer opens as a file, as the
// Linux host feeds mpv. The menu's graphics come through the overlay callback into a DiscMenuCanvas; every flush
// hands its image to `onOverlay` on the main queue. Keys and taps go to bd_user_input / bd_mouse_select.
// Every libbluray call is made on the session's own threads or under `lock`, never on Swift concurrency's pool.
final class DiscMenuSession: DiscMenuControl, @unchecked Sendable {
    typealias Info = DiscMenuRule.Info

    private let files: DiscMenuFiles
    private let filesRef: Unmanaged<DiscMenuFiles>
    private var bd: OpaquePointer?
    private let lock = NSLock()
    private var stopped = false
    private var canvas = DiscMenuCanvas()
    let info: Info
    /// The overlay after each flush (nil: hide it), on the main queue.
    var onOverlay: ((CGImage?) -> Void)?
    /// Why the menu play ended ("end", "error", "encrypted", "read", "closed", "stop"), on the main queue.
    var onEnd: ((String) -> Void)?
    /// Whether the disc offers a pop-up menu now (BD_EVENT_POPUP), on the main queue.
    var onPopup: ((Bool) -> Void)?

    /// Opens the disc with libbluray. Blocking: call it from a thread of its own (`DiscMenuSession.make`).
    init?(disc: DiscFileSystem) {
        files = DiscMenuFiles(disc: disc)
        filesRef = Unmanaged.passRetained(files)
        guard var opened = Self.openDisc(filesRef) else { filesRef.release(); return nil }
        #if DOBBY_BDJ
        // #984: a BD-J disc with the host in the app: start (or reuse) the JVM, hand it to libbluray and open the disc
        // again, as libbluray decides whether it can run the disc's Java when it opens it.
        if opened.info.bdj, DiscBDJ.attach() {
            bd_close(opened.bd)
            guard let again = Self.openDisc(filesRef) else { filesRef.release(); return nil }
            opened = again
            bdjHost = true
        }
        #endif
        info = opened.info
        bd = opened.bd
    }

    private static func openDisc(_ files: Unmanaged<DiscMenuFiles>) -> (bd: OpaquePointer, info: Info)? {
        guard let bd = bd_init() else { return nil }
        guard bd_open_files(bd, files.toOpaque(), discMenuOpenDir, discMenuOpenFile) != 0,
              let di = bd_get_disc_info(bd)?.pointee else { bd_close(bd); return nil }
        return (bd, info(di))
    }

    /// The JVM is attached to libbluray for this disc (#984): its BD-J menu plays.
    private(set) var bdjHost = false

    deinit {
        if let bd { bd_close(bd) }
        filesRef.release()
    }

    /// Opens the disc on a thread of its own; nil when libbluray cannot open it.
    static func make(_ disc: DiscFileSystem) async -> DiscMenuSession? {
        await withCheckedContinuation { done in
            Thread { done.resume(returning: DiscMenuSession(disc: disc)) }.start()
        }
    }

    /// The Linux host's ready rule: an HDMV first play or top menu on a disc with no BD-J.
    static func info(_ di: BLURAY_DISC_INFO) -> Info {
        let fp: UnsafePointer<BLURAY_TITLE>? = di.first_play, tm: UnsafePointer<BLURAY_TITLE>? = di.top_menu
        return DiscMenuRule.info(firstPlay: di.first_play_supported != 0 && fp != nil, firstPlayBdj: (fp?.pointee.bdj ?? 0) != 0,
                                 topMenu: di.top_menu_supported != 0 && tm != nil, topMenuBdj: (tm?.pointee.bdj ?? 0) != 0,
                                 bdjDetected: di.bdj_detected != 0)
    }

    /// Starts the menu play into a new FIFO; its file URL for the player, nil when it cannot start.
    func start(folder: URL) -> URL? {
        guard let bd, DiscMenuRule.playsMenu(isoMode: "menu", engine: true, opened: info, bdjHost: bdjHost) else { return nil }
        #if DOBBY_BDJ
        if info.bdj { guard DiscBDJ.prepare(bd) else { return nil } }
        #endif
        let fifo = folder.appendingPathComponent("dobby-menu-\(UUID().uuidString.lowercased()).ts")
        guard mkfifo(fifo.path, 0o600) == 0 else { return nil }
        let me = Unmanaged.passUnretained(self).toOpaque()
        bd_register_overlay_proc(bd, me, discMenuOverlay)
        bd_register_argb_overlay_proc(bd, me, discMenuArgbOverlay, nil)
        guard bd_play(bd) != 0 else { unlink(fifo.path); return nil }
        let t = Thread { [self] in pump(fifo) }
        t.name = "dobby.disc-menu"
        t.start()
        return fifo
    }

    func stop() { lock.lock(); stopped = true; lock.unlock() }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    /// A remote or controller key (DiscMenuInput).
    func key(_ k: UInt32) {
        lock.lock(); defer { lock.unlock() }
        guard let bd, !stopped else { return }
        _ = bd_user_input(bd, -1, k)
    }

    /// A tap on the overlay plane: move the selection there, then activate the button under it.
    func tap(x: UInt16, y: UInt16) {
        lock.lock(); defer { lock.unlock() }
        guard let bd, !stopped else { return }
        _ = bd_mouse_select(bd, -1, x, y)
        _ = bd_user_input(bd, -1, DiscMenuInput.mouseActivate)
    }

    /// The disc's pop-up menu (a top menu call when the disc has no pop-up).
    func popup() { key(DiscMenuInput.popup) }

    var planeSize: CGSize { lock.lock(); defer { lock.unlock() }; return CGSize(width: canvas.width, height: canvas.height) }

    private func finish(_ reason: String) {
        DispatchQueue.main.async { [weak self] in self?.onEnd?(reason) }
    }

    /// The reader: waits for the player to open the FIFO, then bd_read_ext into it until the play ends.
    private func pump(_ fifo: URL) {
        defer { unlink(fifo.path) }
        var out: Int32 = -1
        while out < 0 {
            if isStopped { finish("stop"); return }
            out = open(fifo.path, O_WRONLY | O_NONBLOCK)
            if out < 0 { usleep(50_000) }
        }
        defer { close(out) }
        _ = fcntl(out, F_SETFL, fcntl(out, F_GETFL) & ~O_NONBLOCK)
        _ = fcntl(out, F_SETNOSIGPIPE, 1)
        var buf = [UInt8](repeating: 0, count: 6144 * 32)
        var reason = "end"
        loop: while !isStopped {
            var ev = BD_EVENT()
            lock.lock()
            guard let bd else { lock.unlock(); break }
            lock.unlock()
            let n = buf.withUnsafeMutableBytes { bd_read_ext(bd, $0.baseAddress, Int32($0.count), &ev) }
            if n < 0 { reason = "read"; break }
            var idle = false
            repeat {
                switch ev.event {
                case UInt32(BD_EVENT_ERROR.rawValue): reason = "error"; break loop
                case UInt32(BD_EVENT_ENCRYPTED.rawValue): reason = "encrypted"; break loop
                case UInt32(BD_EVENT_POPUP.rawValue):
                    let on = ev.param != 0
                    DispatchQueue.main.async { [weak self] in self?.onPopup?(on) }
                case UInt32(BD_EVENT_IDLE.rawValue), UInt32(BD_EVENT_STILL_TIME.rawValue): idle = true
                default: break
                }
            } while ev.event != UInt32(BD_EVENT_NONE.rawValue) && bd_get_event(bd, &ev) != 0
            if n > 0 {
                let wrote = buf.withUnsafeBytes { p -> Bool in
                    var at = 0
                    while at < Int(n) {
                        let w = write(out, p.baseAddress! + at, Int(n) - at)
                        if w <= 0 { return false }
                        at += w
                    }
                    return true
                }
                if !wrote { reason = "closed"; break }
            } else if idle || n == 0 {
                // A menu waiting for a key or a still frame: wait rather than spin.
                usleep(40_000)
            }
        }
        if isStopped { reason = "stop" }
        finish(reason)
    }

    // MARK: Overlay (called by libbluray on the reader thread)

    fileprivate func overlay(_ ov: BD_OVERLAY) {
        guard ov.plane == UInt8(BD_OVERLAY_IG.rawValue) else { return }
        switch UInt32(ov.cmd) {
        case BD_OVERLAY_INIT.rawValue: _ = canvas.reset(width: Int(ov.w), height: Int(ov.h))
        case BD_OVERLAY_CLOSE.rawValue: canvas.free(); show(nil)
        case BD_OVERLAY_CLEAR.rawValue: canvas.clear()
        case BD_OVERLAY_WIPE.rawValue: canvas.wipe(x: Int(ov.x), y: Int(ov.y), w: Int(ov.w), h: Int(ov.h))
        case BD_OVERLAY_HIDE.rawValue: canvas.clear(); show(nil)
        case BD_OVERLAY_FLUSH.rawValue: show(canvas.image())
        case BD_OVERLAY_DRAW.rawValue:
            guard let img = ov.img, let pal = ov.palette else { return }
            let palette = (0..<256).map { DiscMenuCanvas.Palette(y: pal[$0].Y, cr: pal[$0].Cr, cb: pal[$0].Cb, t: pal[$0].T) }
            canvas.drawRLE(x: Int(ov.x), y: Int(ov.y), w: Int(ov.w), h: Int(ov.h),
                           runs: Self.runs(img, w: Int(ov.w), h: Int(ov.h)), palette: palette)
        default: break
        }
    }

    fileprivate func argb(_ ov: BD_ARGB_OVERLAY) {
        guard ov.plane == UInt8(BD_OVERLAY_IG.rawValue) else { return }
        switch UInt32(ov.cmd) {
        case BD_ARGB_OVERLAY_INIT.rawValue: _ = canvas.reset(width: Int(ov.w), height: Int(ov.h))
        case BD_ARGB_OVERLAY_CLOSE.rawValue: canvas.free(); show(nil)
        case BD_ARGB_OVERLAY_FLUSH.rawValue: show(canvas.image())
        case BD_ARGB_OVERLAY_DRAW.rawValue:
            guard let p = ov.argb, ov.h > 0 else { return }
            let count = Int(ov.stride) * (Int(ov.h) - 1) + Int(ov.w)
            canvas.drawARGB(x: Int(ov.x), y: Int(ov.y), w: Int(ov.w), h: Int(ov.h), stride: Int(ov.stride),
                            argb: UnsafeBufferPointer(start: p, count: count))
        default: break
        }
    }

    /// The runs of one RLE object: per row until its width is filled, plus a row's end-of-line run.
    static func runs(_ img: UnsafePointer<BD_PG_RLE_ELEM>, w: Int, h: Int) -> [DiscMenuCanvas.Run] {
        var out: [DiscMenuCanvas.Run] = []
        var i = 0
        for _ in 0..<h {
            var col = 0
            while col < w, img[i].len != 0 { out.append(.init(len: img[i].len, color: img[i].color)); col += Int(img[i].len); i += 1 }
            if img[i].len == 0 { out.append(.init(len: 0, color: 0)); i += 1 }
        }
        return out
    }

    private func show(_ image: CGImage?) {
        DispatchQueue.main.async { [weak self] in self?.onOverlay?(image) }
    }
}

// MARK: libbluray callbacks (C function pointers: no captures; the handle carries the Swift object)

private func discMenuOverlay(_ handle: UnsafeMutableRawPointer?, _ ov: UnsafePointer<BD_OVERLAY>?) {
    guard let handle, let ov else { return }
    Unmanaged<DiscMenuSession>.fromOpaque(handle).takeUnretainedValue().overlay(ov.pointee)
}

private func discMenuArgbOverlay(_ handle: UnsafeMutableRawPointer?, _ ov: UnsafePointer<BD_ARGB_OVERLAY>?) {
    guard let handle, let ov else { return }
    Unmanaged<DiscMenuSession>.fromOpaque(handle).takeUnretainedValue().argb(ov.pointee)
}

private final class DiscMenuDir { var names: [String]; var at = 0; init(_ n: [String]) { names = n } }

private func discMenuOpenDir(_ handle: UnsafeMutableRawPointer?, _ path: UnsafePointer<CChar>?) -> UnsafeMutablePointer<BD_DIR_H>? {
    guard let handle, let path else { return nil }
    let files = Unmanaged<DiscMenuFiles>.fromOpaque(handle).takeUnretainedValue()
    guard let names = files.list(String(cString: path)) else { return nil }
    let d = UnsafeMutablePointer<BD_DIR_H>.allocate(capacity: 1)
    d.initialize(to: BD_DIR_H())
    d.pointee.internal = Unmanaged.passRetained(DiscMenuDir(names)).toOpaque()
    d.pointee.close = { d in
        guard let d else { return }
        if let p = d.pointee.internal { Unmanaged<DiscMenuDir>.fromOpaque(p).release() }
        d.deallocate()
    }
    d.pointee.read = { d, entry in
        guard let d, let entry, let p = d.pointee.internal else { return -1 }
        let dir = Unmanaged<DiscMenuDir>.fromOpaque(p).takeUnretainedValue()
        guard dir.at < dir.names.count else { return 1 }
        let name = Array(dir.names[dir.at].utf8.prefix(255))
        dir.at += 1
        withUnsafeMutableBytes(of: &entry.pointee.d_name) { raw in
            raw.initializeMemory(as: UInt8.self, repeating: 0)
            raw.copyBytes(from: name)
        }
        return 0
    }
    return d
}

private func discMenuOpenFile(_ handle: UnsafeMutableRawPointer?, _ path: UnsafePointer<CChar>?) -> UnsafeMutablePointer<BD_FILE_H>? {
    guard let handle, let path else { return nil }
    let files = Unmanaged<DiscMenuFiles>.fromOpaque(handle).takeUnretainedValue()
    guard let reader = files.open(String(cString: path)) else { return nil }
    let f = UnsafeMutablePointer<BD_FILE_H>.allocate(capacity: 1)
    f.initialize(to: BD_FILE_H())
    f.pointee.internal = Unmanaged.passRetained(reader).toOpaque()
    func r(_ f: UnsafeMutablePointer<BD_FILE_H>?) -> DiscMenuFiles.Reader? {
        guard let p = f?.pointee.internal else { return nil }
        return Unmanaged<DiscMenuFiles.Reader>.fromOpaque(p).takeUnretainedValue()
    }
    f.pointee.close = { f in
        guard let f else { return }
        if let p = f.pointee.internal { Unmanaged<DiscMenuFiles.Reader>.fromOpaque(p).release() }
        f.deallocate()
    }
    f.pointee.seek = { f, off, whence in
        guard let p = f?.pointee.internal else { return -1 }
        return Unmanaged<DiscMenuFiles.Reader>.fromOpaque(p).takeUnretainedValue().seek(off, whence: whence)
    }
    f.pointee.tell = { f in
        guard let p = f?.pointee.internal else { return -1 }
        return Unmanaged<DiscMenuFiles.Reader>.fromOpaque(p).takeUnretainedValue().position
    }
    f.pointee.eof = { f in
        guard let p = f?.pointee.internal else { return 1 }
        return Unmanaged<DiscMenuFiles.Reader>.fromOpaque(p).takeUnretainedValue().atEnd ? 1 : 0
    }
    f.pointee.read = { f, buf, size in
        guard let p = f?.pointee.internal, let buf, size >= 0 else { return -1 }
        return Int64(Unmanaged<DiscMenuFiles.Reader>.fromOpaque(p).takeUnretainedValue().read(into: buf, count: Int(size)))
    }
    f.pointee.write = { _, _, _ in -1 }
    _ = r
    return f
}
#endif

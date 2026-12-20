import CoreGraphics
import Foundation

// #978: HDMV (non-Java) Blu-ray menus. The parts here need no libbluray (Tests/DiscMenuCheck builds them alone):
// the overlay canvas (the Linux host's overlay.c port), the input mapping (touch point and remote keys to
// libbluray's), and a blocking file view of a DiscFileSystem for libbluray's own reader thread. The libbluray
// session itself is in DiscMenuSession.swift.

/// The menu overlay: premultiplied BGRA (CGImage's byteOrder32Little + premultipliedFirst), sized by the disc's
/// overlay plane (1920x1080 on every Blu-ray). Palette (RLE) draws convert BT.709-ish YCbCr as the Linux host does.
struct DiscMenuCanvas: Equatable {
    struct Palette: Equatable { let y: UInt8, cr: UInt8, cb: UInt8, t: UInt8 }
    struct Run: Equatable { let len: UInt16, color: UInt16 }

    private(set) var width = 0
    private(set) var height = 0
    private(set) var px: [UInt8] = []

    /// A new plane, cleared; false (and no plane) for a size off the 1..4096 range.
    mutating func reset(width w: Int, height h: Int) -> Bool {
        guard w > 0, h > 0, w <= 4096, h <= 4096 else { free(); return false }
        width = w
        height = h
        px = [UInt8](repeating: 0, count: w * h * 4)
        return true
    }

    mutating func free() { width = 0; height = 0; px = [] }
    mutating func clear() { for i in px.indices { px[i] = 0 } }

    /// The rectangle clipped to the plane, or nil when nothing of it is on the plane.
    private func clip(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> (Int, Int, Int, Int)? {
        guard !px.isEmpty, x >= 0, y >= 0, x < width, y < height else { return nil }
        let cw = min(w, width - x), ch = min(h, height - y)
        return cw > 0 && ch > 0 ? (x, y, cw, ch) : nil
    }

    mutating func wipe(x: Int, y: Int, w: Int, h: Int) {
        guard let (x, y, w, h) = clip(x, y, w, h) else { return }
        for r in 0..<h { let at = ((y + r) * width + x) * 4; for i in at..<(at + w * 4) { px[i] = 0 } }
    }

    /// One palette entry as premultiplied B, G, R, A.
    static func color(_ e: Palette) -> [UInt8] {
        func sat(_ v: Double) -> UInt8 { v < 0 ? 0 : v > 255 ? 255 : UInt8(v + 0.5) }
        let y = 1.164 * (Double(e.y) - 16), cb = Double(e.cb) - 128, cr = Double(e.cr) - 128, a = Double(e.t) / 255
        return [sat((y + 2.112 * cb) * a), sat((y - 0.213 * cb - 0.533 * cr) * a), sat((y + 1.793 * cr) * a), e.t]
    }

    /// An RLE (palette) object at x, y of w x h. A row ends when its width is filled or at an end-of-line run
    /// (len 0), which is then consumed; runs past the plane are cut.
    mutating func drawRLE(x: Int, y: Int, w: Int, h: Int, runs: [Run], palette: [Palette]) {
        guard !px.isEmpty, x >= 0, y >= 0 else { return }
        let pal = (0..<256).map { $0 < palette.count ? Self.color(palette[$0]) : [0, 0, 0, 0] }
        var i = 0
        for r in 0..<h {
            var col = 0
            while col < w, i < runs.count, runs[i].len != 0 {
                let n = min(Int(runs[i].len), w - col), py = y + r, c = pal[Int(runs[i].color & 0xff)]
                if py < height {
                    for k in 0..<n where x + col + k < width {
                        let at = (py * width + x + col + k) * 4
                        px[at] = c[0]; px[at + 1] = c[1]; px[at + 2] = c[2]; px[at + 3] = c[3]
                    }
                }
                col += n
                i += 1
            }
            if i < runs.count, runs[i].len == 0 { i += 1 }
        }
    }

    /// An ARGB (straight alpha, 0xAARRGGBB) object at x, y of w x h with `stride` pixels a row.
    mutating func drawARGB(x: Int, y: Int, w: Int, h: Int, stride: Int, argb: UnsafeBufferPointer<UInt32>) {
        guard !px.isEmpty, x >= 0, y >= 0 else { return }
        for r in 0..<h where y + r < height {
            for k in 0..<w where x + k < width {
                let s = r * stride + k
                guard s < argb.count else { return }
                let v = argb[s], a = v >> 24, at = ((y + r) * width + x + k) * 4
                px[at] = UInt8(((v & 0xff) * a + 127) / 255)
                px[at + 1] = UInt8((((v >> 8) & 0xff) * a + 127) / 255)
                px[at + 2] = UInt8((((v >> 16) & 0xff) * a + 127) / 255)
                px[at + 3] = UInt8(a)
            }
        }
    }

    var visible: Bool { stride(from: 3, to: px.count, by: 4).contains { px[$0] != 0 } }

    /// The plane as an image; nil when it is empty or fully transparent (the layer is then hidden).
    func image() -> CGImage? {
        guard visible, let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue
                                                | CGImageAlphaInfo.premultipliedFirst.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Input to the menu: libbluray's key codes (keys.h, BD_VK_*) and touch points on the overlay plane.
enum DiscMenuInput {
    static let up: UInt32 = 12, down: UInt32 = 13, left: UInt32 = 14, right: UInt32 = 15, enter: UInt32 = 16
    static let rootMenu: UInt32 = 10, popup: UInt32 = 11, mouseActivate: UInt32 = 17

    /// The key of a navigation command (the page's and the remote's names, as the Linux host's bdo_key).
    static func key(_ name: String) -> UInt32? {
        switch name {
        case "up": return up
        case "down": return down
        case "left": return left
        case "right": return right
        case "ok", "select", "enter": return enter
        case "popup": return popup
        case "menu", "root": return rootMenu
        default:
            if name.count == 1, let d = name.first?.wholeNumberValue { return UInt32(d) }
            return nil
        }
    }

    /// A tap at `point` in a view of `view` size, where the video (and the overlay plane over it, `plane` pixels)
    /// is drawn aspect-fit, as a point on the plane; nil outside the picture.
    static func planePoint(_ point: CGPoint, view: CGSize, plane: CGSize) -> (x: UInt16, y: UInt16)? {
        guard view.width > 0, view.height > 0, plane.width > 0, plane.height > 0 else { return nil }
        let scale = min(view.width / plane.width, view.height / plane.height)
        let ox = (view.width - plane.width * scale) / 2, oy = (view.height - plane.height * scale) / 2
        let x = (point.x - ox) / scale, y = (point.y - oy) / scale
        guard x >= 0, y >= 0, x < plane.width, y < plane.height else { return nil }
        return (UInt16(x), UInt16(y))
    }
}

/// A blocking view of a DiscFileSystem for libbluray, which reads from its own thread: listings and files by
/// path, each file read through a chunk cache (libbluray reads in 6 KB aligned units; one range request per unit
/// would stall playback). Never call it from Swift concurrency's pool: it waits on a semaphore.
final class DiscMenuFiles: @unchecked Sendable {
    static let chunk = 1 << 20
    let disc: DiscFileSystem
    let timeout: DispatchTimeInterval

    init(disc: DiscFileSystem, timeout: DispatchTimeInterval = .seconds(30)) {
        self.disc = disc
        self.timeout = timeout
    }

    /// The result of an async call, waited for; nil on an error or a timeout.
    func wait<T>(_ op: @escaping @Sendable () async throws -> T) -> T? {
        let done = DispatchSemaphore(value: 0)
        let box = Box<T>()
        Task.detached { box.value = try? await op(); done.signal() }
        return done.wait(timeout: .now() + timeout) == .success ? box.value : nil
    }

    private final class Box<T>: @unchecked Sendable { var value: T? }

    /// The names in a disc folder (libbluray's relative paths use `/`; a leading one is dropped).
    func list(_ path: String) -> [String]? {
        let p = Self.clean(path), disc = disc
        return wait { try await disc.list(p) }
    }

    func open(_ path: String) -> Reader? {
        let p = Self.clean(path), disc = disc
        guard let f = wait({ try await disc.file(p) }), let f else { return nil }
        return Reader(files: self, file: f)
    }

    static func clean(_ p: String) -> String {
        p.split(separator: "/").filter { !$0.isEmpty && $0 != "." }.joined(separator: "/")
    }

    final class Reader {
        let files: DiscMenuFiles
        let file: DiscFile
        private(set) var position: Int64 = 0
        private var cacheAt: Int64 = -1
        private var cache = Data()

        init(files: DiscMenuFiles, file: DiscFile) { self.files = files; self.file = file }

        var size: Int64 { file.size }
        var atEnd: Bool { position >= file.size }

        /// Moves to `offset` from the start (0), the current position (1) or the end (2); -1 past the bounds.
        func seek(_ offset: Int64, whence: Int32) -> Int64 {
            let base: Int64 = whence == 0 ? 0 : whence == 1 ? position : whence == 2 ? file.size : -1
            guard base >= 0 else { return -1 }
            let to = base + offset
            guard to >= 0, to <= file.size else { return -1 }
            position = to
            return to
        }

        /// Up to `count` bytes at the position into `buf`; the count copied, 0 at the end, -1 on a read error.
        func read(into buf: UnsafeMutableRawPointer, count: Int) -> Int {
            var done = 0
            while done < count, position < file.size {
                if cacheAt < 0 || position < cacheAt || position >= cacheAt + Int64(cache.count) {
                    let at = position - position % Int64(DiscMenuFiles.chunk), f = file, src = files.disc.source
                    guard let data = files.wait({ try await f.read(src, offset: at, length: DiscMenuFiles.chunk) }),
                          !data.isEmpty else { return done > 0 ? done : -1 }
                    cacheAt = at
                    cache = data
                }
                let from = Int(position - cacheAt), n = min(count - done, cache.count - from)
                cache.withUnsafeBytes { src in (buf + done).copyMemory(from: src.baseAddress! + from, byteCount: n) }
                done += n
                position += Int64(n)
            }
            return done
        }
    }
}

/// The menu decisions, pure so Tests/DiscMenuCheck pins them: the Linux host's ready rule (dobby-bd.c), the same rule
/// over a disc's own index.bdmv and MovieObject.bdmv bytes (the titles answer reads those, so the chooser needs no
/// libbluray open), and whether a payload plays the menu or falls back to the main film (#977).
enum DiscMenuRule {
    struct Info: Equatable { let hdmvMenu: Bool; let bdj: Bool }

    /// libbluray's disc info to the answer: an HDMV first play or top menu, on a disc with no BD-J anywhere.
    static func info(firstPlay: Bool, firstPlayBdj: Bool, topMenu: Bool, topMenuBdj: Bool, bdjDetected: Bool) -> Info {
        let fp = firstPlay && !firstPlayBdj, tm = topMenu && !topMenuBdj
        return Info(hdmvMenu: (fp || tm) && !bdjDetected, bdj: bdjDetected)
    }

    /// The same rule over index.bdmv (INDX: first play, top menu, titles; object type 1 HDMV, 2 BD-J) and
    /// MovieObject.bdmv (MOBJ: the object count). An HDMV entry counts only when its movie object exists. nil for
    /// bytes that are not an index.
    static func info(index: Data, movieObjects: Data?) -> Info? {
        let b = [UInt8](index)
        func u16(_ o: Int) -> Int? { o + 2 <= b.count ? Int(b[o]) << 8 | Int(b[o + 1]) : nil }
        func u32(_ o: Int) -> Int? { o + 4 <= b.count ? Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3]) : nil }
        guard b.count >= 40, String(decoding: b[0..<4], as: UTF8.self) == "INDX", let start = u32(8) else { return nil }
        let objects = movieObjectCount(movieObjects)
        // indexes: length(4), first play(12), top menu(12), title count(2), titles(12 each)
        func entry(_ o: Int) -> (hdmv: Bool, bdj: Bool)? {
            guard o + 12 <= b.count else { return nil }
            switch b[o] >> 6 {
            case 1: guard let ref = u16(o + 6) else { return nil }; return (ref != 0xffff && ref < objects, false)
            case 2: return (false, true)
            default: return (false, false)
            }
        }
        guard let fp = entry(start + 4), let tm = entry(start + 16), let n = u16(start + 28) else { return nil }
        var bdjTitle = false
        for i in 0..<n {
            guard let t = entry(start + 30 + i * 12) else { return nil }
            bdjTitle = bdjTitle || t.bdj
        }
        return info(firstPlay: fp.hdmv || fp.bdj, firstPlayBdj: fp.bdj, topMenu: tm.hdmv || tm.bdj, topMenuBdj: tm.bdj,
                    bdjDetected: fp.bdj || tm.bdj || bdjTitle)
    }

    /// MovieObject.bdmv's object count (MOBJ, the objects block at 40: length(4), reserved(4), count(2)); 0 when
    /// absent or unreadable, so no HDMV entry counts.
    static func movieObjectCount(_ d: Data?) -> Int {
        guard let d, d.count >= 50 else { return 0 }
        let b = [UInt8](d)
        guard String(decoding: b[0..<4], as: UTF8.self) == "MOBJ" else { return 0 }
        return Int(b[48]) << 8 | Int(b[49])
    }

    /// The titles answer's flags on this build: hdmvMenu only where the engine is linked; bdj only where the BD-J
    /// host is in the app too (#984, `bdjHost`), so the chooser shows a BD-J disc's menu row only where it plays.
    /// `gate` is BDJGate.enabled: off, bdj is false whatever the host.
    static func answerFlags(_ info: Info?, engine: Bool, bdjHost: Bool = false,
                            gate: Bool = BDJGate.enabled) -> (hdmvMenu: Bool, bdj: Bool) {
        (engine && (info?.hdmvMenu ?? false), engine && gate && bdjHost && (info?.bdj ?? false))
    }

    /// A payload plays the menu only when it asks for it, the engine is linked, libbluray opened the disc, and the
    /// disc is HDMV with no BD-J, or BD-J with the BD-J host attached (#984); anything else plays the main film as #977 does.
    /// `gate` is BDJGate.enabled: off, a BD-J disc never plays its menu.
    static func playsMenu(isoMode: String?, engine: Bool, opened: Info?, bdjHost: Bool = false,
                          gate: Bool = BDJGate.enabled) -> Bool {
        guard isoMode == "menu", engine, let opened else { return false }
        return opened.bdj ? gate && bdjHost : opened.hdmvMenu
    }
}

/// Navigation while a disc menu plays: remote, keyboard and controller keys to libbluray keys, and Back, which
/// calls the disc's menu first and leaves on a second press (any other key or a tap re-arms it).
enum DiscMenuNav: Equatable { case up, down, left, right, select, back }

enum DiscMenuAction: Equatable { case key(UInt32), leave }

struct DiscMenuBack {
    private(set) var armed = false

    mutating func handle(_ nav: DiscMenuNav) -> DiscMenuAction {
        switch nav {
        case .back:
            if armed { armed = false; return .leave }
            armed = true
            return .key(DiscMenuInput.rootMenu)
        case .up: armed = false; return .key(DiscMenuInput.up)
        case .down: armed = false; return .key(DiscMenuInput.down)
        case .left: armed = false; return .key(DiscMenuInput.left)
        case .right: armed = false; return .key(DiscMenuInput.right)
        case .select: armed = false; return .key(DiscMenuInput.enter)
        }
    }

    mutating func tapped() { armed = false }
}

extension DiscMenuInput {
    /// A controller's d-pad (x, y in -1...1, up positive) to a direction; nil at rest.
    static func pad(x: Float, y: Float) -> DiscMenuNav? {
        if abs(x) < 0.5 && abs(y) < 0.5 { return nil }
        if abs(y) >= abs(x) { return y > 0 ? .up : .down }
        return x > 0 ? .right : .left
    }

    /// A tap goes to the menu only while a menu session is live, its overlay is on screen and the player's own
    /// controls are hidden; otherwise it shows or hides the controls as on any play.
    static func tapGoesToMenu(live: Bool, overlayShown: Bool, controlsVisible: Bool) -> Bool {
        live && overlayShown && !controlsVisible
    }
}

extension DiscMenuRule {
    /// The engine is linked (Vendor/Bluray.xcframework, iOS only).
    #if canImport(Bluray)
    static let engine = true
    #else
    static let engine = false
    #endif

    /// The BD-J host (JVM and layer) is in this build and bundle (#984).
    #if canImport(Bluray) && DOBBY_BDJ
    static var bdjHost: Bool { BDJGate.enabled && DiscBDJ.available }
    #else
    static let bdjHost = false
    #endif
}

extension DiscMenuInput {
    /// Every Blu-ray's graphics plane, used until the disc's overlay reports its own size.
    static let plane = CGSize(width: 1920, height: 1080)
}

/// What the player drives of a live menu session (DiscMenuSession; the protocol keeps the coordinator free of
/// libbluray on builds without it).
protocol DiscMenuControl: AnyObject {
    var onOverlay: ((CGImage?) -> Void)? { get set }
    var onEnd: ((String) -> Void)? { get set }
    var onPopup: ((Bool) -> Void)? { get set }
    var planeSize: CGSize { get }
    func key(_ k: UInt32)
    func tap(x: UInt16, y: UInt16)
    func popup()
    func stop()
}

extension DiscMenuInput {
    /// A key goes to the menu while a session is live and the player's controls are hidden: Back always (the
    /// disc's menu, then leave), the arrows and select only while the menu's overlay is on screen, so the film
    /// under a closed menu keeps the player's own OK (show the controls).
    static func keyGoesToMenu(_ nav: DiscMenuNav, live: Bool, overlayShown: Bool, controlsVisible: Bool) -> Bool {
        guard live, !controlsVisible else { return false }
        return nav == .back || overlayShown
    }
}

/// The app's one BD-J switch. OFF in shipped builds until #985 confines the disc code's file mutators (delete,
/// rename, mkdir, chmod, the setters, hard links and symlinks): until then a disc could delete app files or hard-link
/// an outside file into its store and read it. Off: the titles answer says bdj false, a BD-J disc in menu mode plays
/// the main film, and the JVM is never created (DiscBDJ.attach); HDMV menus are unaffected. The self-tests
/// (scripts/bdj-selftest.sh) build the host without the app and run BD-J regardless. #985 flips it (and the
/// run-checks pin).
enum BDJGate {
    static let enabled = false
}

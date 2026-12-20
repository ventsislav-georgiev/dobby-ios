import CoreGraphics
import Foundation

// #978: the HDMV disc menu's pure parts (Dobby/Disc/DiscMenu.swift), without libbluray: the hdmvMenu/bdj rule over
// synthetic index.bdmv and MovieObject.bdmv bytes (the shapes the Linux shell's bd-menu fixture writes), the titles
// answer's flags, the menu-or-main-film fallback, the overlay canvas (palette and ARGB draws to premultiplied BGRA),
// the key, pad, Back and tap mapping. DISC_MENU_FIXTURE=<a BDMV folder> also reads a real fixture's two files.
@main
enum DiscMenuCheck {
    static func check(_ condition: Bool, _ what: String) {
        guard condition else {
            FileHandle.standardError.write(Data("FAIL: \(what)\n".utf8))
            exit(1)
        }
    }

    static func be16(_ n: Int) -> [UInt8] { [UInt8(n >> 8 & 0xff), UInt8(n & 0xff)] }
    static func be32(_ n: Int) -> [UInt8] { [UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)] }
    static func block(_ b: [UInt8]) -> [UInt8] { be32(b.count) + b }

    /// One first-play / top-menu / title entry: 1 HDMV (movie object idRef), 2 BD-J (a JAR name), 0 none.
    static func entry(_ type: Int, _ idRef: Int) -> [UInt8] {
        if type == 2 { return [0x80, 0, 0, 0, 0x40, 0] + Array("00000".utf8) + [0] }
        return [UInt8(type << 6), 0, 0, 0, 0x40, 0] + be16(type != 0 ? idRef : 0xffff) + be32(0)
    }

    static func index(firstPlay: Int = 1, topMenu: Int = 1, titles: [Int] = [1]) -> Data {
        let appInfo = block([UInt8](repeating: 0, count: 34))
        let list = titles.flatMap { entry($0, 0) }
        let indexes = block(entry(firstPlay, 0) + entry(topMenu, 1) + be16(titles.count) + list)
        var head = [UInt8](repeating: 0, count: 40)
        head.replaceSubrange(0..<8, with: Array("INDX0200".utf8))
        head.replaceSubrange(8..<12, with: be32(40 + appInfo.count))
        return Data(head + appInfo + indexes)
    }

    static func movieObjects(_ n: Int) -> Data {
        let obj = be16(0) + be16(1) + [0x22, 0x80, 0, 0] + be32(0) + be32(0)
        var head = [UInt8](repeating: 0, count: 40)
        head.replaceSubrange(0..<8, with: Array("MOBJ0200".utf8))
        return Data(head + block(be32(0) + be16(n) + Array(repeating: obj, count: n).flatMap { $0 }))
    }

    static func rule() {
        typealias I = DiscMenuRule.Info
        let two = movieObjects(2)
        check(DiscMenuRule.movieObjectCount(two) == 2, "MovieObject count")
        check(DiscMenuRule.movieObjectCount(nil) == 0 && DiscMenuRule.movieObjectCount(Data("MOBX".utf8 + [UInt8](repeating: 0, count: 60))) == 0,
              "no or foreign MovieObject: no objects")
        check(DiscMenuRule.info(index: index(), movieObjects: two) == I(hdmvMenu: true, bdj: false), "HDMV first play and top menu")
        check(DiscMenuRule.info(index: index(firstPlay: 0), movieObjects: two) == I(hdmvMenu: true, bdj: false), "HDMV top menu alone")
        check(DiscMenuRule.info(index: index(topMenu: 0), movieObjects: two) == I(hdmvMenu: true, bdj: false), "HDMV first play alone")
        check(DiscMenuRule.info(index: index(firstPlay: 0, topMenu: 0), movieObjects: two) == I(hdmvMenu: false, bdj: false), "no menu objects")
        check(DiscMenuRule.info(index: index(firstPlay: 2), movieObjects: two) == I(hdmvMenu: false, bdj: true), "BD-J first play")
        check(DiscMenuRule.info(index: index(topMenu: 2), movieObjects: two) == I(hdmvMenu: false, bdj: true), "BD-J top menu")
        check(DiscMenuRule.info(index: index(titles: [1, 2]), movieObjects: two) == I(hdmvMenu: false, bdj: true), "a BD-J title")
        check(DiscMenuRule.info(index: index(firstPlay: 0), movieObjects: movieObjects(1)) == I(hdmvMenu: false, bdj: false),
              "a top menu on a missing movie object does not count")
        check(DiscMenuRule.info(index: index(), movieObjects: nil) == I(hdmvMenu: false, bdj: false), "no MovieObject: no HDMV menu")
        check(DiscMenuRule.info(index: Data("MOBJ0200".utf8 + [UInt8](repeating: 0, count: 80)), movieObjects: two) == nil, "not an index")
        check(DiscMenuRule.info(index: index().prefix(60), movieObjects: two) == nil, "a cut index")
        check(DiscMenuRule.info(firstPlay: true, firstPlayBdj: false, topMenu: false, topMenuBdj: false, bdjDetected: true)
              == I(hdmvMenu: false, bdj: true), "BD-J anywhere wins over an HDMV first play")
        check(DiscMenuRule.info(firstPlay: false, firstPlayBdj: false, topMenu: true, topMenuBdj: true, bdjDetected: false)
              == I(hdmvMenu: false, bdj: false), "a BD-J top menu is no HDMV menu")
        if let dir = ProcessInfo.processInfo.environment["DISC_MENU_FIXTURE"] {
            let u = URL(fileURLWithPath: dir)
            let idx = try? Data(contentsOf: u.appendingPathComponent("BDMV/index.bdmv"))
            let mob = try? Data(contentsOf: u.appendingPathComponent("BDMV/MovieObject.bdmv"))
            check(idx.flatMap { DiscMenuRule.info(index: $0, movieObjects: mob) } == I(hdmvMenu: true, bdj: false),
                  "the Linux shell's bd-menu fixture is an HDMV menu disc")
            print("DiscMenuCheck: fixture \(dir) read as an HDMV menu")
        }

        let hdmv = I(hdmvMenu: true, bdj: false), bdj = I(hdmvMenu: false, bdj: true)
        check(DiscMenuRule.answerFlags(hdmv, engine: true) == (true, false), "answer: HDMV with the engine")
        check(DiscMenuRule.answerFlags(hdmv, engine: false) == (false, false), "answer: no engine, no menu row")
        check(DiscMenuRule.answerFlags(bdj, engine: true) == (false, false), "answer: bdj stays false without the BD-J host")
        check(DiscMenuRule.answerFlags(bdj, engine: true, bdjHost: true, gate: true) == (false, true), "answer: bdj with the BD-J host (#984)")
        check(DiscMenuRule.answerFlags(bdj, engine: false, bdjHost: true, gate: true) == (false, false), "answer: no engine, no BD-J row")
        check(DiscMenuRule.answerFlags(hdmv, engine: true, bdjHost: true) == (true, false), "answer: an HDMV disc is no BD-J one")
        check(DiscMenuRule.answerFlags(nil, engine: true) == (false, false), "answer: an unreadable index")

        check(DiscMenuRule.playsMenu(isoMode: "menu", engine: true, opened: hdmv), "menu: HDMV disc plays its menu")
        check(!DiscMenuRule.playsMenu(isoMode: "main", engine: true, opened: hdmv), "menu: only isoMode menu")
        check(!DiscMenuRule.playsMenu(isoMode: nil, engine: true, opened: hdmv), "menu: no isoMode")
        check(!DiscMenuRule.playsMenu(isoMode: "menu", engine: false, opened: hdmv), "fallback: no engine")
        check(!DiscMenuRule.playsMenu(isoMode: "menu", engine: true, opened: nil), "fallback: libbluray cannot open it")
        check(!DiscMenuRule.playsMenu(isoMode: "menu", engine: true, opened: bdj), "fallback: a BD-J disc")
        check(DiscMenuRule.playsMenu(isoMode: "menu", engine: true, opened: bdj, bdjHost: true, gate: true), "menu: a BD-J disc with the host (#984)")
        check(!DiscMenuRule.playsMenu(isoMode: "main", engine: true, opened: bdj, bdjHost: true, gate: true), "menu: BD-J only on isoMode menu")
        check(!DiscMenuRule.playsMenu(isoMode: "menu", engine: false, opened: bdj, bdjHost: true, gate: true), "fallback: BD-J with no engine")
        check(DiscMenuRule.playsMenu(isoMode: "menu", engine: true, opened: hdmv, bdjHost: true), "menu: HDMV still plays with the host")
        check(!DiscMenuRule.playsMenu(isoMode: "menu", engine: true, opened: I(hdmvMenu: true, bdj: true)), "fallback: HDMV with BD-J")
        check(!DiscMenuRule.playsMenu(isoMode: "menu", engine: true, opened: I(hdmvMenu: false, bdj: false)), "fallback: no menu")

        // #985: the shipped gate is on (the sandbox confines the disc code); with the default gate the host decides
        check(BDJGate.enabled, "the shipped BD-J gate is on (#985)")
        check(DiscMenuRule.answerFlags(bdj, engine: true, bdjHost: true) == (false, true), "shipped gate: the titles answer offers BD-J with the host")
        check(DiscMenuRule.playsMenu(isoMode: "menu", engine: true, opened: bdj, bdjHost: true), "shipped gate: a BD-J disc plays its menu with the host")
        check(!DiscMenuRule.playsMenu(isoMode: "menu", engine: true, opened: bdj), "shipped gate: no host given, a BD-J disc plays the main film")
        // the gate turned off still turns BD-J off whole, HDMV untouched
        check(DiscMenuRule.answerFlags(bdj, engine: true, bdjHost: true, gate: false) == (false, false), "gate off: the titles answer says bdj false")
        check(!DiscMenuRule.playsMenu(isoMode: "menu", engine: true, opened: bdj, bdjHost: true, gate: false), "gate off: a BD-J disc plays the main film")
        check(DiscMenuRule.playsMenu(isoMode: "menu", engine: true, opened: hdmv, bdjHost: true, gate: false), "gate off: HDMV menus still play")
        check(DiscMenuRule.answerFlags(hdmv, engine: true, bdjHost: true, gate: false) == (true, false), "gate off: HDMV menu row stays")
    }

    static func px(_ c: DiscMenuCanvas, _ x: Int, _ y: Int) -> [UInt8] { let at = (y * c.width + x) * 4; return Array(c.px[at..<(at + 4)]) }

    static func canvas() {
        var c = DiscMenuCanvas()
        check(!c.reset(width: 0, height: 10) && c.px.isEmpty, "a zero plane is refused")
        check(!c.reset(width: 5000, height: 10) && c.px.isEmpty, "an oversized plane is refused")
        check(c.reset(width: 8, height: 4) && c.px.count == 8 * 4 * 4, "an 8x4 plane")
        check(c.image() == nil && !c.visible, "an empty plane has no image")
        let white = DiscMenuCanvas.Palette(y: 235, cr: 128, cb: 128, t: 255)
        let half = DiscMenuCanvas.Palette(y: 235, cr: 128, cb: 128, t: 128)
        check(DiscMenuCanvas.color(white) == [255, 255, 255, 255], "palette white")
        check(DiscMenuCanvas.color(half) == [128, 128, 128, 128], "palette alpha premultiplies")
        let red = DiscMenuCanvas.color(.init(y: 63, cr: 240, cb: 102, t: 255))
        check(red[2] > 200 && red[0] < 40 && red[1] < 40, "palette red is red in BGRA order (\(red))")
        let pal = [DiscMenuCanvas.Palette(y: 16, cr: 128, cb: 128, t: 0), white, half]
        // Row 0: 2 white then end of line; row 1: 1 half, 5 white (cut at w 3), end of line.
        c.drawRLE(x: 1, y: 1, w: 3, h: 2, runs: [.init(len: 2, color: 1), .init(len: 0, color: 0),
                                                .init(len: 1, color: 2), .init(len: 5, color: 1), .init(len: 0, color: 0)], palette: pal)
        check(px(c, 1, 1) == [255, 255, 255, 255] && px(c, 2, 1) == [255, 255, 255, 255], "RLE row 0")
        check(px(c, 3, 1) == [0, 0, 0, 0], "an end of line leaves the rest of the row")
        check(px(c, 1, 2) == [128, 128, 128, 128] && px(c, 3, 2) == [255, 255, 255, 255], "RLE row 1 after the end of line")
        check(px(c, 4, 2) == [0, 0, 0, 0], "a run is cut at the object's width")
        check(c.visible, "drawn plane is visible")
        let img = c.image()
        check(img?.width == 8 && img?.height == 4 && img?.bitsPerPixel == 32, "the image is the plane")
        check(img.map { $0.alphaInfo == .premultipliedFirst && $0.bitmapInfo.contains(.byteOrder32Little) } == true, "BGRA premultiplied")
        c.wipe(x: 2, y: 1, w: 100, h: 1)
        check(px(c, 1, 1) == [255, 255, 255, 255] && px(c, 2, 1) == [0, 0, 0, 0], "wipe clips to the plane")
        c.drawRLE(x: 6, y: 3, w: 4, h: 2, runs: [.init(len: 4, color: 1), .init(len: 0, color: 0), .init(len: 4, color: 1)], palette: pal)
        check(px(c, 7, 3) == [255, 255, 255, 255], "RLE past the plane edge is cut, not dropped")
        let argb: [UInt32] = [0x80FF_0000, 0xFF00_FF00, 0x0000_00FF, 0xFFFF_FFFF]
        argb.withUnsafeBufferPointer { c.drawARGB(x: 0, y: 0, w: 2, h: 2, stride: 2, argb: $0) }
        check(px(c, 0, 0) == [0, 0, 128, 128], "ARGB red at half alpha premultiplied to BGRA")
        check(px(c, 1, 0) == [0, 255, 0, 255], "ARGB green")
        check(px(c, 0, 1) == [0, 0, 0, 0], "ARGB fully transparent")
        check(px(c, 1, 1) == [255, 255, 255, 255], "ARGB stride reaches row 1")
        c.clear()
        check(!c.visible && c.image() == nil, "a cleared plane hides")
        c.free()
        check(c.width == 0 && c.px.isEmpty, "free drops the plane")
    }

    static func input() {
        check(DiscMenuInput.key("up") == 12 && DiscMenuInput.key("down") == 13 && DiscMenuInput.key("left") == 14
              && DiscMenuInput.key("right") == 15, "arrow keys are BD_VK 12-15")
        check(DiscMenuInput.key("ok") == 16 && DiscMenuInput.key("select") == 16, "OK is BD_VK_ENTER")
        check(DiscMenuInput.key("popup") == 11 && DiscMenuInput.key("menu") == 10, "pop-up and root menu")
        check(DiscMenuInput.key("7") == 7 && DiscMenuInput.key("x") == nil && DiscMenuInput.key("12") == nil, "digits only")

        var back = DiscMenuBack()
        check(back.handle(.back) == .key(DiscMenuInput.rootMenu), "first Back calls the disc's menu")
        check(back.handle(.back) == .leave, "second Back leaves")
        check(back.handle(.back) == .key(DiscMenuInput.rootMenu), "after leaving, Back starts over")
        check(back.handle(.up) == .key(DiscMenuInput.up), "up after Back")
        check(back.handle(.back) == .key(DiscMenuInput.rootMenu), "a key between re-arms Back")
        back.tapped()
        check(back.handle(.back) == .key(DiscMenuInput.rootMenu), "a tap re-arms Back")
        check(back.handle(.select) == .key(DiscMenuInput.enter) && back.handle(.down) == .key(DiscMenuInput.down)
              && back.handle(.left) == .key(DiscMenuInput.left) && back.handle(.right) == .key(DiscMenuInput.right), "nav keys")

        check(DiscMenuInput.pad(x: 0, y: 1) == .up && DiscMenuInput.pad(x: 0, y: -1) == .down, "pad up/down (up positive)")
        check(DiscMenuInput.pad(x: 1, y: 0) == .right && DiscMenuInput.pad(x: -1, y: 0) == .left, "pad left/right")
        check(DiscMenuInput.pad(x: 0.2, y: -0.3) == nil, "pad at rest")
        check(DiscMenuInput.pad(x: 0.9, y: 0.6) == .right, "pad diagonal goes by the larger axis")

        check(DiscMenuInput.tapGoesToMenu(live: true, overlayShown: true, controlsVisible: false), "tap on a shown menu")
        check(!DiscMenuInput.tapGoesToMenu(live: false, overlayShown: true, controlsVisible: false), "tap: no session")
        check(!DiscMenuInput.tapGoesToMenu(live: true, overlayShown: false, controlsVisible: false), "tap: menu hidden (film)")
        check(!DiscMenuInput.tapGoesToMenu(live: true, overlayShown: true, controlsVisible: true), "tap: controls up")
        check(DiscMenuInput.keyGoesToMenu(.back, live: true, overlayShown: false, controlsVisible: false), "Back under the film")
        check(DiscMenuInput.keyGoesToMenu(.up, live: true, overlayShown: true, controlsVisible: false), "arrow on a shown menu")
        check(!DiscMenuInput.keyGoesToMenu(.select, live: true, overlayShown: false, controlsVisible: false), "OK under the film is the player's")
        check(!DiscMenuInput.keyGoesToMenu(.back, live: false, overlayShown: true, controlsVisible: false), "keys: no session")
        check(!DiscMenuInput.keyGoesToMenu(.back, live: true, overlayShown: true, controlsVisible: true), "keys: controls up")

        let plane = DiscMenuInput.plane
        check(plane == CGSize(width: 1920, height: 1080), "the plane is 1920x1080")
        check(DiscMenuInput.planePoint(CGPoint(x: 960, y: 540), view: CGSize(width: 1920, height: 1080), plane: plane).map { [$0.x, $0.y] } == [960, 540], "same size")
        // Letterbox: 1000x1000 view, picture 1000x562.5 at y 218.75.
        let sq = CGSize(width: 1000, height: 1000)
        check(DiscMenuInput.planePoint(CGPoint(x: 500, y: 500), view: sq, plane: plane).map { [$0.x, $0.y] } == [960, 540], "letterbox centre")
        check(DiscMenuInput.planePoint(CGPoint(x: 0, y: 220), view: sq, plane: plane).map { [$0.x, $0.y] } == [0, 2], "letterbox top left")
        check(DiscMenuInput.planePoint(CGPoint(x: 500, y: 100), view: sq, plane: plane) == nil, "letterbox bar is outside")
        // Pillarbox: 2400x1080 view, picture 1920 wide at x 240.
        let wide = CGSize(width: 2400, height: 1080)
        check(DiscMenuInput.planePoint(CGPoint(x: 250, y: 10), view: wide, plane: plane).map { [$0.x, $0.y] } == [10, 10], "pillarbox")
        check(DiscMenuInput.planePoint(CGPoint(x: 2200, y: 10), view: wide, plane: plane) == nil, "pillarbox bar is outside")
        check(DiscMenuInput.planePoint(.zero, view: .zero, plane: plane) == nil, "no view")
    }

    static func main() {
        rule()
        canvas()
        input()
        print("DiscMenuCheck: all checks passed")
    }
}

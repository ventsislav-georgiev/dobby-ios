import Foundation

// #470: the subtitle style (Dobby/Playback/StyleSheet.swift): the steps, the wrap, the load
// that migrates the pre-#470 keys and never invents values, the sheet rows, and where an
// image (PGS) cue lands. The stand-ins below mirror the OSD types the sheet extension uses.
enum OSDKey { case left, right }
struct OSDItem {
    let id: String, label: String, selected: Bool
    let adjust: ((Int) -> Void)?, action: () -> Void
    init(id: String, label: String, detail: String? = nil, selected: Bool, enabled: Bool = true,
         adjust: ((Int) -> Void)? = nil, action: @escaping () -> Void) {
        self.id = id; self.label = label; self.selected = selected; self.adjust = adjust; self.action = action
    }
}
struct OSDSheetContent { var title: String; var rows: [OSDItem] }
final class PlayerControls {
    var subStyle = SubtitleStyleSettings()
    var closed = false
    func closeSheet() { closed = true }
}

@main
enum StyleSheetCheck {
    static func check(_ condition: Bool, _ what: String) {
        guard condition else {
            FileHandle.standardError.write(Data("FAIL: \(what)\n".utf8))
            exit(1)
        }
    }

    static func load(_ d: [String: Any]) -> SubtitleStyleSettings { SubtitleStyleSettings.load { d[$0] } }

    static func main() {
        typealias S = SubtitleStyleSettings
        check(S.sizeFractions.count == 16 && S.sizeLabels.count == 16, "16 size steps (Android SUB_SIZE_FRACTIONS)")
        check(S.sizeFractions.prefix(3) == [0.030, 0.035, 0.040] && S.sizeLabels.prefix(3) == ["3%", "3.5%", "4%"],
              "#725: 3 % and 3.5 % come before 4 %")
        check(zip(S.sizeFractions, S.sizeLabels).allSatisfy { f, l in l == String(format: "%g%%", f * 100) },
              "every size label names its fraction")
        check(S.positionFractions.count == 20 && S.positionLabels.count == 20, "20 position steps")
        check(S.positionLabels[1] == "+5%" && S.positionLabels[18] == "+90%" && S.positionLabels[19] == "Top",
              "position labels Bottom, +5% ... +90%, Top")

        // Nothing saved: Android's defaults, 5 % / +5 % / Solid.
        let d = load([:])
        check(d == S() && d.sizeFraction == 0.05 && d.positionFraction == 0.05 && d.backgroundOpacity == 1,
              "fresh install reads the Android defaults")

        // Saved new keys win over the old ones and are clamped.
        let saved = load(["dobby.subtitleSizeStep": 7, "dobby.subtitleSizeIndex": 1, "dobby.subtitlePositionIndex": 99,
                          "dobby.subtitleBgIndex": 0, "dobby.subScale": 1.8, "dobby.subtitleStyle": "contrast"])
        check(saved.sizeIndex == 7 && saved.positionIndex == 19 && saved.backgroundIndex == 0,
              "saved indices win over the old keys and clamp into range")
        check(load(["dobby.subtitleSizeStep": 99]).sizeIndex == 15, "the size step clamps into range")

        // #725: a pre-#725 size index (4 % first) keeps its value: every old step reads two on.
        let pre725 = [0.040, 0.045, 0.050, 0.055, 0.060, 0.065, 0.070, 0.075, 0.080, 0.085, 0.090, 0.100, 0.110, 0.120]
        for (i, f) in pre725.enumerated() {
            check(load(["dobby.subtitleSizeIndex": i]).sizeFraction == f, "pre-#725 size index \(i) stays \(f)")
        }
        check(load(["dobby.subtitleSizeIndex": 13, "dobby.subScale": 1.0]).sizeIndex == 15, "the pre-#725 index wins over the pre-#470 keys")
        var w725: [String: Any] = [:]
        load(["dobby.subtitleSizeIndex": 0]).save { w725[$1] = $0 }
        check(w725["dobby.subtitleSizeStep"] as? Int == 2 && w725["dobby.subtitleSizeIndex"] == nil,
              "a save writes the new step key only (the old key is left for an older build)")
        check(load(w725.merging(["dobby.subtitleSizeIndex": 0]) { a, _ in a }).sizeFraction == 0.040, "after a save the new key wins")

        // Migration from the pre-#470 keys, per key.
        check(load(["dobby.subScale": 1.0]).sizeFraction == 0.05, "old Normal size migrates to 5 %")
        check(load(["dobby.subScale": 1.8]).sizeFraction == 0.09, "old Huge size migrates to 9 %")
        check(load(["dobby.subtitleStyle": "large"]).sizeFraction == 0.075, "old Large style migrates to 7.5 %")
        check(load(["dobby.subPos": 0.0]).positionIndex == 0, "old Lower position migrates to Bottom")
        check(load(["dobby.subPos": 120.0]).positionIndex == 3, "old Higher position migrates to +15 %")
        check(load(["dobby.subtitleStyle": "contrast"]).backgroundIndex == 1, "old High Contrast migrates to Translucent")
        check(load(["dobby.subtitleStyle": "standard"]).backgroundIndex == 0, "old Default style migrates to no background")
        check(load(["dobby.subPos": 120.0]).backgroundIndex == 2, "an old key never moves another dimension")

        // Save round trip.
        var written: [String: Any] = [:]
        saved.save { written[$1] = $0 }
        check(load(written) == saved, "save then load returns the same look")

        // Wrap both ways.
        var s = S()
        for _ in 0..<5 { s.cycle(.size, -1) }
        check(s.sizeFraction == 0.12, "size wraps from 3 % back to 12 %")
        s.cycle(.size, 1)
        check(s.sizeIndex == 0 && s.sizeFraction == 0.03, "size wraps from 12 % to 3 %")
        s.cycle(.background, 1)
        check(s.backgroundIndex == 0, "background wraps from Solid to None")

        // The sheet: arrow rows step, Return closes keeping the value, Reset restores defaults.
        let c = PlayerControls()
        let rows = c.styleSheetContent().rows
        check(rows.map(\.id) == ["size", "position", "background", "reset"], "rows: size, position, background, reset")
        check(rows[0].label == "Size: 5%" && rows[2].label == "Text background: Solid", "rows show the current values")
        rows[1].adjust?(1)
        check(c.subStyle.positionIndex == 2 && !c.closed, "right on Position steps it and keeps the sheet open")
        rows[1].action()
        check(c.closed && c.subStyle.positionIndex == 2, "Return on an arrow row closes the sheet keeping the value")
        c.closed = false
        check(rows[3].adjust == nil, "Reset is a plain row")
        rows[3].action()
        check(c.subStyle == S() && !c.closed, "Reset restores the defaults and stays open")

        // Image cues: a 1080p PGS cue on a 2:1 window lands on the fitted 16:9 picture.
        let r = S.imageRect(origin: CGPoint(x: 480, y: 900), imageSize: CGSize(width: 960, height: 100),
                            canvas: CGSize(width: 1920, height: 1080), view: CGSize(width: 1080, height: 540))
        check(r == CGRect(x: 60 + 240, y: 450, width: 480, height: 50), "PGS cue maps through the fitted picture")
        let u = S.imageRect(origin: .zero, imageSize: CGSize(width: 2000, height: 100),
                            canvas: .zero, view: CGSize(width: 1000, height: 500))
        check(u == CGRect(x: 0, y: 450, width: 1000, height: 50), "unknown canvas: bottom-centred, shrunk to fit")

        // #717 / #725: picture subtitles follow Size and Position (Android PictureSubtitleLayout).
        typealias Img = (origin: CGPoint, size: CGSize)
        let cv = CGSize(width: 1000, height: 500), vw = CGSize(width: 1000, height: 500)
        func rects(_ imgs: [Img], _ scale: CGFloat, _ lift: CGFloat) -> [CGRect] {
            S.imageRects(imgs, canvas: cv, view: vw, scale: scale, lift: lift)
        }
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 0.01 && abs(a.minY - b.minY) < 0.01
                && abs(a.width - b.width) < 0.01 && abs(a.height - b.height) < 0.01
        }
        func at(_ i: Int) -> S { var p = S(); p.positionIndex = i; return p }

        // The lift (Android subtitleLift): 3 % margin plus the step, Top held at 95 %, monotonic.
        check(S.bottomMargin == 0.03, "#725: the Bottom margin is Android's 3 %")
        check(abs(at(0).lift - 0.03) < 1e-9 && abs(S().lift - 0.08) < 1e-9 && abs(at(18).lift - 0.93) < 1e-9
              && abs(at(19).lift - 0.95) < 1e-9, "lift: Bottom 3 %, default 8 %, +90 % 93 %, Top 95 %")
        check(S.positionFractions.indices.dropFirst().allSatisfy { at($0).lift > at($0 - 1).lift },
              "lift rises with every Position step")
        check(S().imageScale == 1, "the default size is scale 1")
        check(abs(load(["dobby.subtitleSizeStep": 8]).imageScale - 1.4) < 1e-9, "7 % over the 5 % default is scale 1.4")
        check(abs(load(["dobby.subtitleSizeStep": 0]).imageScale - 0.6) < 1e-9, "#725: 3 % over the 5 % default is scale 0.6")
        check(abs(load(["dobby.subtitleSizeStep": 1]).imageScale - 0.7) < 1e-9, "#725: 3.5 % over the 5 % default is scale 0.7")

        // A lower-half cue (y 400...450) goes to the lift line, up or down from where it was authored.
        let one: [Img] = [(CGPoint(x: 300, y: 400), CGSize(width: 400, height: 50))]
        check(near(rects(one, 1, 0.08)[0], CGRect(x: 300, y: 410, width: 400, height: 50)), "default: bottom at 1 - 8 %")
        check(near(rects(one, 1, 0.20)[0], CGRect(x: 300, y: 350, width: 400, height: 50)), "a higher step moves it up")
        check(near(rects(one, 1.5, 0.08)[0], CGRect(x: 200, y: 460 - 75, width: 600, height: 75)),
              "scale grows around the bottom centre, on the line")
        check(near(rects(one, 0.5, 0.08)[0], CGRect(x: 400, y: 460 - 25, width: 200, height: 25)),
              "scale shrinks around the bottom centre, on the line")

        // A two-part group keeps its layout: every gap and size scales by the same factor.
        let two: [Img] = [(CGPoint(x: 400, y: 300), CGSize(width: 200, height: 40)),
                          (CGPoint(x: 300, y: 400), CGSize(width: 400, height: 50))]
        let gb = two.map { S.imageRect(origin: $0.origin, imageSize: $0.size, canvas: cv, view: vw) }
        let g = rects(two, 1.5, 0.08)
        check(near(g[1], CGRect(x: 200, y: 385, width: 600, height: 75)), "the group's lower part sits on the line")
        check(near(g[0], CGRect(x: 350, y: 450 - 1.5 * 150 + 10, width: 300, height: 60)), "the upper part keeps its place in the group")
        check(abs((g[1].minY - g[0].maxY) - 1.5 * (gb[1].minY - gb[0].maxY)) < 0.01, "the gap between the parts scales with the group")

        // An upper-half group keeps its authored place at every step and scales around its top centre.
        let upper: [Img] = [(CGPoint(x: 300, y: 50), CGSize(width: 400, height: 50))]
        let ub = S.imageRect(origin: upper[0].origin, imageSize: upper[0].size, canvas: cv, view: vw)
        check(S.positionFractions.indices.allSatisfy { rects(upper, 1, CGFloat(at($0).lift)) == [ub] },
              "an upper-half group is never moved by Position")
        check(near(rects(upper, 2, 0.03)[0], CGRect(x: 100, y: 50, width: 800, height: 100)), "an upper group scales around its top centre")

        // Clamps: top (shifted back down), growth (stops at the view), sides.
        let tall: [Img] = [(CGPoint(x: 300, y: 300), CGSize(width: 400, height: 200))]
        check(near(rects(tall, 1, 0.95)[0], CGRect(x: 300, y: 0, width: 400, height: 200)), "Top never pushes a group off the top")
        let wide: [Img] = [(CGPoint(x: 100, y: 400), CGSize(width: 800, height: 50))]
        check(near(rects(wide, 3, 0.08)[0], CGRect(x: 0, y: 460 - 62.5, width: 1000, height: 62.5)), "growth stops at the view width")
        let off: [Img] = [(CGPoint(x: 0, y: 400), CGSize(width: 400, height: 50))]
        check(near(rects(off, 1.5, 0.08)[0], CGRect(x: 0, y: 460 - 75, width: 600, height: 75)), "left edge stays on screen")
        let big: [Img] = [(CGPoint(x: 0, y: 0), CGSize(width: 1000, height: 500))]
        check(rects(big, 2, 0.08) == rects(big, 1, 0.08) && near(rects(big, 1, 0.08)[0], CGRect(origin: .zero, size: vw)),
              "a group as big as the view is not grown and stays inside")

        // #725 owner case: a letterboxed 2.40 film fitted into a 2:1 view, cue authored inside the picture.
        let film = CGSize(width: 1920, height: 800)
        let filmCue: [Img] = [(CGPoint(x: 660, y: 640), CGSize(width: 600, height: 80))]
        func filmAt(_ i: Int, _ k: CGFloat = 1) -> CGRect {
            S.imageRects(filmCue, canvas: film, view: cv, scale: k, lift: CGFloat(at(i).lift))[0]
        }
        let authored = S.imageRect(origin: filmCue[0].origin, imageSize: filmCue[0].size, canvas: film, view: cv)
        check(authored.maxY < 420, "the authored 2.40 cue sits inside the picture, above the bar")
        check(abs(filmAt(0).maxY - 500 * 0.97) < 0.01, "Bottom: the 2.40 cue's bottom at 97 % of the screen")
        check(abs((filmAt(0).maxY - filmAt(1).maxY) - 0.05 * 500) < 0.01, "Bottom and +5 % differ by exactly 5 % on the 2.40 cue")
        // Strictly up while it fits; the highest steps hold it at the top edge (never lower).
        check(S.positionFractions.indices.dropFirst().allSatisfy {
                  filmAt($0).maxY < filmAt($0 - 1).maxY || (filmAt($0).minY == 0 && filmAt($0).maxY <= filmAt($0 - 1).maxY) },
              "the 2.40 cue rises with every Position step until the top edge holds it")
        check(abs(filmAt(0).height - authored.height) < 0.01, "Position moves, never resizes")
        // 1080p canvas, 16:9 cue in a 2:1 view, scaled down and up: on the Bottom line, inside the view.
        let hd = CGSize(width: 1920, height: 1080)
        let hdCue: [Img] = [(CGPoint(x: 560, y: 900), CGSize(width: 800, height: 100))]
        for k: CGFloat in [0.6, 1, 2.4] {
            let rr = S.imageRects(hdCue, canvas: hd, view: cv, scale: k, lift: 0.03)[0]
            check(abs(rr.maxY - 485) < 0.01 && rr.minX >= 0 && rr.maxX <= 1000 && rr.minY >= 0,
                  "Bottom at scale \(k): on the line, inside the view")
        }
        // Unknown canvas (bottom-centred at the edge): lifted to the line like any lower group.
        check(abs(S.imageRects([(CGPoint.zero, CGSize(width: 100, height: 20))], canvas: .zero, view: vw,
                               scale: 1, lift: 0.03)[0].maxY - 485) < 0.01, "unknown canvas sits on the Bottom line")

        // Text cues never reach imageRects: size and background read the settings directly, and
        // SubtitleOverlay pads text by the same lift, so text and pictures share one line.
        check(S().sizeFraction == 0.05 && S().positionFraction == 0.05 && S().backgroundOpacity == 1,
              "text size, position and background still read the settings directly")
        print("StyleSheetCheck: all checks passed")
    }
}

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

        // #717: picture subtitles follow Size and Position (Android PictureSubtitleLayout).
        typealias Img = (origin: CGPoint, size: CGSize)
        let cv = CGSize(width: 1000, height: 500), vw = CGSize(width: 1000, height: 500)
        func rects(_ imgs: [Img], _ scale: CGFloat, _ offset: CGFloat) -> [CGRect] {
            S.imageRects(imgs, canvas: cv, view: vw, scale: scale, offset: offset)
        }
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 0.01 && abs(a.minY - b.minY) < 0.01
                && abs(a.width - b.width) < 0.01 && abs(a.height - b.height) < 0.01
        }
        let one: [Img] = [(CGPoint(x: 300, y: 400), CGSize(width: 400, height: 50))]
        let base = S.imageRect(origin: one[0].origin, imageSize: one[0].size, canvas: cv, view: vw)
        check(S().imageScale == 1 && S().imageOffset == 0, "default size and position: scale 1, offset 0")
        check(rects(one, S().imageScale, S().imageOffset) == [base], "defaults draw the image exactly as authored")
        check(abs(load(["dobby.subtitleSizeStep": 8]).imageScale - 1.4) < 1e-9, "7 % over the 5 % default is scale 1.4")
        check(abs(load(["dobby.subtitleSizeStep": 0]).imageScale - 0.6) < 1e-9, "#725: 3 % over the 5 % default is scale 0.6")
        check(abs(load(["dobby.subtitleSizeStep": 1]).imageScale - 0.7) < 1e-9, "#725: 3.5 % over the 5 % default is scale 0.7")
        check(abs(load(["dobby.subtitlePositionIndex": 3]).imageOffset - 0.10) < 1e-9, "+15 % over the +5 % default is offset 0.10")
        check(load(["dobby.subtitlePositionIndex": 0]).imageAtBottom && !S().imageAtBottom, "only Bottom pins the picture to the bottom")

        // Scale 1.5 around the bottom centre (500, 450).
        check(near(rects(one, 1.5, 0)[0], CGRect(x: 500 - 300, y: 450 - 75, width: 600, height: 75)),
              "scale grows around the bottom centre")
        check(near(rects(one, 0.5, 0)[0], CGRect(x: 500 - 100, y: 450 - 25, width: 200, height: 25)),
              "scale shrinks around the bottom centre")

        // A two-part group keeps its layout: every gap and size scales by the same factor.
        let two: [Img] = [(CGPoint(x: 400, y: 300), CGSize(width: 200, height: 40)),
                          (CGPoint(x: 300, y: 400), CGSize(width: 400, height: 50))]
        let gb = two.map { S.imageRect(origin: $0.origin, imageSize: $0.size, canvas: cv, view: vw) }
        let g = rects(two, 1.5, 0)
        check(near(g[1], CGRect(x: 200, y: 375, width: 600, height: 75)), "the group's lower part scales around its bottom centre")
        check(near(g[0], CGRect(x: 500 - 150, y: 450 - 1.5 * 150, width: 300, height: 60)), "the upper part keeps its place in the group")
        check(abs((g[1].minY - g[0].maxY) - 1.5 * (gb[1].minY - gb[0].maxY)) < 0.01, "the gap between the parts scales with the group")

        // Position: up by offset x view height, size untouched.
        check(near(rects(one, 1, 0.1)[0], CGRect(x: 300, y: 400 - 50, width: 400, height: 50)), "offset 0.1 moves the image up 10 % of the view")

        // Clamps: bottom (shifted back up), top (shifted back down), growth (stops at the view).
        check(near(rects(one, 1, -0.2)[0], CGRect(x: 300, y: 450, width: 400, height: 50)), "pushed below the bottom is shifted back inside")
        check(near(rects(one, 1, 2)[0], CGRect(x: 300, y: 0, width: 400, height: 50)), "pushed above the top is shifted back inside")
        let wide: [Img] = [(CGPoint(x: 100, y: 400), CGSize(width: 800, height: 50))]
        check(near(rects(wide, 3, 0)[0], CGRect(x: 0, y: 450 - 50 * 1.25, width: 1000, height: 62.5)), "growth stops at the view width")
        let off: [Img] = [(CGPoint(x: 0, y: 400), CGSize(width: 400, height: 50))]
        check(near(rects(off, 1, 0.05)[0], CGRect(x: 0, y: 375, width: 400, height: 50)), "left edge stays on screen")
        let big: [Img] = [(CGPoint(x: 0, y: 0), CGSize(width: 1000, height: 500))]
        check(rects(big, 2, 0) == rects(big, 1, 0), "a group already as big as the view is not grown")

        // #725: Bottom puts the group's bottom at the margin above the screen's edge, in any mode.
        let vb = CGSize(width: 1000, height: 500), m = 500 * CGFloat(S.bottomMargin)
        // Letterboxed 2.40 picture fitted into a 2:1 view: the cue authored inside the picture.
        let film = CGSize(width: 1920, height: 800)
        let filmCue: [Img] = [(CGPoint(x: 660, y: 640), CGSize(width: 600, height: 80))]
        let fb = S.imageRects(filmCue, canvas: film, view: vb, scale: 1, offset: 0, bottom: true)[0]
        check(abs(fb.maxY - (500 - m)) < 0.01 && fb.minY >= 0, "letterboxed film cue drops to the screen's bottom margin")
        check(abs(fb.height - S.imageRect(origin: filmCue[0].origin, imageSize: filmCue[0].size, canvas: film, view: vb).height) < 0.01,
              "Bottom moves, never resizes")
        // 1080p canvas with a 16:9 cue in a 2:1 (full screen / fill) view, scaled up and down.
        let hd = CGSize(width: 1920, height: 1080)
        let hdCue: [Img] = [(CGPoint(x: 560, y: 900), CGSize(width: 800, height: 100))]
        for k: CGFloat in [0.6, 1, 2.4] {
            let rr = S.imageRects(hdCue, canvas: hd, view: vb, scale: k, offset: 0, bottom: true)[0]
            check(abs(rr.maxY - (500 - m)) < 0.01 && rr.minX >= 0 && rr.maxX <= 1000 && rr.minY >= 0,
                  "Bottom at scale \(k): at the margin, inside the view")
        }
        // A two-part group keeps its layout at Bottom.
        let b2 = S.imageRects(two, canvas: cv, view: vw, scale: 1, offset: 0, bottom: true)
        check(abs(b2[1].maxY - (500 - m)) < 0.01 && abs((b2[1].minY - b2[0].minY) - (gb[1].minY - gb[0].minY)) < 0.01,
              "a two-part group drops together")
        // Already under the margin line: never lifted.
        let low: [Img] = [(CGPoint(x: 300, y: 445), CGSize(width: 400, height: 50))]
        check(S.imageRects(low, canvas: cv, view: vw, scale: 1, offset: 0, bottom: true)[0].maxY == 495
              && S.imageRects(low, canvas: cv, view: vw, scale: 1, offset: 0, bottom: true)[0].maxY > 500 - m,
              "a cue already below the margin line stays where it is")
        // Unknown canvas (bottom-centred at the edge): already lower, so never lifted.
        check(S.imageRects([(CGPoint.zero, CGSize(width: 100, height: 20))], canvas: .zero, view: vw,
                           scale: 1, offset: 0, bottom: true)[0].maxY == 500, "unknown canvas at the edge is not lifted")
        // Text: Bottom lifts by the margin only; every other position is unchanged.
        var tb = S(); tb.positionIndex = 0
        check(tb.textLiftFraction == S.bottomMargin && S.bottomMargin > 0 && S.bottomMargin < S.positionFractions[1],
              "text at Bottom sits the margin above the edge, below +5 %")
        check(S.positionFractions.indices.dropFirst().allSatisfy { i in var p = S(); p.positionIndex = i; return p.textLiftFraction == p.positionFraction },
              "text above Bottom lifts by its position")

        // Text cues never reach imageRects; the settings leave text sizes where they were.
        check(S().sizeFraction == 0.05 && S().positionFraction == 0.05 && S().backgroundOpacity == 1,
              "text size, lift and background still read the settings directly")
        print("StyleSheetCheck: all checks passed")
    }
}

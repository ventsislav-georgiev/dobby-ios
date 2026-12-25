import Foundation

// #472: the aspect model's pure logic: the transform math, the knob steps, the auto stretch
// pick, the level reapply, the per-title memory (eviction, TTL, #180 removal) and its restore.
@main
enum AspectModelCheck {
    static func check(_ condition: Bool, _ what: String) {
        guard condition else {
            FileHandle.standardError.write(Data("FAIL: \(what)\n".utf8))
            exit(1)
        }
    }

    static func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    static func main() {
        // Defaults: nothing applied, Auto stretch Off (#408).
        var a = AspectModel()
        check(a.autoLevel == 0 && AspectModel.level(stored: nil) == 0 && AspectModel.level(stored: 7) == 0,
              "auto stretch is Off by default and for an unknown stored level")
        var t = a.transform(width: 1600, height: 900)
        check(t.x == 1 && t.y == 1 && t.dy == 0, "default transform is the identity")

        // scaleX = stretchH x zoom, scaleY = stretchV x zoom, dy = offset x picture height.
        a.stretchH = 110; a.stretchV = 120; a.zoom = 105; a.offsetY = 10
        a.videoWidth = 2400; a.videoHeight = 1000          // 2.40 picture fitted in 16:9: 666.67 tall
        t = a.transform(width: 1600, height: 900)
        check(near(t.x, 1.155) && near(t.y, 1.26), "stretch and zoom compose on each axis")
        check(near(t.dy, 0.1 * 1600 / 2.4), "position Y moves by the picture height, not the window's")
        a = AspectModel(); a.videoWidth = 2400; a.videoHeight = 1000; a.mode = .stretch
        t = a.transform(width: 1600, height: 900)
        check(t.x == 1 && near(t.y, 2.4 / (16.0 / 9)), "Stretch to screen fills the height of a wide picture")
        check(a.modeHasNoEffect(viewAspect: 2.41) && !a.modeHasNoEffect(viewAspect: 16.0 / 9),
              "the Mode row is disabled only within 1 % of the view")

        // Steps: coarse snaps onto the 5 % grid, both directions wrap.
        check(AspectModel.step(128, 1, by: 5) == 130 && AspectModel.step(128, -1, by: 5) == 125,
              "coarse step snaps an off-grid percent")
        check(AspectModel.step(140, 1, by: 5) == 80 && AspectModel.step(80, -1, by: 1) == 140, "steps wrap")
        a = AspectModel(); a.adjust(.offsetY, -1)
        check(a.offsetY == -5, "position Y steps 5 %")
        a.offsetY = 20; a.adjust(.offsetY, 1)
        check(a.offsetY == -20, "position Y wraps")
        a = AspectModel(); a.stretchV = 120; a.offsetY = 5
        check(a.adjust(.mode, 1) == "stretchV" && a.mode == .stretch && a.stretchV == 100 && a.offsetY == 5,
              "a Mode pick resets the stretch knobs and keeps Position Y")

        // Auto stretch pick (Android pickStretchStepForAspect).
        let tv = 16.0 / 9
        check(AspectModel.pickStretch(videoAspect: 2.39, screenAspect: tv, level: 100) == 134,
              "Full floors the fill factor onto the 1 % grid")
        check(AspectModel.pickStretch(videoAspect: 2.39, screenAspect: tv, level: 10) == 110, "a level caps the fill")
        check(AspectModel.pickStretch(videoAspect: 2.76, screenAspect: tv, level: 100) == 140, "the grid caps the fill")
        check(AspectModel.pickStretch(videoAspect: 1.8, screenAspect: tv, level: 100) == 100, "16:9 sits in the dead-band")
        a = AspectModel(); a.autoLevel = 0
        check(a.autoStretch(videoAspect: 2.39, screenAspect: tv) == nil && a.stretchV == 100, "Off never stretches")
        a.autoLevel = 100; a.userAdjusted = true
        check(a.autoStretch(videoAspect: 2.39, screenAspect: tv) == nil, "a manual knob blocks the auto fill")
        a.userAdjusted = false
        check(a.autoStretch(videoAspect: 2.39, screenAspect: tv) == 134 && a.stretchFromAuto, "auto fill applies")
        check(a.autoStretch(videoAspect: 2.39, screenAspect: tv) == nil, "auto fill runs once per playback")
        a.autoLevel = 5
        check(a.reapplyLevel() == .remember && a.stretchV == 105, "a level change re-picks from the fill factor")
        a.autoLevel = 0
        check(a.reapplyLevel() == .none && a.stretchV == 100, "Off puts an auto stretch back to 100 %")

        // Per-title memory: 10 titles, oldest first out, 30 days, manual 100/100 removes the row.
        var m = StretchMemory()
        var s = AspectModel(); s.stretchV = 115
        for i in 0..<11 { m.remember(key: "k\(i)", aspect: s, knob: "stretchV", source: "manual", now: 1000 + Double(i)) }
        check(m.rows.count == 10 && m.rows["k0"] == nil && m.rows["k10"] != nil, "eviction drops the oldest row")
        m.prune(now: 1001.5 + StretchMemory.ttl)
        check(m.rows.count == 9 && m.rows["k1"] == nil, "rows past 30 days drop")
        s.stretchV = 100
        m.remember(key: "k5", aspect: s, knob: "stretchV", source: "manual", now: 1020)
        check(m.rows["k5"] == nil, "a manual choice back at 100 % removes the row (#180)")
        check(StretchMemory.key(videoId: nil, titleKey: nil, url: "https://x.test/a.mkv?tok=1#t") == "https://x.test/a.mkv",
              "the URL key drops the query and fragment")
        check(StretchMemory.titleKey(imdbId: "tt1", type: "series", season: "1", episode: "2") == "tt1_series_s1e2"
              && StretchMemory.titleKey(imdbId: "tt1", type: "series", season: nil, episode: "2") == nil,
              "the title key matches Android's")

        // Restore: manual zoom comes back on zoom; an auto row needs the same level stamp.
        var r = AspectModel(); r.autoLevel = 100
        let zoomRow = StretchMemory.Row(p: 112, k: "zoom", m: "manual", cap: 0, n: nil, t: 0)
        check(r.restore(zoomRow)! == ("zoom", 112) && r.zoom == 112 && r.userAdjusted, "manual zoom restores on zoom")
        r = AspectModel(); r.autoLevel = 10
        let autoRow = StretchMemory.Row(p: 134, k: "zoom", m: "auto", cap: StretchMemory.capStamp(100), n: 1.34, t: 0)
        check(r.restore(autoRow) == nil && r.stretchV == 100, "an auto row from another level drops")
        r.autoLevel = 100
        check(r.restore(autoRow)! == ("stretchV", 134) && r.autoApplied, "an auto row restores on stretch height")
        r = AspectModel()
        check(r.restore(autoRow) == nil, "Off ignores an auto row")

        // #1034: a series keeps its manual changes per show, every knob; episodes keep their own auto rows.
        func episode(_ n: Int, _ w: Double = 1920, _ h: Double = 1080) -> AspectModel {
            var a = AspectModel(); a.videoWidth = w; a.videoHeight = h; a.autoLevel = 100
            a.titleKey = StretchMemory.titleKey(imdbId: "tt1", type: "series", season: "1", episode: "\(n)")!
            a.showKey = StretchMemory.showKey(imdbId: "tt1", type: "series")
            return a
        }
        check(episode(1).showKey == "tt1_series" && StretchMemory.showKey(imdbId: "tt1", type: "movie") == ""
              && StretchMemory.showKey(imdbId: nil, type: "series") == "", "only a series has a show key")
        func save(_ a: AspectModel, _ source: String, _ m: inout StretchMemory, _ now: Double) {
            m.remember(key: a.titleKey, aspect: a, knob: "stretchV", source: source, now: now)
        }
        var shows = StretchMemory()
        var e1 = episode(1)
        e1.adjust(.mode, 1); e1.adjust(.stretchV, 1); e1.adjust(.stretchH, -1); e1.adjust(.zoom, 1); e1.adjust(.offsetY, 1)
        save(e1, "manual", &shows, 1000)
        check(Array(shows.rows.keys) == ["tt1_series"], "a manual change on an episode is the show's row")
        var e2 = episode(2, 1920, 1036)
        check(e2.restore(from: &shows, now: 2000)! == ("stretchV", 105) && e2.showKnobs == e1.showKnobs
              && e2.mode == .stretch && e2.modePicked && e2.stretchH == 95 && e2.zoom == 105 && e2.offsetY == 5 && e2.userAdjusted,
              "the next episode restores every knob")
        check(shows.rows["tt1_series"]?.t == 2000, "a show in use has its date renewed")
        var old = episode(3, 1440, 1080)
        check(old.restore(from: &shows, now: 3000) == nil && old.showKnobs == nil && shows.rows["tt1_series"]?.t == 2000,
              "4:3 takes nothing from a 16:9 show and the row stays")
        check(StretchMemory.sameShape(2.39, 2.2) && !StretchMemory.sameShape(2.39, 1.78) && StretchMemory.sameShape(0, 1.78),
              "the shape rule is 10 %, an unknown shape fits")
        // An older app's row of one episode: decodes, never comes back on a series, still does on a film.
        let stored = #"{"rows":{"tt1_series_s1e4":{"p":120,"k":"stretchV","m":"manual","cap":20000,"t":1},"tt2_movie":{"p":115,"k":"zoom","m":"manual","cap":20000,"t":1}}}"#
        var legacy = try! JSONDecoder().decode(StretchMemory.self, from: Data(stored.utf8))
        var e4 = episode(4)
        check(e4.restore(from: &legacy, now: 2) == nil && e4.stretchV == 100, "a stale manual row of one episode is ignored")
        var film = AspectModel(); film.titleKey = "tt2_movie"
        check(film.restore(from: &legacy, now: 2)! == ("zoom", 115) && legacy.rows["tt2_movie"]?.t == 1,
              "a film restores its own row as before")
        check(try! JSONDecoder().decode(StretchMemory.self, from: JSONEncoder().encode(shows)) == shows, "a show row round-trips")
        // Width alone leaves the auto fill on, and the auto height is not saved as the user's.
        var wide = episode(5); wide.stretchV = 134; wide.stretchFromAuto = true; wide.autoApplied = true; wide.autoNeed = 1.34
        save(wide, "auto", &shows, 3000)
        wide.adjust(.stretchH, 1); save(wide, "manual", &shows, 3001)
        check(shows.rows["tt1_series"]?.all == StretchMemory.Knobs(h: 105) && shows.rows["tt1_series_s1e5"]?.m == "auto",
              "an auto fill stays the episode's, out of the show's row")
        var again = episode(5)
        check(again.restore(from: &shows, now: 3002)! == ("stretchV", 134) && again.stretchH == 105 && again.stretchFromAuto,
              "the episode's auto row comes back beside the show's width")
        // Reset, or every knob back at default, ends it; a phone's picked Original is a choice.
        again.adjust(.reset, 1); save(again, "manual", &shows, 3003)
        check(shows.rows["tt1_series"] == nil, "Reset deletes the show's row")
        var phone = episode(6); phone.orientationDefault = true; phone.adjust(.mode, 1)
        check(phone.mode == .original && phone.showKnobs?.mode == 0, "Original picked on a phone is kept")
        save(phone, "manual", &shows, 3004)
        var phone2 = episode(7); phone2.orientationDefault = true
        _ = phone2.restore(from: &shows, now: 3005)
        check(phone2.effectiveMode(portrait: false) == .original, "and the next episode shows it")
        // A season of auto rows does not push a show out, nor shows the films.
        for i in 10..<25 { save(episode(i), "auto", &shows, 4000 + Double(i)) }
        check(shows.rows["tt1_series"] != nil && shows.rows.count == 11, "ten titles beside the shows")

        // #477 letterbox detector (Android LetterboxDetector): a 128 x 216 luma frame, bars dark.
        func frame(top: Int, bottom: Int, picture: UInt8 = 200, rows: [Int: UInt8] = [:]) -> [UInt8] {
            let w = Letterbox.sampleW, h = Letterbox.sampleH
            var f = [UInt8](repeating: 0, count: w * h)
            for y in top..<(h - bottom) { for x in 0..<w { f[y * w + x] = rows[y] ?? picture } }
            for (y, v) in rows where y < top || y >= h - bottom { for x in 0..<w { f[y * w + x] = v } }
            return f
        }
        func bars(_ f: [UInt8]) -> (top: Int, bottom: Int)? {
            Letterbox.detectBars(f, width: Letterbox.sampleW, height: Letterbox.sampleH)
        }
        check(bars(frame(top: 28, bottom: 28))! == (28, 28), "clean 2.39 bars in a 16:9 frame are found")
        check(bars(frame(top: 0, bottom: 0))! == (0, 0), "a full frame has no bars")
        check(bars(frame(top: 28, bottom: 28, rows: [28: 40]))! == (29, 28), "a dirty boundary row belongs to the bar")
        check(bars(frame(top: 28, bottom: 28, rows: [28: 40, 29: 40, 30: 40])) == nil,
              "a picture fading into the bar is unreliable")
        check(bars(frame(top: 28, bottom: 28, picture: 50)) == nil, "a dark scene is unreliable")
        check(bars(frame(top: 28, bottom: 10)) == nil, "lopsided bars are rejected")
        check(bars(frame(top: 60, bottom: 60)) == nil, "bars covering half the frame are rejected")

        // #477 sampler fold: apply on the first sample with bars, then only ever correct down.
        var l = AspectModel(); l.autoLevel = 100; l.videoWidth = 1920; l.videoHeight = 1080
        check(l.startLetterbox(token: 7) && !l.startLetterbox(token: 8), "the sampler starts once per playback")
        guard case .applied(135, let fills) = l.foldLetterbox((28, 28), screenAspect: tv), abs(fills - 2.4) < 1e-9
        else { check(false, "the first sample with bars applies the fill"); return }
        check(l.stretchV == 135 && l.stretchFromAuto && l.autoApplied, "the applied fill is an auto stretch")
        check(l.foldLetterbox((20, 20), screenAspect: tv) == .corrected(122) && l.stretchV == 122,
              "smaller bars correct the fill down")
        check(l.foldLetterbox((28, 28), screenAspect: 1.6) == .none && l.stretchV == 122,
              "the fill never grows back, not even for a narrower window")
        _ = l.foldLetterbox(nil, screenAspect: tv); _ = l.foldLetterbox((28, 28), screenAspect: tv)
        check(!l.lbDone, "an unreliable frame does not count as accepted")
        check(l.foldLetterbox((28, 28), screenAspect: tv) == .none && l.lbDone, "five accepted samples end the sampler")
        l = AspectModel(); l.autoLevel = 100; l.videoWidth = 1920; l.videoHeight = 1080
        for _ in 0..<4 { _ = l.foldLetterbox((0, 0), screenAspect: tv) }
        check(l.foldLetterbox((0, 0), screenAspect: tv) == .noFill && l.autoNeed == 1 && l.stretchV == 100,
              "no bars: the sampler remembers no stretch needed")
        l = AspectModel(); l.autoLevel = 100
        for _ in 0..<19 { _ = l.foldLetterbox(nil, screenAspect: tv) }
        check(l.foldLetterbox(nil, screenAspect: tv) == .none && l.lbDone, "twenty rounds without a frame give up silently")
        l = AspectModel(); l.autoLevel = 100; _ = l.autoStretch(videoAspect: 2.39, screenAspect: tv)
        check(!l.startLetterbox(token: 1), "the metadata fill keeps the sampler off")
        l = AspectModel(); l.autoLevel = 0
        check(!l.startLetterbox(token: 1), "Off does not start the sampler")
        l.lbToken = 1; l.videoWidth = 1920; l.videoHeight = 1080
        check(l.foldLetterbox((28, 28), screenAspect: tv) == .none && l.stretchV == 100 && abs(l.autoNeed - 1.35) < 1e-9,
              "at Off the sampler measures but applies nothing (#275)")
        l.autoLevel = 10
        check(l.reapplyLevel() == .remember && l.stretchV == 110 && l.lbApplied == 110,
              "a level step re-picks from the measured bars")
        l = AspectModel(); l.autoLevel = 0; l.videoWidth = 1920; l.videoHeight = 1080
        _ = l.foldLetterbox((0, 0), screenAspect: tv); l.autoLevel = 100
        check(l.reapplyLevel() == .none && !l.autoApplied, "measured without bars, a level step applies nothing")

        // #563: phone and pad follow the view's orientation until a pick; the Mac keeps Original.
        var o = AspectModel(); o.videoWidth = 2400; o.videoHeight = 1000
        check(o.effectiveMode(portrait: true) == .original && o.effectiveMode(portrait: false) == .original,
              "the Mac default stays Original")
        check(AspectModel.isPortrait(9.0 / 16) && !AspectModel.isPortrait(1) && !AspectModel.isPortrait(0),
              "portrait is a laid-out view aspect under 1")
        o.orientationDefault = true
        check(o.effectiveMode(portrait: true) == .crop && o.effectiveMode(portrait: false) == .crop,
              "phone and pad: Crop to screen is the default in both orientations (#612)")
        t = o.transform(width: 1600, height: 900)
        check(t.x == 1 && t.y == 1, "landscape renders Crop to screen, no stretch")
        t = o.transform(width: 900, height: 1600)
        check(t.x == 1 && t.y == 1, "a rotation to portrait stays Crop")
        check(o.modeHasNoEffect(viewAspect: 2.41), "a picture matching the view still disables the Mode row")
        o.adjust(.mode, -1, portrait: false)
        check(o.mode == .stretch && o.effectiveMode(portrait: false) == .stretch && o.effectiveMode(portrait: true) == .stretch,
              "a pick steps from the mode on screen and survives a rotation")
        o.adjust(.mode, -1, portrait: true)
        check(o.effectiveMode(portrait: true) == .original && o.effectiveMode(portrait: false) == .original,
              "a pick of Original holds in both orientations")
        o.adjust(.reset, 1)
        check(o.followsOrientation && o.effectiveMode(portrait: true) == .crop && o.effectiveMode(portrait: false) == .crop,
              "Reset returns phone and pad to the orientation default")
        var mac = AspectModel(); mac.adjust(.mode, 1); mac.adjust(.reset, 1)
        check(mac.effectiveMode(portrait: false) == .original, "Reset on the Mac is Original")
        // No auto stretch on top of an orientation-default Stretch or Crop.
        var f = AspectModel(); f.orientationDefault = true; f.autoLevel = 100; f.videoWidth = 1920; f.videoHeight = 1080
        check(f.autoStretch(videoAspect: 2.39, screenAspect: tv) == nil && f.stretchV == 100, "no metadata auto stretch")
        check(!f.startLetterbox(token: 1), "no letterbox sampler")
        check(f.reapplyLevel() == .none && f.stretchV == 100, "a level step applies nothing")
        check(f.restore(StretchMemory.Row(p: 134, k: "stretchV", m: "auto", cap: StretchMemory.capStamp(100), n: 1.34, t: 0)) == nil
              && f.stretchV == 100, "a remembered auto row is not restored")
        check(f.restore(StretchMemory.Row(p: 115, k: "stretchV", m: "manual", cap: 0, n: nil, t: 0))! == ("stretchV", 115),
              "a remembered manual row still restores")

        print("AspectModelCheck: all checks passed")
    }
}

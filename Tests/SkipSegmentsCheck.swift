import Foundation

// #560: the intro / recap skip and the next-episode prompt (SkipSegments.swift), and the play
// payload's optional `skip` (PlayNativePayload.swift).
@main
enum SkipSegmentsCheck {
    static func check(_ condition: Bool, _ what: String) {
        guard condition else {
            FileHandle.standardError.write(Data("FAIL: \(what)\n".utf8))
            exit(1)
        }
    }

    typealias Seg = SkipSegments.Segment

    static func segments(introMode: SkipSegments.Mode = .auto, recapMode: SkipSegments.Mode = .auto,
                         creditsMode: SkipSegments.Mode = .auto, confident: Bool = true,
                         length: Double? = nil, hasNext: Bool = true) -> SkipSegments {
        SkipSegments(intro: Seg(start: 83, end: 114, confident: confident),
                     recap: Seg(start: 0, end: 41.5, confident: confident),
                     credits: Seg(start: 1300, end: nil, confident: true), length: length,
                     introMode: introMode, recapMode: recapMode, creditsMode: creditsMode, hasNext: hasNext)
    }

    /// Ticks the positions in order on one state; returns the actions.
    static func run(_ s: inout SkipState, _ skip: SkipSegments?, _ positions: [Double],
                    duration: Double = 1430) -> [SkipState.Action?] {
        positions.map { s.tick(ref: "r1", position: $0, duration: duration, skip: skip) }
    }

    static func main() {
        // Mode auto, confident, length null: one seek to the end, the label for 3 s of playback.
        var s = SkipState()
        check(run(&s, segments(), [80]) == [nil], "before the intro nothing happens")
        check(s.button == nil && s.skipped == nil, "before the intro nothing shows")
        check(run(&s, segments(), [84]) == [.seek(114)], "auto + confident + length null seeks to the intro end")
        check(s.skipped == .intro && s.button == nil, "the auto-skip shows Skipped intro, no button")
        check(run(&s, segments(), [84.1]) == [nil], "a tick before the seek lands does not skip again")
        check(s.button == nil && s.skipped == .intro, "no Skip button flickers while the seek lands")
        _ = run(&s, segments(), [114, 116.9])
        check(s.skipped == .intro, "the label holds for 3 s after the skip")
        _ = run(&s, segments(), [117])
        check(s.skipped == nil, "the label goes after 3 s")

        // No re-skip after the user seeks back in: the button shows instead.
        check(run(&s, segments(), [90]) == [nil], "seeking back into a skipped intro does not skip again")
        check(s.button == .intro && s.buttonTarget(segments()) == 114, "it offers the Skip intro button instead")
        s = SkipState()
        _ = run(&s, segments(introMode: .button), [100])
        check(run(&s, segments(introMode: .button), [112.9]) == [nil] && s.button == .intro, "the button stays up to end - 1")
        _ = run(&s, segments(introMode: .button), [113])
        check(s.button == nil, "the button hides at end - 1")

        // A seek back into the segment drops a label still showing.
        s = SkipState()
        _ = run(&s, segments(), [85, 114, 115, 100])
        check(s.skipped == nil && s.button == .intro, "a seek back in drops the label and shows the button")

        // Recap: same rules, its own once-per-playback memory.
        s = SkipState()
        check(run(&s, segments(), [0.5]) == [.seek(41.5)] && s.skipped == .recap, "the recap auto-skips with Skipped recap")
        check(run(&s, segments(), [41.5, 84]) == [nil, .seek(114)], "the intro still auto-skips after the recap")

        // Mode button: never seeks, shows the button inside [start, end - 1).
        s = SkipState()
        check(run(&s, segments(introMode: .button), [84, 98]) == [nil, nil], "mode button never seeks")
        check(s.button == .intro && s.skipped == nil, "mode button shows Skip intro")
        s = SkipState()
        _ = run(&s, segments(recapMode: .button), [10])
        check(s.button == .recap, "mode button shows Skip recap")

        // The 15 s window (intro and recap button): playback position from where it entered the
        // segment, so a pause holds it; leaving and re-entering starts a fresh one.
        let btn = segments(introMode: .button, recapMode: .button)
        s = SkipState()
        _ = run(&s, btn, [84, 98.9])
        check(s.button == .intro, "the Skip intro button shows inside its 15 s")
        _ = run(&s, btn, [99])
        check(s.button == nil, "the Skip intro button hides 15 s after entering")
        _ = run(&s, btn, [105, 110])
        check(s.button == nil, "it stays hidden for the rest of the segment")
        _ = run(&s, btn, [120, 90])
        check(s.button == .intro, "leaving and re-entering the intro shows it again")
        _ = run(&s, btn, [105.1])
        check(s.button == nil, "the fresh window also ends after 15 s")
        _ = run(&s, btn, [60, 100])
        check(s.button == .intro, "re-entering later in the segment still gets a full window")
        s = SkipState()
        _ = run(&s, btn, [84])
        _ = run(&s, btn, [90, 90, 90, 90, 90])
        check(s.button == .intro, "a pause (the same position again) keeps the button")
        s = SkipState()
        _ = run(&s, btn, [84, 110])
        check(s.button == nil, "a seek forward inside the segment past the window keeps it hidden")
        s = SkipState()
        _ = run(&s, btn, [0.5])
        check(s.button == .recap, "the Skip recap button shows on entering")
        _ = run(&s, btn, [16])
        check(s.button == nil, "the Skip recap button hides after 15 s")
        _ = run(&s, btn, [50, 5])
        check(s.button == .recap, "re-entering the recap shows it again")
        // Auto's fallback (an unconfident segment) gets the same window.
        s = SkipState()
        _ = run(&s, segments(confident: false), [84, 99])
        check(s.button == nil, "an auto fallback button also hides after 15 s")
        // A new playback forgets the window.
        s = SkipState()
        _ = run(&s, btn, [84, 99])
        _ = s.tick(ref: "r2", position: 99, duration: 1430, skip: btn)
        check(s.button == .intro, "a new ref starts a fresh window")
        // Next episode outlasts it (its own minute: guessChecks).
        s = SkipState()
        _ = run(&s, segments(creditsMode: .button), [1300, 1316, 1350])
        check(s.nextShown, "the Next episode button outlasts the 15 s")

        // Absent mode reads as button (never auto).
        check(SkipSegments().introMode == .button && SkipSegments().recapMode == .button
              && SkipSegments().creditsMode == .button, "the default mode is button")

        // Mode off: nothing at all.
        s = SkipState()
        check(run(&s, segments(introMode: .off, recapMode: .off), [10, 84, 100]) == [nil, nil, nil], "mode off never seeks")
        check(s.button == nil && s.skipped == nil, "mode off shows nothing")

        // Not confident: the button, never an auto-skip.
        s = SkipState()
        check(run(&s, segments(confident: false), [84]) == [nil] && s.button == .intro, "an unconfident intro gets the button")

        // The length tolerance: within 20 s of the duration auto-skips, beyond it the button.
        for (length, duration, auto) in [(1430.7, 1430.0, true), (1450.0, 1430.0, true), (1410.0, 1430.0, true),
                                         (1451.0, 1430.0, false), (1300.0, 1430.0, false), (1430.0, Double.nan, false)] {
            s = SkipState()
            let a = run(&s, segments(length: length), [84], duration: duration)
            check(a == (auto ? [.seek(114)] : [nil]), "length \(length) on duration \(duration) auto-skips: \(auto)")
            check(auto || s.button == .intro, "length \(length) on duration \(duration) falls back to the button")
        }
        check(segments().autoSkips(.intro, duration: .nan), "a null length auto-skips even before the duration is known")

        // A segment from the very start auto-skips whatever the length; a later one keeps the 20 s rule.
        for (start, end, auto) in [(0.0, 90.0, true), (30.0, 120.0, false)] {
            let skip = SkipSegments(intro: Seg(start: start, end: end, confident: true), recap: nil, credits: nil,
                                    length: 1375.374, introMode: .auto)
            s = SkipState()
            let a = run(&s, skip, [start + 0.5], duration: 1428.3)
            check(a == (auto ? [.seek(end)] : [nil]), "an intro at \(start) with the length 53 s off auto-skips: \(auto)")
            check(auto ? s.button == nil : s.button == .intro, "an intro at \(start) with the length off shows the button: \(!auto)")
        }

        // Credits, hasNext false: nothing happens at the end.
        s = SkipState()
        check(run(&s, segments(hasNext: false), [1299, 1300, 1400]) == [nil, nil, nil], "hasNext false never fires next")
        check(!s.nextShown && s.countdown == nil, "hasNext false shows no Next episode button")
        s = SkipState()
        _ = run(&s, segments(creditsMode: .off), [1300, 1400])
        check(!s.nextShown, "credits mode off shows no Next episode button")
        var noCredits = segments(); noCredits.credits = nil
        s = SkipState()
        _ = run(&s, noCredits, [1300, 1420])
        check(!s.nextShown, "without credits data nothing happens at the end")

        // Credits, mode button: the button, no countdown.
        s = SkipState()
        check(run(&s, segments(creditsMode: .button), [1300, 1320]) == [nil, nil], "credits mode button never fires itself")
        check(s.nextShown && s.countdown == nil, "credits mode button shows Next episode without a countdown")

        // Credits, mode auto: a 10 s countdown that fires next.
        s = SkipState()
        check(run(&s, segments(), [1299.9]) == [nil] && !s.nextShown, "before credits.start no button")
        check(run(&s, segments(), [1300.2]) == [nil] && s.nextShown && s.countdown == 10, "credits.start shows Next episode, 10 s")
        check(run(&s, segments(), [1305.2]) == [nil] && s.countdown == 5, "the countdown follows the position")
        check(run(&s, segments(), [1310.2]) == [.next], "the countdown runs out and fires next")
        check(run(&s, segments(), [1310.3]) == [nil], "next fires once")

        // Cancel: the countdown stops, the button stays.
        s = SkipState()
        _ = run(&s, segments(), [1300, 1303])
        s.cancelCountdown()
        check(s.nextShown && s.countdown == nil, "a cancelled countdown leaves the button")
        check(run(&s, segments(), [1311, 1350]) == [nil, nil] && s.nextShown, "a cancelled countdown never fires")

        // The natural end inside a running countdown is next (credits within 10 s of the end).
        s = SkipState()
        _ = run(&s, segments(), [1300, 1304])
        check(s.nextOnNaturalEnd(ref: "r1", failed: false), "the end during the auto countdown carries next")
        check(!s.nextOnNaturalEnd(ref: "r1", failed: true), "a failed end during the countdown ends plainly")
        check(!s.nextOnNaturalEnd(ref: "r2", failed: false), "another playback's countdown never makes its end next")
        var cancelled = s; cancelled.cancelCountdown()
        check(!cancelled.nextOnNaturalEnd(ref: "r1", failed: false), "the end after a cancelled countdown ends plainly")
        var buttonMode = SkipState()
        _ = run(&buttonMode, segments(creditsMode: .button), [1300, 1304])
        check(!buttonMode.nextOnNaturalEnd(ref: "r1", failed: false), "credits mode button ends plainly")
        var offMode = SkipState()
        _ = run(&offMode, segments(creditsMode: .off), [1300, 1304])
        check(!offMode.nextOnNaturalEnd(ref: "r1", failed: false), "credits mode off ends plainly")
        var noNext = SkipState()
        _ = run(&noNext, segments(hasNext: false), [1300, 1304])
        check(!noNext.nextOnNaturalEnd(ref: "r1", failed: false), "hasNext false ends plainly")
        var before = SkipState()
        _ = run(&before, segments(), [1200])
        check(!before.nextOnNaturalEnd(ref: "r1", failed: false), "an end before credits.start ends plainly")
        check(!SkipState().nextOnNaturalEnd(ref: nil, failed: false), "an absent skip ends plainly")

        // Seeking back before the credits hides the button; reaching them again restarts it.
        _ = run(&s, segments(), [1200])
        check(!s.nextShown && s.countdown == nil, "seeking back before the credits hides Next episode")
        _ = run(&s, segments(), [1300])
        check(s.nextShown && s.countdown == 10, "reaching the credits again starts a fresh countdown")

        guessChecks()

        // A new playback starts over (a skipped intro skips again in the next episode).
        s = SkipState()
        _ = run(&s, segments(), [84])
        check(s.tick(ref: "r2", position: 84, duration: 1430, skip: segments()) == .seek(114), "a new ref forgets the skips")

        // Absent skip: nothing ever shows or fires.
        s = SkipState()
        check(run(&s, nil, [0, 10, 84, 1300, 1400]).allSatisfy { $0 == nil }, "an absent skip never acts")
        check(s == SkipState(ref: "r1"), "an absent skip leaves the state empty")

        // Parse: the contract's payload.
        let full = #"""
        {"ref":"a","skip":{
          "intro":{"start":83,"end":114.0,"confident":true},
          "recap":{"start":0.0,"end":41.5,"confident":false},
          "credits":{"start":2847.6,"confident":true},"length":1430.7,
          "mode":{"intro":"auto","recap":"button","credits":"off"},"hasNext":true}}
        """#
        let p = PlayNativePayload.decode(full)
        check(p?.skip == SkipSegments(intro: Seg(start: 83, end: 114, confident: true),
                                      recap: Seg(start: 0, end: 41.5, confident: false),
                                      credits: Seg(start: 2847.6, end: nil, confident: true), length: 1430.7,
                                      introMode: .auto, recapMode: .button, creditsMode: .off, hasNext: true),
              "the contract's skip object decodes field for field")

        let noMode = PlayNativePayload.decode(#"{"ref":"a","skip":{"intro":{"start":83,"end":114,"confident":true},"mode":{"recap":"auto"}}}"#)
        check(noMode?.skip?.introMode == .button && noMode?.skip?.creditsMode == .button, "an absent mode decodes as button")
        check(noMode?.skip?.recapMode == .auto, "an explicit auto stays auto")

        let absent = PlayNativePayload.decode(#"{"ref":"a"}"#)
        check(absent != nil && absent?.skip == nil, "a payload without skip decodes with skip nil")
        check(PlayNativePayload.decode(#"{"ref":"a","skip":null}"#)?.skip == nil, "skip null reads as absent")

        let nulls = PlayNativePayload.decode(#"{"ref":"a","skip":{"intro":null,"recap":null,"credits":null,"length":null}}"#)
        check(nulls?.skip == SkipSegments(), "all-null segments, no mode: nothing, modes button, hasNext false")

        // A malformed skip never costs the payload.
        for odd in [#""skip":"x""#, #""skip":[1,2]"#, #""skip":{"intro":{"start":"83","end":114},"mode":"auto","hasNext":"yes"}"#,
                    #""skip":{"intro":{"start":90,"end":80,"confident":true},"mode":{"intro":"sometimes"}}"#] {
            let q = PlayNativePayload.decode(#"{"ref":"a","#  + odd + "}")
            check(q?.ref == "a", "a malformed skip (\(odd)) still decodes the payload")
            check(q?.skip?.intro == nil && q?.skip?.hasNext != true, "a malformed skip (\(odd)) offers nothing")
            check(q?.skip.map { $0.introMode == .button } ?? true, "an unknown mode (\(odd)) reads as button")
        }

        print("PASS: SkipSegments auto/button/off per segment, confident, the 20 s length tolerance incl. null, "
              + "once-per-playback auto-skip with the button on seek-back, the 3 s label, the 15 s button window with re-entry, button as the default mode, credits with hasNext "
              + "false/off/button/auto, the 10 s countdown and its cancel, next on a natural end inside the countdown, an absent skip; PlayNativePayload "
              + "decodes skip, absent, null and malformed (#560); a guessed credits start shows the button only (#1035)")
    }

    /// #1035: a payload's skip with a guess and hasNext, plus any extra fields.
    static func guess(_ fromEnd: String, hasNext: Bool = true, _ extra: String = "") -> SkipSegments? {
        let p = PlayNativePayload.decode(#"{"ref":"a","skip":{"hasNext":\#(hasNext),"creditsFromEnd":\#(fromEnd)\#(extra)}}"#)
        check(p?.skip != nil, "a skip with only hasNext and creditsFromEnd \(fromEnd) decodes")
        return p?.skip
    }

    static func creditsMode(_ m: String) -> String { #","mode":{"credits":"\#(m)"}"# }

    static func guessChecks() {
        var s = SkipState()
        _ = run(&s, guess("45"), [1384.9])
        check(!s.nextShown, "before the guessed start no button")
        _ = run(&s, guess("45"), [1385])
        check(s.nextShown, "the guessed start shows Next episode")
        _ = run(&s, guess("45"), [1300])
        check(!s.nextShown, "a seek back before the guessed start hides it")
        _ = run(&s, guess("45"), [1400])
        check(s.nextShown, "reaching the guessed start again shows it")

        // #1037: a minute of playback from the entry, then it goes; a new entry shows it again.
        for skip in [segments(), guess("130")] {
            s = SkipState()
            _ = run(&s, skip, [1300]); s.cancelCountdown()
            _ = run(&s, skip, [1359.9])
            check(s.nextShown, "the Next button stands for a minute")
            _ = run(&s, skip, [1360])
            check(!s.nextShown, "and goes after it")
            check(run(&s, skip, [1420]) == [nil] && !s.nextShown, "and stays away")
            _ = run(&s, skip, [1200, 1400])
            check(s.nextShown, "a new entry shows it again")
        }

        // Never a countdown, a jump or a next on the natural end, whatever the mode.
        for mode in ["auto", "button"] {
            s = SkipState()
            for position in stride(from: 1385.0, through: 1430, by: 1) {
                check(run(&s, guess("45", creditsMode(mode)), [position]) == [nil], "a guess never fires next (\(mode))")
                check(s.nextShown && s.countdown == nil, "a guess shows the button without a countdown (\(mode))")
                check(!s.nextOnNaturalEnd(ref: "r1", failed: false), "the end after a guess ends plainly (\(mode))")
            }
        }

        // A measured credits.start wins, on either side of the guess.
        let measured = #","credits":{"start":1380}"# + creditsMode("auto")
        s = SkipState()
        _ = run(&s, guess("100", measured), [1350])
        check(!s.nextShown, "an earlier guess does not beat the measured start")
        s = SkipState()
        _ = run(&s, guess("10", measured), [1380])
        check(s.nextShown && s.countdown == 10, "a measured start beside a later guess still counts down")

        // The duration: unknown or not longer than the guess shows nothing; it may arrive late or change.
        s = SkipState()
        for duration in [0, -1, Double.nan, .infinity, 45, 30] {
            _ = run(&s, guess("45"), [1400], duration: duration)
            check(!s.nextShown, "a guess on duration \(duration) shows nothing")
        }
        _ = run(&s, guess("45"), [1400])
        check(s.nextShown, "a duration that arrives late shows the button")
        _ = run(&s, guess("45"), [1400], duration: 1500)
        check(!s.nextShown, "a longer duration moves the guessed start")
        _ = run(&s, guess("45"), [1455], duration: 1500)
        check(s.nextShown, "and the button shows at the new start")

        // Nothing without a next episode, with mode off, or with an unusable or absent guess.
        for (skip, what) in [(guess("45", hasNext: false), "hasNext false"), (guess("45", creditsMode("off")), "mode off"),
                             (guess("0"), "zero"), (guess("-45"), "negative"), (guess("null"), "null"),
                             (guess(#""x""#), "a string"),
                             (PlayNativePayload.decode(#"{"ref":"a","skip":{"hasNext":true}}"#)?.skip, "absent")] {
            s = SkipState()
            _ = run(&s, skip, [1420, 1430])
            check(!s.nextShown, "a guess shows nothing: \(what)")
        }
        s = SkipState()
        _ = run(&s, guess("45", #","intro":null,"recap":null,"credits":null,"length":null"#), [1420])
        check(s.nextShown, "credits null reads as no measured start")
    }
}

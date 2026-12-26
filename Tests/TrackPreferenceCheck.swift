import Foundation

// #473: the initial audio / subtitle language pick (Dobby/Playback/TrackPreference.swift).
@main
enum TrackPreferenceCheck {
    static func check(_ condition: Bool, _ what: String) {
        guard condition else {
            FileHandle.standardError.write(Data("FAIL: \(what)\n".utf8))
            exit(1)
        }
    }

    static func main() {
        check(TrackPreference.normalize("eng") == "en", "eng is en")
        check(TrackPreference.normalize("ger") == "de", "Matroska B code ger is de")
        check(TrackPreference.normalize("pt_BR") == "pt", "region dropped")
        check(TrackPreference.normalize("und") == nil && TrackPreference.normalize(nil) == nil, "und is no language")

        let p = TrackPreference.priority("bg, en", deviceLanguage: "de")
        check(p == ["bg", "en", "de"], "priority keeps order, adds the device language, en once")
        check(TrackPreference.priority(nil, deviceLanguage: nil) == ["en"], "no preference falls back to en")

        check(TrackPreference.pick(["eng", "bul"], priority: p) == 1, "earliest preferred language beats track order")
        check(TrackPreference.pick([nil, "fre", "ger"], priority: p) == 2, "device language after the preferred list")
        check(TrackPreference.pick(["jpn", nil], priority: p) == nil, "no match leaves the player's own pick")

        // #1034: the show's own subtitle pick: its language in its kind, else in another, else the automatic rule.
        let langs: [String?] = ["bul", "eng", "eng", "eng", nil]
        let kinds = ["normal", "forced", "normal", "sdh", "sdh"]
        check(TrackPreference.pickLike(langs, kinds: kinds, lang: "en", kind: "sdh") == 3, "the same language and kind")
        check(TrackPreference.pickLike(langs, kinds: kinds, lang: "en", kind: "forced") == 1, "a forced pick takes the forced track")
        check(TrackPreference.pickLike(langs, kinds: kinds, lang: "bg", kind: "sdh") == 0, "else the language in another kind")
        check(TrackPreference.pickLike(langs, kinds: ["", "forced", "sdh", "normal", ""], lang: "en", kind: nil) == 3, "no kind is normal")
        check(TrackPreference.pickLike(langs, kinds: kinds, lang: "de", kind: "normal") == nil
              && TrackPreference.pickLike(langs, kinds: kinds, lang: nil, kind: "sdh") == nil, "no such language, or no pick: nothing")
        check(TrackPreference.kind("English(hearing impaired)", forced: false) == "sdh"
              && TrackPreference.kind("English [CC]", forced: false) == "sdh" && TrackPreference.kind("Accents", forced: false) == "normal"
              && TrackPreference.kind("English (Forced)", forced: false) == "forced" && TrackPreference.kind("English", forced: true) == "forced",
              "a track's kind in the page's words")
        // #1052: Bulgarian audio, the cases of the Android player's BulgarianAudioTest: the language, then the label, then the source's name.
        func bg(_ language: String?, _ label: String?, _ tracks: Int, _ named: Bool) -> Bool {
            TrackPreference.isBulgarianAudio(language: language, label: label, audioTracks: tracks, named: named)
        }
        for lang in ["bg", "bul", "bg-BG"] { check(bg(lang, "English", 2, false), "\(lang) is Bulgarian (#1052)") }
        check(!bg("en", "Bulgarian", 1, true), "a code beats the label and the name (#1052)")
        for label in ["Bulgarian", "BG Audio", "BGAUDIO 5.1", "Dub (bul)", "БГ аудио", "бг", "Български", "БЪЛГАРСКИ дублаж"] {
            check(bg("und", label, 2, false) && bg(nil, label, 1, false), "\(label) is Bulgarian (#1052)")
        }
        for label in ["English", "BG Subs", "БГ субтитри", "bgm", "абг", "Track 1"] {
            check(!bg("und", label, 1, true), "\(label) is not Bulgarian (#1052)")
        }
        check(bg("und", nil, 1, true), "an only track with nothing: the source's name (#1052)")
        check(!bg(nil, " ", 1, false) && !bg(nil, nil, 2, true), "no name, or several tracks: only the track's own words (#1052)")
        // #1070: a file without Bulgarian audio for certain, the cases of BulgarianAudioTest.
        func none(_ tracks: (String?, String?)...) -> Bool { TrackPreference.noBulgarianAudio(tracks.map { (language: $0.0, label: $0.1) }) }
        check(none(("en", nil), ("jpn", "Commentary"), ("pt-BR", "")), "every track names its language, none is Bulgarian (#1070)")
        check(!none(), "no audio track says nothing (#1070)")
        check(!none(("en", nil)) && !none(("eng", nil), ("en-US", "Stereo")), "English alone may be a track without a language (#1070)")
        for lang in [nil, "", " ", "und", "mul", "zxx", "mis", "unknown", "bg", "bul", "bg-BG"] {
            check(!none(("en", nil), (lang, nil)), "\(lang ?? "nil") beside English says nothing (#1070)")
        }
        for label in ["Bulgarian", "BG Audio", "БГ аудио", "Български дублаж"] { check(!none(("ja", nil), ("en", label)), "\(label) says nothing (#1070)") }
        print("TrackPreferenceCheck: all checks passed")
    }
}

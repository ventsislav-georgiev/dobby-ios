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
        print("TrackPreferenceCheck: all checks passed")
    }
}

import Foundation

// #586: the play payload's subtitleMode and the subtitle auto-pick it gates
// (Dobby/Playback/TrackPreference.swift pickSubtitle, called from PlaybackCoordinator.applyPreferredTracks).
@main
enum SubtitleModeCheck {
    static func check(_ condition: Bool, _ what: String) {
        guard condition else {
            FileHandle.standardError.write(Data("FAIL: \(what) (#586)\n".utf8))
            exit(1)
        }
    }

    static func mode(_ json: String) -> SubtitleMode? {
        PlayNativePayload.decode(json).map { SubtitleMode($0.subtitleMode) }
    }

    static func main() {
        // Decode: missing or unknown reads on, and an unknown value never drops the payload.
        check(mode(#"{"ref":"r","preferredSubtitleLang":"bg"}"#) == .on, "decode: a payload without subtitleMode reads on")
        check(mode(#"{"ref":"r","subtitleMode":"sometimes"}"#) == .on, "decode: an unknown subtitleMode reads on")
        check(mode(#"{"ref":"r","subtitleMode":null}"#) == .on, "decode: a null subtitleMode reads on")
        check(mode(#"{"ref":"r","subtitleMode":"off"}"#) == .off, "decode: off reads off")
        check(mode(#"{"ref":"r","subtitleMode":"forced"}"#) == .forced, "decode: forced reads forced")
        check(mode(#"{"ref":"r","subtitleMode":"on"}"#) == .on, "decode: on reads on")
        check(SubtitleMode(nil) == .on, "decode: no value at all reads on")

        let p = TrackPreference.priority("bg,en", deviceLanguage: "de")
        let langs: [String?] = ["eng", "bul", "ger"]
        let noneForced = [false, false, false]

        // on: exactly pick(), whatever the forced marks say.
        for forced in [noneForced, [true, false, false], [false, false, true]] {
            check(TrackPreference.pickSubtitle(langs, forced: forced, priority: p, mode: .on)
                  == TrackPreference.pick(langs, priority: p), "on: the pick is unchanged")
        }
        check(TrackPreference.pickSubtitle(langs, forced: noneForced, priority: p, mode: .on) == 1, "on: earliest preferred language")
        check(TrackPreference.pickSubtitle(["jpn"], forced: [false], priority: p, mode: .on) == nil, "on: no match still picks nothing")

        // off: nothing, even with a forced track in the first preferred language.
        check(TrackPreference.pickSubtitle(langs, forced: noneForced, priority: p, mode: .off) == nil, "off: picks nothing")
        check(TrackPreference.pickSubtitle(langs, forced: [true, true, true], priority: p, mode: .off) == nil,
              "off: picks nothing even when every track is forced")

        // forced: only a forced track, in priority order; nothing when none is forced or none is preferred.
        check(TrackPreference.pickSubtitle(langs, forced: noneForced, priority: p, mode: .forced) == nil,
              "forced: nothing when no track is forced")
        check(TrackPreference.pickSubtitle(langs, forced: [true, false, false], priority: p, mode: .forced) == 0,
              "forced: the forced track beats an unforced earlier-priority one")
        check(TrackPreference.pickSubtitle(langs, forced: [true, true, false], priority: p, mode: .forced) == 1,
              "forced: earliest preferred language among the forced tracks")
        check(TrackPreference.pickSubtitle(["jpn", "eng"], forced: [true, false], priority: p, mode: .forced) == nil,
              "forced: a forced track outside the preferred languages is not picked")
        check(TrackPreference.pickSubtitle(langs, forced: [], priority: p, mode: .forced) == nil,
              "forced: a short forced list marks nothing")

        // The forced marking a title or label carries.
        for name in ["English (Forced)", "eng.forced.srt", "FORCED", "eng_forced", "Forced - Signs"] {
            check(TrackPreference.isForcedLabel(name), "label: \(name) is forced")
        }
        for name in ["English", "English SDH", "Unforced cut", "forcedly", nil] as [String?] {
            check(!TrackPreference.isForcedLabel(name), "label: \(name ?? "nil") is not forced")
        }

        // #1034: the show's own pick in the payload; an odd one never costs the payload.
        let pick = PlayNativePayload.decode(#"{"ref":"r","subtitlePick":{"lang":"en","kind":"sdh","online":true}}"#)?.subtitlePick
        check(pick?.lang == "en" && pick?.kind == "sdh" && pick?.online == true, "decode: subtitlePick")
        for odd in [#""en""#, "null", #"{"lang":1,"online":"yes"}"#] {
            let p = PlayNativePayload.decode(#"{"ref":"r","subtitlePick":\#(odd)}"#)
            check(p != nil && p?.subtitlePick?.lang == nil && p?.subtitlePick?.online != true, "decode: an odd subtitlePick is no pick")
        }

        // What the page is told of a hand pick (js/21 handleSubtitlePicked).
        let show = #""allowBookmarks":true,"video":{"imdbId":"tt1","type":"series","season":1,"episode":2}"#
        func told(_ fields: String, _ kind: String?, _ lang: String?, _ online: Bool = false) -> NSDictionary? {
            PlayNativePayload.decode("{\"ref\":\"r\",\(fields)}")?.subtitlePicked(kind: kind, lang: lang, online: online) as NSDictionary?
        }
        let video = ["imdbId": "tt1", "type": "series", "season": "1", "episode": "2"]
        check(told(show, nil, nil) == ["ref": "r", "video": video, "off": true], "picked: Off")
        check(told(show, "sdh", "en", true) == ["ref": "r", "video": video, "lang": "en", "kind": "sdh", "online": true], "picked: a track")
        check(told(show, "normal", nil) == ["ref": "r", "video": video, "lang": "und", "kind": "normal", "online": false],
              "picked: a track without a language")
        check(told(show.replacingOccurrences(of: "true", with: "false"), nil, nil) == nil, "picked: never for a trailer")
        check(told(show + #","videoId":"v""#, nil, nil) == nil && told(show + #","playbackKind":"smarttube""#, nil, nil) == nil,
              "picked: never for YouTube")
        // #1052: the page's question about Bulgarian audio; an older page sends none.
        check(PlayNativePayload.decode(#"{"ref":"r","bgAudioQuiet":"named"}"#)?.bgAudioQuiet == "named", "decode: bgAudioQuiet")
        check(PlayNativePayload.decode(#"{"ref":"r"}"#).map { $0.bgAudioQuiet == nil } == true, "decode: no bgAudioQuiet")
        check(PlayNativePayload.decode(#"{"ref":"r","bgAudioCheck":true}"#)?.bgAudioCheck == true, "decode: bgAudioCheck (#1070)")
        print("SubtitleModeCheck: all checks passed")
    }
}

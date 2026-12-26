import Foundation

// E8 (#473): the initial audio and subtitle pick from the payload's preferredAudioLang /
// preferredSubtitleLang (Android languagePriority :7470-7489, selectDefaultSubtitleIfNeeded
// :7323-7383). Foundation only, so Tests/run-checks.sh compiles it standalone with
// Tests/TrackPreferenceCheck.swift.
enum TrackPreference {
    /// Track tag to a two-letter code: "en-US" / "eng" / "ger" -> "en" / "en" / "de".
    /// nil for empty and "und". The shared table maps ISO 639-2/B (Matroska), Foundation the rest.
    static func normalize(_ raw: String?) -> String? {
        guard let code = LanguageCodes.normalize(raw) else { return nil }
        return Locale.Language(identifier: code).languageCode?.identifier(.alpha2) ?? code
    }

    /// Android languagePriority: the comma list in order, then the device language, then "en".
    static func priority(_ csv: String?, deviceLanguage: String?) -> [String] {
        var out: [String] = []
        for raw in (csv ?? "").split(separator: ",").map(String.init) + [deviceLanguage ?? "", "en"] {
            if let code = normalize(raw), !out.contains(code) { out.append(code) }
        }
        return out
    }

    /// Index of the track to start on: the first track in the earliest priority language,
    /// nil when no track matches (leave the player's own pick alone).
    static func pick(_ trackLangs: [String?], priority: [String]) -> Int? {
        let langs = trackLangs.map(normalize)
        for want in priority {
            if let i = langs.firstIndex(of: want) { return i }
        }
        return nil
    }

    /// #586: the subtitle auto-pick under the page's subtitle mode. on is pick() unchanged; forced
    /// considers only tracks marked forced, in the same priority; off never auto-picks (a hand
    /// pick in SubtitleSheet still works and leaves the mode alone).
    static func pickSubtitle(_ trackLangs: [String?], forced: [Bool], priority: [String], mode: SubtitleMode) -> Int? {
        switch mode {
        case .on: return pick(trackLangs, priority: priority)
        case .off: return nil
        case .forced:
            return pick(trackLangs.indices.map { forced.indices.contains($0) && forced[$0] ? trackLangs[$0] : nil },
                        priority: priority)
        }
    }

    /// #1034: the track closest to the show's own subtitle pick (payload subtitlePick), tried before the
    /// automatic rule in every mode: its language in its kind, else in another kind; nil when none has it.
    static func pickLike(_ trackLangs: [String?], kinds: [String], lang: String?, kind: String?) -> Int? {
        guard let want = normalize(lang) else { return nil }
        let langs = trackLangs.map(normalize)
        for k in [kind ?? "normal", "normal", "sdh", "forced"] {
            if let i = langs.indices.first(where: { langs[$0] == want && kinds[$0] == k }) { return i }
        }
        return nil
    }

    /// #1034: a track's kind in the page's words (js/17 subtitleTrackKind). KSPlayer writes the hearing
    /// impaired mark into the name; `forced` is the stream's own mark.
    static func kind(_ name: String, forced: Bool) -> String {
        let sdh = #"(?<![a-z])(sdh|hearing[ -]?impaired|closed captions?|cc)(?![a-z])"#
        if name.range(of: sdh, options: [.regularExpression, .caseInsensitive]) != nil { return "sdh" }
        return forced || isForcedLabel(name) ? "forced" : "normal"
    }

    /// #1052: whether an audio track is Bulgarian: by its language, else by its label ("Bulgarian", "BG Audio", "БГ аудио";
    /// not one that speaks of subtitles), else, for an only track with neither, by the source's own name (`named`, read
    /// by the page). The Android player's BulgarianAudio.
    static func isBulgarianAudio(language: String?, label: String?, audioTracks: Int, named: Bool) -> Bool {
        if let code = LanguageCodes.normalize(language) { return code == "bg" }
        guard let label, !label.trimmingCharacters(in: .whitespaces).isEmpty else { return audioTracks == 1 && named }
        return namesBulgarian(label) && label.range(of: #"(?<!\p{L})sub|суб"#, options: [.regularExpression, .caseInsensitive]) == nil
    }

    /// #1070: whether a file has no Bulgarian audio for certain: every audio track names its language, and none is
    /// Bulgarian by it or by its name. English alone tells nothing: a Matroska track without a
    /// language counts as English. The Android player's BulgarianAudio.none.
    static func noBulgarianAudio(_ tracks: [(language: String?, label: String?)]) -> Bool {
        tracks.contains { LanguageCodes.normalize($0.language) != "en" } && tracks.allSatisfy { track in
            guard let code = LanguageCodes.normalize(track.language), !["bg", "mul", "zxx", "mis"].contains(code),
                  code.range(of: "^[a-z]{2,3}$", options: .regularExpression) != nil else { return false }
            return !namesBulgarian(track.label ?? "")
        }
    }

    private static func namesBulgarian(_ label: String) -> Bool {
        label.range(of: #"(?<!\p{L})(?:bulgarian|bulg?|bgaudio|bg|бг|българск\p{L}*)(?!\p{L})"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A forced marking in a track's title or label ("English (Forced)", "eng.forced").
    static func isForcedLabel(_ name: String?) -> Bool {
        name?.range(of: #"(?<![a-z])forced(?![a-z])"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// #586: the play payload's subtitleMode. Missing or unknown reads on (owner ruling, OQ-76).
enum SubtitleMode: String {
    case on, forced, off

    init(_ raw: String?) { self = raw.flatMap(SubtitleMode.init(rawValue:)) ?? .on }
}

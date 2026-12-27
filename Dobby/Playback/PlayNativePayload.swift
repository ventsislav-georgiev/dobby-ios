import Foundation

/// Codable mirror of the web app's `playNative` JSON envelope (shared contract with
/// the Android wrapper). Unknown keys are ignored; optionals tolerate older/newer web.
struct PlayNativePayload: Decodable {
    let ref: String
    let url: String?
    let mimeType: String?
    let title: String?
    let artist: String?          // Now Playing secondary line (YouTube channel / author)
    let album: String?           // Now Playing tertiary line (series / show)
    let startMs: Int?
    let poster: String?
    let preferredSubtitleLang: String?
    let preferredAudioLang: String?
    let subtitleMode: String?    // #586 "on" | "forced" | "off"; read through SubtitleMode(_:), missing or unknown is on
    let subtitlePick: SubtitlePick?   // #1034 the show's own hand pick, tried before the automatic rule
    let bgAudioQuiet: String?    // #1052 "ask" | "named" (TrackPreference.isBulgarianAudio): no subtitle by itself over Bulgarian audio
    let bgAudioCheck: Bool?      // #1070 the source is marked as Bulgarian audio: say when the file has none (bgAudioNone)
    let dub: Bool?               // #1065 the stream's address has a token and the page needs to know how it ended (DubPlayback)
    let allowBookmarks: Bool?
    let kind: String?            // "trailer", else the film or episode; read by PlayWatch only
    let play: Timing?            // #1078 how long the source took, for the record of slow starts (PlayRecord)
    let subs: [SubtitleTrack]?

    // OSD (#466, Android parity). All optional: an older page sends none of them.
    let skin: String?               // "appletv" or anything else (Simple); see OsdTint.forSkin
    let uiLanguage: String?         // the page's interface language, "en" or "bg"; see PlayerLanguage
    let description: String?        // pause info card plot
    let subtitle: String?           // pause info card meta line, "S1 · E5 · 2024 · ★ 8.4"
    let thumb: String?              // pause info card still (absolute URL), else poster
    let video: VideoMeta?           // the page's video descriptor; per-title memory key
    let serverUrl: String?          // the page's API origin
    let skip: SkipSegments?         // #560 intro/recap/credits segments (SkipSegments.swift); absent = nothing new

    // SmartTube / YouTube variants
    let playbackKind: String?       // "smarttube"
    let qualityMode: String?        // "ytdlpAdaptive", ...
    let isLive: Bool?
    let videoId: String?
    let videoUrl: String?           // ytdlpAdaptive: separate streams
    let audioUrl: String?
    let videoMimeType: String?
    let audioMimeType: String?
    let durationMs: Int?            // ytdlpAdaptive: for the synthesized MPD
    let qualityOptions: [QualityOption]?   // ytdlpAdaptive: per-height video alternates
    let sponsorBlock: SponsorBlockConfig?  // #645 the user's SponsorBlock settings (SponsorBlock.swift)

    // #977: a Blu-ray disc (DiscPlay.swift): isoUrl an image, isoFiles a BDMV folder's map (relative path ->
    // { url, size }); isoMode ("largest") and isoPlaylist (Title N) are the chooser's pick, as on Linux.
    let isoUrl: String?
    let isoFiles: [String: DiscFileEntry]?
    let isoMode: String?
    let isoPlaylist: Int?

    /// #1078: the page's own times of the start, numbers only; the bridge's playUnresolved sends the same. Never throws.
    struct Timing: Decodable {
        let pressedAt, searchMs, resolveMs, tries, sizeMb: Int64?
        let lostNetwork: Bool
        private enum K: String, CodingKey { case pressedAt, searchMs, resolveMs, tries, sizeMb, lostNetwork }
        init(from decoder: Decoder) {
            let c = try? decoder.container(keyedBy: K.self)
            func number(_ key: K) -> Int64? { (try? c?.decode(Double.self, forKey: key)).flatMap { $0 }.flatMap { Int64(exactly: $0.rounded()) } }
            pressedAt = number(.pressedAt); searchMs = number(.searchMs); resolveMs = number(.resolveMs)
            tries = number(.tries); sizeMb = number(.sizeMb)
            lostNetwork = (try? c?.decode(Bool.self, forKey: .lostNetwork)).flatMap { $0 } ?? false
        }
    }

    /// #1034: { lang, kind: "normal" | "sdh" | "forced", online }. Decoding never throws, as sponsorBlock below.
    struct SubtitlePick: Decodable {
        let lang: String?
        let kind: String?
        let online: Bool
        private enum K: String, CodingKey { case lang, kind, online }
        init(from decoder: Decoder) {
            let c = try? decoder.container(keyedBy: K.self)
            lang = try? c?.decode(String.self, forKey: .lang)
            kind = try? c?.decode(String.self, forKey: .kind)
            online = (try? c?.decode(Bool.self, forKey: .online)) ?? false
        }
    }

    /// #1034: what window.dobbyNativeSubtitlePicked (js/21 handleSubtitlePicked) gets for a hand pick, `kind` nil
    /// for Off; nil for a trailer or YouTube, which keep nothing. `video` serves a page reloaded during the play.
    func subtitlePicked(kind: String?, lang: String?, online: Bool) -> [String: Any]? {
        guard allowBookmarks == true, videoId == nil, playbackKind == nil else { return nil }
        let meta = ["imdbId": video?.imdbId, "type": video?.type, "season": video?.season, "episode": video?.episode]
        var out: [String: Any] = ["ref": ref, "video": meta.compactMapValues { $0 }]
        if let kind {
            out["lang"] = lang ?? "und"; out["kind"] = kind; out["online"] = online
        } else {
            out["off"] = true
        }
        return out
    }

    /// One isoFiles entry, read leniently: a field of the wrong type is left out (the folder map then skips the
    /// entry) instead of failing the whole payload's decode.
    struct DiscFileEntry: Decodable {
        let url: String?
        let size: Int64?
        private enum K: String, CodingKey { case url, size }
        init(from decoder: Decoder) {
            let c = try? decoder.container(keyedBy: K.self)
            url = try? c?.decode(String.self, forKey: .url)
            size = (try? c?.decode(Int64.self, forKey: .size)) ?? nil
        }
    }

    /// #645: the page's SponsorBlock settings (14-settings / sponsorBlock), read as Android does: enabled
    /// defaults to true, a non-string category is dropped. Decoding never throws, so an odd
    /// `sponsorBlock` can never cost the whole payload.
    struct SponsorBlockConfig: Decodable, Equatable {
        var enabled = true
        var categories: [String] = []
        private enum K: String, CodingKey { case enabled, categories }
        init(enabled: Bool = true, categories: [String] = []) { self.enabled = enabled; self.categories = categories }
        init(from decoder: Decoder) {
            let c = try? decoder.container(keyedBy: K.self)
            enabled = (try? c?.decode(Bool.self, forKey: .enabled)).flatMap { $0 } ?? true
            let raw = (try? c?.decode([Lenient].self, forKey: .categories)).flatMap { $0 } ?? []
            categories = raw.compactMap(\.value)
        }
        private struct Lenient: Decodable {
            let value: String?
            init(from decoder: Decoder) { value = try? decoder.singleValueContainer().decode(String.self) }
        }
    }

    /// One selectable quality: a video-only URL sharing the payload's audio stream.
    struct QualityOption: Decodable {
        let label: String?
        let height: Int?
        let videoUrl: String?
        let videoMimeType: String?
        let isDefault: Bool?
    }

    /// The page sends its whole video meta object here, whose field types vary (season may be a
    /// number or a string, the object may be absent or not an object at all). Decoding it never
    /// throws, so an odd `video` can never cost the whole payload (and with it playback).
    struct VideoMeta: Decodable {
        let imdbId: String?
        let type: String?
        let season: String?
        let episode: String?

        private struct Key: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        init(from decoder: Decoder) {
            let c = try? decoder.container(keyedBy: Key.self)
            func str(_ k: String) -> String? {
                guard let c else { return nil }
                if let s = try? c.decode(String.self, forKey: Key(stringValue: k)) { return s }
                if let i = try? c.decode(Int.self, forKey: Key(stringValue: k)) { return String(i) }
                return nil
            }
            imdbId = str("imdbId"); type = str("type"); season = str("season"); episode = str("episode")
        }
    }

    var startSeconds: Double { Double(startMs ?? 0) / 1000.0 }

    /// Separate adaptive video+audio URLs that must be merged at playback time.
    var isAdaptivePair: Bool {
        qualityMode == "ytdlpAdaptive" && videoUrl != nil && audioUrl != nil
    }

    static func decode(_ json: String) -> PlayNativePayload? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PlayNativePayload.self, from: data)
    }
}

/// Payload for the `attachSubtitle` bridge call (a single external track added
/// mid-playback, e.g. an online subtitle the user picked).
struct AttachSubtitlePayload: Decodable {
    let ref: String?
    let url: String?
    let dataBase64: String?
    let mimeType: String?
    let lang: String?
    let label: String?
    let catalogId: String?

    static func decode(_ json: String) -> AttachSubtitlePayload? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(AttachSubtitlePayload.self, from: data)
    }
}

/// One entry of the web's online-subtitle catalog (`setSubtitleCatalog`) — results the
/// user hasn't downloaded yet. Selecting one asks the web (via
/// `dobbyNativeRequestSubtitle`) to fetch it and call `attachSubtitle` back.
struct SubtitleCatalogEntry: Decodable, Identifiable {
    let id: String
    let lang: String?
    let label: String?
    let fileName: String?
    let kind: String?
    /// The source type within a language (E3, SubtitleOrdering): 1 or 2 from the page, which
    /// knows its providers; absent reads as 1.
    let rank: Int?

    var displayName: String { label ?? fileName ?? lang ?? id }
}

struct SubtitleTrack: Decodable {
    let url: String?
    let dataBase64: String?
    let mimeType: String?
    let lang: String?
    let label: String?
    let isDefault: Bool?

    enum CodingKeys: String, CodingKey {
        case url, dataBase64, mimeType, lang, label
        case isDefault = "default"
    }
}

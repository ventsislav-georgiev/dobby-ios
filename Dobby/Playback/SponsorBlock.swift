import Foundation

// #645: SponsorBlock on the native YouTube player, as Android's PlaybackActivity does it. The play
// payload's `sponsorBlock` (PlayNativePayload.swift) carries the user's settings, not the segments:
// the player fetches the video's segments for the enabled categories from the SponsorBlock API, then
// on every position tick seeks past a segment playback enters and toasts "<Category> skipped (Ns)"
// once per entry. A seek back into a skipped segment skips it again. Pure (Foundation only), checked
// by Tests/SponsorBlockCheck.swift; SkipOverlay.swift feeds it the ticks and runs the fetch.

struct SponsorSegment: Equatable {
    var category: String
    var start: Double
    var end: Double
}

enum SponsorBlock {
    static let api = "https://sponsor.ajay.app/api/skipSegments"

    /// The segments request for this video, nil when there is nothing to fetch: no videoId, no
    /// `sponsorBlock`, disabled, or no category enabled. `categories` is a JSON array, as the API takes it.
    static func segmentsURL(videoId: String?, config: PlayNativePayload.SponsorBlockConfig?) -> URL? {
        guard let videoId, !videoId.isEmpty, let config, config.enabled, !config.categories.isEmpty,
              let cats = try? JSONEncoder().encode(config.categories) else { return nil }
        var c = URLComponents(string: api)
        c?.queryItems = [URLQueryItem(name: "videoID", value: videoId),
                         URLQueryItem(name: "categories", value: String(decoding: cats, as: UTF8.self))]
        return c?.url
    }

    /// The API's `[{ "segment": [start, end], "category": "sponsor" }, ...]`, keeping only the enabled
    /// categories. An entry without two numbers or with end <= start is dropped; a body that is not
    /// an array reads as no segments.
    static func segments(from data: Data, categories: [String]) -> [SponsorSegment] {
        guard let arr = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
        return arr.compactMap { item in
            guard let o = item as? [String: Any], let seg = o["segment"] as? [Any], seg.count >= 2,
                  let s = (seg[0] as? NSNumber)?.doubleValue, let e = (seg[1] as? NSNumber)?.doubleValue,
                  e > s else { return nil }
            let category = o["category"] as? String ?? "sponsor"
            guard categories.contains(category) else { return nil }
            return SponsorSegment(category: category, start: s, end: e)
        }
    }

    /// Android sponsorCategoryLabel / the web's _sbCategoryLabel.
    static func label(_ category: String) -> String {
        switch category {
        case "sponsor": return "Sponsor"
        case "selfpromo": return "Self-promotion"
        case "interaction": return "Interaction reminder"
        case "intro": return "Intro"
        case "outro": return "Outro"
        case "preview": return "Preview / recap"
        case "music_offtopic": return "Non-music"
        case "filler": return "Filler"
        case "poi_highlight": return "Highlight"
        case "": return "Segment"
        default: return category.prefix(1).uppercased() + category.dropFirst()
        }
    }
}

/// One playback's segments and skip latch, advanced by the position ticks.
struct SponsorSkipState: Equatable {
    struct Skip: Equatable {
        var seek: Double
        var toast: String?
    }

    /// The playback these segments belong to; a new ref starts over.
    var ref: String?
    var segments: [SponsorSegment] = []
    /// The segment last toasted for, so one crossing toasts once (Android sponsorLastNotifiedIdx).
    /// Forgotten once playback is more than 1 s outside it, so a seek back in toasts again.
    var lastNotified: Int?
    /// The segment a seek is leaving: ticks still inside it wait for the seek to land.
    var pending: Int?

    /// One position tick: inside [start, end) of a segment, seek to its end.
    mutating func tick(position: Double) -> Skip? {
        guard !segments.isEmpty, position.isFinite else { return nil }
        for (i, s) in segments.enumerated() where position >= s.start && position < s.end {
            if pending == i { return nil }
            pending = i
            var toast: String?
            if lastNotified != i {
                lastNotified = i
                toast = "\(SponsorBlock.label(s.category)) skipped (\(max(1, Int((s.end - s.start).rounded())))s)"
            }
            return Skip(seek: s.end, toast: toast)
        }
        pending = nil
        if let i = lastNotified, position < segments[i].start - 1 || position > segments[i].end + 1 {
            lastNotified = nil
        }
        return nil
    }
}

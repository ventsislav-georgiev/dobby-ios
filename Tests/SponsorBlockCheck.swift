import Foundation

// #645: SponsorBlock on the native YouTube player (SponsorBlock.swift), and the play payload's
// `sponsorBlock` settings (PlayNativePayload.swift).
@main
enum SponsorBlockCheck {
    static func check(_ condition: Bool, _ what: String) {
        guard condition else {
            FileHandle.standardError.write(Data("FAIL: \(what)\n".utf8))
            exit(1)
        }
    }

    typealias Config = PlayNativePayload.SponsorBlockConfig

    static func main() {
        // The payload: enabled + categories; enabled defaults to true; odd values never cost playback.
        let p = PlayNativePayload.decode(#"{"ref":"a","videoId":"v1","sponsorBlock":{"enabled":false,"categories":["sponsor","intro"]}}"#)
        check(p?.sponsorBlock == Config(enabled: false, categories: ["sponsor", "intro"]), "sponsorBlock decodes enabled and categories")
        let q = PlayNativePayload.decode(#"{"ref":"a","sponsorBlock":{"categories":["sponsor",3]}}"#)
        check(q?.sponsorBlock == Config(enabled: true, categories: ["sponsor"]), "enabled defaults to true, a non-string category is dropped")
        check(PlayNativePayload.decode(#"{"ref":"a"}"#)?.sponsorBlock == nil, "an absent sponsorBlock reads as nil")
        for odd in [#""sponsorBlock":"x""#, #""sponsorBlock":{"enabled":"no","categories":"sponsor"}"#] {
            check(PlayNativePayload.decode(#"{"ref":"a","# + odd + "}")?.ref == "a", "a malformed sponsorBlock (\(odd)) still decodes the payload")
        }

        // The request: only for a video with the feature on and a category enabled.
        let on = Config(enabled: true, categories: ["sponsor", "selfpromo"])
        let url = SponsorBlock.segmentsURL(videoId: "v1", config: on)
        let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        check(items.first { $0.name == "videoID" }?.value == "v1", "the request names the video")
        check(items.first { $0.name == "categories" }?.value == #"["sponsor","selfpromo"]"#, "the request sends the categories as a JSON array")
        check(SponsorBlock.segmentsURL(videoId: "v1", config: Config(enabled: false, categories: ["sponsor"])) == nil, "disabled fetches nothing")
        check(SponsorBlock.segmentsURL(videoId: "v1", config: Config(enabled: true, categories: [])) == nil, "no category fetches nothing")
        check(SponsorBlock.segmentsURL(videoId: nil, config: on) == nil, "no videoId fetches nothing")
        check(SponsorBlock.segmentsURL(videoId: "v1", config: nil) == nil, "no sponsorBlock fetches nothing")

        // The response: enabled categories only; malformed entries dropped.
        let body = Data(#"""
        [{"segment":[10,40],"category":"sponsor"},{"segment":[50,60],"category":"intro"},
         {"segment":[70,65],"category":"sponsor"},{"segment":[80],"category":"sponsor"},
         {"segment":[90.5,100.25],"category":"selfpromo"}]
        """#.utf8)
        let segs = SponsorBlock.segments(from: body, categories: ["sponsor", "selfpromo"])
        check(segs == [SponsorSegment(category: "sponsor", start: 10, end: 40),
                       SponsorSegment(category: "selfpromo", start: 90.5, end: 100.25)],
              "a disabled category (intro) and malformed segments are dropped")
        check(SponsorBlock.segments(from: body, categories: ["intro"]).map(\.category) == ["intro"], "an enabled category is kept")
        check(SponsorBlock.segments(from: Data("{}".utf8), categories: ["sponsor"]).isEmpty, "a non-array body is no segments")

        // The skip: the boundary, once per entry, a seek back in.
        var s = SponsorSkipState(ref: "r", segments: [SponsorSegment(category: "sponsor", start: 10, end: 40)])
        check(s.tick(position: 9.99) == nil, "just before the start nothing happens")
        check(s.tick(position: 10) == .init(seek: 40, toast: "Sponsor skipped (30s)"), "at the start it seeks to the end and toasts")
        check(s.tick(position: 10.1) == nil, "a tick before the seek lands does not seek or toast again")
        check(s.tick(position: 40) == nil, "the end itself is outside the segment")
        check(s.tick(position: 40.5) == nil && s.lastNotified == 0, "just past the end keeps the toast latch")
        check(s.tick(position: 20) == .init(seek: 40, toast: nil), "a seek straight back in skips again without a second toast")
        _ = s.tick(position: 40)
        _ = s.tick(position: 45)
        check(s.lastNotified == nil, "more than 1 s past the end forgets the latch")
        check(s.tick(position: 39.9) == .init(seek: 40, toast: "Sponsor skipped (30s)"), "a later seek back in skips and toasts again")
        var edge = SponsorSkipState(ref: "r", segments: [SponsorSegment(category: "sponsor", start: 10, end: 40)])
        check(edge.tick(position: 40) == nil, "landing exactly on the end is outside the segment")
        var none = SponsorSkipState(ref: "r")
        check(none.tick(position: 20) == nil, "no segments never skips")

        check(SponsorBlock.label("music_offtopic") == "Non-music" && SponsorBlock.label("custom") == "Custom"
              && SponsorBlock.label("") == "Segment", "the toast labels match Android")

        print("PASS: SponsorBlock settings decode (enabled default, lenient), the request only when enabled with categories, "
              + "enabled-category filter and malformed segments, the [start, end) boundary, one seek per landing, "
              + "one toast per entry with the 1 s latch, seek-back re-skip (#645)")
    }
}

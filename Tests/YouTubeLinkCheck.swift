import Foundation

/// #695 Share to Dobby: every YouTube link form the share sheet hands over gives its 11-character
/// id, everything else gives nil, and the app URL round-trips only a valid id. Ids are made up.
@main
enum YouTubeLinkCheck {
    static var failures = 0

    static func expect(_ got: String?, _ want: String?, _ what: String) {
        if got != want {
            failures += 1
            FileHandle.standardError.write("FAIL: \(what): got \(got ?? "nil"), want \(want ?? "nil") (#695)\n".data(using: .utf8)!)
        }
    }

    static func main() {
        let id = "dQw4w9WgXc_"
        let accepted: [String] = [
            "https://youtu.be/\(id)",
            "https://youtu.be/\(id)?is=AbCdEf123",
            "https://youtu.be/\(id)?si=xyz&t=42",
            "http://youtu.be/\(id)",
            "youtu.be/\(id)",
            "https://www.youtube.com/watch?v=\(id)",
            "https://youtube.com/watch?v=\(id)&t=1m2s",
            "https://www.youtube.com/watch?feature=share&v=\(id)&si=abc",
            "youtube.com/watch?v=\(id)",
            "HTTPS://WWW.YOUTUBE.COM/watch?v=\(id)",
            "https://m.youtube.com/watch?v=\(id)",
            "https://music.youtube.com/watch?v=\(id)&list=RDAMVM",
            "https://www.youtube.com/shorts/\(id)",
            "https://youtube.com/shorts/\(id)?si=abc",
            "https://m.youtube.com/shorts/\(id)",
            "https://www.youtube.com/live/\(id)?si=abc",
            "https://www.youtube.com/embed/\(id)?start=10",
            "https://youtu.be/\(id)/",
        ]
        for link in accepted {
            expect(YouTubeLink.videoId(link: link), id, "link \(link)")
            expect(YouTubeLink.videoId(in: link), id, "text of only \(link)")
        }
        // The link inside a sentence, with punctuation around it.
        expect(YouTubeLink.videoId(in: "watch this https://youtu.be/\(id)?is=x it's great"), id, "sentence")
        expect(YouTubeLink.videoId(in: "Look (youtube.com/shorts/\(id)), wow."), id, "parenthesised")
        expect(YouTubeLink.videoId(in: "first\nhttps://m.youtube.com/watch?v=\(id).\n"), id, "multi-line with a full stop")
        expect(YouTubeLink.videoId(in: "https://example.com/x then https://youtu.be/\(id)"), id, "first YouTube link wins over others")
        // Ids at the edges of the character set.
        expect(YouTubeLink.videoId(link: "https://youtu.be/-_0aZ9-_0aZ"), "-_0aZ9-_0aZ", "dash and underscore id")

        let rejected: [String] = [
            "", " ", "hello", id,
            "https://example.com/watch?v=\(id)",
            "https://youtube.com.evil.com/watch?v=\(id)",
            "https://evil.com/youtube.com/watch?v=\(id)",
            "https://evilyoutube.com/watch?v=\(id)",
            "https://youtu.be.evil.com/\(id)",
            "https://youtube.com@evil.com/watch?v=\(id)",
            "https://user@youtube.com/watch?v=\(id)",
            "ftp://youtu.be/\(id)",
            "javascript://youtu.be/\(id)",
            "https://youtu.be/dQw4w9WgXc",       // 10
            "https://youtu.be/dQw4w9WgXcQQ",     // 12
            "https://youtu.be/dQw4w9WgX'c",
            "https://youtu.be/dQw4w9WgX%22",
            "https://youtu.be/dQw4w9WgX.c",
            "https://youtu.be/dQw4w9Wg\u{0430}c",  // Cyrillic a
            "https://www.youtube.com/watch?v=dQw4w9WgXc",
            "https://www.youtube.com/watch?v=dQw4w9WgXcQQ",
            "https://www.youtube.com/watch?v=\(id)%27",
            "https://www.youtube.com/watch?v=",
            "https://www.youtube.com/watch",
            "https://www.youtube.com/",
            "https://youtu.be/",
            "https://youtu.be/\(id)/extra",
            "https://www.youtube.com/channel/\(id)",
            "https://www.youtube.com/shorts/dQw4w9WgXcQQ",
            "https://www.youtube.com/live/",
            "https://music.youtube.com/shorts/\(id)",
            "https://www.youtube.com/watch/\(id)",
        ]
        for link in rejected {
            expect(YouTubeLink.videoId(link: link), nil, "reject link \(link)")
            expect(YouTubeLink.videoId(in: link), nil, "reject text \(link)")
        }
        expect(YouTubeLink.videoId(in: "no links here, just youtube.com and youtu.be"), nil, "bare hosts")

        // The app URL: built only for a valid id, and the app takes back only that exact shape.
        let play = YouTubeLink.playURL(videoId: id)
        expect(play?.absoluteString, "dobby://play-youtube?v=\(id)", "play URL")
        expect(play.flatMap(YouTubeLink.videoId(playURL:)), id, "play URL round trip")
        expect(YouTubeLink.playURL(videoId: "dQw4w9WgXc")?.absoluteString, nil, "no play URL for a 10-char id")
        expect(YouTubeLink.playURL(videoId: "dQw4w9WgX\"c")?.absoluteString, nil, "no play URL for a quote")
        let badOpens = [
            "dobby://play-youtube?v=dQw4w9WgXc",
            "dobby://play-youtube?v=dQw4w9WgXcQQ",
            "dobby://play-youtube?v=dQw4w9WgX%27",
            "dobby://play-youtube?v=dQw4w9WgX%22);alert(1)//",
            "dobby://play-youtube",
            "dobby://play-youtube?v=",
            "dobby://play-youtube?v=\(id)&v=AAAAAAAAAAA",
            "dobby://play-youtube?x=\(id)",
            "dobby://other?v=\(id)",
            "dobby://play-youtube/path?v=\(id)",
            "other://play-youtube?v=\(id)",
            "https://play-youtube?v=\(id)",
            "https://youtu.be/\(id)",
        ]
        for s in badOpens {
            expect(URL(string: s).flatMap(YouTubeLink.videoId(playURL:)), nil, "reject app URL \(s)")
        }

        if failures > 0 { exit(1) }
        print("PASS: YouTubeLink takes the id from youtu.be, youtube.com/watch, m., music., shorts, live and embed links "
              + "(any extra query, http/https/no scheme, inside a sentence), refuses other hosts and malformed ids, and the "
              + "app takes back only dobby://play-youtube?v=<11-char id> (#695)")
    }
}

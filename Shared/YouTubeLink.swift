import Foundation

/// #695: Share to Dobby. The YouTube video id in a shared link or text, and the app URL that
/// carries it from the share extension to the app. Used on both sides: the extension parses
/// what was shared, and the app parses the URL again because any app can open the scheme.
/// Nothing that is not an 11-character id from a YouTube host ever gets out of here.
enum YouTubeLink {
    /// The app's URL scheme (Dobby/Info.plist CFBundleURLSchemes, iOS only).
    static let scheme = "dobby"
    static let playHost = "play-youtube"

    /// The first YouTube video link in `text` (a bare URL or a sentence with one in it).
    static func videoId(in text: String) -> String? {
        let edge = CharacterSet(charactersIn: ".,;:!?()[]{}<>\"'«»“”‘’")
        for word in text.components(separatedBy: .whitespacesAndNewlines) {
            let token = word.trimmingCharacters(in: edge)
            if !token.isEmpty, let id = videoId(link: token) { return id }
        }
        return nil
    }

    /// The video id of one link: youtu.be/<id>, (www|m|music.)youtube.com/watch?v=<id>, and
    /// youtube.com/shorts|live|embed/<id>, with or without http(s)://, extra query ignored.
    static func videoId(link: String) -> String? {
        let hasScheme = link.range(of: "://") != nil
        guard let c = URLComponents(string: hasScheme ? link : "https://" + link),
              let scheme = c.scheme?.lowercased(), scheme == "https" || scheme == "http",
              c.user == nil, c.password == nil,
              let host = c.host?.lowercased() else { return nil }
        let parts = c.path.split(separator: "/").map(String.init)
        let candidate: String?
        switch host {
        case "youtu.be":
            candidate = parts.count == 1 ? parts[0] : nil
        case "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com":
            if parts == ["watch"] {
                candidate = c.queryItems?.first(where: { $0.name == "v" })?.value
            } else if parts.count == 2, ["shorts", "live", "embed"].contains(parts[0]), host != "music.youtube.com" {
                candidate = parts[1]
            } else {
                candidate = nil
            }
        default:
            candidate = nil
        }
        return candidate.flatMap { isVideoId($0) ? $0 : nil }
    }

    /// `^[A-Za-z0-9_-]{11}$`, ASCII only.
    static func isVideoId(_ s: String) -> Bool {
        let scalars = s.unicodeScalars
        return scalars.count == 11 && scalars.allSatisfy { u in
            (u >= "A" && u <= "Z") || (u >= "a" && u <= "z") || (u >= "0" && u <= "9") || u == "_" || u == "-"
        }
    }

    /// dobby://play-youtube?v=<id>, the URL the share extension opens.
    static func playURL(videoId: String) -> URL? {
        guard isVideoId(videoId) else { return nil }
        return URL(string: "\(scheme)://\(playHost)?v=\(videoId)")
    }

    /// The id in a URL the app was opened with, or nil for anything else.
    static func videoId(playURL url: URL) -> String? {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme?.lowercased() == scheme, c.host?.lowercased() == playHost,
              c.path.isEmpty || c.path == "/",
              let items = c.queryItems, items.count == 1, items[0].name == "v",
              let id = items[0].value, isVideoId(id) else { return nil }
        return id
    }
}

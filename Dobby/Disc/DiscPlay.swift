import Foundation

// #977: a disc payload (isoUrl: an image; isoFiles: a BDMV folder's map) to the URL KSMEPlayer opens: the plan's
// clips go on the loopback server, and a playlist becomes an ffconcat script in the app's temp folder. The Largest
// pick plays its one clip URL. Any failure is a DiscError: the play then ends with `errorCode`, the code the page
// already handles for a disc it cannot play (js/21 rarUnsupportedEnd, as Android and Linux report it).
enum DiscPlay {
    static let errorCode = "ISO_UNSUPPORTED"

    struct Request {
        let isoUrl: String?
        let isoFiles: [String: FolderDisc.Entry]?
        let isoMode: String?
        let isoPlaylist: Int?

        var isDisc: Bool { webLink(isoUrl) != nil || isoFiles != nil }

        /// The chooser's pick, as on Linux: isoMode "largest", else isoPlaylist (Title N), else the main title.
        var mode: BDMV.Mode {
            if isoMode == "largest" { return .largest }
            if let n = isoPlaylist { return .title(n) }
            return .main
        }
    }

    static func webLink(_ s: String?) -> URL? {
        guard let s, let u = URL(string: s), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https",
              u.host != nil else { return nil }
        return u
    }

    /// The disc of a request; nil when it is not a disc payload.
    static func open(_ r: Request, makeSource: ([URL]) -> DiscByteSource) async throws -> DiscFileSystem? {
        if let u = webLink(r.isoUrl) { return try await UDFImage.open(makeSource([u])) }
        if let files = r.isoFiles {
            guard let d = FolderDisc(files: files, makeSource: makeSource) else { throw DiscError("folder-no-index") }
            return d
        }
        return nil
    }

    /// The URL to play: the concat script's file URL, or the one clip's loopback URL for Largest.
    static func prepare(_ r: Request, server: DiscRangeServer, folder: URL,
                        makeSource: ([URL]) -> DiscByteSource) async throws -> URL {
        guard let disc = try await open(r, makeSource: makeSource) else { throw DiscError("not-a-disc") }
        let plan = try await BDMV.plan(disc, mode: r.mode)
        let urls = try await server.serve(plan.clips, source: disc.source)
        if plan.cuts.isEmpty {
            guard let only = plan.clips.keys.first, plan.clips.count == 1, let u = urls[only] else { throw DiscError("no-clip") }
            return u
        }
        guard let text = DiscConcat.script(plan.cuts, urls: urls) else { throw DiscError("no-clip") }
        let file = folder.appendingPathComponent("dobby-disc-\(UUID().uuidString.lowercased()).ffconcat")
        try Data(text.utf8).write(to: file, options: .atomic)
        return file
    }
}

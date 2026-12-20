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
        guard let text = DiscConcat.script(plan.cuts, urls: urls, streams: plan.streams, chapters: plan.chapters,
                                          durationMs: plan.durationMs) else { throw DiscError("no-clip") }
        let file = folder.appendingPathComponent("dobby-disc-\(UUID().uuidString.lowercased()).ffconcat")
        try Data(text.utf8).write(to: file, options: .atomic)
        return file
    }
}

/// #977 P3: the page's disc chooser asks `window.Dobby.discTitles(isoUrl, callbackName)` or
/// `discFolderTitles(filesJson, callbackName)`; the answer (BDMV.titlesAnswer, the Android bridge's shape) goes to the
/// named callback as a JSON string, as js/20 discTitlesParse reads it. Only a name of the page's own form is ever
/// evaluated (the Linux shell's TITLES_CALLBACK_RE), so a page cannot have the app run arbitrary script.
enum DiscTitlesBridge {
    static func callbackOK(_ name: Any?) -> Bool {
        guard let name = name as? String else { return false }
        return name.range(of: #"^window\._discTitlesCallbacks\.d[0-9]{1,9}$"#, options: .regularExpression) != nil
    }

    /// The request of a discTitles call (its isoUrl as given; a non-web link answers the error form).
    static func imageRequest(_ isoUrl: Any?) -> DiscPlay.Request {
        DiscPlay.Request(isoUrl: isoUrl as? String, isoFiles: nil, isoMode: nil, isoPlaylist: nil)
    }

    /// The request of a discFolderTitles call: the page's file map (path -> { url, size }) as JSON. Unreadable JSON
    /// is an empty map (no index: the error form), as on Linux; an entry of the wrong shape is left out.
    static func folderRequest(_ filesJson: Any?) -> DiscPlay.Request {
        var files: [String: FolderDisc.Entry] = [:]
        if let text = filesJson as? String,
           let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
            for (path, v) in obj {
                guard let e = v as? [String: Any] else { continue }
                files[path] = FolderDisc.Entry(url: e["url"] as? String, size: (e["size"] as? NSNumber)?.int64Value)
            }
        }
        return DiscPlay.Request(isoUrl: nil, isoFiles: files, isoMode: nil, isoPlaylist: nil)
    }

    /// The titles answer of a request: the error form when it is no disc or cannot be read.
    static func answer(_ r: DiscPlay.Request, makeSource: ([URL]) -> DiscByteSource) async -> BDMV.TitlesAnswer {
        do {
            guard let disc = try await DiscPlay.open(r, makeSource: makeSource) else { throw DiscError("not-a-disc") }
            let titles = await BDMV.titles(disc)
            guard titles.error == nil, DiscMenuRule.engine else { return titles }
            // #978: the menu row (js/20 "Disc menu") shows for an HDMV disc where the engine plays it; the same rule
            // libbluray's disc info gives the player, read from the disc's index and movie objects.
            let flags = DiscMenuRule.answerFlags(await menuInfo(disc), engine: DiscMenuRule.engine, bdjHost: DiscMenuRule.bdjHost)
            return BDMV.TitlesAnswer(titles: titles.titles, hdmvMenu: flags.hdmvMenu, bdj: flags.bdj, error: nil)
        } catch {
            return BDMV.TitlesAnswer(titles: [], hdmvMenu: false, bdj: false, error: (error as? DiscError)?.reason ?? "io")
        }
    }

    /// The menu rule over BDMV/index.bdmv and BDMV/MovieObject.bdmv; nil when the index cannot be read.
    static func menuInfo(_ disc: DiscFileSystem) async -> DiscMenuRule.Info? {
        func bytes(_ p: String) async -> Data? {
            guard let f = try? await disc.file(p),
                  let b = try? await disc.read(f, max: BDMV.maxSmallFile) else { return nil }
            return Data(b)
        }
        guard let index = await bytes("BDMV/index.bdmv") else { return nil }
        return DiscMenuRule.info(index: index, movieObjects: await bytes("BDMV/MovieObject.bdmv"))
    }

    /// The script that hands the answer to the callback; nil for a name not of the page's form.
    static func script(callback: Any?, answer: BDMV.TitlesAnswer) -> String? {
        guard callbackOK(callback), let name = callback as? String,
              let json = try? JSONEncoder().encode(answer),
              let quoted = try? JSONSerialization.data(withJSONObject: [String(decoding: json, as: UTF8.self)]) else { return nil }
        // The JSON string as a JS string literal: the one-element array's text without its brackets.
        let literal = String(decoding: quoted, as: UTF8.self).dropFirst().dropLast()
        return "typeof \(name) === 'function' && \(name)(\(literal));"
    }
}

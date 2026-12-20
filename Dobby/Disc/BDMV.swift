import Foundation

// #977: Blu-ray playlists (MPLS), clip info (CLPI) and the main-title rule, ported from the Linux disc.js
// (parseMpls, stnOf, rankTitles, titlesJson, chaptersOf, langsOf) so iPhone and iPad pick the same title,
// chapters and track languages as the Linux shell and the Android wrapper.

enum BDMV {
    /// MPLS and CLPI times are 45 kHz (the clip's own PTS / 2).
    static let ticks = 45_000
    static let maxPlaylists = 2000
    static let maxSmallFile = 4 << 20
    static let poolPercent = 90
    static let maxTitles = 200

    struct PlayItem: Equatable { let clip: String; let stc: Int; let inTime: Int; let outTime: Int }
    struct Mark: Equatable { let item: Int; let time: Int }
    struct Stream: Equatable { let pid: Int; let coding: Int; let lang: String }
    struct Streams: Equatable {
        var video: [Int] = []
        var audio: [Stream] = []
        var subs: [Stream] = []
    }
    struct Playlist: Equatable {
        var number: Int
        let items: [PlayItem]
        let marks: [Mark]
        let ticks: Int
        let streams: Streams
    }

    // MARK: MPLS

    /// An ISO 639-2 code as the STN holds it, or "und".
    static func lang(_ s: String) -> String {
        let l = s.lowercased()
        return l.count == 3 && l.allSatisfy({ ("a"..."z").contains($0) }) ? l : "und"
    }

    /// The STN table of a play item (body: its first byte after the length): the main clip's (stream entry type 1)
    /// primary video, audio and PG/TextST entries. A multi-angle item's angle list sits before it. A short or
    /// malformed table gives what was read before the fault.
    static func stn(_ b: [UInt8], body: Int, end: Int) -> Streams {
        var out = Streams()
        var q = body + 32
        if Bytes.u8(b, body + 10) & 0x10 != 0 {
            if q + 2 > end || Bytes.u8(b, q) < 1 { return out }
            q += 2 + (Bytes.u8(b, q) - 1) * 10
        }
        if q + 16 > end { return out }
        let stnEnd = min(end, q + 2 + Bytes.be16(b, q))
        let nVideo = Bytes.u8(b, q + 4), nAudio = Bytes.u8(b, q + 5)
        let total = nVideo + nAudio + Bytes.u8(b, q + 6)
        var s = q + 16
        for k in 0..<total {
            if s + 2 > stnEnd { break }
            let entryEnd = s + 1 + Bytes.u8(b, s)
            if entryEnd + 2 > stnEnd { break }
            let attrEnd = entryEnd + 1 + Bytes.u8(b, entryEnd)
            if attrEnd > stnEnd { break }
            let pid = Bytes.u8(b, s + 1) == 1 && s + 4 <= entryEnd ? Bytes.be16(b, s + 2) : -1
            let coding = Bytes.u8(b, entryEnd + 1)
            let langAt = coding == 0x90 ? entryEnd + 2 : entryEnd + 3 // PG: right after the coding; audio, TextST: one later
            let l = langAt + 3 <= attrEnd ? lang(Bytes.latin1(b, langAt, langAt + 3)) : "und"
            s = attrEnd
            if pid < 0 { continue }
            if k < nVideo { out.video.append(pid) }
            else if k < nVideo + nAudio { out.audio.append(Stream(pid: pid, coding: coding, lang: l)) }
            else { out.subs.append(Stream(pid: pid, coding: coding, lang: l)) }
        }
        return out
    }

    /// A playlist (number 0; the caller sets it from the file name), or nil when it is not one.
    static func parseMpls(_ b: [UInt8]) -> Playlist? {
        guard b.count >= 20, Bytes.latin1(b, 0, 4) == "MPLS" else { return nil }
        let plAt = Bytes.be32(b, 8), markAt = Bytes.be32(b, 12)
        guard plAt + 10 <= b.count else { return nil }
        var items: [PlayItem] = []
        var streams = Streams()
        var p = plAt + 10
        for i in 0..<Bytes.be16(b, plAt + 6) {
            guard p + 2 <= b.count else { return nil }
            let len = Bytes.be16(b, p)
            let body = p + 2
            guard body + 20 <= b.count else { return nil }
            items.append(PlayItem(clip: Bytes.latin1(b, body, body + 5), stc: Bytes.u8(b, body + 11),
                                  inTime: Bytes.be32(b, body + 12), outTime: Bytes.be32(b, body + 16)))
            if i == 0 { streams = stn(b, body: body, end: min(body + len, b.count)) }
            p = body + len
        }
        var marks: [Mark] = []
        if markAt + 6 <= b.count {
            for i in 0..<Bytes.be16(b, markAt + 4) {
                let m = markAt + 6 + i * 14
                if m + 14 > b.count { break }
                if Bytes.u8(b, m + 1) == 1 { marks.append(Mark(item: Bytes.be16(b, m + 2), time: Bytes.be32(b, m + 4))) }
            }
        }
        let ticks = items.reduce(0) { $0 + max(0, $1.outTime - $1.inTime) }
        return Playlist(number: 0, items: items, marks: marks, ticks: ticks, streams: streams)
    }

    // MARK: CLPI

    /// A clip's STC sequences: presentation start and end (45 kHz) by STC id. A play item's in_time is in its
    /// STC's timeline, so its offset into the clip file is in_time minus that STC's presentation start.
    struct ClipInfo: Equatable {
        struct STC: Equatable { let start: Int; let end: Int }
        let firstStcId: Int
        let stcs: [STC]

        func stc(_ id: Int) -> STC? {
            let k = id - firstStcId
            return stcs.indices.contains(k) ? stcs[k] : nil
        }
    }

    /// The SequenceInfo of a CLPI file (its first ATC sequence; BD clips have one), or nil when it is not one.
    static func parseClpi(_ b: [UInt8]) -> ClipInfo? {
        guard b.count >= 20, Bytes.latin1(b, 0, 4) == "HDMV" else { return nil }
        let seq = Bytes.be32(b, 8)
        guard seq + 12 <= b.count, Bytes.u8(b, seq + 5) >= 1 else { return nil }
        let atc = seq + 6
        let count = Bytes.u8(b, atc + 4)
        var stcs: [ClipInfo.STC] = []
        for k in 0..<count {
            let at = atc + 6 + k * 14
            guard at + 14 <= b.count else { return nil }
            stcs.append(ClipInfo.STC(start: Bytes.be32(b, at + 6), end: Bytes.be32(b, at + 10)))
        }
        return ClipInfo(firstStcId: Bytes.u8(b, atc + 5), stcs: stcs)
    }

    // MARK: The main title

    static func playable(_ pl: Playlist) -> Bool {
        !pl.items.isEmpty && pl.ticks > 0 && pl.items.allSatisfy { $0.outTime > $0.inTime }
    }
    static func repeatsClip(_ pl: Playlist) -> Bool { Set(pl.items.map(\.clip)).count != pl.items.count }
    static func ascending(_ pl: Playlist) -> Bool {
        pl.items.indices.allSatisfy { $0 == 0 || pl.items[$0].clip > pl.items[$0 - 1].clip }
    }
    static func firstAudio(_ pl: Playlist) -> String? { pl.streams.audio.first?.lang }

    /// The Linux rankWith: < 0 when x ranks before y.
    static func rank(_ mainLang: String?) -> (Playlist, Playlist) -> Int {
        { x, y in
            if ascending(x) != ascending(y) { return ascending(x) ? -1 : 1 }
            let xl = mainLang != nil && firstAudio(x) == mainLang
            let yl = mainLang != nil && firstAudio(y) == mainLang
            if xl != yl { return xl ? -1 : 1 }
            let cx = chapters(x).count, cy = chapters(y).count
            if (cx < 2 || cy < 2) && abs(cx - cy) > 5 { return cy - cx }
            if x.ticks != y.ticks { return y.ticks - x.ticks }
            if x.items.count != y.items.count { return x.items.count - y.items.count }
            return x.number - y.number
        }
    }

    /// The pool's most common first audio language (the first met wins a tie), "und" not counted.
    static func mainLanguage(_ pool: [Playlist]) -> String? {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for pl in pool {
            guard let l = firstAudio(pl), l != "und" else { continue }
            if counts[l] == nil { order.append(l) }
            counts[l, default: 0] += 1
        }
        var best: String?
        for l in order where best == nil || counts[l]! > counts[best!]! { best = l }
        return best
    }

    struct Ranked { let main: Playlist?; let titles: [Playlist]; let decoys: Int }

    /// The main-title rule for obfuscated discs (the Linux rankTitles, after libbluray and the Android wrapper):
    /// 1. playable; 2. one playlist per clip set, the best ranked kept; 3. no clip played twice unless every
    /// playlist repeats one; 4. the pool within poolPercent of the longest; 5. rank. Titles: main first, then
    /// the others by duration, one per whole second, at most maxTitles.
    static func rankTitles(_ playlists: [Playlist]) -> Ranked {
        let all = playlists.filter(playable)
        guard !all.isEmpty else { return Ranked(main: nil, titles: [], decoys: 0) }
        let neutral = rank(nil)
        var keys: [String] = []
        var bySet: [String: Playlist] = [:]
        for pl in all {
            let key = Set(pl.items.map(\.clip)).sorted().joined(separator: ",")
            if let had = bySet[key] {
                let better = repeatsClip(had) != repeatsClip(pl) ? repeatsClip(had) : neutral(pl, had) < 0
                if better { bySet[key] = pl }
            } else {
                keys.append(key)
                bySet[key] = pl
            }
        }
        let unique = keys.map { bySet[$0]! }
        let clean = unique.filter { !repeatsClip($0) }
        let base = clean.isEmpty ? unique : clean
        let longest = base.map(\.ticks).max() ?? 0
        let pool = base.filter { $0.ticks * 100 >= longest * poolPercent }
        let ranker = rank(mainLanguage(pool))
        let main = pool.sorted { ranker($0, $1) < 0 }[0]
        var titles = [main]
        let second = { (pl: Playlist) in pl.ticks / ticks }
        var seen: Set<Int> = [second(main)]
        let others = base.filter { $0.number != main.number }.sorted { x, y in
            second(x) != second(y) ? second(x) > second(y) : ranker(x, y) < 0
        }
        for pl in others {
            if titles.count >= maxTitles { break }
            if seen.insert(second(pl)).inserted { titles.append(pl) }
        }
        return Ranked(main: main, titles: titles, decoys: all.count - base.count)
    }

    /// The playlist asked for, else rankTitles' main.
    static func pickMain(_ playlists: [Playlist], wanted: Int?) -> Playlist? {
        if let wanted, let hit = playlists.first(where: { $0.number == wanted }) { return hit }
        return rankTitles(playlists).main
    }

    /// Chapters (ms from the feature's start) of a playlist's entry marks, deduplicated and sorted, 0 first.
    static func chapters(_ pl: Playlist) -> [Int] {
        var before: [Int] = []
        var sum = 0
        for it in pl.items { before.append(sum); sum += max(0, it.outTime - it.inTime) }
        var ms = Set<Int>()
        for m in pl.marks {
            guard pl.items.indices.contains(m.item) else { continue }
            let it = pl.items[m.item]
            guard m.time >= it.inTime, m.time <= it.outTime else { continue }
            ms.insert(Int((Double(before[m.item] + m.time - it.inTime) * 1000 / Double(ticks)).rounded()))
        }
        var out = ms.sorted()
        if out.first.map({ $0 > 0 }) ?? true { out.insert(0, at: 0) }
        let total = Double(sum) * 1000 / Double(ticks)
        return out.enumerated().filter { $0.offset == 0 || Double($0.element) < total }.map(\.element)
    }

    static func durationMs(_ pl: Playlist) -> Int { Int((Double(pl.ticks) * 1000 / Double(ticks)).rounded()) }

    /// The STN languages in per-type PID order (the order FFmpeg lists a TS's tracks): an m2ts carries none.
    static func langs(_ s: Streams) -> (audio: [String], sub: [String]) {
        let byPid = { (list: [Stream]) in list.enumerated().sorted { ($0.element.pid, $0.offset) < ($1.element.pid, $1.offset) }.map(\.element.lang) }
        return (byPid(s.audio), byPid(s.subs))
    }

    // MARK: The titles answer

    /// The discTitles bridge answer, the Android wrapper's shape (BdmvTitles.titlesJson). Built here with
    /// both menu flags false; DiscTitlesBridge.answer sets hdmvMenu where the menu engine is linked (#978), and bdj
    /// stays false on iOS, so the chooser offers Disc menu (HDMV only), Main film, Title N and Largest.
    struct TitlesAnswer: Codable, Equatable {
        struct Title: Codable, Equatable { let playlist: Int; let durationMs: Int; let chapters: Int; let clips: Int; let main: Bool }
        let titles: [Title]
        let hdmvMenu: Bool
        let bdj: Bool
        let error: String?
    }

    static func titlesAnswer(_ playlists: [Playlist]) -> TitlesAnswer {
        let r = rankTitles(playlists)
        return TitlesAnswer(titles: r.titles.map {
            .init(playlist: $0.number, durationMs: durationMs($0), chapters: chapters($0).count, clips: $0.items.count, main: $0.number == r.main?.number)
        }, hdmvMenu: false, bdj: false, error: nil)
    }

    // MARK: Reading a disc

    /// Every BDMV/PLAYLIST/NNNNN.MPLS that parses, with its number, by number. Eight reads in flight.
    static func playlists(_ disc: DiscFileSystem) async throws -> [Playlist] {
        let names = try await disc.list("BDMV/PLAYLIST").filter { n in
            let u = n.uppercased()
            return u.count == 10 && u.hasSuffix(".MPLS") && u.prefix(5).allSatisfy(\.isASCII) && u.prefix(5).allSatisfy(\.isNumber)
        }.sorted().prefix(maxPlaylists)
        var out: [Playlist] = []
        var queue = Array(names)
        while !queue.isEmpty {
            let batch = queue.prefix(8)
            queue.removeFirst(batch.count)
            try await withThrowingTaskGroup(of: Playlist?.self) { group in
                for n in batch {
                    group.addTask {
                        guard let f = try await disc.file("BDMV/PLAYLIST/\(n)"),
                              let bytes = try? await disc.read(f, max: maxSmallFile),
                              var pl = parseMpls(bytes) else { return nil }
                        pl.number = Int(n.prefix(5)) ?? 0
                        return pl
                    }
                }
                for try await pl in group { if let pl { out.append(pl) } }
            }
        }
        return out.sorted { $0.number < $1.number }
    }

    /// The titles answer of a disc, or the error form the Android wrapper answers.
    static func titles(_ disc: DiscFileSystem) async -> TitlesAnswer {
        do {
            let answer = titlesAnswer(try await playlists(disc))
            if answer.titles.isEmpty { throw DiscError("no-playlist") }
            return answer
        } catch {
            return TitlesAnswer(titles: [], hdmvMenu: false, bdj: false, error: (error as? DiscError)?.reason ?? "io")
        }
    }

    // MARK: The play plan

    /// What the player needs for a disc payload: the clip files (where their bytes are), one cut per play item
    /// (seconds into its clip file, the ffconcat inpoint/outpoint), chapters, duration and STN languages.
    struct Plan {
        struct Cut: Equatable { let clip: String; let inSeconds: Double; let outSeconds: Double }
        let playlist: Int?
        let clips: [String: DiscFile]
        let cuts: [Cut]
        let chapters: [Int]
        let durationMs: Int
        let audioLangs: [String]
        let subLangs: [String]
        /// The playlist's STN streams (PIDs and languages), for the concat script's stream declarations.
        var streams = Streams()
    }

    enum Mode: Equatable { case main, title(Int), largest }

    /// The plan of a disc. Throws a DiscError when it cannot be read.
    static func plan(_ disc: DiscFileSystem, mode: Mode) async throws -> Plan {
        if mode == .largest {
            var best: (String, DiscFile)?
            for n in try await disc.list("BDMV/STREAM") where n.uppercased().hasSuffix(".M2TS") && n.count == 10 {
                if let f = try await disc.file("BDMV/STREAM/\(n)"), best == nil || f.size > best!.1.size { best = (String(n.prefix(5)), f) }
            }
            guard let best, best.1.size > 0 else { throw DiscError("no-clip") }
            return Plan(playlist: nil, clips: [best.0: best.1], cuts: [], chapters: [], durationMs: 0, audioLangs: [], subLangs: [])
        }
        let all = try await playlists(disc)
        var wanted: Int?
        if case .title(let n) = mode { wanted = n }
        guard let main = pickMain(all, wanted: wanted) else { throw DiscError("no-playlist") }
        var clips: [String: DiscFile] = [:]
        var infos: [String: ClipInfo] = [:]
        for clip in main.items.map(\.clip) where clips[clip] == nil {
            guard let f = try await disc.file("BDMV/STREAM/\(clip).M2TS"), f.size > 0 else { throw DiscError("no-clip") }
            clips[clip] = f
            if let ci = try await disc.file("BDMV/CLIPINF/\(clip).CLPI"), let info = parseClpi(try await disc.read(ci, max: maxSmallFile)) {
                infos[clip] = info
            }
        }
        let cuts = main.items.map { it -> Plan.Cut in
            // Without clip info the clip is taken to start at its first item's in_time (FFmpeg's start_time).
            let start = infos[it.clip]?.stc(it.stc)?.start ?? main.items.first(where: { $0.clip == it.clip })!.inTime
            return Plan.Cut(clip: it.clip, inSeconds: Double(max(0, it.inTime - start)) / Double(ticks),
                            outSeconds: Double(max(0, it.outTime - start)) / Double(ticks))
        }
        let l = langs(main.streams)
        return Plan(playlist: main.number, clips: clips, cuts: cuts, chapters: chapters(main), durationMs: durationMs(main),
                    audioLangs: l.audio, subLangs: l.sub, streams: main.streams)
    }
}

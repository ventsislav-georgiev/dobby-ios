import Foundation

// #977: the Blu-ray disc reader (Dobby/Disc) as a standalone binary, the same pattern as ScrubStateCheck.
// Tests/Fixtures/bd-fixture.json holds two UDF images (FE with short ADs; EFE with small files embedded),
// their files, and what the Linux shell's disc.js answers for them; built by the Linux fixture builder, so
// both readers are held to the same bytes and the same titles, chapters and languages.
//
//   ./Tests/run-checks.sh

@main
enum DiscReaderCheck {
    static var failures = 0

    static func check(_ condition: Bool, _ what: String) {
        if !condition {
            FileHandle.standardError.write(Data("FAIL: \(what)\n".utf8))
            failures += 1
        }
    }

    struct Fixture: Decodable {
        struct Image: Decodable { let size: Int; let sectors: [String: String] }
        struct Expected: Decodable {
            struct Langs: Decodable { let audio: [String]; let sub: [String] }
            struct Stream: Decodable { let pid: Int; let coding: Int?; let lang: String? }
            struct Streams: Decodable { let video: [Stream]; let audio: [Stream]; let subs: [Stream] }
            struct Item: Decodable { let clip: String; let stc: Int; let inTime: Int; let outTime: Int }
            struct Mark: Decodable { let item: Int; let time: Int }
            let titles: BDMV.TitlesAnswer
            let main: Int
            let decoys: Int
            let chapters: [Int]
            let langs: Langs
            let streams: Streams
            let items: [Item]
            let marks: [Mark]
            let ticks: Int
        }
        let files: [String: String]
        let images: [String: Image]
        let expected: Expected
    }

    static func image(_ i: Fixture.Image) -> Data {
        var d = Data(count: i.size)
        for (n, b64) in i.sectors {
            let bytes = Data(base64Encoded: b64)!
            let at = Int(n)! * 2048
            d.replaceSubrange(at..<at + bytes.count, with: bytes)
        }
        return d
    }

    static func main() async {
        let fx = try! JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: "Tests/Fixtures/bd-fixture.json")))
        let files = fx.files.mapValues { [UInt8](Data(base64Encoded: $0)!) }
        await mplsMatchesLinux(fx, files)
        for (name, img) in fx.images.sorted(by: { $0.key < $1.key }) { await udfImage(name, image(img), fx, files) }
        await folderMap(fx, files)
        await planCuts(fx)
        await hostileBytes(files)
        await httpRanges()
        guard failures == 0 else { FileHandle.standardError.write(Data("DiscReaderCheck: \(failures) failed\n".utf8)); exit(1) }
        print("DiscReaderCheck: all checks passed")
    }

    static func parsed(_ files: [String: [UInt8]]) -> [BDMV.Playlist] {
        files.keys.filter { $0.hasPrefix("BDMV/PLAYLIST/") }.sorted().compactMap { k in
            guard var pl = BDMV.parseMpls(files[k]!) else { return nil }
            pl.number = Int(k.dropFirst("BDMV/PLAYLIST/".count).prefix(5))!
            return pl
        }
    }

    /// The parse, the main-title rule, chapters and STN languages give what the Linux disc.js gives.
    static func mplsMatchesLinux(_ fx: Fixture, _ files: [String: [UInt8]]) async {
        let e = fx.expected
        let pls = parsed(files)
        check(pls.count == 6, "every fixture playlist parses (\(pls.count))")
        let main = pls.first { $0.number == e.main }!
        check(main.items.map { [$0.clip, "\($0.stc)", "\($0.inTime)", "\($0.outTime)"] } == e.items.map { [$0.clip, "\($0.stc)", "\($0.inTime)", "\($0.outTime)"] }, "play items")
        check(main.marks.map { [$0.item, $0.time] } == e.marks.map { [$0.item, $0.time] }, "entry marks only, in order")
        check(main.ticks == e.ticks, "ticks")
        check(main.streams.video == e.streams.video.map(\.pid), "STN video pids")
        check(main.streams.audio.map { "\($0.pid) \($0.coding) \($0.lang)" } == e.streams.audio.map { "\($0.pid) \($0.coding!) \($0.lang!)" }, "STN audio (a sub-path entry skipped)")
        check(main.streams.subs.map { "\($0.pid) \($0.coding) \($0.lang)" } == e.streams.subs.map { "\($0.pid) \($0.coding!) \($0.lang!)" }, "STN PG and TextST languages")
        let ranked = BDMV.rankTitles(pls)
        check(ranked.main?.number == e.main, "main title \(String(describing: ranked.main?.number)) == \(e.main)")
        check(ranked.decoys == e.decoys, "decoys \(ranked.decoys) == \(e.decoys)")
        check(BDMV.titlesAnswer(pls) == e.titles, "titles answer == Linux titlesJson: \(BDMV.titlesAnswer(pls))")
        check(BDMV.chapters(main) == e.chapters, "chapters \(BDMV.chapters(main))")
        let l = BDMV.langs(main.streams)
        check(l.audio == e.langs.audio && l.sub == e.langs.sub, "languages in PID order \(l)")
        let multi = pls.first { $0.number == 4 }!
        check(multi.streams.audio.map(\.lang) == ["fra"], "a multi-angle item's STN is read past its angle list")
        check(BDMV.pickMain(pls, wanted: 4)?.number == 4, "Title N picks its playlist")
        check(BDMV.pickMain(pls, wanted: 77)?.number == e.main, "an unknown title falls back to the main")
        // The language rule: of two equal-length playlists, the one whose first audio is the pool's language.
        let a = BDMV.Playlist(number: 10, items: [.init(clip: "00010", stc: 0, inTime: 0, outTime: 900)], marks: [], ticks: 900,
                              streams: .init(video: [], audio: [.init(pid: 1, coding: 0x81, lang: "fra")], subs: []))
        let b = BDMV.Playlist(number: 11, items: [.init(clip: "00011", stc: 0, inTime: 0, outTime: 900)], marks: [], ticks: 900,
                              streams: .init(video: [], audio: [.init(pid: 1, coding: 0x81, lang: "eng")], subs: []))
        let c = BDMV.Playlist(number: 12, items: [.init(clip: "00012", stc: 0, inTime: 0, outTime: 880)], marks: [], ticks: 880,
                              streams: .init(video: [], audio: [.init(pid: 1, coding: 0x81, lang: "eng")], subs: []))
        check(BDMV.rankTitles([a, b, c]).main?.number == 11, "the pool's most common first audio ranks first")
        check(BDMV.rankTitles([a, b, c]).titles.map(\.number) == [11], "one title per whole second")
        // The pool: a far shorter playlist in the pool's language does not beat the longest.
        let d = BDMV.Playlist(number: 13, items: [.init(clip: "00013", stc: 0, inTime: 0, outTime: 500)], marks: [], ticks: 500,
                              streams: .init(video: [], audio: [.init(pid: 1, coding: 0x81, lang: "eng")], subs: []))
        let d2 = BDMV.Playlist(number: 15, items: [.init(clip: "00015", stc: 0, inTime: 0, outTime: 500)], marks: [], ticks: 500,
                               streams: .init(video: [], audio: [.init(pid: 1, coding: 0x81, lang: "eng")], subs: []))
        check(BDMV.rankTitles([a, d, d2]).main?.number == 10, "only playlists within 90% of the longest are in the pool")
        // Clips in authored (ascending) order rank first; then many chapters over few when one side has under 2.
        let desc = BDMV.Playlist(number: 20, items: [.init(clip: "00021", stc: 0, inTime: 0, outTime: 450), .init(clip: "00020", stc: 0, inTime: 0, outTime: 450)],
                                 marks: [], ticks: 900, streams: .init())
        let asc = BDMV.Playlist(number: 21, items: [.init(clip: "00022", stc: 0, inTime: 0, outTime: 450), .init(clip: "00023", stc: 0, inTime: 0, outTime: 450)],
                                marks: [], ticks: 900, streams: .init())
        check(BDMV.rankTitles([desc, asc]).main?.number == 21, "clips in ascending order rank first")
        let bare = BDMV.Playlist(number: 30, items: [.init(clip: "00030", stc: 0, inTime: 0, outTime: 1000)], marks: [], ticks: 1000, streams: .init())
        let marked = BDMV.Playlist(number: 31, items: [.init(clip: "00031", stc: 0, inTime: 0, outTime: 950)],
                                   marks: (0..<8).map { .init(item: 0, time: $0 * 100) }, ticks: 950, streams: .init())
        check(BDMV.rankTitles([bare, marked]).main?.number == 31, "many chapters beat a slightly longer playlist with one")
        // Chapters: a mark outside its item's in/out and a mark at the very end are not chapters.
        let e2 = BDMV.Playlist(number: 14, items: [.init(clip: "00014", stc: 0, inTime: 45000, outTime: 450_000)],
                               marks: [.init(item: 0, time: 90000), .init(item: 0, time: 9000), .init(item: 0, time: 450_000), .init(item: 3, time: 90000)],
                               ticks: 405_000, streams: .init())
        check(BDMV.chapters(e2) == [0, 1000], "chapters skip marks outside the item and at the end (\(BDMV.chapters(e2)))")
        let ci = BDMV.ClipInfo(firstStcId: 1, stcs: [.init(start: 10, end: 20), .init(start: 30, end: 40)])
        check(ci.stc(1)?.start == 10 && ci.stc(2)?.start == 30 && ci.stc(0) == nil, "CLPI STC ids count from the clip's offset id")
    }

    static func udfImage(_ name: String, _ img: Data, _ fx: Fixture, _ files: [String: [UInt8]]) async {
        do {
            let disc = try await UDFImage.open(MemorySource(volumes: [img]))
            let names = try await disc.list("BDMV/PLAYLIST")
            check(names.sorted() == ["00000.MPLS", "00001.MPLS", "00002.MPLS", "00003.MPLS", "00004.MPLS", "00005.MPLS"], "\(name): playlist dir \(names)")
            check(try await disc.list("BDMV/NOPE").isEmpty, "\(name): a missing dir lists empty")
            check(try await disc.file("bdmv/stream/missing.m2ts") == nil, "\(name): a missing file is nil")
            for (path, want) in files {
                guard let f = try await disc.file(path.lowercased()) else { check(false, "\(name): \(path) found"); continue }
                check(f.size == Int64(want.count), "\(name): \(path) size")
                if f.size <= 8192 { check(try await disc.read(f, max: 1 << 20) == want, "\(name): \(path) bytes") }
            }
            let clip = try await disc.file("BDMV/STREAM/00001.M2TS")!
            if name == "fe" {
                check(clip.segments.count == 2 && clip.embedded == nil, "\(name): a clip spanning blocks has two extents")
                var joined = [UInt8]()
                for s in clip.segments { joined += [UInt8](img.subdata(in: Int(s.offset)..<Int(s.offset + s.length))) }
                check(joined == files["BDMV/STREAM/00001.m2ts"]!, "\(name): extents are image byte ranges of the clip")
            } else {
                check(try await disc.file("BDMV/index.bdmv")?.embedded != nil, "\(name): a small file is embedded in its entry")
            }
            do { _ = try await disc.read(clip, max: 100); check(false, "\(name): a read over max is refused") }
            catch { check((error as? DiscError)?.reason == "file-too-big", "\(name): over max is file-too-big") }
            check(await BDMV.titles(disc) == fx.expected.titles, "\(name): titles answer over the image")
        } catch {
            check(false, "\(name): opens and reads (\(error))")
        }
    }

    static func folderMap(_ fx: Fixture, _ files: [String: [UInt8]]) async {
        var map: [String: FolderDisc.Entry] = [:]
        for (p, b) in files { map["Disc 1\\" + p.replacingOccurrences(of: "/", with: "\\")] = .init(url: "https://h.invalid/v/\(p)", size: Int64(b.count)) }
        map["Disc 1/BDMV/STREAM/00009.m2ts"] = .init(url: "ftp://h.invalid/x", size: 10)          // not a web link
        map["Disc 1/BDMV/STREAM/00008.m2ts"] = .init(url: "https://h.invalid/y", size: nil)       // no size
        map["Extras/readme.txt"] = .init(url: "https://h.invalid/z", size: 3)                     // outside the root
        var volumeURLs: [URL] = []
        guard let disc = FolderDisc(files: map, makeSource: { urls in
            volumeURLs = urls
            // Volume k holds the file whose URL is urls[k]: the map's own bytes, by its path.
            return MemorySource(volumes: urls.map { Data(files[String($0.path.dropFirst(3))] ?? []) })
        }) else { return check(false, "folder: a map with BDMV/index.bdmv opens") }
        check(volumeURLs.count == files.count, "folder: only web links with a size under the root are volumes (\(volumeURLs.count))")
        check(disc.paths == disc.paths.sorted() && disc.paths.allSatisfy { $0 == $0.uppercased() && !$0.hasPrefix("DISC") }, "folder: paths from the root, upper-cased, in order")
        check(await BDMV.titles(disc) == fx.expected.titles, "folder: titles answer")
        check(FolderDisc(files: ["BDMV/PLAYLIST/00001.mpls": .init(url: "https://h.invalid/a", size: 1)], makeSource: { MemorySource(volumes: $0.map { _ in Data() }) }) == nil,
              "folder: no index.bdmv is no disc")
        check(FolderDisc(files: ["XBDMV/index.bdmv": .init(url: "https://h.invalid/a", size: 1)], makeSource: { MemorySource(volumes: $0.map { _ in Data() }) }) == nil,
              "folder: XBDMV is not a BDMV folder")
    }

    static func planCuts(_ fx: Fixture) async {
        let disc = try! await UDFImage.open(MemorySource(volumes: [image(fx.images["fe"]!)]))
        do {
            let main = try await BDMV.plan(disc, mode: .main)
            check(main.playlist == fx.expected.main, "plan: the main playlist")
            check(main.cuts == [.init(clip: "00001", inSeconds: 0, outSeconds: 3000), .init(clip: "00002", inSeconds: 0, outSeconds: 2400)],
                  "plan: cuts are seconds into each clip file, from its STC's presentation start (\(main.cuts))")
            check(Set(main.clips.keys) == ["00001", "00002"] && main.chapters == fx.expected.chapters && main.durationMs == 5_400_000, "plan: clips, chapters, duration")
            check(main.audioLangs == fx.expected.langs.audio && main.subLangs == fx.expected.langs.sub, "plan: languages")
            let title = try await BDMV.plan(disc, mode: .title(4))
            check(title.playlist == 4 && title.cuts == [.init(clip: "00003", inSeconds: 0, outSeconds: 1200)], "plan: Title N, a clip without clip info (\(title.cuts))")
            let largest = try await BDMV.plan(disc, mode: .largest)
            check(largest.clips.keys.first == "00003" && largest.clips["00003"]?.size == 7000 && largest.cuts.isEmpty, "plan: Largest is the largest clip file")
        } catch { check(false, "plan: \(error)") }
        let clpi = BDMV.parseClpi([UInt8](Data(base64Encoded: fx.files["BDMV/CLIPINF/00002.clpi"]!)!))
        check(clpi?.stcs.map(\.start) == [45000, 9_000_000] && clpi?.stc(1)?.end == 9_045_000 && clpi?.stc(2) == nil, "CLPI: STC presentation times by id")
    }

    /// Short and hostile input never traps and never parses as a playlist it is not.
    static func hostileBytes(_ files: [String: [UInt8]]) async {
        let mpls = files["BDMV/PLAYLIST/00001.mpls"]!
        for n in 0..<mpls.count { _ = BDMV.parseMpls(Array(mpls.prefix(n))) }
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            var b = mpls
            for _ in 0..<8 { b[Int.random(in: 0..<b.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng) }
            _ = BDMV.parseMpls(b)
            _ = BDMV.parseClpi(b)
        }
        check(BDMV.parseMpls(Array("MPLS0200".utf8) + [UInt8](repeating: 0xff, count: 40)) == nil, "an MPLS pointing past its end is nil")
        check(BDMV.parseClpi(files["BDMV/PLAYLIST/00001.mpls"]!) == nil, "an MPLS is not a CLPI")
        do { _ = try await UDFImage.open(MemorySource(volumes: [Data(count: 600 * 2048)])); check(false, "a blank image opens") }
        catch { check((error as? DiscError)?.reason == "udf-no-avdp", "a blank image is udf-no-avdp (\(error))") }
        do { _ = try await UDFImage.open(MemorySource(volumes: [Data(count: 4096)])); check(false, "a short image opens") }
        catch { check((error as? DiscError)?.reason == "udf-short", "a short image is udf-short (\(error))") }
        check(await BDMV.titles(MemoryFS()).error == "no-playlist", "a disc without playlists answers the error form")
        // FIDs: a named parent entry and a nameless child are not listed; a UTF-16 name is; a directory flag is kept.
        func fid(_ chars: UInt8, _ name: [UInt8], lbn: UInt8) -> [UInt8] {
            var b = [UInt8](repeating: 0, count: (38 + name.count + 3) & ~3)
            b[0] = 1; b[1] = 1 // tag 257
            b[18] = chars; b[19] = UInt8(name.count); b[24] = lbn; b[28] = 1
            b.replaceSubrange(38..<38 + name.count, with: name)
            return b
        }
        let dir = fid(2 | 8, [8] + Array("UP".utf8), lbn: 1) + fid(0, [], lbn: 2) + fid(2, [16, 0, 0x42, 0, 0x44], lbn: 3) + fid(0, [8] + Array("x.m2ts".utf8), lbn: 4)
        check(UDFImage.fids(dir) == [.init(name: "BD", icb: .init(ref: 1, lbn: 3), isDir: true), .init(name: "X.M2TS", icb: .init(ref: 1, lbn: 4), isDir: false)],
              "FIDs: parent and nameless entries skipped, UTF-16 and 8-bit names upper-cased (\(UDFImage.fids(dir)))")
    }

    struct MemoryFS: DiscFileSystem {
        let source: DiscByteSource = MemorySource(volumes: [])
        func list(_ dir: String) async throws -> [String] { [] }
        func file(_ path: String) async throws -> DiscFile? { nil }
    }

    /// HTTP: one Range request per read; 206 is the bytes; 200 only from offset 0; other statuses are errors.
    final class Stub: URLProtocol {
        nonisolated(unsafe) static var status = 206
        nonisolated(unsafe) static var lastRange: String?
        nonisolated(unsafe) static var lastHeader: String?
        override class func canInit(with request: URLRequest) -> Bool { request.url?.scheme == "stub" }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.lastRange = request.value(forHTTPHeaderField: "Range")
            Self.lastHeader = request.value(forHTTPHeaderField: "X-Check")
            let resp = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data([1, 2, 3, 4, 5, 6]))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    static func httpRanges() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        let src = HTTPRangeSource(urls: [URL(string: "stub://volume/0")!, URL(string: "stub://volume/1")!], headers: ["X-Check": "1"], session: URLSession(configuration: config))
        func reason(_ body: () async throws -> Data) async -> String {
            do { _ = try await body(); return "ok" } catch { return (error as? DiscError)?.reason ?? "\(error)" }
        }
        Stub.status = 206
        let got = try? await src.read(volume: 1, offset: 4096, length: 4)
        check(got == Data([1, 2, 3, 4]) && Stub.lastRange == "bytes=4096-4099" && Stub.lastHeader == "1", "206: the range asked, the disc headers sent, the length kept")
        Stub.status = 200
        check(await reason { try await src.read(volume: 0, offset: 0, length: 2) } == "ok", "200 from offset 0 is its prefix")
        check(await reason { try await src.read(volume: 0, offset: 10, length: 2) } == "http-no-range", "200 for a read in the middle is refused")
        Stub.status = 403
        check(await reason { try await src.read(volume: 0, offset: 0, length: 2) } == "http-403", "403 is http-403")
        check(await reason { try await src.read(volume: 2, offset: 0, length: 2) } == "bad-read", "an unknown volume is bad-read")
    }
}

import AppKit
import AVFoundation
import Network
import WebKit

// #1250: the parts that only WebKit and AVPlayer can answer: the rules compile, the page cannot see the script that looks, no sound
// without a press; the player asks for the lists under Dobby's own name, and starts with the best version. Loopback only.
func expect(_ ok: Bool, _ what: String) { if !ok { print("FAIL: \(what) (#1250)"); exit(1) } }

/// A web server of one answer each; what was asked, with its headers.
final class Site: @unchecked Sendable {
    let listener = try! NWListener(using: .tcp, on: .any)
    private let lock = NSLock()
    private var all: [String] = []
    var asked: [String] { lock.withLock { all } }
    func start(_ answer: @escaping (String) -> String) async -> UInt16 {
        listener.newConnectionHandler = { c in
            c.start(queue: .global())
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let head = String(decoding: data ?? Data(), as: UTF8.self)
                self.lock.withLock { self.all.append(head) }
                let body = answer(String(head.split(separator: " ").dropFirst().first ?? ""))
                let type = body.hasPrefix("#EXTM3U") ? "application/vnd.apple.mpegurl" : "text/html"
                c.send(content: Data("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8), completion: .contentProcessed { _ in c.cancel() })
            }
        }
        await withCheckedContinuation { go in
            listener.stateUpdateHandler = { if case .ready = $0 { go.resume() } }
            listener.start(queue: .global())
        }
        return listener.port!.rawValue
    }
}

@MainActor func wait(_ seconds: Double, _ until: () -> Bool) async -> Bool {
    for _ in 0..<Int(seconds * 20) { if until() { return true }; try? await Task.sleep(nanoseconds: 50_000_000) }
    return until()
}

@MainActor func check() async {
    // The rules
    let rules = LivePage.rules(["ads.example.test"])
    let list = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "check.live", encodedContentRuleList: rules)
    expect(list != nil && rules.contains("ads\\\\.example\\\\.test") && rules.contains("third-party"), "the rules must compile, adverts for other sites' pages only")
    expect(LivePage.rules([]).contains("192"), "the home network stays closed")

    // The page's world, and the sound
    let channel = TvLane.Channel(id: "lamp", title: "", page: URL(string: "https://lamp.invalid/")!, printed: false)
    var ended: LiveFailure?
    var page: LivePage?
    let find = LiveFind(channel, get: { _, _ in throw LiveFailure.offline }, open: { f in page = LivePage(channel.page, adverts: [], find: f); return page },
                        done: { if case .failure(let w) = $0 { ended = w } })
    find.start()
    let c = page!.webView.configuration
    expect(c.mediaTypesRequiringUserActionForPlayback == .audio && !c.websiteDataStore.isPersistent && page!.webView.customUserAgent?.isEmpty != false
           && c.applicationNameForUserAgent?.isEmpty != false, "no sound without a press, nothing kept, the browser's own name")
    let view = page!.webView
    let failed = await wait(20) { ended != nil }
    expect(failed && ended == .offline, "a page that does not come is no network: \(ended.map(\.rawValue) ?? "nothing")")
    expect(view.configuration.userContentController.userScripts.isEmpty, "nothing of ours stays in a closed page")

    // What the player's list requests look like, and which version is first
    let site = Site()
    let seg = (0..<20).map { "#EXTINF:6.0,\nseg\($0).ts" }.joined(separator: "\n")
    let port = await site.start { $0.contains("m3u8") ? "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:6\n#EXT-X-MEDIA-SEQUENCE:5\n" + seg : "x" }
    let base = "http://127.0.0.1:\(port)/"
    let s = LiveStream(url: URL(string: "https://cdn.example.test/main.m3u8")!, referrer: "https://lamp.example.test/", versions: [
        .init(info: "#EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1920x1080", url: URL(string: base + "high.m3u8")!, height: 1080, bits: 6_000_000),
        .init(info: "#EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=640x360", url: URL(string: base + "low.m3u8")!, height: 360, bits: 900_000)])
    let source = LiveSource(s.list(top: nil)!)
    let asset = AVURLAsset(url: LiveSource.address, options: ["AVURLAssetHTTPHeaderFieldsKey": ["Referer": s.referrer], AVURLAssetHTTPUserAgentKey: LiveWeb.name])
    asset.resourceLoader.setDelegate(source, queue: source.queue)
    let item = AVPlayerItem(asset: asset)
    item.startsOnFirstEligibleVariant = true
    let player = AVPlayer(playerItem: item)
    player.isMuted = true
    player.play()
    let came = await wait(15) { site.asked.contains { $0.contains("seg") } }
    let first = site.asked.first ?? ""
    expect(came && first.hasPrefix("GET /high.m3u8"), "the best version is asked for first: \(site.asked.map { $0.prefix(20) })")
    for a in site.asked { expect(a.contains("User-Agent: \(LiveWeb.name)\r\n") && a.contains("Referer: https://lamp.example.test/"), "every request says Dobby and the page: \(a)") }
    player.replaceCurrentItem(with: nil)
    print("PASS: the hidden page is closed and silent, the player asks as Dobby and for the best first (#1250)")
    exit(0)
}

@main struct Main { @MainActor static func main() { NSApplication.shared.setActivationPolicy(.prohibited); Task { @MainActor in await check() }; NSApplication.shared.run() } }

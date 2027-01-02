#if DEBUG
import AVFoundation
import WebKit

/// #1250: a look at live channels without a hand on the machine: DOBBY_TV_SELFTEST=id,id plays each through the page's own call,
/// muted, and writes sizes and seconds to DOBBY_SELFTEST_LOG, never an address. DOBBY_TV_SECONDS: how long each (30).
@MainActor
enum LiveSelfTest {
    private static var ran = false

    static func run(_ playback: PlaybackCoordinator, web: WKWebView?) {
        let env = ProcessInfo.processInfo.environment
        guard !ran, let ids = env["DOBBY_TV_SELFTEST"]?.split(separator: ",").map(String.init), !ids.isEmpty else { return }
        ran = true
        let seconds = env["DOBBY_TV_SECONDS"].flatMap(Int.init) ?? 30
        let tv = playback.liveTv, mark = playback.markSelftest
        tv.player.isMuted = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            #if os(macOS)
            mark("livetest window \(web?.window?.windowNumber ?? 0)")
            #endif
            let list = try? await web?.evaluateJavaScript("window.Dobby.tvChannels() + ' shown ' + (typeof tvList === 'function' ? tvList().length : -1)")
            mark("livetest offered \(list.map { "\($0)" } ?? "nil")")
            for id in ids {
                mark("livetest open \(id)")
                let from = Date()
                _ = try? await web?.evaluateJavaScript("window.Dobby.tvPlay('\(id)'); 1")
                var stood = 0, seen = false
                for s in 1...seconds {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if tv.channel == nil { mark("livetest \(id) closed after \(s) s"); break }
                    if tv.loaded, !seen { seen = true; mark(String(format: "livetest \(id) picture within %.1f s", Date().timeIntervalSince(from))) }
                    if tv.waiting { stood += 1 }
                    if s % 10 == 0 || s == seconds { mark("livetest \(id) at \(s) s: " + state(tv) + " waited=\(stood) late=\(Int(Date().timeIntervalSince(tv.screenDate)))") }
                    if s == seconds - 15, let low = tv.heights.last, tv.heights.count > 1 { mark("livetest \(id) pick \(low) by keys"); await keys(web, [12]); try? await Task.sleep(nanoseconds: 2_500_000_000); await keys(web, Array(repeating: 125, count: tv.heights.count - 1) + [36]) }
                    if s == seconds - 5, tv.heights.count > 1 { mark("livetest \(id) with \(low(tv)): " + state(tv)); tv.pick(nil) }
                }
                await keys(web, [53])
                if tv.channel != nil { mark("livetest Esc did not close it"); tv.close() }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            let now = try? await web?.evaluateJavaScript("window.Dobby.tvNow(); 1")
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            let on = try? await web?.evaluateJavaScript("typeof tvState === 'undefined' ? '' : Array.from(tvState.on.keys()).join(',')")
            mark("livetest now asked=\(now != nil) known=\(on.map { "\($0)" } ?? "nil")")
            mark("livetest done")
        }
    }

    /// Into this app's own window and nowhere else.
    private static func keys(_ web: WKWebView?, _ codes: [UInt16]) async {
        #if os(macOS)
        for code in codes {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: web?.window?.windowNumber ?? 0,
                                            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        #endif
    }

    private static func low(_ tv: LivePlayer) -> String { tv.height.map { "\($0)p" } ?? "best" }

    private static func state(_ tv: LivePlayer) -> String {
        guard let item = tv.player.currentItem else { return "no item" }
        let t = tv.player.currentTime().seconds
        let ahead = item.loadedTimeRanges.map(\.timeRangeValue).filter { $0.start.seconds <= t + 0.5 }.map { $0.end.seconds - t }.max() ?? 0
        let end = item.seekableTimeRanges.last?.timeRangeValue.end.seconds ?? .nan
        return String(format: "size=%.0fx%.0f ahead=%.0f behind=%.0f stalls=%d mbit=%.1f shows=%d", item.presentationSize.width, item.presentationSize.height,
                      ahead, end - t, item.accessLog()?.events.map(\.numberOfStalls).reduce(0, +) ?? 0, (item.accessLog()?.events.last?.indicatedBitrate ?? 0) / 1e6, tv.shows.count)
    }
}
#endif

import Foundation
import JavaScriptCore

/// #243 D4: the offline index reaches the page only through the wrapper's _setOffline push after
/// ready, so a tab or Offline Books pass that ran before it kept the empty answer. The injected
/// literal is run in JavaScriptCore with a stub page: the push must call the PWA's
/// refreshOfflineBooksSection when the finished set changes, and a page without one (an older
/// PWA) must not throw.
@main
enum BridgeInjectionCheck {
    static func main() {
        let checks: [(String, () -> Void)] = [
            ("setOfflineRefreshesTheOfflineBooksSection", setOfflineRefreshesTheOfflineBooksSection),
            ("setOfflineSkipsAPageWithoutTheRefresh", setOfflineSkipsAPageWithoutTheRefresh),
            ("setOfflineRefreshesOnlyWhenTheDoneSetChanges", setOfflineRefreshesOnlyWhenTheDoneSetChanges),
            ("externalURLOpensOnlyHttpsFromTheMainFrame", externalURLOpensOnlyHttpsFromTheMainFrame),
            ("youTubeFetchesGoToTheCoreOnlyPiLess", youTubeFetchesGoToTheCoreOnlyPiLess),
            ("dubFlagFollowsTheLane", dubFlagFollowsTheLane),
            ("liveChannelsAnswerAtOnceOrAreAbsent", liveChannelsAnswerAtOnceOrAreAbsent),
        ]
        let only = Set(CommandLine.arguments.dropFirst())
        for (name, run) in checks where only.isEmpty || only.contains(name) { run() }
        print("BridgeInjectionCheck: all checks passed")
    }

    static func check(_ condition: Bool, _ what: String) {
        guard condition else {
            FileHandle.standardError.write(Data("FAIL: \(what) (#243)\n".utf8))
            exit(1)
        }
    }

    /// #486: the openExternal gate, the one decision between a page message and the system browser.
    static func externalURLOpensOnlyHttpsFromTheMainFrame() {
        let ok = "https://sign-in.example.test/login?p=fake-pickup"
        check(BridgeInjection.externalURL(ok, mainFrame: true)?.absoluteString == ok, "#486: an https link from the main frame opens")
        check(BridgeInjection.externalURL("HTTPS://sign-in.example.test/x", mainFrame: true) != nil, "#486: the scheme is case-insensitive")
        check(BridgeInjection.externalURL(ok, mainFrame: false) == nil, "#486: a sub-frame's link is refused")
        for bad: Any? in ["http://sign-in.example.test/login", "javascript:alert(1)", "file:///etc/hosts", "data:text/html,x",
                          "dobby-api://streaming/x", "https:///no-host", "https:no-host", "sign-in.example.test/login", "", nil, 42,
                          ["url": ok]] {
            check(BridgeInjection.externalURL(bad, mainFrame: true) == nil, "#486: refused: \(String(describing: bad))")
        }
    }

    /// #639, the router: Pi-less, the page's /api/smarttube/* fetches (relative, or absolute on the page origin)
    /// go to dobby-api://smarttube/* and the flag says so; with a Pi the shim is empty and they stay on the Pi.
    static func youTubeFetchesGoToTheCoreOnlyPiLess() {
        let stub = "var location = { origin: 'https://pi.example.test' }; var sent = [];"
            + "window.fetch = function (u, init) { sent.push(u); return 'ok'; };"
        let (ctx, thrown) = page(stub)
        ctx.evaluateScript("""
            fetch('/api/smarttube/config'); fetch('https://pi.example.test/api/smarttube/channels/UC%2Fx?continuation=a%3D');
            fetch('/api/smarttube/settings', { method: 'PUT' }); fetch('/api/settings'); fetch('https://other.example.test/api/smarttube/x');
            """)
        check(thrown.all.isEmpty, "#639: the shim threw: \(thrown.all)")
        check(ctx.evaluateScript("sent.join(' ')")?.toString()
              == "dobby-api://smarttube/config dobby-api://smarttube/channels/UC%2Fx?continuation=a%3D "
              + "dobby-api://smarttube/settings /api/settings https://other.example.test/api/smarttube/x",
              "#639: Pi-less, /api/smarttube/* must go to dobby-api://smarttube/* and nothing else may: \(ctx.evaluateScript("sent.join(' ')")?.toString() ?? "")")
        // #646: the core is arm64 only; run-checks also runs this check as an x86_64 build, where it must be false.
        #if arch(arm64)
        let ytCore = "true"
        #else
        let ytCore = "false"
        #endif
        check(ctx.evaluateScript("window.Dobby.ytCore === \(ytCore) && window.Dobby.piEnabled() === false")?.toBool() == true,
              "#639, #646: Pi-less, the page must read ytCore \(ytCore) on this arch and piEnabled false")
        let withPi = JSContext()!
        withPi.evaluateScript("var window = this;" + stub + BridgeInjection.coreFetchShim(piEnabled: true) + "fetch('/api/smarttube/config');")
        check(withPi.evaluateScript("sent.join(' ')")?.toString() == "/api/smarttube/config",
              "#639: with a Pi, /api/smarttube/* must stay on the Pi")
    }

    /// #1065: the page asks dobby-api://streaming/dub only with this flag, which is off unless the app has the lane, and
    /// stays when Python would not start.
    static func dubFlagFollowsTheLane() {
        for on in [false, true] {
            BridgeInjection.onDeviceDub = on
            BridgeInjection.dubPages = on
            BridgeInjection.withdrawOnDeviceSearch(from: nil)
            let (ctx, _) = page("")
            check(ctx.evaluateScript("window.Dobby.onDeviceDub === \(on) && window.Dobby.onDeviceSearch === false")?.toBool() == true,
                  "#1065: window.Dobby.onDeviceDub must be \(on)")
            check(ctx.evaluateScript("(typeof window.Dobby.playDubPages === 'function') === \(on)")?.toBool() == true,
                  "#1066: window.Dobby.playDubPages must be there only with web players: \(on)")
        }
        BridgeInjection.onDeviceDub = false
        BridgeInjection.dubPages = false
    }

    /// #1250: the page asks for the list before its first script ends, so the answer is there at once, as JSON text.
    static func liveChannelsAnswerAtOnceOrAreAbsent() {
        check(page("").0.evaluateScript("typeof window.Dobby.tvChannels + typeof window.Dobby.tvPlay")?.toString() == "undefinedundefined",
              "#1250: an app without live channels must not offer them")
        BridgeInjection.liveChannels = ["a1", "b\"2"]
        let (ctx, thrown) = page("")
        check(ctx.evaluateScript("JSON.parse(window.Dobby.tvChannels()).join('|')")?.toString() == "a1|b\"2" && thrown.all.isEmpty,
              "#1250: tvChannels must answer the offered ids at once: \(thrown.all)")
        BridgeInjection.liveChannels = []
    }

    final class Thrown { var all: [String] = [] }

    /// A stub page (window is the global object, as in WebKit) with the injected literal run in it.
    static func page(_ pwa: String) -> (JSContext, Thrown) {
        let ctx = JSContext()!
        let thrown = Thrown()
        ctx.exceptionHandler = { _, e in thrown.all.append(e?.toString() ?? "?") }
        ctx.evaluateScript("var window = this; var navigator = { userAgent: 'check' };"
            + "var document = { addEventListener: function () {} };"
            + "var console = { log: function () {}, warn: function () {} };"
            + "window.webkit = { messageHandlers: { dobby: { postMessage: function () {} } } };" + pwa)
        ctx.evaluateScript(BridgeInjection.script())
        check(thrown.all.isEmpty && ctx.evaluateScript("typeof window.Dobby._setOffline")?.toString() == "function",
              "test setup: the injected literal did not run: \(thrown.all)")
        return (ctx, thrown)
    }

    static func setOfflineRefreshesTheOfflineBooksSection() {
        // The refresh records what the page's listNativeOffline() answers when it runs: it has to
        // be the pushed index, so the cache is assigned before the refresh, not after.
        let (ctx, thrown) = page("var refreshed = 0, seen = null;"
            + "function refreshOfflineBooksSection() { refreshed++; seen = window.Dobby.listNativeOffline(); }")
        ctx.evaluateScript("window.Dobby._setOffline([{ id: 'fake-book-5', videoId: 'fake-book-5', kind: 'book', status: 'complete' }]);")
        let pushed = "[{\"id\":\"fake-book-5\",\"videoId\":\"fake-book-5\",\"kind\":\"book\",\"status\":\"complete\"}]"
        check(thrown.all.isEmpty, "D4: _setOffline threw: \(thrown.all)")
        check(ctx.evaluateScript("refreshed")?.toInt32() == 1,
              "D4: _setOffline must call window.refreshOfflineBooksSection when a finished book arrives")
        check(ctx.evaluateScript("seen")?.toString() == pushed,
              "D4: the refresh must run after the cache holds the pushed index")
        check(ctx.evaluateScript("window.Dobby.listNativeOffline()")?.toString() == pushed,
              "D4: _setOffline must still store the pushed index")
    }

    /// #243 review: every saveIndex pushes (book start, extras, each chapter, video start and
    /// finish), and renderOfflineBooks rebuilds the section with its group closed, so the push
    /// re-renders only when the finished set changes: complete entries by id, cover and meta.
    /// The #210 backfill lands meta, then the cover, on a book that already finished.
    static func setOfflineRefreshesOnlyWhenTheDoneSetChanges() {
        let (ctx, thrown) = page("var refreshed = 0; function refreshOfflineBooksSection() { refreshed++; }")
        let a = "{ id: 'fake-book-7', videoId: 'fake-book-7', kind: 'book', status: 'complete', title: 'Fake Book' }"
        let bPart = "{ id: 'fake-book-8', videoId: 'fake-book-8', kind: 'book', status: 'downloading', chapters: [{ name: '01.mp3', status: 'complete' }, { name: '02.mp3', status: 'downloading' }] }"
        let b = "{ id: 'fake-book-8', videoId: 'fake-book-8', kind: 'book', status: 'complete', chapters: [{ name: '01.mp3', status: 'complete' }, { name: '02.mp3', status: 'complete' }] }"
        let c = "{ id: 'fake-book-9', videoId: 'fake-book-9', kind: 'book', status: 'complete', title: 'Fake Book' }"
        let cMeta = "{ id: 'fake-book-9', videoId: 'fake-book-9', kind: 'book', status: 'complete', title: 'Fake Book', meta: '{}' }"
        let cCover = "{ id: 'fake-book-9', videoId: 'fake-book-9', kind: 'book', status: 'complete', title: 'Fake Book', meta: '{}', cover: 'cover' }"
        let cRenamed = "{ id: 'fake-book-9', videoId: 'fake-book-9', kind: 'book', status: 'complete', title: 'Fake Book 2', meta: '{}', cover: 'cover' }"
        for (push, want, what) in [
            ("[\(a)]", 1, "the first finished book"),
            ("[\(a)]", 1, "the same set again"),
            ("[\(a), \(bPart)]", 1, "a chapter landing on an unfinished book"),
            ("[\(a), \(b)]", 2, "that book finishing"),
            ("[\(b), \(a)]", 2, "the same set reordered"),
            ("[\(b)]", 3, "one book removed"),
            ("[]", 4, "the last one removed"),
            ("[\(c)]", 5, "a new finished book"),
            ("[\(cMeta)]", 6, "the meta backfill on a finished book"),
            ("[\(cCover)]", 7, "the cover backfill on a finished book"),
            ("[\(cRenamed)]", 7, "an unrelated field changing"),
        ] {
            ctx.evaluateScript("window.Dobby._setOffline(\(push));")
            let got = ctx.evaluateScript("refreshed")?.toInt32() ?? -1
            check(thrown.all.isEmpty && got == want,
                  "D4: after \(what) the refresh count must be \(want), got \(got) \(thrown.all)")
        }
    }

    static func setOfflineSkipsAPageWithoutTheRefresh() {
        let (ctx, thrown) = page("")
        // A finished book, so the push reaches the guard.
        ctx.evaluateScript("window.Dobby._setOffline([{ id: 'fake-book-6', videoId: 'fake-book-6', status: 'complete' }]);")
        check(thrown.all.isEmpty, "D4: _setOffline must not throw on a page without refreshOfflineBooksSection: \(thrown.all)")
        check(ctx.evaluateScript("window.Dobby.getNativeOffline('fake-book-6')")?.toString()
                == "{\"id\":\"fake-book-6\",\"videoId\":\"fake-book-6\",\"status\":\"complete\"}",
              "D4: _setOffline must store the pushed index on an older page too")
    }
}

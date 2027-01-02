import Foundation
import WebKit

/// JS injected at document start. Advertises the native bridge to the web app.
///
/// `canPlayNative` gates the playback handoff: while false (phase 1 skeleton) the web
/// app keeps using its own `<video>` element, so the wrapper is verified end-to-end
/// before native playback exists. Phase 2 flips it to true once KSPlayer is wired.
enum BridgeInjection {
    static let canPlayNative = true

    /// #197: only the iOS build installs the left-edge recognizer (WebContainer.makeWebView).
    #if os(iOS)
    static let edgeBack = true
    #else
    static let edgeBack = false
    #endif

    /// #541: the native remote player (the sender side of the remote control) is iOS only. On the Mac
    /// openRemotePlayer throws, and the PWA's hubRemoteOpen catches that and opens its own remote player.
    #if os(iOS)
    static let remotePlayer = true
    #else
    static let remotePlayer = false
    #endif

    /// #977: iPhone and iPad play a Blu-ray image or folder (Dobby/Disc); the page's disc gates open on it. The Mac
    /// build shares the code but has not been proven on a disc, so its page keeps the gates shut.
    #if os(iOS)
    static let discImages = true
    #else
    static let discImages = false
    #endif

    /// #646: the core package is arm64 only (CoreBridge), so the x86_64 half of the universal Mac app has no core
    /// and the page shows its needs-Pi screen.
    #if arch(arm64)
    static let ytCore = true
    #else
    static let ytCore = false
    #endif

    /// #488: the Settings > Diagnostics recorder (Dobby/Diagnostics) is Mac only; iPhone and iPad declare none of its
    /// members, so the row stays hidden there.
    #if os(macOS)
    static let diagnostics = true
    #else
    static let diagnostics = false
    #endif

    /// #488: the APK's diagnostics contract on window.Dobby (diagnosticsState/Start/Stop/Send, the state a JSON string
    /// of {state, startedAt, bytes, finishedAt}), and a console hook that posts each console line to the recorder while
    /// it records. diagnosticsState is synchronous, so it reads the state WebBridge pushes into _setDiagnostics.
    /// Empty when off. `post` is the script's own.
    static func diagnosticsShim(_ on: Bool) -> String {
        guard on else { return "" }
        return """
          (function () {
            var d = window.Dobby, busy = false;
            d.diagnosticsState = function () { return d._diagnostics; };
            d.diagnosticsStart = function () { post('diagnosticsStart', null); };
            d.diagnosticsStop = function () { post('diagnosticsStop', null); };
            d.diagnosticsSend = function () { post('diagnosticsSend', null); };
            var text = function (a) {
              if (typeof a === 'string') return a;
              if (a instanceof Error) return a.stack || String(a);
              try { return JSON.stringify(a); } catch (e) { return String(a); }
            };
            var record = function (level, args) {
              if (busy || d._diagnostics.indexOf('"state":"recording"') < 0) return;
              busy = true;
              try { post('diagnosticsConsole', level + ': ' + Array.prototype.map.call(args, text).join(' ')); } catch (e) {}
              busy = false;
            };
            ['log', 'info', 'warn', 'error', 'debug'].forEach(function (level) {
              var orig = console[level];
              if (typeof orig !== 'function') return;
              console[level] = function () { record(level, arguments); return orig.apply(console, arguments); };
            });
            if (typeof window.addEventListener !== 'function') return;
            window.addEventListener('error', function (e) {
              record('uncaught', [String(e.message) + ' at ' + e.filename + ':' + e.lineno]);
            });
            window.addEventListener('unhandledrejection', function (e) { record('unhandledrejection', [e.reason]); });
          })();
"""
    }

    /// #483: `window.Dobby.onDeviceSearch`, the PWA's switch for the on-device lanes (`apiUrlFor`,
    /// #484). WebContainer sets it from `PythonRuntime.bundled` before the first injection and takes
    /// it back through `withdrawOnDeviceSearch` if the interpreter then fails to start, so it stays
    /// true only while `PythonRuntime.shared` is non-nil, without the main thread ever starting Python.
    static var onDeviceSearch = false

    /// #1065: `window.Dobby.onDeviceDub`, the page's switch for `dobby-api://streaming/dub` (OnDeviceLane.dub). Not
    /// taken back with onDeviceSearch: that lane has no Python.
    static var onDeviceDub = false

    /// #1066: that lane also knows web players, so the page gets `window.Dobby.playDubPages` (DubPages).
    static var dubPages = false

    /// #1250: the live channels this build can play, by the ids the page knows them by. Empty: the page gets no method and shows no TV.
    static var liveChannels: [String] = []

    /// The offered ids as the JS text of a JSON list; "" when there are none, and then the page gets none of the three calls.
    /// tvChannels answers at once, before the page's first script; the answers of the other two come through dobbyTvNow,
    /// dobbyTvFailed and dobbyTvClosed (WebBridge).
    static func liveText(_ ids: [String]) -> String {
        guard !ids.isEmpty, let list = try? JSONEncoder().encode(ids), let text = try? JSONEncoder().encode(String(decoding: list, as: UTF8.self)) else { return "''" }
        return String(decoding: text, as: UTF8.self)
    }

    /// #486: what openExternal may open: an https link with a host, posted by the app page's main frame (a sub-frame
    /// reaches the message handler too). nil refuses it. No host list: this repo names no server.
    static func externalURL(_ payload: Any?, mainFrame: Bool) -> URL? {
        guard mainFrame, let text = payload as? String, let url = URL(string: text),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// #483: the interpreter would not start. The page's live flag and every later injection go false.
    static func withdrawOnDeviceSearch(from webView: WKWebView?) {
        onDeviceSearch = false
        guard let webView else { return }
        let ucc = webView.configuration.userContentController
        ucc.removeAllUserScripts()
        ucc.addUserScript(userScript())
        webView.evaluateJavaScript("if (window.Dobby) window.Dobby.onDeviceSearch = false;")
    }

    /// What `WebContainer` installs, and what `withdrawOnDeviceSearch` re-installs.
    static func userScript() -> WKUserScript {
        WKUserScript(source: script(), injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    /// #639: the page fetches `/api/smarttube/*` relative to its document, which sits on the Pi origin that
    /// PiRequestBlock refuses. With the Pi off this sends those fetches (relative, or absolute on the page
    /// origin) to `dobby-api://smarttube/*` instead; with a Pi it is empty and the page talks to the Pi as
    /// before. shortcut: string URLs only (every call site in the page passes one); a Request object
    /// passes through unchanged.
    static func coreFetchShim(piEnabled: Bool) -> String {
        guard !piEnabled else { return "" }
        return """
          (function () {
            var pageFetch = window.fetch, prefix = '/api/smarttube/';
            if (typeof pageFetch !== 'function') return;
            window.fetch = function (input, init) {
              if (typeof input === 'string') {
                var path = input.indexOf(location.origin + prefix) === 0 ? input.slice(location.origin.length) : input;
                if (path.indexOf(prefix) === 0) input = 'dobby-api://smarttube/' + path.slice(prefix.length);
              }
              return pageFetch.call(this, input, init);
            };
          })();
"""
    }

    static func script() -> String {
        """
        (function () {
          if (window.Dobby) return;
          var post = function (action, payload) {
            try {
              window.webkit.messageHandlers.dobby.postMessage({ action: action, payload: payload });
            } catch (e) { console.warn('Dobby bridge post failed', e); }
          };
          window.Dobby = {
            platform: 'native',
            version: '0.1',
            canPlayNative: \(canPlayNative ? "true" : "false"),
            // #483: this build answers the search and subtitle routes itself (dobby-api://streaming, ://subtitles).
            onDeviceSearch: \(onDeviceSearch ? "true" : "false"),
            // #1065: and, with its settings in the bundle, dobby-api://streaming/dub.
            onDeviceDub: \(onDeviceDub ? "true" : "false"),
            // #1066: a dub on web players only, { pages, referrer, hint }: DubPages. No such method without players to open.
            playDubPages: \(dubPages ? "true" : "false") ? function (json) { post('playDubPages', String(json)); } : undefined,
            tvChannels: \(liveChannels.isEmpty ? "false" : "true") ? function () { return \(liveText(liveChannels)); } : undefined,
            tvPlay: \(liveChannels.isEmpty ? "false" : "true") ? function (id) { var root = document.documentElement; post('tvPlay', { id: String(id), language: root.lang, skin: root.getAttribute('data-skin') || '' }); } : undefined,
            tvNow: \(liveChannels.isEmpty ? "false" : "true") ? function () { post('tvNow', {}); } : undefined,
            // Audio is routed to a car head unit. Pushed by the wrapper on every
            // route change (and once after 'ready'); read it, don't set it.
            isCarAudio: false,
            // #197: the wrapper's left-edge swipe sends Back itself (WebBridge.edgeBack), so
            // the PWA's own flick handler leaves touches that start at the edge alone.
            edgeBack: \(edgeBack ? "true" : "false"),
            // #181, #508: the Pi is retired, so the answer is always no. The PWA reads it
            // (piEnabledBridge in js/12-service-worker-offline.js) to keep every Pi route closed.
            // The no-op setter keeps the pair the PWA requires (both, or it reads no bridge as Pi on).
            piEnabled: function () { return false; },
            // #639: this build answers /api/smarttube/* itself (dobby-api://smarttube, the in-process core).
            ytCore: \(ytCore ? "true" : "false"),
            setPiEnabled: function () {},
            // #977: Blu-ray images and folders play on the device (Dobby/Disc), and the page's disc chooser asks
            // for the titles; the answer comes back into the named callback (WebBridge, DiscTitlesBridge).
            discImages: \(discImages ? "true" : "false"),
            discTitles: function (isoUrl, cb) { post('discTitles', { arg: String(isoUrl), cb: String(cb) }); },
            discFolderTitles: function (filesJson, cb) { post('discFolderTitles', { arg: String(filesJson), cb: String(cb) }); },
            playNative: function (json) { post('playNative', json); },
            // #1078: a source that never opened, with the page's times of the try; the player reads them from playNative's `play`.
            playUnresolved: function (json) { post('playUnresolved', json); },
            attachSubtitle: function (json) { post('attachSubtitle', json); },
            setSubtitleCatalog: function (json) { post('setSubtitleCatalog', json); },
            setSubtitleOffsetMs: function (ref, ms) { post('setSubtitleOffsetMs', { ref: ref, ms: ms }); },
            stop: function (ref) { post('stop', { ref: ref }); },
            // #541, the remote control (dobby protocol.md, "#521 addendum"). Receiver: the hub's play, pause,
            // toggle, seek, skip, audio and subtitle for the native player, {"cmd", "args"} as JSON.
            remoteCommand: function (json) { post('remoteCommand', json); },
            // Sender: the native remote player, opened with the session's view and fed each change of it.
            openRemotePlayer: function (json) { if (!\(remotePlayer ? "true" : "false")) throw new Error('no native remote player'); post('openRemotePlayer', json); },
            remotePlayerState: function (json) { post('remotePlayerState', json); },
            // Now Playing state for the web-driven audiobook lane, so it also gets a
            // Live Activity (lock screen / Dynamic Island / CarPlay Dashboard). Native
            // playback pushes its own; call this only for <audio>-element playback.
            // { title, subtitle, elapsed, duration, isPlaying, ended }
            setNowPlaying: function (json) { post('setNowPlaying', json); },
            openTvLink: function () { post('openTvLink', null); },
            openExternal: function (url) { post('openExternal', url); },
            // Offline downloads. list/get are synchronous reads of a native-pushed cache.
            // #243: a tab or Offline Books pass that ran before this push read an empty cache,
            // so the push re-renders; an older PWA without the function is skipped. Only when the
            // finished set (complete entries by id, cover and meta, the #210 backfill) changes:
            // every saveIndex pushes, and each re-render shuts an open Offline Books group.
            _offline: [],
            _setOffline: function (arr) {
              var done = function (a) { return a.filter(function (e) { return e && e.status === 'complete'; }).map(function (e) { return [e.id, e.cover || '', e.meta || ''].join('\\t'); }).sort().join('\\n'); };
              var before = done(this._offline);
              this._offline = Array.isArray(arr) ? arr : [];
              if (done(this._offline) !== before && typeof window.refreshOfflineBooksSection === 'function') window.refreshOfflineBooksSection();
            },
            // #488: the diagnostics recorder's state as WebBridge pushes it (Mac only); the Mac-only diagnosticsState
            // (diagnosticsShim) returns it. On iPhone and iPad nothing pushes and nothing reads it.
            _diagnostics: '{"state":"idle","startedAt":0,"bytes":0,"finishedAt":0}',
            _setDiagnostics: function (s) { this._diagnostics = JSON.stringify(s); },
            downloadNativeOffline: function (json) { post('downloadNativeOffline', json); },
            downloadNativeBook: function (json) { post('downloadNativeBook', json); },
            removeNativeOffline: function (id) { post('removeNativeOffline', id); },
            cancelNativeOfflineDownload: function (id) { post('cancelNativeOfflineDownload', id); },
            // Offline playback URL for a natively-downloaded file (custom scheme; the
            // https page can't load file://). Segments are percent-encoded.
            offlineFileURL: function (id, name) {
              return 'dobby-offline:///' + encodeURIComponent(id) + '/' + encodeURIComponent(name);
            },
            listNativeOffline: function () { return JSON.stringify(this._offline || []); },
            getNativeOffline: function (id) {
              var l = this._offline || [];
              for (var i = 0; i < l.length; i++) { if (l[i] && l[i].videoId === id) return JSON.stringify(l[i]); }
              return '';
            }
          };
          // #1172: js/00-speed.js measures the presses when this is there before it runs, and passes them as a JSON array.
          window.dobbySpeed = function (json) {
            post('speed', { items: String(json), skin: document.documentElement.getAttribute('data-skin') || 'simple' });
          };
        \(coreFetchShim(piEnabled: false /* the #508 answer of piEnabled above */))
        \(diagnosticsShim(diagnostics))
          console.log('Dobby native bridge injected (canPlayNative=' + window.Dobby.canPlayNative + ')');
          post('ready', { canPlayNative: window.Dobby.canPlayNative, ua: navigator.userAgent });
          // Every classic script (23-voice.js defines the voice handler) has run by DOMContentLoaded;
          // `ready` above fires at document start, too early to hand the page a command (#695).
          var onCommandsReady = function () { post('commandsReady', {}); };
          document.addEventListener('DOMContentLoaded', onCommandsReady, { once: true });
        })();
        """
    }
}

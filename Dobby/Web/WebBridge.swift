import Foundation
import WebKit

/// Receives web → native messages and forwards native → web callbacks.
/// One instance per WKWebView (the SwiftUI representable Coordinator).
final class WebBridge: NSObject {
    private let playback: PlaybackCoordinator
    private let offline: OfflineStore
    private(set) weak var webView: WKWebView?
    /// The web view's navigationDelegate, which WKWebView holds weakly (#540).
    let navigation = ShellNavigation()

    /// Title the web audiobook lane last reported — a change means a new item.
    private var webNowPlayingTitle: String?

    init(playback: PlaybackCoordinator, offline: OfflineStore) {
        self.playback = playback
        self.offline = offline
        super.init()
    }

    @MainActor
    func attach(webView: WKWebView) {
        self.webView = webView
        playback.bridge = self
        playback.plays.speed.pageDrawn = { [weak self] done in self?.pageDrawn(done) }
        playback.carRoute.onChange = { [weak self] isCar in self?.pushCarRoute(isCar) }
        // #541: the native remote player's controls, into the PWA's session (it returns false without one).
        playback.remote.send = { [weak self] button in
            self?.webView?.evaluateJavaScript(button.js) { result, _ in
                MainActor.assumeIsolated {
                    self?.playback.markSelftest("remote control \(button.cmd) \(button.args) -> \(result.map { "\($0)" } ?? "nil")")
                }
            }
        }
        playback.liveTv.mark = { [weak playback] in playback?.markSelftest($0) }
        playback.liveTv.onClose = { [weak self, weak webView] id, why in
            #if os(macOS)
            webView?.window?.makeFirstResponder(webView)
            #endif
            self?.callJS(why.map { LiveProgramme.script("dobbyTvFailed", id, $0.rawValue) } ?? LiveProgramme.script("dobbyTvClosed"))
        }
        #if os(macOS)
        playback.dubPages.onClose = { [weak webView] in webView?.window?.makeFirstResponder(webView) }
        #endif
        // `deliver` is wired on the page's `commandsReady` (DOMContentLoaded), not here: a command
        // handed over while the page is still loading has nothing to run it and would vanish.
        // Every shell (re)load and a dead WebContent process take it away again until the new
        // page's `commandsReady` (#695).
        VoiceCommandQueue.shared.pageGone()
        navigation.pageGone = { VoiceCommandQueue.shared.pageGone() }
        offline.activate()   // create bg session + reclaim downloads from a prior launch
        offline.pushIndex = { [weak self] json in
            self?.callJS("window.Dobby && window.Dobby._setOffline(\(json));")
        }
        offline.reportProgress = { [weak self] json in
            self?.callJS("window.dobbyNativeDownloadProgress && window.dobbyNativeDownloadProgress(\(json));")
        }
        #if os(macOS)
        // #464: the DMG update's state on the PWA version stamp, the APK's #460 contract.
        Updater.shared.push = { [weak self] json in
            self?.callJS("window.dobbyUpdateProgress && window.dobbyUpdateProgress(\(json));")
        }
        // #488: the diagnostics recorder's state, read by the Settings row through window.Dobby.diagnosticsState.
        DiagRecorder.shared.push = { [weak self] json in
            self?.callJS("window.Dobby && window.Dobby._setDiagnostics && window.Dobby._setDiagnostics(\(json));")
        }
        #endif
    }

    /// Tell the web app the audio route entered/left a car head unit, so it can drop
    /// into a car-friendly mode (no CarPlay entitlement is involved — this is just
    /// the audio route). Latched on `window.Dobby` so late readers see it too.
    private func pushCarRoute(_ isCar: Bool) {
        callJS("window.Dobby && (window.Dobby.isCarAudio = \(isCar));"
             + "window.dobbyNativeAudioRoute && window.dobbyNativeAudioRoute({car:\(isCar)});")
    }

    /// Hand a Siri command to the web app (see `js/23-voice.js`). `ack` gets true only when the
    /// page's handler ran (a throw inside it still ran it); a dead or reloading page, a page
    /// without the handler, or an evaluation error give false and the queue keeps the command (#695).
    @MainActor
    private func pushVoiceCommand(_ command: [String: Any], ack: @escaping @MainActor (Bool) -> Void) {
        guard let webView, let data = try? JSONSerialization.data(withJSONObject: command),
              let json = String(data: data, encoding: .utf8) else { ack(false); return }
        webView.evaluateJavaScript(VoiceCommandQueue.js(json)) { result, error in
            MainActor.assumeIsolated { ack(error == nil && (result as? Bool) == true) }
        }
    }

    /// #977 P3: read the disc's titles off the main thread, then hand the answer to the page's callback.
    @MainActor
    private func answerDiscTitles(_ req: DiscPlay.Request, callback: Any?) {
        let headers = ["User-Agent": AppConfig.streamUserAgent]
        let name = callback as? String
        Task { [weak self] in
            let answer = await DiscTitlesBridge.answer(req) { HTTPRangeSource(urls: $0, headers: headers) }
            NSLog("%@", "Dobby disc titles count=\(answer.titles.count)\(answer.error.map { " error=\($0)" } ?? "")")
            guard let js = DiscTitlesBridge.script(callback: name, answer: answer) else { return }
            await MainActor.run { self?.callJS(js) }
        }
    }

    /// #1172: `done` once the page has drawn a frame after what it was last told. A page that draws none, or is gone, never answers.
    @MainActor
    private func pageDrawn(_ done: @escaping @MainActor () -> Void) {
        webView?.callAsyncJavaScript("await new Promise(function (r) { requestAnimationFrame(function () { setTimeout(r, 0); }); }); return true;",
                                     in: nil, in: .page) { result in
            if case .success = result { MainActor.assumeIsolated(done) }
        }
    }

    /// Evaluate a JS expression in the web app (native → web callback).
    func callJS(_ js: String) {
        guard let webView else { return }
        if Thread.isMainThread {
            webView.evaluateJavaScript(js, completionHandler: nil)
        } else {
            DispatchQueue.main.async { webView.evaluateJavaScript(js, completionHandler: nil) }
        }
    }
}

// MARK: - Web → Native

extension WebBridge: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController,
                              didReceive message: WKScriptMessage) {
        guard message.name == AppConfig.bridgeName,
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else { return }
        let payload = body["payload"]
        let mainFrame = message.frameInfo.isMainFrame && message.webView === webView

        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.dispatch(action: action, payload: payload, mainFrame: mainFrame) }
        }
    }

    @MainActor
    private func dispatch(action: String, payload: Any?, mainFrame: Bool) {
        switch action {
        case "ready":
            NSLog("%@", "Dobby ready bridge \(String(describing: payload))")
            callJS("window.Dobby && window.Dobby._setOffline(\(offline.indexJSON()));")
            pushCarRoute(playback.carRoute.isCar)   // page reload lost the latched value
            #if os(macOS)
            Updater.shared.repush()                 // and the update stamp with it (#464)
            DiagRecorder.shared.repush()          // and the diagnostics state (#488)
            #endif
            // Headless e2e: DOBBY_SELFTEST_URL drives the real web→playNative→decode path.
            if let u = ProcessInfo.processInfo.environment["DOBBY_SELFTEST_URL"] {
                // artist/album/poster included so the Now Playing merge path is
                // exercised too, not just decode-and-open.
                let env = ProcessInfo.processInfo.environment
                let poster = env["DOBBY_SELFTEST_POSTER"] ?? ""
                // #537: DOBBY_SELFTEST_START_MS resumes mid-file, the owner's usual open (demuxer seek at open).
                let start = env["DOBBY_SELFTEST_START_MS"].flatMap(Int.init).map { "\"startMs\":\($0)," } ?? ""
                // #977: DOBBY_SELFTEST_ISO=1 sends the URL as a disc image (isoUrl), the disc lane end to end.
                let key = env["DOBBY_SELFTEST_ISO"] == "1" ? "isoUrl" : "url"
                let json = """
                {"ref":"selftest",\(start)"\(key)":"\(u)","title":"selftest",\
                "artist":"selftest artist","album":"selftest album","poster":"\(poster)"}
                """
                if let req = PlayNativePayload.decode(json) { playback.play(req) }
            }
            // #149 device round seam: one fixed, named settings self-test (see
            // SettingsSelfTest.swift). The step name is all the environment supplies.
            #if DEBUG
            if let step = ProcessInfo.processInfo.environment["DOBBY_SETTINGS_SELFTEST"] { SettingsSelfTest.run(step, in: webView) }
            #endif
            // #541 simulator seam: the remote control through this bridge (RemoteSelfTest.swift, Debug only).
            #if DEBUG
            if let mode = ProcessInfo.processInfo.environment["DOBBY_REMOTE_SELFTEST"] { RemoteSelfTest.run(mode, web: webView, playback: playback) }
            #endif
        case "commandsReady":
            // Posted at DOMContentLoaded, once the page's scripts defined the voice handler. A
            // Siri or Share command pending since launch can run now (#695).
            guard mainFrame else { return }
            VoiceCommandQueue.shared.ready { [weak self] command, ack in
                guard let self else { return ack(false) }
                self.pushVoiceCommand(command, ack: ack)
            }
            #if DEBUG
            LiveSelfTest.run(playback, web: webView)   // #1250, by the environment only
            #endif
        case "downloadNativeOffline":
            if let json = payload as? String { offline.startDownload(json) }
        case "downloadNativeBook":
            if let json = payload as? String { offline.startBookDownload(json) }
        case "removeNativeOffline":
            if let id = payload as? String { offline.delete(id) }
        case "cancelNativeOfflineDownload":
            if let id = payload as? String { offline.cancel(id) }
        case "playNative":
            guard let json = payload as? String,
                  let req = PlayNativePayload.decode(json) else {
                // #1065: never the payload: a stream address can carry a token.
                NSLog("%@", "Dobby: playNative bad payload (\((payload as? String)?.utf8.count ?? 0) bytes)")
                return
            }
            PlayerLanguage.set(req.uiLanguage)
            playback.play(req)
        case "playUnresolved":
            if mainFrame, let json = payload as? String { playback.plays.unresolved(json) }
        case "speed":
            if mainFrame { playback.plays.speedPage(payload) }   // #1172
        case "playDubPages":
            // #1066: from the app page only, and never beside the native player. What the page itself plays stops.
            guard mainFrame, playback.activeRef == nil, let request = (payload as? String).flatMap(DubPages.Request.init) else {
                NSLog("%@", "Dobby: playDubPages refused")
                return
            }
            webView?.pauseAllMediaPlayback(completionHandler: nil)
            playback.dubPages.open(request)
        case "tvPlay":
            // #1250: from the app page only, and never beside the native player. What the page itself plays stops.
            guard mainFrame, let p = payload as? [String: Any], let id = p["id"] as? String else { return }
            guard playback.activeRef == nil, let channel = TvLane.channels.first(where: { $0.id == id }), BridgeInjection.liveChannels.contains(id) else {
                callJS(LiveProgramme.script("dobbyTvFailed", id, LiveFailure.none.rawValue))
                return
            }
            webView?.pauseAllMediaPlayback(completionHandler: nil)
            playback.dubPages.close()
            PlayerLanguage.set(p["language"] as? String)
            playback.liveTv.open(channel, language: p["language"] as? String, skin: p["skin"] as? String)
        case "tvNow":
            guard mainFrame else { return }
            for channel in TvLane.channels where BridgeInjection.liveChannels.contains(channel.id) {
                Task.detached(priority: .utility) { [weak self] in
                    let wall = Date(), shows = await LiveProgramme.shared.shows(channel, at: wall)
                    guard let json = LiveProgramme.json(channel.id, shows, at: wall) else { return }
                    let js = LiveProgramme.script("dobbyTvNow", json)
                    await MainActor.run { [weak self] in self?.callJS(js) }
                }
            }
        case "attachSubtitle":
            if let json = payload as? String { playback.attachSubtitle(json) }
        case "setSubtitleCatalog":
            if let json = payload as? String { playback.setSubtitleCatalog(json) }
        case "setSubtitleOffsetMs":
            if let dict = payload as? [String: Any],
               let ref = dict["ref"] as? String,
               let ms = (dict["ms"] as? NSNumber)?.intValue {
                playback.setSubtitleOffset(ref: ref, ms: ms)
            }
        case "discTitles":
            // #977 P3: the disc chooser's titles, from the main frame only, answered into a callback of the page's form.
            guard mainFrame, let p = payload as? [String: Any], DiscTitlesBridge.callbackOK(p["cb"]) else { return }
            answerDiscTitles(DiscTitlesBridge.imageRequest(p["arg"]), callback: p["cb"])
        case "discFolderTitles":
            guard mainFrame, let p = payload as? [String: Any], DiscTitlesBridge.callbackOK(p["cb"]) else { return }
            answerDiscTitles(DiscTitlesBridge.folderRequest(p["arg"]), callback: p["cb"])
        case "stop":
            playback.stop()
        case "remoteCommand":
            if let json = payload as? String { playback.remoteCommand(json) }
        case "openRemotePlayer":
            if let json = payload as? String { playback.remote.open(json) }
        case "remotePlayerState":
            if let json = payload as? String { playback.remote.update(json) }
        #if os(macOS)
        // #488: Settings > Diagnostics, from the app page's main frame only.
        case "diagnosticsStart":
            if mainFrame { DiagRecorder.shared.start() }
        case "diagnosticsStop":
            if mainFrame { DiagRecorder.shared.stop() }
        case "diagnosticsSend":
            if mainFrame { DiagRecorder.shared.send() }
        case "diagnosticsConsole":
            if mainFrame, let line = payload as? String { DiagRecorder.shared.console(line) }
        #endif
        case "openTvLink":
            NotificationCenter.default.post(name: TvLink.open, object: nil)
        case "openExternal":
            // #486: the sync sign-in page in the system browser; the page's poll finishes the sign-in.
            guard let url = BridgeInjection.externalURL(payload, mainFrame: mainFrame) else {
                NSLog("%@", "Dobby: openExternal refused (mainFrame=\(mainFrame)): only an https link from the app page")
                return
            }
            NSLog("%@", "Dobby: openExternal hands an https link to the system browser")
            #if os(iOS)
            UIApplication.shared.open(url)
            #else
            NSWorkspace.shared.open(url)
            #endif
        case "setNowPlaying":
            #if os(iOS)
            guard let json = payload as? String,
                  let data = json.data(using: .utf8),
                  let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            if d["ended"] as? Bool == true { NowPlayingActivity.shared.end(); return }
            let title = d["title"] as? String ?? "Dobby"
            let subtitle = d["subtitle"] as? String ?? ""
            let elapsed = (d["elapsed"] as? NSNumber)?.doubleValue ?? 0
            let duration = (d["duration"] as? NSNumber)?.doubleValue ?? 0
            let playing = d["isPlaying"] as? Bool ?? false
            // A new title means a new item — restart rather than update, so the
            // dashboard card doesn't keep the previous book's timeline.
            if webNowPlayingTitle != title {
                webNowPlayingTitle = title
                NowPlayingActivity.shared.start(title: title, subtitle: subtitle, kind: "book",
                                                elapsed: elapsed, duration: duration, isLive: false)
            } else {
                NowPlayingActivity.shared.update(title: title, subtitle: subtitle,
                                                 elapsed: elapsed, duration: duration,
                                                 isLive: false, isPlaying: playing)
            }
            #endif
        default:
            NSLog("%@", "Dobby: unhandled bridge action \(action)")
        }
    }
}

// MARK: - UI panels (JS alert/confirm/prompt)
// WKWebView drops these unless a WKUIDelegate is set — confirm() returns false,
// silently breaking the app's confirm dialogs (e.g. "remove offline download").

#if os(iOS)
import UIKit

// MARK: - Left-edge back swipe (#197)

extension WebBridge {
    /// The Escape keydown dobby-android's MainActivity.handleWebBackOrRootExit dispatches for
    /// the TV Back key; the page's document keydown listener is the back action for every
    /// view. On a root view the page ignores Escape, which is the do-nothing iOS wants (no
    /// app exit on iOS, so Android's root branch has no counterpart here).
    static let backJS = "(function(){var t=document.activeElement||document.body||document;"
        + "t.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',code:'Escape',keyCode:27,which:27,bubbles:true,cancelable:true}));})();"

    /// One back per completed swipe; a drag released near the edge (under 50 pt) is a cancel.
    @objc func edgeBack(_ gesture: UIScreenEdgePanGestureRecognizer) {
        guard gesture.state == .ended, gesture.translation(in: gesture.view).x > 50 else { return }
        callJS(Self.backJS)
    }
}

extension WebBridge: WKUIDelegate {
    private func topVC() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let root = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }?.rootViewController
        var vc = root
        while let p = vc?.presentedViewController { vc = p }
        return vc
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard let vc = topVC() else { completionHandler(); return }
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        vc.present(a, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard let vc = topVC() else { completionHandler(false); return }
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        vc.present(a, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        guard let vc = topVC() else { completionHandler(defaultText); return }
        let a = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        a.addTextField { $0.text = defaultText }
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(a.textFields?.first?.text) })
        vc.present(a, animated: true)
    }
}
#else
import AppKit

extension WebBridge: WKUIDelegate {
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = NSAlert(); a.messageText = message; a.addButton(withTitle: "OK")
        a.runModal(); completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert(); a.messageText = message
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        completionHandler(a.runModal() == .alertFirstButtonReturn)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let a = NSAlert(); a.messageText = prompt
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        let tf = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        tf.stringValue = defaultText ?? ""
        a.accessoryView = tf
        completionHandler(a.runModal() == .alertFirstButtonReturn ? tf.stringValue : nil)
    }
}
#endif

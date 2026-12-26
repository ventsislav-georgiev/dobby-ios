import AVFoundation
import Combine
import Foundation
import WebKit

/// #1066: a dub that only a public web player has, as the Linux app shows it (#1028). Its page is untrusted: each page gets a
/// WKWebView of its own with a data store in memory, and none of Dobby's bridge, scripts or schemes. Nothing runs in it and
/// nothing about it is changed besides the page's Referer; what it may reach is `DubPage.rules` and its navigation policy.
///
/// THE APP NEVER PRESSES PLAY: only the person's own touch, click or key reaches the page. Addresses are never logged.
@MainActor
final class DubPages: NSObject, ObservableObject {
    /// The page's request (dobby js/20 dubPagesOpen): the players in order, the Referer, and two texts in the page's language.
    struct Request {
        let pages: [URL]
        let referrer: String
        /// The next player's button, and what is said when the last one does not load.
        let next: String
        let last: String

        init?(json: String) {
            struct Body: Decodable {
                struct Hint: Decodable { let next: String; let last: String }
                let pages: [String]
                let referrer: String
                let hint: Hint
            }
            guard let body = try? JSONDecoder().decode(Body.self, from: Data(json.utf8)), (1...10).contains(body.pages.count) else { return nil }
            let urls = (body.pages + [body.referrer]).compactMap(URL.init).filter { $0.scheme?.lowercased() == "https" && $0.host?.isEmpty == false }
            guard urls.count == body.pages.count + 1 else { return nil }
            self.init(pages: Array(urls.dropLast()), referrer: body.referrer,
                      next: String(body.hint.next.prefix(200)), last: String(body.hint.last.prefix(200)))
        }

        init(pages: [URL], referrer: String, next: String, last: String) {
            (self.pages, self.referrer, self.next, self.last) = (pages, referrer, next, last)
        }
    }

    @Published private(set) var request: Request?
    @Published private(set) var index = 0
    /// The page did not load, or its player's frame answered with an error.
    @Published private(set) var failed = false
    /// The page on the screen.
    weak var page: DubPage?
    /// The keyboard goes back to Dobby's page.
    var onClose: () -> Void = {}
    #if os(macOS)
    private var awake: NSObjectProtocol?
    #endif

    var hasNext: Bool { index + 1 < (request?.pages.count ?? 0) }

    func open(_ request: Request) {
        guard self.request == nil else { return }
        (index, failed) = (0, false)
        self.request = request
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = true
        // Sound with the ring switch off, as in the native player.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        #else
        awake = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Playing video")
        #endif
        NSLog("%@", "Dobby dub pages: open pages=\(request.pages.count)")
    }

    /// The person's press, never the app's own.
    func next() {
        guard hasNext else { return }
        index += 1
        failed = false
    }

    func close() {
        guard request != nil else { return }
        request = nil
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = false
        #else
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        awake = nil
        #endif
        NSLog("%@", "Dobby dub pages: closed")
        onClose()
    }

    #if os(iOS)
    @objc func edgeBack(_ gesture: UIScreenEdgePanGestureRecognizer) {
        if gesture.state == .ended, gesture.translation(in: gesture.view).x > 50 { close() }
    }
    #endif

    /// From page number `page`; a late word of an earlier one does not count.
    func fail(_ page: Int) {
        guard request != nil, page == index, !failed else { return }
        failed = true
        NSLog("%@", "Dobby dub pages: page \(page + 1) did not load")
    }
}

/// One player's page: its web view and what that may do.
@MainActor
final class DubPage: NSObject {
    let webView: WKWebView
    private let url: URL
    private let failed: () -> Void
    /// Frames the page itself holds: an error there is the player's. Deeper ones are ads.
    private var near = Set<URL>()
    private var committed = false
    private var closed = false

    init(url: URL, referrer: String, rules: String = DubPage.rules, failed: @escaping () -> Void) {
        self.url = url
        self.failed = failed
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = [] // as on Linux: a player starts its film some time after the press
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isElementFullscreenEnabled = true
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = false // it would outlive the player
        #endif
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsLinkPreview = false
        #if os(iOS)
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.bounces = false
        #endif
        webView.underPageBackgroundColor = .black
        var request = URLRequest(url: url)
        request.setValue(referrer, forHTTPHeaderField: "Referer")
        // Nothing loads without the rules.
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "dobby.dub-pages", encodedContentRuleList: rules) { [weak self] list, _ in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                guard let list else { self.failed(); return }
                self.webView.configuration.userContentController.add(list)
                self.webView.load(request)
            }
        }
    }

    /// Its sound ends now, and not when the web view is let go.
    func close() {
        closed = true
        webView.closeAllMediaPresentations(completionHandler: nil)
        webView.stopLoading()
        webView.pauseAllMediaPlayback(completionHandler: nil)
        webView.load(URLRequest(url: URL(string: "about:blank")!))
    }

    /// Nothing on the home network, for any request of the page: no plain http or ws, no private address, no local name.
    /// WebKit tells no name's address, so a public name that points home is stopped by https: nothing at home has its
    /// certificate. An address is matched in its normal form (0x7f.1 is 127.0.0.1 by then).
    nonisolated static let rules: String = {
        let start = "^[a-z]+://([^/]*@)?"
        let private4 = ["0\\.", "10\\.", "100\\.6[4-9]\\.", "100\\.[7-9][0-9]\\.", "100\\.1[01][0-9]\\.", "100\\.12[0-7]\\.", "127\\.",
                        "169\\.254\\.", "172\\.1[6-9]\\.", "172\\.2[0-9]\\.", "172\\.3[01]\\.", "192\\.168\\.", "22[4-9]\\.", "2[3-5][0-9]\\."]
        let filters = ["^http://", "^ws://", start + "\\[", start + "[^./:@]+\\.?[:/]"]
            + private4.map { start + $0 + "[0-9.]+[:/]" }
            + ["localhost", "local", "lan", "internal", "home\\.arpa"].map { start + "[^/:]*\\." + $0 + "\\.?[:/]" }
        let list = filters.map { ["trigger": ["url-filter": $0], "action": ["type": "block"]] }
        return (try? JSONSerialization.data(withJSONObject: list)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }()
}

extension DubPage: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let to = action.request.url
        // No target: a new window. Another scheme: another app.
        guard !closed, let to, let target = action.targetFrame, !action.shouldPerformDownload,
              ["http", "https", "about", "blob", "data"].contains(to.scheme?.lowercased() ?? "") else {
            decisionHandler(closed && to?.absoluteString == "about:blank" ? .allow : .cancel)
            return
        }
        // The top page stays on its own host, a redirect too.
        if target.isMainFrame { decisionHandler(to.host == url.host ? .allow : .cancel); return }
        if action.sourceFrame.isMainFrame { near.insert(to) }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let status = (response.response as? HTTPURLResponse)?.statusCode ?? 200
        if status >= 400, response.isForMainFrame || response.response.url.map(near.contains) == true { failed() }
        decisionHandler(response.canShowMIMEType ? .allow : .cancel) // never a download
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { committed = true }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if !closed, !committed { failed() } // later ones are refused redirects
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if !closed { failed() }
    }
}

/// Without the panel methods WebKit answers a page's alert, confirm and prompt itself and shows none.
extension DubPage: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) { decisionHandler(.deny) }

    #if os(iOS)
    func webView(_ webView: WKWebView, requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, decisionHandler: @escaping (WKPermissionDecision) -> Void) { decisionHandler(.deny) }
    #endif
}

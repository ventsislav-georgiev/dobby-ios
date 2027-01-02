import Foundation
import WebKit

/// #1250: a channel's own live page under the player's loading screen, for the seconds its player needs to ask for its stream.
/// It is opened as a browser opens it: nothing in it is pressed or changed, and it is offered no bridge. What its player asks
/// for is read from the browser's own list of requests, in a script world that the page cannot see. Its sound never plays:
/// WebKit wants a press for that.
@MainActor
final class LivePage: NSObject, LiveFind.Page {
    let webView: WKWebView
    private weak var find: LiveFind?
    private let url: URL
    private var closed = false

    init(_ url: URL, adverts: [String], find: LiveFind) {
        self.url = url
        self.find = find
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = .audio
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = false
        #endif
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 720), configuration: config)
        super.init()
        let world = WKContentWorld.world(name: "dobby-live")
        config.userContentController.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
        // Through a weak hand: the controller holds its handlers.
        webView.configuration.userContentController.add(Ear(self), contentWorld: world, name: "live")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        #if os(iOS)
        webView.isOpaque = false
        #endif
        webView.underPageBackgroundColor = .black
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "dobby.live-tv", encodedContentRuleList: Self.rules(adverts)) { [weak self] list, _ in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                guard let list else { self.find?.pageFailed(500); return } // nothing loads without the rules
                self.webView.configuration.userContentController.add(list)
                self.webView.load(URLRequest(url: self.url))
            }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        find = nil
        let gone = webView.configuration.userContentController
        gone.removeAllUserScripts()
        gone.removeAllScriptMessageHandlers()
        webView.stopLoading()
        webView.load(URLRequest(url: URL(string: "about:blank")!)) // its player ends now, and not when the view is let go
        webView.removeFromSuperview()
    }

    fileprivate func heard(_ text: String, _ origin: WKSecurityOrigin) {
        guard !closed, let url = URL(string: text), origin.protocol == "https" else { return }
        find?.asked(url, referrer: "https://" + origin.host + (origin.port == 0 ? "" : ":\(origin.port)") + "/")
    }

    /// Whether WebKit lets us read what a page asks for. On iOS an app whose Info.plist names WKAppBoundDomains (the app's own
    /// page) may run no script in a page of any other domain: measured on iOS 26.5. The way round is private, so it is not taken:
    /// such a build offers only the channels whose page names the stream in its text. Without that key it offers all.
    static var canLook: Bool {
        #if os(iOS)
        (Bundle.main.object(forInfoDictionaryKey: "WKAppBoundDomains") as? [String] ?? []).isEmpty
        #else
        true
        #endif
    }

    /// The addresses of the lists that this frame's player asks for, once each.
    private static let script = """
    (function () {
      var said = {}, n = 0;
      var say = function (u) {
        if (typeof u !== 'string' || n >= 40 || said[u] || u.indexOf('https:') !== 0 || u.toLowerCase().indexOf('.m3u8') < 0) return;
        said[u] = true; n++;
        window.webkit.messageHandlers.live.postMessage(u);
      };
      new PerformanceObserver(function (l) { l.getEntries().forEach(function (e) { say(e.name); }); }).observe({ type: 'resource', buffered: true });
      ['loadstart', 'loadedmetadata', 'error'].forEach(function (t) {
        document.addEventListener(t, function (e) { if (e.target) say(e.target.currentSrc); }, true);
      });
    })();
    """

    /// What DubPage refuses (the home network, plain http), and the advert companies, unless the page is theirs.
    nonisolated static func rules(_ adverts: [String]) -> String {
        let mine = adverts.map { ["trigger": ["url-filter": "^[a-z]+://([^/:]*\\.)?" + NSRegularExpression.escapedPattern(for: $0) + "[:/]", "load-type": ["third-party"]],
                                  "action": ["type": "block"]] as [String: Any] }
        let home = (try? JSONSerialization.jsonObject(with: Data(DubPage.rules.utf8))) as? [[String: Any]] ?? []
        guard !home.isEmpty, let data = try? JSONSerialization.data(withJSONObject: home + mine) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private final class Ear: NSObject, WKScriptMessageHandler {
        weak var page: LivePage?
        init(_ page: LivePage) { self.page = page }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            if let text = m.body as? String { page?.heard(text, m.frameInfo.securityOrigin) }
        }
    }
}

extension LivePage: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let scheme = action.request.url?.scheme?.lowercased() ?? ""
        // No target: a new window. Another scheme: another app.
        let ok = action.targetFrame != nil && !action.shouldPerformDownload && ["https", "about", "blob", "data"].contains(scheme)
        decisionHandler(ok ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let status = (response.response as? HTTPURLResponse)?.statusCode ?? 200
        decisionHandler(response.canShowMIMEType ? .allow : .cancel)
        if status >= 400, response.isForMainFrame { find?.pageFailed(status) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let e = error as NSError
        if !(e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled) { find?.pageFailed(e.domain == NSURLErrorDomain ? 0 : 500) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { find?.pageFailed(500) }
}

/// Without the panel methods WebKit answers a page's alert, confirm and prompt itself and shows none.
extension LivePage: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) { decisionHandler(.deny) }
}

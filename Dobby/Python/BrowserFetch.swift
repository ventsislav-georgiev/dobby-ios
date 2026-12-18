import Foundation
import WebKit

/// #914: a real browser for the full search's providers behind a Cloudflare browser check. The Python side
/// (a4k's `request.set_browser_fetch`) calls `fetch` from a provider worker thread only after its own client
/// got a check page; this loads the URL in one hidden WKWebView, waits as a browser would until the page is no
/// longer a check, and hands back its HTML. It never touches the page: no clicks, no input, no script beyond
/// reading the document and re-requesting its own URL. A page still a check at the deadline, or one showing an interactive widget, is nil.
///
/// One web view, made once on main, one fetch at a time. A fetch's timeout runs from the moment its load starts;
/// the wait for its turn has its own cap (`maxQueueWait`), so parallel callers each get a full page load.
///
/// What it hands back is the page's source as a plain HTTP client would see it, not the rendered DOM: once the
/// check has passed, the document re-reads its own URL (same cookies, same user agent) and returns that body,
/// or the rendered DOM when that re-read comes back empty or failed.
/// The serialised DOM escapes attribute text (`&` turns into `&amp;` inside an href), which breaks parsers
/// written against the server's HTML.
final class BrowserFetch: NSObject, WKNavigationDelegate {
    static let shared = BrowserFetch()

    struct Page: Equatable {
        let status: Int
        let text: String
        let url: String
    }

    /// What one look at the loaded document says.
    enum Verdict: Equatable { case wait, page, giveUp }

    /// A check page: Cloudflare's interstitial title or its challenge options; the challenge-platform script
    /// counts only on an error status, because Cloudflare also injects it into ordinary pages. An interactive
    /// widget (Turnstile, or the challenge frame still up after `widgetGrace`) asks for a human: give up.
    static func verdict(title: String, html: String, status: Int?, widget: Bool, elapsed: Double, ready: Bool) -> Verdict {
        let errorStatus = (status ?? 200) >= 400
        let check = title == "Just a moment..." || html.contains("_cf_chl_opt")
            || (errorStatus && html.contains("challenge-platform"))
        if check {
            return widget && elapsed >= widgetGrace ? .giveUp : .wait
        }
        return ready && !html.isEmpty ? .page : .wait
    }

    /// A non-interactive check runs inside its frame and moves on within a few seconds; a frame still up
    /// after this is waiting for a person.
    static let widgetGrace = 6.0
    static let pollInterval = 0.4

    /// Reads the document; never writes to it.
    static let probe = """
    (() => {
      const root = document.documentElement;
      const widget = !!document.querySelector('.cf-turnstile, iframe[src*="challenges.cloudflare.com"]');
      return JSON.stringify({title: document.title || '', ready: document.readyState === 'complete',
                             widget: widget, html: root ? root.outerHTML : ''});
    })()
    """

    /// Once the page is no longer a check: re-reads the document's own URL with the page's cookies and returns
    /// the body as sent. Reads only; the request is the one a plain client made before the check stopped it.
    static let source = """
    (() => {
      try {
        const x = new XMLHttpRequest();
        x.open('GET', location.href, false);
        x.send(null);
        return JSON.stringify({status: x.status, text: x.responseText || '', url: x.responseURL || location.href});
      } catch (e) {
        return JSON.stringify({status: 0, text: '', url: ''});
      }
    })()
    """

    /// The re-read's answer as a page: an error status, an empty body or a body that is still a check is nil
    /// (the caller then keeps the rendered DOM).
    static func sourcePage(status: Int, text: String, url: String, fallbackURL: String) -> Page? {
        guard (200..<400).contains(status),
              verdict(title: "", html: text, status: status, widget: false, elapsed: 0, ready: true) == .page else { return nil }
        return Page(status: status, text: text, url: url.isEmpty ? fallbackURL : url)
    }

    /// The longest a fetch waits for its turn before its own timeout starts; past it the fetch is nil. Under the
    /// walled providers' 55 s budget, less one page load.
    static let maxQueueWait = 40.0

    private final class Job {
        let request: URLRequest
        let started = Date()
        let done = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var settled = false
        private var answer: Page?
        var status: Int?  // main thread only
        var committed = false  // main thread only: the document is this job's, not the last one or a blank

        init(_ request: URLRequest) { self.request = request }

        /// First settle wins; later ones (a late poll after the timeout) are dropped.
        func settle(_ page: Page?) {
            lock.lock()
            defer { lock.unlock() }
            guard !settled else { return }
            (settled, answer) = (true, page)
            done.signal()
        }

        var result: Page? {
            lock.lock()
            defer { lock.unlock() }
            return answer
        }
    }

    private let queue = NSLock()  // one fetch at a time; the rest queue here
    private var webView: WKWebView?  // main thread only
    private var current: Job?  // main thread only
    private var timer: Timer?  // main thread only

    /// Blocks the calling worker thread at most `queueWait` for its turn, then at most `timeout` seconds for the
    /// page. nil on either timeout, on a page that is still a check, on an interactive widget, or on a URL that
    /// is not http(s).
    func fetch(_ urlString: String, headers: [String: String], timeout: Double, queueWait: Double = maxQueueWait) -> Page? {
        dispatchPrecondition(condition: .notOnQueue(.main))
        guard let url = URL(string: urlString), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        guard queue.lock(before: Date().addingTimeInterval(queueWait)) else { return nil }
        defer { queue.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        var request = URLRequest(url: url)
        // The web view's own user agent and cookies stay; only the provider's plain headers pass.
        for (name, value) in headers where !["user-agent", "cookie", "host"].contains(name.lowercased()) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let job = Job(request)
        DispatchQueue.main.async { self.start(job) }
        if job.done.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .timedOut {
            job.settle(nil)
        }
        DispatchQueue.main.async { self.stop(job) }
        return job.result
    }

    private func start(_ job: Job) {
        let view = webView ?? {
            let made = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: WKWebViewConfiguration())
            made.navigationDelegate = self
            webView = made
            return made
        }()
        current = job
        view.load(job.request)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in self?.poll() }
    }

    private func stop(_ job: Job) {
        guard current === job else { return }
        current = nil
        timer?.invalidate()
        timer = nil
        webView?.stopLoading()
    }

    private func poll() {
        guard let job = current, let view = webView else { return }
        view.evaluateJavaScript(Self.probe) { [weak self] value, _ in
            guard let self, self.current === job, job.committed,
                  let text = value as? String,
                  let doc = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return }
            let html = doc["html"] as? String ?? ""
            switch Self.verdict(title: doc["title"] as? String ?? "", html: html, status: job.status,
                                widget: doc["widget"] as? Bool ?? false, elapsed: Date().timeIntervalSince(job.started),
                                ready: job.committed && doc["ready"] as? Bool ?? false) {
            case .wait: return
            case .giveUp: job.settle(nil)
            case .page:
                let dom = Page(status: job.status ?? 200, text: html, url: view.url?.absoluteString ?? job.request.url?.absoluteString ?? "")
                return self.readSource(job, view, dom: dom)
            }
            self.stop(job)
        }
    }

    /// The source as sent when the re-read gives it; else the rendered DOM (some sites answer a script's
    /// request for the page with an empty body), which is still the page, only serialised.
    private func readSource(_ job: Job, _ view: WKWebView, dom: Page) {
        view.evaluateJavaScript(Self.source) { [weak self] value, _ in
            guard let self, self.current === job else { return }
            let doc = (value as? String).flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] } ?? [:]
            job.settle(Self.sourcePage(status: doc["status"] as? Int ?? 0, text: doc["text"] as? String ?? "",
                                       url: doc["url"] as? String ?? "", fallbackURL: dom.url) ?? dom)
            self.stop(job)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
            current?.status = http.statusCode
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        current?.committed = true
    }

    /// A load that failed leaves an empty document behind, which is no page: nil at once.
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    private func failed(_ error: Error) {
        // A check page that reloads itself cancels the load in flight; that is the check moving on, not a failure.
        guard let job = current, (error as NSError).code != NSURLErrorCancelled else { return }
        job.settle(nil)
        stop(job)
    }
}

/// The C entry Python's apple_entry.set_browser_fetch wraps with ctypes: (url, headers JSON, timeout s) ->
/// a malloc'd UTF-8 JSON {"status", "text", "url"} that Python frees, or NULL. ctypes releases the GIL for
/// the call, so blocking here holds no other Python thread.
let browserFetchEntry: @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, Double) -> UnsafeMutableRawPointer? = { url, headers, timeout in
    guard let url else { return nil }
    let headerMap = headers.flatMap { (try? JSONSerialization.jsonObject(with: Data(String(cString: $0).utf8))) as? [String: String] } ?? [:]
    let started = Date()
    let page = BrowserFetch.shared.fetch(String(cString: url), headers: headerMap, timeout: timeout)
    NSLog("BrowserFetch: %@ status=%ld bytes=%ld in %.1fs", page == nil ? "none" : "page", page?.status ?? 0,
          page?.text.utf8.count ?? 0, Date().timeIntervalSince(started))
    guard let page,
          let data = try? JSONSerialization.data(withJSONObject: ["status": page.status, "text": page.text, "url": page.url]),
          let json = String(data: data, encoding: .utf8) else { return nil }
    return strdup(json).map { UnsafeMutableRawPointer($0) }
}

import Foundation

// #914: the hidden-WKWebView fetch's page verdict, its refusals, and the serialised queue with its timeout.
// Run by Tests/run-checks.sh; the main thread spins its run loop so the web view can work.

func expect(_ cond: Bool, _ msg: String) {
    if !cond {
        FileHandle.standardError.write("FAIL: \(msg) (#914)\n".data(using: .utf8)!)
        exit(1)
    }
}

@main
enum BrowserFetchCheck {
static func main() {
let checkTitle = "Just a moment..."
expect(BrowserFetch.verdict(title: checkTitle, html: "<html>", status: 403, widget: false, elapsed: 1, ready: true) == .wait,
       "the interstitial title is a check")
expect(BrowserFetch.verdict(title: "x", html: "window._cf_chl_opt={}", status: 200, widget: false, elapsed: 1, ready: true) == .wait,
       "_cf_chl_opt is a check")
expect(BrowserFetch.verdict(title: "x", html: "/cdn-cgi/challenge-platform/x", status: 503, widget: false, elapsed: 1, ready: true) == .wait,
       "challenge-platform on an error status is a check")
expect(BrowserFetch.verdict(title: "x", html: "/cdn-cgi/challenge-platform/scripts/jsd", status: 200, widget: false, elapsed: 1, ready: true) == .page,
       "challenge-platform on an ordinary page is no check")
expect(BrowserFetch.verdict(title: "x", html: "rows", status: nil, widget: false, elapsed: 1, ready: true) == .page,
       "a page without a status is a page")
expect(BrowserFetch.verdict(title: "x", html: "rows", status: 200, widget: false, elapsed: 1, ready: false) == .wait,
       "a page still loading is waited for")
expect(BrowserFetch.verdict(title: checkTitle, html: "", status: 403, widget: true, elapsed: 1, ready: true) == .wait,
       "a challenge frame gets its grace")
expect(BrowserFetch.verdict(title: checkTitle, html: "", status: 403, widget: true, elapsed: BrowserFetch.widgetGrace, ready: true) == .giveUp,
       "an interactive widget past the grace gives up")
expect(BrowserFetch.verdict(title: "x", html: "rows", status: 200, widget: true, elapsed: 30, ready: true) == .page,
       "a widget on a page that is no check does not matter")
expect(!BrowserFetch.probe.contains(".click") && !BrowserFetch.probe.contains("dispatchEvent"),
       "the probe only reads the document")

var finished = 0
let lock = NSLock()
func done() { lock.lock(); finished += 1; lock.unlock() }
func count() -> Int { lock.lock(); defer { lock.unlock() }; return finished }

DispatchQueue.global().async {
    expect(BrowserFetch.shared.fetch("file:///etc/hosts", headers: [:], timeout: 1) == nil, "a non-http URL is refused")
    expect(browserFetchEntry(nil, nil, 1) == nil, "the C entry refuses a NULL url")
    // Nothing listens on port 9 here: each load fails fast and is nil, not the empty error document.
    let t0 = Date()
    expect(BrowserFetch.shared.fetch("http://127.0.0.1:9/", headers: ["Accept": "text/html"], timeout: 5) == nil, "a failed load is nil")
    expect(Date().timeIntervalSince(t0) < 4.5, "a failed load waited for the timeout")
    done()
}

// Two fetches at once: one runs, the other waits its turn inside its own timeout. The first waits on a server
// that accepts and never answers, so the second can only time out in the queue.
let silent = socket(AF_INET, SOCK_STREAM, 0)
var addr = sockaddr_in()
addr.sin_family = sa_family_t(AF_INET)
addr.sin_addr.s_addr = inet_addr("127.0.0.1")
addr.sin_port = 0
_ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(silent, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
listen(silent, 4)
var len = socklen_t(MemoryLayout<sockaddr_in>.size)
_ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(silent, $0, &len) } }
let port = Int(UInt16(bigEndian: addr.sin_port))
DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
    let t0 = Date()
    expect(BrowserFetch.shared.fetch("http://127.0.0.1:\(port)/a", headers: [:], timeout: 2) == nil, "a silent server is nil")
    let took = Date().timeIntervalSince(t0)
    expect(took >= 1.8 && took < 3.5, "the timeout did not bound the fetch: \(took)")
    done()
}
DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
    let t0 = Date()
    expect(BrowserFetch.shared.fetch("http://127.0.0.1:\(port)/b", headers: [:], timeout: 1, queueWait: 0.5) == nil, "a fetch queued past its queue wait is nil")
    let took = Date().timeIntervalSince(t0)
    expect(took >= 0.45 && took < 0.95, "a queued fetch did not give up at its queue wait: \(took)")
    done()
}

// A check page that moves on by itself (a meta refresh, as a passed check reloads) gives the page behind it,
// with its status and final URL. One tiny HTTP server answers both paths.
let server = socket(AF_INET, SOCK_STREAM, 0)
var on: Int32 = 1
setsockopt(server, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
var saddr = sockaddr_in()
saddr.sin_family = sa_family_t(AF_INET)
saddr.sin_addr.s_addr = inet_addr("127.0.0.1")
_ = withUnsafePointer(to: &saddr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
listen(server, 8)
var slen = socklen_t(MemoryLayout<sockaddr_in>.size)
_ = withUnsafeMutablePointer(to: &saddr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(server, $0, &slen) } }
let sport = Int(UInt16(bigEndian: saddr.sin_port))
Thread.detachNewThread {
    while true {
        let c = accept(server, nil, nil)
        if c < 0 { return }
        // One thread per connection: WebKit may open a spare connection and send nothing on it, which must not
        // hold up the next request (it did: a flaky "lost its status").
        Thread.detachNewThread {
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = read(c, &buf, buf.count)
        let head = String(decoding: buf.prefix(max(0, n)), as: UTF8.self)
        let body: String, status: String
        if head.hasPrefix("GET /once") {
            // the page for a navigation, an empty 200 for the script's re-read (Accept: */*)
            (status, body) = ("200 OK", head.contains("Accept: text/html") ? "<html><body>dom page</body></html>" : "")
        } else if head.hasPrefix("GET /amp") {
            // as the server sends it: a plain & in the href, which the serialised DOM would write as &amp;
            (status, body) = ("200 OK", "<html><body><a href=\"magnet:?xt=urn:btih:abc&dn=x&tr=y\">m</a></body></html>")
        } else if head.hasPrefix("GET /ok") {
            (status, body) = ("200 OK", "<html><head><title>rows</title></head><body>row one</body></html>")
        } else {
            (status, body) = ("503 Service Unavailable", "<html><head><title>Just a moment...</title><meta http-equiv=\"refresh\" content=\"1;url=/ok\"></head><body></body></html>")
        }
        let reply = "HTTP/1.1 \(status)\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        _ = reply.withCString { write(c, $0, strlen($0)) }
        close(c)
        }
    }
}
DispatchQueue.global().asyncAfter(deadline: .now() + 3.5) {
    let page = BrowserFetch.shared.fetch("http://127.0.0.1:\(sport)/check", headers: ["Accept": "text/html"], timeout: 8)
    expect(page?.status == 200, "the page behind the check lost its status: \(String(describing: page?.status))")
    expect(page?.text.contains("row one") == true, "the page behind the check was not returned")
    expect(page?.url == "http://127.0.0.1:\(sport)/ok", "the final URL is not the one after the check: \(String(describing: page?.url))")
    let plain = BrowserFetch.shared.fetch("http://127.0.0.1:\(sport)/ok", headers: [:], timeout: 8)
    expect(plain?.text.contains("row one") == true && plain?.status == 200, "a plain page was not returned")
    let raw = BrowserFetch.shared.fetch("http://127.0.0.1:\(sport)/amp", headers: [:], timeout: 8)
    expect(raw?.text.contains("btih:abc&dn=x&tr=y") == true, "the page is the source as sent, not the serialised DOM")

    let once = BrowserFetch.shared.fetch("http://127.0.0.1:\(sport)/once", headers: [:], timeout: 8)
    expect(once?.text.contains("dom page") == true && once?.status == 200, "an empty re-read lost the page: keep the rendered DOM")

    // A queued fetch's timeout starts at its own load: queued behind a 2 s fetch, a 1 s fetch still gets its page.
    DispatchQueue.global().async { _ = BrowserFetch.shared.fetch("http://127.0.0.1:\(port)/c", headers: [:], timeout: 2) }
    Thread.sleep(forTimeInterval: 0.3)
    let t0 = Date()
    let queued = BrowserFetch.shared.fetch("http://127.0.0.1:\(sport)/ok", headers: [:], timeout: 1)
    let took = Date().timeIntervalSince(t0)
    expect(queued?.text.contains("row one") == true, "a queued fetch lost its page to the wait: \(took)")
    expect(took >= 1.5, "the queued fetch did not wait for the first: \(took)")
    done()
}

expect(BrowserFetch.sourcePage(status: 200, text: "rows", url: "", fallbackURL: "f") == BrowserFetch.Page(status: 200, text: "rows", url: "f"),
       "a re-read without a URL keeps the page's own")
expect(BrowserFetch.sourcePage(status: 200, text: "rows", url: "u", fallbackURL: "f")?.url == "u", "the re-read's final URL wins")
expect(BrowserFetch.sourcePage(status: 403, text: "rows", url: "u", fallbackURL: "f") == nil, "an error status is no page")
expect(BrowserFetch.sourcePage(status: 0, text: "", url: "", fallbackURL: "f") == nil, "a failed re-read is no page")
expect(BrowserFetch.sourcePage(status: 200, text: "", url: "u", fallbackURL: "f") == nil, "an empty body is no page")
expect(BrowserFetch.sourcePage(status: 200, text: "window._cf_chl_opt={}", url: "u", fallbackURL: "f") == nil, "a re-read that is a check is no page")
expect(BrowserFetch.source.contains("location.href") && !BrowserFetch.source.contains(".click") && !BrowserFetch.source.contains("dispatchEvent"),
       "the re-read only requests the page's own URL")

let end = Date().addingTimeInterval(30)
while count() < 4 && Date() < end {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
expect(count() == 4, "the fetches did not all finish")
print("PASS: browser fetch verdicts, refusals, failed load, timeout, queue, check page then page (#914)")
}
}

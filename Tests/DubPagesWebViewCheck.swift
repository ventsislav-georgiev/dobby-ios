import AppKit
import Foundation
import Network
import WebKit

// #1066: a dub's web player pages in a real WKWebView, on invented pages of a loopback server. The shipped rules refuse
// loopback, so the site's own port is let through by one rule put after them; a second port stands for the home network.
// Each refusal is run once more without the rules or in a way that must arrive, so that it cannot pass by itself.
//
// macOS only: `run-checks.sh` skips it elsewhere, like the other WebView checks.

/// Answers GETs from `pages` and keeps what was asked.
private final class Site {
    private let listener = try! NWListener(using: .tcp)
    private let queue = DispatchQueue(label: "site")
    private let lock = NSLock()
    private var asked: [String] = []
    var pages: [String: (Int, String)] = [:]

    init() {
        let up = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { up.signal() } }
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.start(queue: self.queue)
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let head = String(decoding: data ?? Data(), as: UTF8.self)
                let path = head.components(separatedBy: " ").dropFirst().first ?? ""
                self.lock.withLock { self.asked.append(head) }
                let (status, body) = self.pages[path] ?? (200, "")
                let more = status == 302 ? "Location: \(body)\r\n" : ""
                let answer = "HTTP/1.1 \(status) X\r\n\(more)Content-Type: text/html\r\nSet-Cookie: seen=1\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                c.send(content: Data(answer.utf8), completion: .contentProcessed { _ in c.cancel() })
            }
        }
        listener.start(queue: queue)
        up.wait()
    }

    var port: UInt16 { listener.port!.rawValue }
    var heads: [String] { lock.withLock { asked } }
    func got(_ path: String) -> String? { heads.last { $0.hasPrefix("GET \(path) ") } }
}

@main
@MainActor
enum DubPagesWebViewCheck {
    private static var failures = 0

    private static func check(_ condition: Bool, _ label: String) {
        print("\(condition ? "ok  " : "FAIL") \(label)")
        if !condition { failures += 1 }
    }

    private static func pump(_ seconds: TimeInterval, _ ready: () -> Bool = { false }) {
        let deadline = Date().addingTimeInterval(seconds)
        while !ready() && Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02)) }
    }

    static func main() {
        _ = NSApplication.shared
        requests()
        addresses()
        page()
        model()
        if failures > 0 { print("FAIL: \(failures) dub page check(s) (#1066)"); exit(1) }
        print("PASS: a dub's web player page stays on its host, reaches nothing at home, opens no window and shares nothing with the app (#1066)")
    }

    private static func requests() {
        func json(_ pages: String, _ referrer: String = "https://site.example.test/12-x.html") -> String {
            "{\"pages\":[\(pages)],\"referrer\":\"\(referrer)\",\"hint\":{\"next\":\"N\",\"last\":\"L\"},\"own\":true,\"runtime\":90}"
        }
        let page = "\"https://site.example.test/p?x=1\""
        let good = DubPages.Request(json: json(page + "," + page))
        check(good?.pages.count == 2 && good?.referrer == "https://site.example.test/12-x.html" && good?.next == "N" && good?.last == "L", "the page's request is read")
        for bad in ["", "{}", json(""), json("\"http://site.example.test/p\""), json("\"file:///etc/hosts\""), json(page, "x"),
                    json(Array(repeating: page, count: 11).joined(separator: ","))] {
            check(DubPages.Request(json: bad) == nil, "refused: \(bad.prefix(60))")
        }
    }

    /// The rules' patterns on addresses in the form WebKit matches.
    private static func addresses() {
        let list = try! JSONSerialization.jsonObject(with: Data(DubPage.rules.utf8)) as! [[String: [String: String]]]
        func blocked(_ url: String) -> Bool {
            list.contains { url.range(of: $0["trigger"]!["url-filter"]!, options: [.regularExpression, .caseInsensitive]) != nil }
        }
        for url in ["http://site.example.test/", "ws://site.example.test/", "https://10.0.0.1/", "https://127.0.0.1:8443/x", "https://192.168.1.5/",
                    "wss://192.168.1.5/", "https://172.16.0.1/", "https://172.31.9.9/", "https://169.254.1.1/", "https://100.64.0.1/", "https://100.127.0.1/",
                    "https://0.0.0.0/", "https://239.1.1.1/", "https://255.255.255.255/", "https://[::1]/", "https://[fe80::1]:443/", "https://router/", "https://nas:8443/x",
                    "https://localhost./", "https://box.local/", "https://box.local.:8443/", "https://tv.home.arpa/", "https://a.internal/", "https://u:p@192.168.1.5/"] {
            check(blocked(url), "blocked \(url)")
        }
        for url in ["https://site.example.test/p?to=http://192.168.1.5/", "wss://site.example.test/", "https://172.15.0.1/", "https://172.32.0.1/", "https://100.63.0.1/",
                    "https://100.128.0.1/", "https://192.169.1.1/", "https://8.8.8.8/", "https://10.example.test/", "https://local.example.test/", "https://localhosts.example.test/",
                    "https://site.example.test:8443/a@b", "data:text/html,x", "about:blank"] {
            check(!blocked(url), "open \(url)")
        }
    }

    private static func page() {
        let site = Site(), home = Site()
        let at = "http://127.0.0.1:\(site.port)", there = "http://127.0.0.1:\(home.port)"
        // Asks for all it should not get, then says that it got to the end.
        site.pages["/p"] = (200, """
            <body><iframe src="/frame"></iframe><iframe src="\(there)/frame"></iframe><img src="\(there)/img">
            <script>
              var bridge = !!(window.Dobby || (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dobby));
              fetch('/said?bridge=' + bridge + '&cookie=' + (document.cookie || 'none') + '&referrer=' + document.referrer);
              fetch('\(there)/fetch', { mode: 'no-cors' }).catch(function () {});
              try { new WebSocket('ws://127.0.0.1:\(home.port)/socket'); } catch (e) {}
              var w = window.open('/popup'); alert('x');
              var a = document.createElement('a'); a.href = '/blank'; a.target = '_blank'; document.body.append(a); a.click();
              var f = document.createElement('iframe'); f.src = 'other-app://x'; document.body.append(f);
              setTimeout(function () { fetch('/end?window=' + !!w); location.href = 'http://localhost:\(site.port)/away'; }, 700);
            </script></body>
            """)
        site.pages["/frame"] = (200, "<script>fetch('/framed');</script>")
        site.pages["/gone"] = (404, "no")
        site.pages["/holds"] = (200, "<iframe src='/gone'></iframe>")
        site.pages["/redirects"] = (302, "http://localhost:\(site.port)/away")
        func rules(_ shipped: Bool) -> String {
            var list = shipped ? try! JSONSerialization.jsonObject(with: Data(DubPage.rules.utf8)) as! [Any] : []
            for own in ["127\\.0\\.0\\.1", "localhost"] {
                list.append(["trigger": ["url-filter": "^http://\(own):\(site.port)/"], "action": ["type": "ignore-previous-rules"]])
            }
            return String(decoding: try! JSONSerialization.data(withJSONObject: list), as: UTF8.self)
        }
        func open(_ path: String, shipped: Bool = true, _ seconds: TimeInterval = 10, until: @escaping () -> Bool) -> (page: DubPage, failed: Bool) {
            var failed = false
            let page = DubPage(url: URL(string: at + path)!, referrer: "https://site.example.test/12-x.html", rules: rules(shipped)) { failed = true }
            page.webView.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
            pump(seconds) { failed || until() }
            pump(1)
            return (page, failed)
        }

        let first = open("/p") { site.got("/end?window=false") != nil }
        check(!first.failed && site.got("/framed") != nil, "the page and its player's frame load and run")
        check(site.got("/p")?.contains("Referer: https://site.example.test/12-x.html\r\n") == true, "the page is asked for with its Referer")
        check(site.got("/p")?.contains("Dobby") == false, "WebKit's own user agent, without Dobby's name")
        check(site.heads.contains { $0.contains("/said?bridge=false&cookie=") }, "no bridge in the page")
        check(site.got("/end?window=false") != nil && site.got("/popup") == nil && site.got("/blank") == nil, "no window opens and no dialog stops the page")
        check(site.got("/away") == nil && first.page.webView.url?.path == "/p", "the top page does not leave its host")
        check(home.heads.isEmpty, "nothing reaches the home network (\(home.heads.count) requests)")
        first.page.close()
        pump(0.5)
        check(first.page.webView.url?.absoluteString == "about:blank", "a closed page is gone at once")

        _ = open("/p", shipped: false) { home.heads.count >= 4 }
        for path in ["/frame", "/img", "/fetch", "/socket"] { check(home.got(path) != nil, "without the rules \(path) does reach it") }
        check(site.heads.filter { $0.hasPrefix("GET /p ") }.count == 2 && site.got("/p")?.contains("Cookie:") == false, "the next page starts without the last one's cookies")

        check(open("/gone") { false }.failed, "a page with an error status is a failure")
        check(open("/holds") { false }.failed, "so is an error in the player's frame")
        check(open("/redirects", 5) { false }.failed && site.got("/away") == nil, "a page that only redirects elsewhere is one, and is not followed")
        check(open("/p?", until: { site.got("/p?") != nil }).failed == false, "a page that loads is none")
        var broken = false
        let none = DubPage(url: URL(string: at + "/never")!, referrer: "", rules: "x") { broken = true }
        pump(5) { broken }
        check(broken && site.got("/never") == nil && none.webView.url == nil, "without its rules a page does not load")
    }

    private static func model() {
        let url = URL(string: "https://site.example.test/p")!, model = DubPages()
        var closed = 0
        model.onClose = { closed += 1 }
        model.close()
        check(closed == 0, "closing nothing does nothing")
        model.open(.init(pages: [url, url], referrer: "", next: "N", last: "L"))
        model.fail(1)
        check(!model.failed && model.hasNext, "another page's failure does not count")
        model.fail(0)
        check(model.failed && model.index == 0, "a failed page waits for the person")
        model.next()
        model.fail(0)
        check(model.index == 1 && !model.failed && !model.hasNext, "the next player opens, and a late word of the last one is not its own")
        model.next()
        check(model.index == 1, "there is none after the last")
        model.open(.init(pages: [url], referrer: "", next: "", last: ""))
        check(model.request?.pages.count == 2, "a second request does not replace the open one")
        model.close(); model.close()
        check(model.request == nil && closed == 1, "closed once")
    }
}

import AppKit
import WebKit

// #1172: the page's own measuring (dobby js/00-speed.js) in a real WKWebView, through the app's bridge: window.dobbySpeed is
// there before the page's scripts, a key's own time counts, a blocked thread shows, and a press that does nothing is one.
// The argument is the page's js folder. The keys go to this process's web view only. macOS only.
@main
@MainActor
enum SpeedWebViewCheck {
    final class Inbox: NSObject, WKScriptMessageHandler {
        var items: [[String: Any]] = []
        var skins: [String] = []
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            guard let b = m.body as? [String: Any], b["action"] as? String == "speed", let p = b["payload"] as? [String: Any],
                  let json = p["items"] as? String, let a = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else { return }
            items += a
            skins.append(p["skin"] as? String ?? "")
        }
    }

    static func check(_ ok: Bool, _ what: String, line: UInt = #line) {
        guard ok else {
            FileHandle.standardError.write(Data("FAIL (line \(line)): \(what) (#1172)\n".utf8))
            exit(1)
        }
    }
    static func pump(_ s: TimeInterval, _ ready: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(s)
        while !ready(), Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let speed = try! String(contentsOfFile: CommandLine.arguments[1] + "/00-speed.js", encoding: .utf8)
        // Left: answers after 40 ms. Right: the thread is blocked 200 ms first. Return: a loading sign at once, its content
        // after 400 ms. Up: nothing. Down: an element in a faded-out parent changes, which nobody sees.
        let html = """
        <!DOCTYPE html><html data-skin="invented"><head><script>\(speed)</script><script>
        var currentMode = 'home', router = { current: function () { return 'home'; } }, n = 0;
        document.addEventListener('keydown', function (e) {
          var box = document.getElementById('box'), list = document.getElementById('list');
          if (e.key === 'ArrowLeft') setTimeout(function () { box.textContent = 'left ' + (++n); }, 40);
          if (e.key === 'ArrowRight') { var t = performance.now(); while (performance.now() - t < 200) {} box.textContent = 'right ' + (++n); }
          if (e.key === 'ArrowDown') document.getElementById('hidden').textContent = 'down ' + (++n);
          if (e.key === 'Enter') { list.innerHTML = '<div class="loading-spinner">.</div>'; setTimeout(function () { list.innerHTML = '<p>invented</p>'; }, 400); }
        });
        </script></head><body><div id="box">box</div><div id="list"></div><div style="opacity:0"><span id="hidden">x</span></div></body></html>
        """
        let inbox = Inbox(), config = WKWebViewConfiguration()
        config.userContentController.add(inbox, name: AppConfig.bridgeName)
        config.userContentController.addUserScript(BridgeInjection.userScript())
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 200), configuration: config)
        let window = NSWindow(contentRect: web.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = web
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        // WebKit stops the frames of a covered window; this one is never to come to the front.
        let covered = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if web.responds(to: covered) {
            typealias Set = @convention(c) (NSObject, Selector, Bool) -> Void
            unsafeBitCast(web.method(for: covered), to: Set.self)(web, covered, false)
        }
        window.orderFrontRegardless()
        web.loadHTMLString(html, baseURL: URL(string: "https://shell-origin.example"))
        pump(10) { !web.isLoading }
        var frames = false
        web.callAsyncJavaScript("await new Promise(function (r) { requestAnimationFrame(function () { setTimeout(r, 0); }); }); return true;",
                                in: nil, in: .page) { if case .success = $0 { frames = true } }   // as WebBridge.pageDrawn asks
        pump(5) { frames }
        guard frames else { return print("SKIP: this Mac draws no frames now (its display sleeps or is locked) (#1172)") }

        func press(_ code: UInt16, _ c: Int, ago: TimeInterval = 0, wait: TimeInterval) {
            let s = String(UnicodeScalar(UInt32(c))!)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime - ago,
                                         windowNumber: window.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code)!
                if type == .keyDown { web.keyDown(with: e) } else { web.keyUp(with: e) }
            }
            pump(wait)
        }
        window.makeFirstResponder(web)
        press(123, NSLeftArrowFunctionKey, wait: 0.7)
        press(123, NSLeftArrowFunctionKey, ago: 0.3, wait: 0.7)
        press(124, NSRightArrowFunctionKey, wait: 0.9)
        press(36, 13, wait: 1.2)
        press(126, NSUpArrowFunctionKey, wait: 1.5)
        press(125, NSDownArrowFunctionKey, wait: 1.5)
        web.evaluateJavaScript("window.dispatchEvent(new Event('pagehide'))")
        pump(3) { !inbox.items.isEmpty }
        let got = inbox.items
        print("in WebKit: " + got.map { i in ["a", "first", "done", "stuck", "block", "none", "f"].map { "\($0)=\(i[$0].map { "\($0)".filter { !$0.isWhitespace } } ?? "-")" }.joined(separator: " ") }.joined(separator: "\n           "))
        check(got.count == 6 && got.map { $0["a"] as? String } == ["left", "left", "right", "ok", "up", "down"], "six presses by their names: \(got.count)")
        check(inbox.skins == ["invented"], "with the page's skin")
        func ms(_ i: Int, _ key: String) -> Int { (got[i][key] as? NSNumber)?.intValue ?? -1 }
        check((40...200).contains(ms(0, "first")) && ms(0, "done") == ms(0, "first"), "40 ms and a frame or two: \(ms(0, "first"))")
        check((340...500).contains(ms(1, "first")), "a key that waited 300 ms counts from its own time: \(ms(1, "first"))")
        check((200...400).contains(ms(2, "first")) && ms(2, "block") >= 150, "a blocked thread: \(ms(2, "first")), \(ms(2, "block"))")
        check(ms(3, "first") < 150 && (400...650).contains(ms(3, "done")) && ms(3, "stuck") >= 250, "a loading sign first, then the list: \(got[3])")
        for i in [4, 5] { check((got[i]["none"] as? Bool) == true && ms(i, "first") == -1, "nothing anyone sees: \(got[i])") }
        for i in 0..<4 {
            let f = got[i]["f"] as? [Int] ?? []
            check(f.count == 3 && f[0] >= 10 && f[1] <= f[0], "its frames: \(f)")
        }
        print("PASS: js/00-speed.js measures in WebKit through the app's bridge (#1172)")
    }
}

import Foundation
import JavaScriptCore

/// #695: a Siri or Share to Dobby command reaches the page exactly once. The shipped VoiceCommandQueue
/// with a fake `deliver` whose answers the check controls, and the shipped page call run in JavaScriptCore.
@main
enum VoiceCommandQueueCheck {
    static var failures = 0

    static func expect(_ ok: Bool, _ what: String) {
        if !ok {
            failures += 1
            FileHandle.standardError.write("FAIL: \(what) (#695)\n".data(using: .utf8)!)
        }
    }

    /// One page: records what it was handed and keeps each answer until the check gives it.
    @MainActor
    final class Page {
        var got: [String] = []
        var acks: [(Bool) -> Void] = []
        func deliver(_ command: [String: Any], _ ack: @escaping @MainActor (Bool) -> Void) {
            got.append(command["videoId"] as? String ?? "?")
            acks.append { ack($0) }
        }
        func answer(_ ran: Bool) {
            guard !acks.isEmpty else { return expect(false, "answer with nothing handed over") }
            acks.removeFirst()(ran)
        }
    }

    @MainActor
    static func main() {
        // Cold launch: held until the first ready, then handed over once.
        do {
            let q = VoiceCommandQueue(), page = Page()
            q.send(["videoId": "a"])
            expect(page.got.isEmpty, "cold launch: nothing is handed over before ready")
            q.ready(deliver: page.deliver)
            expect(page.got == ["a"], "cold launch: the first ready hands the held command over, got \(page.got)")
            page.answer(true)
            q.ready(deliver: page.deliver)
            expect(page.got == ["a"], "an acknowledged command is never handed over again, got \(page.got)")
        }
        // Ready page: delivered at once; ack true clears it.
        do {
            let q = VoiceCommandQueue(), page = Page()
            q.ready(deliver: page.deliver)
            q.send(["videoId": "a"])
            expect(page.got == ["a"], "ready page: sent at once, got \(page.got)")
            page.answer(true)
            q.send(["videoId": "b"])
            page.answer(true)
            q.ready(deliver: page.deliver)
            expect(page.got == ["a", "b"], "ready page: each command once, got \(page.got)")
        }
        // Dead page (the browser share): the answer is false, the command is held, the next send does
        // not go to the dead page, and the reload's ready hands it over exactly once.
        do {
            let q = VoiceCommandQueue(), dead = Page(), fresh = Page()
            q.ready(deliver: dead.deliver)
            q.send(["videoId": "a"])
            dead.answer(false)
            expect(dead.got == ["a"], "dead page: tried once, got \(dead.got)")
            q.ready(deliver: fresh.deliver)
            expect(fresh.got == ["a"], "dead page: the next ready delivers the held command, got \(fresh.got)")
            fresh.answer(true)
            q.ready(deliver: fresh.deliver)
            expect(fresh.got == ["a"], "dead page: delivered once, got \(fresh.got)")
        }
        // A newer send replaces the held one: only the latest plays.
        do {
            let q = VoiceCommandQueue(), dead = Page(), fresh = Page()
            q.ready(deliver: dead.deliver)
            q.send(["videoId": "a"])
            dead.answer(false)
            q.send(["videoId": "b"])
            expect(dead.got == ["a"], "after a failed answer nothing goes to that page, got \(dead.got)")
            q.ready(deliver: fresh.deliver)
            expect(fresh.got == ["b"], "a newer send replaces the held one, got \(fresh.got)")
        }
        // Shell reload: pageGone holds commands until the new page's ready.
        do {
            let q = VoiceCommandQueue(), old = Page(), fresh = Page()
            q.ready(deliver: old.deliver)
            q.pageGone()
            q.send(["videoId": "a"])
            expect(old.got.isEmpty, "during a reload nothing goes to the old page, got \(old.got)")
            q.ready(deliver: fresh.deliver)
            fresh.answer(true)
            expect(fresh.got == ["a"], "the reload's ready hands it over, got \(fresh.got)")
        }
        // A ready while the answer is still out: not handed over twice; a late true clears it,
        // a late false hands it to the new page.
        do {
            let q = VoiceCommandQueue(), old = Page(), fresh = Page()
            q.ready(deliver: old.deliver)
            q.send(["videoId": "a"])
            q.ready(deliver: fresh.deliver)
            expect(fresh.got.isEmpty, "in flight: a ready does not hand it over a second time")
            old.answer(true)
            q.ready(deliver: fresh.deliver)
            expect(fresh.got.isEmpty, "in flight: a late true clears it, got \(fresh.got)")

            let q2 = VoiceCommandQueue(), old2 = Page(), fresh2 = Page()
            q2.ready(deliver: old2.deliver)
            q2.send(["videoId": "a"])
            q2.ready(deliver: fresh2.deliver)
            old2.answer(false)
            expect(fresh2.got == ["a"], "in flight: a late false hands it to the page that became ready, got \(fresh2.got)")
        }
        // A newer send while the older answer is out: the older false does not drop the newer.
        do {
            let q = VoiceCommandQueue(), page = Page()
            q.ready(deliver: page.deliver)
            q.send(["videoId": "a"])
            q.send(["videoId": "b"])
            page.answer(false)   // a
            page.answer(true)    // b
            q.ready(deliver: page.deliver)
            expect(page.got == ["a", "b"], "the newer command's own answer decides, got \(page.got)")
        }
        // The page call: true only when the handler ran.
        do {
            let ctx = JSContext()!
            ctx.evaluateScript("var window = this; var ran = [];")
            let call = VoiceCommandQueue.js("{\"action\":\"playVideo\",\"videoId\":\"a\"}")
            expect(ctx.evaluateScript(call).toBool() == false && ctx.exception == nil, "no handler: the call answers false")
            ctx.evaluateScript("window.dobbyNativeVoiceCommand = function (c) { ran.push(c.videoId); };")
            expect(ctx.evaluateScript(call).toBool() == true, "handler: the call answers true")
            expect(ctx.evaluateScript("ran.join(',')").toString() == "a", "handler: it got the command")
            ctx.evaluateScript("window.dobbyNativeVoiceCommand = function () { throw new Error('x'); };")
            expect(ctx.evaluateScript(call).toBool() == true && ctx.exception == nil, "a throwing handler still ran: true")
            ctx.evaluateScript("window.dobbyNativeVoiceCommand = 1;")
            expect(ctx.evaluateScript(call).toBool() == false, "a non-function: false")
        }
        if failures > 0 { exit(1) }
        print("PASS: voice commands reach the page once: held until a ready page acknowledges, a failed answer waits for the next ready, the latest replaces a held one, pageGone holds during a reload (#695)")
    }
}

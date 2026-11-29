import Foundation

/// A Siri (or Share to Dobby) command waiting for the web app to run it.
///
/// App Intents and URL opens run inside the app process, but they can fire before (or while)
/// the WKWebView finishes loading, or while its WebContent process is dead: iOS kills it while
/// the app sits in the background and WebKit often notices only when the app is used again, after
/// the command was sent. So a command stays here until the page acknowledges it ran (#695).
/// `deliver` hands it to the page and reports whether the page's handler ran; anything else
/// keeps the command and waits for the page's next `commandsReady`. Only the latest command matters, and an
/// acknowledged one is never handed over again.
@MainActor
final class VoiceCommandQueue {
    static let shared = VoiceCommandQueue()

    typealias Deliver = @MainActor (_ command: [String: Any], _ ack: @escaping @MainActor (Bool) -> Void) -> Void

    private var pending: (id: Int, command: [String: Any])?
    private var nextId = 0
    /// The pending command's id while its delivery waits for the page's answer: not handed over twice.
    private var inFlight: Int?
    /// Set on the page's `commandsReady` (DOMContentLoaded), dropped when the page goes away or fails to acknowledge.
    private var deliver: Deliver?
    /// Bumped on every `ready(deliver:)` and `pageGone`: a failed answer from an older page must not drop a newer page's `deliver`.
    private var epoch = 0

    func send(_ command: [String: Any]) {
        nextId += 1
        pending = (nextId, command)   // only the latest matters; a queue of stale plays helps nobody
        attempt()
    }

    /// The web app reported `commandsReady` (DOMContentLoaded, its scripts ran): it can run commands now.
    func ready(deliver: @escaping Deliver) {
        self.deliver = deliver
        epoch += 1
        attempt()
    }

    /// The page is going away (shell (re)load, WebContent process gone): hold commands until the next `commandsReady`.
    func pageGone() {
        deliver = nil
        epoch += 1
    }

    /// The page call for one command (JSON): true only when the page's handler ran (a throw inside it
    /// still ran it, so it is not handed over again), false when the page has no handler yet.
    nonisolated static func js(_ json: String) -> String {
        "(function(){var f=window.dobbyNativeVoiceCommand;if(typeof f!=='function')return false;"
            + "try{f(\(json))}catch(e){}return true})()"
    }

    private func attempt() {
        guard let pending, inFlight != pending.id, let deliver else { return }
        let id = pending.id
        inFlight = id
        let sentEpoch = epoch
        deliver(pending.command) { [weak self] ran in
            guard let self else { return }
            if self.inFlight == id { self.inFlight = nil }
            guard self.pending?.id == id else { return }   // a newer command replaced it; its own answer decides
            if ran {
                self.pending = nil
            } else if self.epoch == sentEpoch {
                self.deliver = nil   // that page could not run it; the next `commandsReady` flushes it
            } else {
                self.attempt()       // a new page became ready meanwhile: hand it over there
            }
        }
    }
}

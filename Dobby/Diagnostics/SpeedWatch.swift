import Combine
import Foundation

/// #1172: from a press the app itself handles to what the viewer sees, the APK's PlayerSpeed and SpeedMeter (#1169), and the
/// app's own start and return. The player's methods say what a press did (`act`, `seek`); a key they say nothing about keeps
/// its name. Frames come from a display link that runs from a press to done plus `tailMs`; at rest nothing runs.
/// Times are ms of uptime. Main thread; the numbers are handed on to PlayLog's queue.
@MainActor
final class SpeedWatch {
    static let tailMs = 300.0, limitMs = 10_000.0, silentMs = 1000.0
    /// A tap's action comes after its touch: a single tap waits for a second one.
    static let tapMs = 600.0
    /// Older than this, an end is not this press's.
    static let handoffMs = 60_000.0
    /// A longer way from the process's start to the page: the system started it earlier, for its own reasons.
    static let coldMs = 10_000.0

    struct Env {
        var now: () -> Double
        /// At the end of this turn of the main thread.
        var later: (@escaping @MainActor () -> Void) -> Void
        var frames: (_ on: Bool) -> Void
        var add: (SpeedDay.Item) -> Void
    }

    /// Calls back once the page has drawn a frame and answers; never when it does not.
    var pageDrawn: (@escaping @MainActor () -> Void) -> Void = { _ in }
    /// The picture moves at the place of the last seek.
    var picture: () -> Bool = { true }

    private struct Press {
        var act: String?          // the first word of the player's methods holds
        let key: String
        let at: Double, from: Double
        var to = 0.0
        var seek = false, landed = false
        var first: Double?
        var block = 0.0
    }

    /// Back or Next: pressed in the player, done on the page or at the next picture.
    private struct Handoff { let act: String, id: Int; let at: Double; var first: Double? }

    private let env: Env
    private var routing: Press?
    private var cur: Press?
    private var handoff: Handoff?
    private var tapAt: Double?
    private var count = 0
    private var start: (act: String, at: Double, first: Double?)?
    private var gone = 0   // times the app went to the back: what was asked before is void

    // the frames since the link began
    private var running = false
    private var endAt = 0.0, linkAt = 0.0
    private var last: (at: Double, period: Double)?
    private var n = 0, late = 0, longest = 0.0

    init(env: Env) { self.env = env }

    // MARK: presses

    /// A key through the player's router; the answer is the router's. `changes` fires when something will be drawn anew.
    func key(_ name: String, at: Double, held: Bool = false, changes: ObservableObjectPublisher, route: () -> Bool) -> Bool {
        routed()   // a tap of the same turn
        routing = press(name + (held ? "+" : ""), at)
        var drew = false
        let c = changes.sink { drew = true }
        let handled = route()
        c.cancel()
        if handled { routed(drew: drew) } else { routing = nil }
        return handled
    }

    private func press(_ key: String, _ at: Double) -> Press {
        let now = env.now()
        return Press(key: key, at: at > now - Self.handoffMs && at <= now ? at : now, from: now)
    }

    /// A finger or the mouse button went up.
    func tapped(at: Double) { tapAt = at }

    /// From the player's own methods: what this press does. Without a press just before it is not one.
    func act(_ name: String) {
        if routing == nil {
            guard let at = tapAt, env.now() - at <= Self.tapMs else { return }
            tapAt = nil
            routing = press(name, at)
            // The rest of the tap's work is part of it.
            env.later { [weak self] in self?.routed() }
        }
        if routing?.act == nil { routing?.act = name }
    }

    /// A seek is on its way to the player: done when the picture moves again. The answer goes back into `landed`.
    func seek() -> Int {
        act("seek")
        count += 1
        if routing?.act == "seek" { routing?.seek = true }
        return count
    }

    /// The player came to the place, or took no seek (`false`: there is no new picture to wait for).
    func landed(_ seek: Int, _ ok: Bool) {
        guard seek == count else { return }   // a later one took over
        func land(_ p: inout Press) { if ok { p.landed = true } else { p.seek = false } }
        if routing?.seek == true { land(&routing!) } else if cur?.seek == true { land(&cur!) }
    }

    private func routed(drew: Bool = true) {
        guard var p = routing else { return }
        routing = nil
        p.to = env.now()
        p.block = max(p.from - p.at, p.to - p.from)
        if let c = cur {
            cur = nil
            env.add(item(c) { $0.cut = true })
            endAt = p.to
        }
        guard p.act != nil || drew else { return env.add(item(p) { $0.none = true }) }
        if p.act == "close" || p.act == "next" {
            count += 1
            let id = count
            handoff = Handoff(act: p.act!, id: id, at: p.at)
            if p.act == "close" { pageDrawn { [weak self] in self?.ended(id) } }
        }
        cur = p
        // A link that fell silent (its window went) is made anew.
        guard !running || p.to - (last?.at ?? linkAt) > Self.silentMs else { return }
        running = true
        linkAt = p.to
        last = nil
        env.frames(true)
    }

    private func item(_ p: Press, _ also: (inout SpeedDay.Item) -> Void = { _ in }) -> SpeedDay.Item {
        var i = Self.item("player", (p.act ?? p.key) + (p.act != nil && p.key.hasSuffix("+") ? "+" : ""), nil, nil)
        i.block = Int64(p.block)
        also(&i)
        return i
    }

    private static func item(_ s: String, _ act: String, _ first: Double?, _ done: Double?) -> SpeedDay.Item {
        var i = SpeedDay.Item()
        (i.s, i.a) = (SpeedDay.screen(s), SpeedDay.act(act))
        if let first { i.first = Int64(first) }
        if let done {
            i.done = Int64(done)
            i.stuck = Int64(first.map { max($0, done - $0) } ?? done)
        }
        return i
    }

    // MARK: frames

    /// A turn of the display: what was drawn up to `at` is on screen at `next`.
    func frame(at: Double, next: Double) {
        guard running else { return }
        let now = env.now(), period = max(1, next - at)
        if let last {
            let took = at - last.at
            n += 1
            if took > 1.5 * max(period, last.period) { late += 1 }   // the display may change its rate
            longest = max(longest, took)
            if cur != nil, took > 25 { cur!.block = max(cur!.block, took) }
        }
        last = (at, period)
        if let p = cur {
            if p.first == nil, at >= p.to { shown(next - p.at) }
            else if p.first != nil, !p.seek || p.landed && picture() { done(now - p.at) }
            else if now - p.at >= Self.limitMs { done(now - p.at) }
        } else if now >= endAt + Self.tailMs {
            stop()
        }
    }

    private func shown(_ ms: Double) {
        cur?.first = ms
        guard let p = cur else { return }
        if handoff != nil, handoff?.at == p.at, p.act == handoff?.act {   // the screen that ends it counts it
            handoff?.first = ms
            cur = nil
            endAt = env.now()
        } else if !p.seek {
            done(ms)
        }
    }

    private func done(_ ms: Double) {
        guard let p = cur else { return }
        cur = nil
        endAt = env.now()
        var i = Self.item("player", item(p).a ?? "", p.first, max(p.first ?? 0, ms))
        i.block = Int64(p.block)
        env.add(i)
    }

    private func stop() {
        running = false
        env.frames(false)
        if n > 0 {
            var i = SpeedDay.Item()
            (i.s, i.press, i.frames, i.late, i.longest) = ("player", false, n, late, Int64(longest))
            env.add(i)
        }
        (n, late, longest) = (0, 0, 0)
    }

    // MARK: acts that end elsewhere

    private func ended(_ id: Int? = nil) {
        guard let h = handoff, id == nil || id == h.id else { return }
        handoff = nil
        let ms = env.now() - h.at
        if ms <= Self.handoffMs { env.add(Self.item("player", h.act, h.first, ms)) }
    }

    /// The first picture of a play. `sincePress`: from the press on the page, which counted that press itself.
    func opened(sincePress: Int64?) {
        if handoff?.act == "next" { ended() }
        guard let sincePress else { return }
        var i = Self.item("player", "open", nil, Double(sincePress))
        (i.press, i.stuck) = (false, -1)   // the play record judges the time
        env.add(i)
    }

    /// The web view is made. `process`: when the process began, nil when that says nothing (made ahead by the system).
    func started(process: Double?) {
        let now = env.now(), cold = process.map { now - $0 < Self.coldMs && $0 <= now } ?? false
        start = (cold ? "start:cold" : "start:warm", cold ? process! : now, nil)
        env.later { [weak self] in
            guard let self, let at = self.start?.at else { return }
            self.start?.first = self.env.now() - at   // the launch cover
        }
    }

    /// The page's first screen with its content.
    func startShown() {
        guard let s = start else { return }
        start = nil
        app(s.act, s.at, s.first)
    }

    func returned() { app("return", env.now(), nil) }

    private func app(_ act: String, _ at: Double, _ first: Double?) {
        let g = gone
        pageDrawn { [weak self] in
            guard let self, self.gone == g, self.env.now() - at <= Self.handoffMs else { return }
            var i = Self.item("app", act, first, self.env.now() - at)
            i.press = false   // the press was the system's
            self.env.add(i)
        }
    }

    /// The app goes to the back: no frame comes any more, and what still waits has no end that counts.
    func left() {
        gone += 1
        (routing, cur, handoff, start, tapAt) = (nil, nil, nil, nil, nil)
        if running { stop() }
    }
}

import Foundation

/// #1250: what is on now and next, as each channel's own pages say it for everybody. One GET in five minutes, a failed one
/// included; an actor, so never on the main thread. The titles are somebody else's text.
actor LiveProgramme {
    static let shared = LiveProgramme(get: LiveWeb.get)
    static let keep: TimeInterval = 5 * 60
    private static let mostComing = 16

    private let get: LiveStream.Get
    private var kept: [String: (at: Date, shows: [TvLane.Show])] = [:]
    private var reading: [String: Task<[TvLane.Show], Never>] = [:]

    init(get: @escaping LiveStream.Get) { self.get = get }

    /// In order, what was on before the first one included while it can still be on the screen. Empty: not known.
    func shows(_ c: TvLane.Channel, at wall: Date = Date()) async -> [TvLane.Show] {
        if let k = kept[c.id], abs(wall.timeIntervalSince(k.at)) < Self.keep { return k.shows }
        if let r = reading[c.id] { return await r.value }
        let get = get
        let read = Task.detached(priority: .utility) { () -> [TvLane.Show] in
            for guide in c.guides(wall) {
                guard let a = try? await get(guide, ""), a.status == 200 else { continue }
                if let all = TvLane.shows(c, a.text, at: wall) { return all }
            }
            return []
        }
        reading[c.id] = read
        let new = await read.value
        reading[c.id] = nil
        let before = new.first.flatMap { first in kept[c.id]?.shows.last { $0.from < first.from } }
        kept[c.id] = (wall, (before.map { [$0] } ?? []) + new)
        return kept[c.id]?.shows ?? []
    }

    /// What is on the screen at `date`, and after it.
    nonisolated static func on(_ shows: [TvLane.Show], at date: Date) -> (now: TvLane.Show?, next: TvLane.Show?) {
        let i = shows.lastIndex { $0.from <= date }
        let next = shows[(i.map { $0 + 1 } ?? 0)...].first
        let now = i.map { shows[$0] }.flatMap { $0.to.map { $0 > date } ?? true ? $0 : nil }
        return (now, next)
    }

    /// The page's JSON (window.dobbyTvNow), nil when nothing is known.
    nonisolated static func json(_ id: String, _ shows: [TvLane.Show], at wall: Date) -> String? {
        let (now, next) = on(shows, at: wall)
        guard let now else { return nil }
        var o: [String: Any] = ["now": now.title, "from": TvLane.clock(now.from)]
        if let to = now.to ?? next?.from { o["to"] = TvLane.clock(to) }
        if let next { (o["next"], o["nextFrom"]) = (next.title, TvLane.clock(next.from)) }
        let coming = shows.filter { $0.from > wall }.prefix(mostComing)
        if coming.count > 1 { o["coming"] = coming.map { [Int($0.from.timeIntervalSince1970 * 1000), TvLane.clock($0.from), $0.title] as [Any] } }
        return (try? JSONSerialization.data(withJSONObject: [id: o])).map { String(decoding: $0, as: UTF8.self) }
    }

    /// A call of the page with texts, each a JavaScript string that no content can leave.
    nonisolated static func script(_ name: String, _ texts: String...) -> String {
        let list = (try? JSONSerialization.data(withJSONObject: texts)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return "window.\(name) && window.\(name).apply(window, "
            + list.replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029") + ");"
    }
}

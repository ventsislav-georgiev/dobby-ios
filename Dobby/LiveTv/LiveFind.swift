import Foundation

/// #1250: one search for a channel's live stream: the address used a while ago, and only when that one is refused or dead the
/// channel's own page, once. The page is looked at and nothing else: the first live list with versions that its player asks for
/// is the answer, and the page is closed at once. Lists are read off the main thread.
@MainActor
final class LiveFind {
    /// The hidden page; `close` leaves nothing of it.
    @MainActor protocol Page: AnyObject { func close() }

    struct Times {
        var deadline = 20.0
        /// A list of one version waits this long for the page to ask for one that names several.
        var single = 2.0
    }

    /// The addresses used last, in memory only. An old one costs one refused request.
    static let keep: TimeInterval = 2 * 60 * 60
    private static var kept: [String: (stream: LiveStream, at: Date)] = [:]
    private static let mostLists = 12

    private let channel: TvLane.Channel
    private let get: LiveStream.Get
    private let times: Times
    private let open: (LiveFind) -> Page?
    private let done: (Result<LiveStream, LiveFailure>) -> Void
    private var page: Page?
    private var over = false
    private var asked = Set<URL>()
    private var single: LiveStream?
    private var tasks: [Task<Void, Never>] = []

    init(_ channel: TvLane.Channel, get: @escaping LiveStream.Get, times: Times = Times(), open: @escaping (LiveFind) -> Page?,
         done: @escaping (Result<LiveStream, LiveFailure>) -> Void) {
        (self.channel, self.get, self.times, self.open, self.done) = (channel, get, times, open, done)
    }

    /// `remembered` false: the address in memory has just failed, so only the page is asked.
    func start(remembered: Bool = true) {
        later(times.deadline) { $0.end(.failure(.none)) }
        let known = Self.kept[channel.id].flatMap { remembered && Date().timeIntervalSince($0.at) < Self.keep ? $0.stream : nil }
        let (channel, get) = (channel, get)
        guard known != nil || channel.printed else { openPage(); return }
        run {
            if let known, let good = try? await LiveStream.check(known.url, referrer: known.referrer, get: get) { return good }
            guard channel.printed else { return nil }
            do { return try await LiveStream.printed(channel.page, get: get) } catch LiveFailure.refused { throw LiveFailure.refused } catch { return nil }
        } then: { find, result in
            switch result {
            case .success(let good?): find.end(.success(good))
            case .success: find.openPage() // the page itself may still come, or say why not
            case .failure(let why): find.end(.failure(why)) // and the page is not opened after it
            }
        }
    }

    private func openPage() {
        Self.kept[channel.id] = nil
        page = open(self)
        if page == nil { end(.failure(.none)) }
    }

    /// A request of the page, which goes on as it was.
    func asked(_ url: URL, referrer: String) {
        guard !over, LiveStream.isList(url), asked.count < Self.mostLists, asked.insert(url).inserted else { return }
        let get = get
        run {
            do { return try await LiveStream.check(url, referrer: referrer, get: get) } catch LiveFailure.refused { throw LiveFailure.refused } catch { return nil } // the page asks again or for another
        } then: { find, result in
            switch result {
            case .success(let found?): find.listed(found)
            case .success: break
            case .failure(let why): find.end(.failure(why))
            }
        }
    }

    private func listed(_ found: LiveStream) {
        if !found.versions.isEmpty { end(.success(found)); return }
        guard single == nil else { return }
        single = found
        later(times.single) { $0.end(.success(found)) }
    }

    /// The page itself did not come. `status` 0: no answer at all.
    func pageFailed(_ status: Int) {
        end(.failure(status == 0 ? .offline : LiveStream.isRefusal(status) ? .refused : .none))
    }

    /// The player is left, or there is an answer: whatever comes later does nothing.
    func stop() {
        over = true
        tasks.forEach { $0.cancel() }
        tasks = []
        page?.close()
        page = nil
    }

    private func end(_ result: Result<LiveStream, LiveFailure>) {
        guard !over else { return }
        stop()
        if case .success(let s) = result { Self.kept[channel.id] = (s, Date()) }
        done(result)
    }

    private func run(_ work: @escaping @Sendable () async throws -> LiveStream?, then: @escaping @MainActor (LiveFind, Result<LiveStream?, LiveFailure>) -> Void) {
        tasks.append(Task { [weak self] in
            let result: Result<LiveStream?, LiveFailure> = await Task.detached(priority: .userInitiated) {
                do { return .success(try await work()) } catch { return .failure(error as? LiveFailure ?? .none) }
            }.value
            guard let self, !self.over else { return }
            then(self, result)
        })
    }

    private func later(_ seconds: Double, _ act: @escaping @MainActor (LiveFind) -> Void) {
        tasks.append(Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            guard let self, !self.over, !Task.isCancelled else { return }
            act(self)
        })
    }
}

/// When a play that stopped is looked for again, and when it is given up.
struct LiveRetry {
    /// Failures this close together are one trouble.
    static let apart: TimeInterval = 120
    /// A network that is gone is waited for this long.
    static let patience: TimeInterval = 90
    /// A picture that stands still this long is a failure.
    static let still: TimeInterval = 20
    /// This long: the smaller versions are let in.
    static let slow: TimeInterval = 4

    enum Step: Equatable {
        /// `remembered`: the same address may be good still.
        case again(remembered: Bool, after: TimeInterval)
        case end(LiveFailure)
    }

    private var failures: [Date] = []

    mutating func failed(_ why: LiveFailure, at now: Date) -> Step {
        failures = failures.filter { now.timeIntervalSince($0) < Self.apart } + [now]
        if why == .refused { return .end(.refused) }
        if why == .offline { return now.timeIntervalSince(failures[0]) < Self.patience ? .again(remembered: true, after: 5) : .end(.offline) }
        return failures.count < 3 ? .again(remembered: failures.count == 1, after: 0) : .end(why)
    }
}

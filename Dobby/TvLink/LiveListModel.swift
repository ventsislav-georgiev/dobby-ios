import Combine
import Foundation
import Network

/// #1088: asks the paired TVs for the live DJ's playlist while the app is in front, and sends the panel's
/// searches, additions and removals. One request at a time. It holds no player, audio session or lock screen.
@MainActor final class LiveListModel: ObservableObject {
    /// What the outside gives; LiveListCheck puts fakes here.
    struct Outside {
        /// The page's answer to LiveList.pageScript.
        var page: @MainActor () async -> Any?
        var anyPairing: () -> Bool = LiveList.anyPairing
        var resolve: (NWEndpoint) async -> TvLink.Address? = TvLink.resolve
        var store = TvLink.store
        /// LiveListCheck puts its TV in by hand and must not look for real ones.
        var browses = true
    }

    enum Mark { case adding, added }

    @Published private(set) var show: LiveList.Show?
    /// The panel. Closing it forgets the search.
    @Published var open = false {
        didSet {
            guard open != oldValue else { return }
            note = nil
            if open { poke() } else { forgetSearch() }
        }
    }
    /// The panel's short line: a refusal or a call without an answer.
    @Published private(set) var note: String?
    /// The set ended under an open panel.
    @Published private(set) var ended = false
    @Published private(set) var results: [LiveList.Found]?
    @Published private(set) var searching = false
    @Published private(set) var marks: [String: Mark] = [:]
    @Published private(set) var removing: Set<String> = []
    /// The page's interface language, so the texts are drawn again when it changes.
    @Published private(set) var language = ""

    var outside = Outside(page: { nil })
    /// The paired TVs in sight, by name. The browser fills it; LiveListCheck sets it.
    var tvs: [(name: String, endpoint: NWEndpoint)] = [] { didSet { poke() } }

    private var watch = LiveList.Watch() { didSet { if show != watch.show { show = watch.show } } }
    /// The TV whose list is shown.
    private var tv: String?
    /// Where each TV answered since the app came to the front, and the ones that then failed.
    private var places: [String: TvLink.Address] = [:]
    private var doubted: Set<String> = []
    private let browser = TvLinkBrowser()
    private var sight: AnyCancellable?
    private var loop: Task<Void, Never>?
    private var nap: Task<Void, Never>?
    private var poked = false
    private var last: Task<Void, Never>?
    private var searchTurn = 0

    // MARK: In front

    /// The app came to the front. Addresses are found again: the phone may be on another network now.
    func start() {
        guard loop == nil else { return }
        places = [:]
        doubted = []
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                if Task.isCancelled { return }
                await self?.rest()
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        sight = nil
        browser.stop()
    }

    private func rest() async {
        if !poked {
            let seconds = LiveList.wait(open: open)
            let sleep = Task<Void, Never> { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            nap = sleep
            await withTaskCancellationHandler { await sleep.value } onCancel: { sleep.cancel() }
        }
        poked = false
    }

    /// Ask now instead of at the next turn.
    private func poke() {
        poked = true
        nap?.cancel()
    }

    private func tick() async {
        let person = LiveList.person(await outside.page())
        if Task.isCancelled { return }
        guard let person, outside.anyPairing() else { return take(.notLive) }
        if !person.language.isEmpty, person.language != language {
            PlayerLanguage.set(person.language)
            language = person.language
        }
        if sight == nil, outside.browses {
            sight = browser.$tvs.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] seen in
                MainActor.assumeIsolated { self?.tvs = seen.map { ($0.name, $0.endpoint) } }
            }
            browser.start()
        }
        if let held = tv {
            let answer = await ask(held)
            if Task.isCancelled { return }
            take(answer)
            if tv != nil { return }
        }
        for name in tvs.map(\.name) {
            let answer = await ask(name)
            if Task.isCancelled { return }
            guard case .live = answer else { continue }
            tv = name
            return take(answer)
        }
    }

    private func take(_ answer: LiveList.Answer) {
        watch.take(answer)
        guard watch.show == nil else { return }
        tv = nil
        guard open else { return }
        open = false
        ended = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            self?.ended = false
        }
    }

    private func ask(_ name: String) async -> LiveList.Answer {
        if places[name] == nil || doubted.contains(name),
           let endpoint = tvs.first(where: { $0.name == name })?.endpoint, let at = await outside.resolve(endpoint) {
            places[name] = at
            doubted.remove(name)
        }
        guard case .token = saved(name) else { return .notLive }
        guard let (status, body) = await send("/v1/live", to: name) else {
            if !Task.isCancelled { doubted.insert(name) }
            return .failed
        }
        // The pairing's own rule: a 401 is a TV that forgot this phone.
        _ = TvLink.answered(status, tv: name, store: outside.store)
        return LiveList.live(status: status, body: body)
    }

    private func saved(_ name: String) -> TvLink.Saved {
        TvLink.saved(outside.store.read(name), key: (nil, errSecItemNotFound))
    }

    /// One request at a time: each waits for the one before. Who is signed in is read for each call, so a
    /// sign-out or a switched person never sends the old account.
    private func send(_ path: String, _ body: [String: Any]? = nil, to name: String) async -> (status: Int, body: Data)? {
        let before = last
        let call = Task { () -> (status: Int, body: Data)? in
            await before?.value
            guard let person = LiveList.person(await outside.page()), let at = places[name],
                  case .token(let token, _) = saved(name),
                  let account = LiveList.account(person.email, token: token) else { return nil }
            return await LiveList.call(path, body, at: at, token: token, account: account)
        }
        last = Task { _ = await call.value }
        return await call.value
    }

    // MARK: The panel

    private static var silent: String { L("The TV did not answer. Look at the list before you try again.") }

    func add(_ song: LiveList.Found) {
        guard let tv, marks[song.ref] == nil else { return }
        marks[song.ref] = .adding
        note = nil
        Task {
            let answer = await send("/v1/live/add", ["ref": song.ref], to: tv)
            if answer?.status == 200 {
                marks[song.ref] = .added
                if let new = LiveList.song(LiveList.object(answer?.body ?? Data())),
                   watch.show?.songs.contains(where: { $0.key == new.key }) == false {
                    watch.show?.songs.append(new)
                }
            } else {
                marks[song.ref] = nil
                note = refused(answer, adding: true)
            }
            poke()
        }
    }

    func remove(_ song: LiveList.Song) {
        guard let tv, removing.insert(song.key).inserted else { return }
        note = nil
        Task {
            let answer = await send("/v1/live/remove", ["key": song.key], to: tv)
            if answer?.status == 200 {
                watch.show?.songs.removeAll { $0.key == song.key }
            } else {
                note = refused(answer, adding: false)
            }
            removing.remove(song.key)
            poke()
        }
    }

    private func refused(_ answer: (status: Int, body: Data)?, adding: Bool) -> String {
        guard let answer, answer.status == 409 else { return Self.silent }
        return LiveList.refusal(answer.body, adding: adding)
    }

    func search(_ text: String) {
        let words = LiveList.clean(text)
        guard let tv, !words.isEmpty else { return }
        forgetSearch()
        let turn = searchTurn
        note = nil
        searching = true
        Task {
            let found = await results(of: words, on: tv, turn: turn)
            guard turn == searchTurn else { return }
            searching = false
            results = found
            if found == nil { note = L("The search did not work. Try again.") }
        }
    }

    private func forgetSearch() {
        searchTurn += 1
        searching = false
        results = nil
        marks = [:]
    }

    /// nil: no answer within the TV's 45 s, or three failures in a row. Nothing is asked in the background.
    private func results(of words: String, on tv: String, turn: Int) async -> [LiveList.Found]? {
        guard let start = await send("/v1/live/search", ["q": words], to: tv), start.status == 200,
              let id = LiveList.searchId(start.body) else { return nil }
        let until = Date().addingTimeInterval(LiveList.searchSeconds)
        var misses = 0
        while turn == searchTurn, Date() < until, misses < 3 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard turn == searchTurn else { return nil }
            guard loop != nil else { continue }
            guard let answer = await send("/v1/live/search?id=" + id, to: tv), answer.status == 200,
                  let state = LiveList.search(answer.body) else { misses += 1; continue }
            misses = 0
            if case .done(let found) = state { return found }
        }
        return nil
    }
}

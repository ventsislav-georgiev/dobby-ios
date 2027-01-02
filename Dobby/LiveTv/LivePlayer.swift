import AVFoundation
import Combine
import Foundation
import MediaPlayer
import WebKit

/// #1250: a live channel in Dobby's own player. It plays or it is closed: no pause and no seeking. The best version first; about
/// 90 s behind live with all of that in the buffer, so a short gap of the network is never seen. The stream's address is known
/// here only: it is in no log line, no file and no Now Playing field.
@MainActor
final class LivePlayer: ObservableObject {
    @Published private(set) var channel: TvLane.Channel?
    @Published private(set) var title = ""
    /// The picture is there; before it, the preparing screen.
    @Published private(set) var loaded = false
    /// It waits for the network.
    @Published private(set) var waiting = false
    /// The heights to choose from, best first; fewer than two: no choice.
    @Published private(set) var heights: [Int] = []
    /// Nil: the best.
    @Published private(set) var height: Int?
    @Published private(set) var shows: [TvLane.Show] = []
    /// The channel's hidden page while it is looked at.
    @Published private(set) var page: LivePage?
    private(set) var tint = OsdTint.simple
    let player = AVPlayer()

    /// What the page is told: the channel, and why it ended or nil when it was closed.
    var onClose: (String, LiveFailure?) -> Void = { _, _ in }
    var mark: (String) -> Void = { _ in }

    private let get: LiveStream.Get
    private var find: LiveFind?
    private var retry = LiveRetry()
    private var stream: LiveStream?
    private var source: LiveSource?
    private var watch: Timer?
    private var stoodSince: Date?
    private var lastTime = 0.0
    private var pausedAt: Date?
    private var observers: [NSObjectProtocol] = []
    private var itemWatch: [AnyCancellable] = []
    private var tasks: [Task<Void, Never>] = []
    private var commands: [(MPRemoteCommand, was: Bool, target: Any?)] = []
    private var clockAt = Date.distantPast
    /// The network did not keep up with the best version, so the player may go down by itself from now on.
    private var slow = false

    init(get: @escaping LiveStream.Get = LiveWeb.get) {
        self.get = get
        player.automaticallyWaitsToMinimizeStalling = true
        player.appliesMediaSelectionCriteriaAutomatically = false // no subtitles, whatever the system's caption setting
        player.allowsExternalPlayback = false
    }

    // MARK: Open and close

    func open(_ channel: TvLane.Channel, language: String?, skin: String?) {
        guard self.channel == nil else { return }
        retry = LiveRetry()
        (loaded, waiting, heights, height, shows, slow) = (false, false, [], nil, [], false)
        title = TvLane.title(channel, language: language)
        tint = .forSkin(skin)
        self.channel = channel
        #if os(iOS)
        // Sound with the ring switch off, as in the film player. Off the main thread: it waits for the system's sound server.
        Task.detached {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        #endif
        takeCommands()
        listen()
        watch = .scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        look(remembered: true)
    }

    func close() { end(nil) }

    private func end(_ why: LiveFailure?) {
        guard let id = channel?.id else { return }
        channel = nil
        mark("live tv end \(why?.rawValue ?? "closed")")
        find?.stop()
        (find, page) = (nil, nil)
        tasks.forEach { $0.cancel() }
        tasks = []
        watch?.invalidate()
        watch = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        unload()
        giveCommandsBack()
        onClose(id, why)
    }

    private func unload() {
        itemWatch = []
        player.replaceCurrentItem(with: nil)
        (source, stream, stoodSince, pausedAt) = (nil, nil, nil, nil)
    }

    private func look(remembered: Bool) {
        guard let channel else { return }
        find?.stop()
        page = nil
        let find = LiveFind(channel, get: get, open: { [weak self] find in
            guard LivePage.canLook else { return nil }
            let page = LivePage(channel.page, adverts: TvLane.adverts, find: find)
            self?.page = page
            return page
        }, done: { [weak self] result in
            guard let self else { return }
            (self.find, self.page) = (nil, nil)
            switch result {
            case .success(let s): self.play(s)
            case .failure(let why): self.failed(why)
            }
        })
        self.find = find
        find.start(remembered: remembered)
    }

    private func play(_ s: LiveStream) {
        unload()
        stream = s
        heights = s.heights
        if let h = height, !s.heights.contains(h) { height = nil }
        let headers: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": s.referrer.isEmpty ? [:] : ["Referer": s.referrer],
                                      AVURLAssetHTTPUserAgentKey: LiveWeb.name]
        let asset: AVURLAsset
        if let list = s.list(top: height, alone: !slow) {
            asset = AVURLAsset(url: LiveSource.address, options: headers)
            let source = LiveSource(list)
            asset.resourceLoader.setDelegate(source, queue: source.queue)
            self.source = source // the asset holds it weakly
        } else {
            asset = AVURLAsset(url: s.url, options: headers)
        }
        let item = AVPlayerItem(asset: asset)
        item.startsOnFirstEligibleVariant = true // the list names the best one first
        item.automaticallyPreservesTimeOffsetFromLive = false // after a gap it goes on where it was
        if let behind = s.behind {
            item.configuredTimeOffsetFromLive = CMTime(seconds: behind, preferredTimescale: 1)
            item.preferredForwardBufferDuration = behind
        }
        itemWatch = [
            item.publisher(for: \.status).receive(on: RunLoop.main).sink { [weak self, weak item] status in
                MainActor.assumeIsolated { if status == .failed, let item { self?.broke(item, item.error) } }
            },
            player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main).sink { [weak self] _ in MainActor.assumeIsolated { self?.tick() } },
        ]
        player.replaceCurrentItem(with: item)
        player.play()
        mark("live tv play versions=\(s.versions.count) heights=\(s.heights) window=\(Int(s.window)) behind=\(Int(s.behind ?? -1))")
    }

    // MARK: Trouble

    private func broke(_ item: AVPlayerItem, _ error: Error?) {
        guard item === player.currentItem else { return }
        // The status of the last request says more than the player's error; neither's text is kept.
        let status = item.errorLog()?.events.last?.errorStatusCode ?? 0
        mark("live tv broke code=\((error as NSError?)?.code ?? 0) status=\(status)")
        let gone = (error as NSError?)?.domain == NSURLErrorDomain
        failed(gone ? .offline : .none)
    }

    private func failed(_ why: LiveFailure) {
        unload()
        (waiting, slow) = (loaded, slow || loaded)
        // Before the first picture there is nothing to hold on to: the viewer waits in front of an empty screen.
        switch loaded ? retry.failed(why, at: Date()) : .end(why) {
        case .end(let why): end(why)
        case .again(let remembered, let after):
            mark("live tv again after \(why.rawValue)")
            guard after > 0 else { look(remembered: remembered); return }
            tasks.append(Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(after * 1e9))
                if !Task.isCancelled { self?.look(remembered: remembered) }
            })
        }
    }

    /// Once a second, and at every change of the player.
    private func tick() {
        guard channel != nil else { return }
        programme()
        guard let item = player.currentItem else { return }
        let t = player.currentTime().seconds, now = Date()
        if player.timeControlStatus == .paused { // the system's: a call, headphones taken out
            if loaded, pausedAt == nil { pausedAt = now }
            (stoodSince, waiting) = (nil, false)
            return
        }
        pausedAt = nil
        if t.isFinite, t != lastTime, player.timeControlStatus == .playing {
            if !loaded, item.status == .readyToPlay { loaded = true; clockAt = .distantPast; mark("live tv first picture") }
            (lastTime, stoodSince) = (t, nil)
        } else if stoodSince == nil {
            stoodSince = now
        }
        let still = stoodSince.map { now.timeIntervalSince($0) } ?? 0
        let wait = loaded && still > 0.8
        if wait != waiting { waiting = wait }
        if loaded, still > LiveRetry.slow, !slow, let s = stream, s.versions.count > 1 { slow = true; mark("live tv slow"); play(s) } else if still > LiveRetry.still { failed(.none) }
    }

    /// A click or a tap after the system paused it, or Play on the headphones. Long after, the place is gone from the list.
    func resume() {
        guard channel != nil, player.timeControlStatus == .paused, let since = pausedAt else { return }
        pausedAt = nil
        if Date().timeIntervalSince(since) > 30 { look(remembered: true) } else { player.play() }
    }

    var paused: Bool { pausedAt != nil }

    // MARK: Quality

    func pick(_ height: Int?) {
        guard height != self.height, let s = stream else { return }
        self.height = height
        play(s)
    }

    // MARK: What is on

    /// The wall time of the picture.
    var screenDate: Date { player.currentItem?.currentDate() ?? Date().addingTimeInterval(-(stream?.behind ?? 0)) }

    private func programme() {
        guard Date().timeIntervalSince(clockAt) > LiveProgramme.keep, let channel, loaded else { return }
        clockAt = Date()
        tasks.append(Task { [weak self] in
            let shows = await LiveProgramme.shared.shows(channel)
            if let self, self.channel == channel, shows != self.shows { self.shows = shows }
        })
    }

    // MARK: Headphones, Control Centre, the system

    /// Play and stop, and every other command off while a channel plays; as they were after it (the film player's are the same ones).
    private func takeCommands() {
        let c = MPRemoteCommandCenter.shared()
        let all: [MPRemoteCommand] = [c.playCommand, c.stopCommand, c.togglePlayPauseCommand, c.pauseCommand, c.nextTrackCommand, c.previousTrackCommand,
                                      c.skipForwardCommand, c.skipBackwardCommand, c.seekForwardCommand, c.seekBackwardCommand,
                                      c.changePlaybackPositionCommand, c.changePlaybackRateCommand]
        commands = all.enumerated().map { i, command in
            let was = command.isEnabled
            guard i < 3 else { command.isEnabled = false; return (command, was, nil) }
            let target = command.addTarget { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, self.channel != nil else { return .noActionableNowPlayingItem }
                    if self.paused { self.resume() } else if event.command !== c.playCommand { self.close() }
                    return .success
                }
            }
            command.isEnabled = true
            return (command, was, target)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: title, MPNowPlayingInfoPropertyIsLiveStream: true,
                                                           MPNowPlayingInfoPropertyPlaybackRate: 1]
        #if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = .playing
        #endif
    }

    private func giveCommandsBack() {
        for (command, was, target) in commands {
            if let target { command.removeTarget(target) }
            command.isEnabled = was
        }
        commands = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        #if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        #endif
    }

    private func listen() {
        let nc = NotificationCenter.default
        func on(_ name: Notification.Name, _ act: @escaping @MainActor (LivePlayer, Notification) -> Void) {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                MainActor.assumeIsolated { if let self, self.channel != nil { act(self, n) } }
            })
        }
        on(.AVPlayerItemFailedToPlayToEndTime) { me, n in
            if let item = n.object as? AVPlayerItem { me.broke(item, n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error) }
        }
        on(.AVPlayerItemDidPlayToEndTime) { me, n in
            if let item = n.object as? AVPlayerItem { me.broke(item, nil) } // the channel went off the air
        }
        #if os(iOS)
        on(AVAudioSession.interruptionNotification) { me, n in
            if n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.ended.rawValue { me.resume() }
        }
        #endif
    }
}

/// The main list, from memory, as the player asks for it under an address of ours; what it names is the channel's own.
final class LiveSource: NSObject, AVAssetResourceLoaderDelegate {
    static let address = URL(string: "dobby-live://channel/list.m3u8")!
    let queue = DispatchQueue(label: "dobby.live-list")
    private let list: Data

    init(_ list: String) { self.list = Data(list.utf8) }

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard request.request.url == Self.address else { return false }
        request.contentInformationRequest?.contentType = "public.m3u-playlist"
        request.contentInformationRequest?.contentLength = Int64(list.count)
        request.contentInformationRequest?.isByteRangeAccessSupported = false
        request.dataRequest?.respond(with: list)
        request.finishLoading()
        return true
    }
}

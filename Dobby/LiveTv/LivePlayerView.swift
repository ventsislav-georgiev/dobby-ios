import AVFoundation
import SwiftUI
import WebKit

/// #1250: LivePlayer over everything, in the film player's own parts: its preparing screen and loader, its sheet for Quality. A
/// click or a tap shows what is on and next.
struct LivePlayerView: View {
    @ObservedObject var model: LivePlayer

    var body: some View {
        if model.channel != nil {
            LiveScreen(model: model).transition(.opacity)
        }
    }
}

private struct LiveScreen: View {
    @ObservedObject var model: LivePlayer
    @State private var bar = false
    @State private var sheet = false
    @State private var focus = 0
    @State private var hide: Task<Void, Never>?
    #if os(macOS)
    @State private var keyMonitor: Any?
    @State private var window: NSWindow?
    @State private var wentFull = false
    #endif

    var body: some View {
        ZStack {
            if let page = model.page { LivePageHost(page: page).id(ObjectIdentifier(page)).accessibilityHidden(true) }
            Color.black // the page is never seen
            LivePicture(player: model.player)
            Color.clear.contentShape(Rectangle())
                #if os(macOS)
                .onTapGesture(count: 2) { toggleFullscreen() }
                #endif
                .onTapGesture { press() }
            if !model.loaded {
                PreparingScreen(title: model.title, accent: model.tint.accent).allowsHitTesting(false).transition(.opacity)
            } else if model.waiting {
                TraceLoader(color: model.tint.accent).allowsHitTesting(false)
            }
            if model.loaded, bar { info.transition(.opacity) }
            if bar || !model.loaded { closeButton }
            if sheet {
                OSDSheetView(content: qualities, tint: model.tint, focusIndex: focus, onFocus: { focus = $0 },
                             onPick: { qualities.rows[$0].action() }, onDismiss: { sheet = false })
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.18), value: bar)
        .animation(.easeInOut(duration: 0.16), value: sheet)
        .animation(.easeOut(duration: 0.24), value: model.loaded)
        .onChange(of: model.loaded) { on in if on { wake() } } // what was chosen, and what is on
        .onDisappear { hide?.cancel() }
        #if os(iOS)
        .simultaneousGesture(DragGesture(minimumDistance: 30, coordinateSpace: .global).onEnded { v in
            if v.startLocation.x < 24, v.translation.width > 50 { back() }
        })
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        #else
        .background(LiveWindow { window = $0 })
        .onAppear { installKeys() }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            if wentFull, window?.styleMask.contains(.fullScreen) == true { window?.toggleFullScreen(nil) }
        }
        #endif
    }

    // MARK: What is on

    private var info: some View {
        TimelineView(.periodic(from: .now, by: 15)) { _ in
            let at = model.screenDate, on = LiveProgramme.on(model.shows, at: at)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(L("LIVE")).font(.system(size: 11, weight: .bold)).tracking(1.5).foregroundStyle(model.tint.onAccent)
                        .padding(.horizontal, 6).padding(.vertical, 2).background(model.tint.accent, in: RoundedRectangle(cornerRadius: 4))
                    Text(model.title).font(.system(size: 15, weight: .bold)).foregroundStyle(model.tint.accent)
                    Spacer(minLength: 8)
                    if model.heights.count > 1 { tile(L("Quality"), "slider.horizontal.3") { openSheet() } }
                    #if os(macOS)
                    tile(L("Full screen"), "arrow.up.left.and.arrow.down.right") { toggleFullscreen() }
                    #endif
                }
                if let now = on.now {
                    Text(verbatim: now.title).font(.system(size: 20, weight: .semibold)).foregroundStyle(model.tint.text).lineLimit(2)
                    let end = now.to ?? on.next?.from
                    HStack(spacing: 10) {
                        Text(verbatim: TvLane.clock(now.from) + (end.map { " - " + TvLane.clock($0) } ?? ""))
                            .font(.system(size: 12).monospacedDigit()).foregroundStyle(model.tint.text(0x99))
                        if let end, end > now.from {
                            ProgressView(value: min(1, max(0, at.timeIntervalSince(now.from) / end.timeIntervalSince(now.from))))
                                .tint(model.tint.progress ?? model.tint.accent)
                        }
                    }
                }
                if let next = on.next {
                    Text(verbatim: L("Next: \(TvLane.clock(next.from) + " " + next.title)")).font(.system(size: 13)).foregroundStyle(model.tint.text(0xB3)).lineLimit(1)
                }
            }
            .padding(16)
            .osdCard(fill: model.tint.panel, radius: 14, hairline: model.tint.accent(0x4D))
            .frame(maxWidth: 760)
            .padding(.horizontal, 16).padding(.bottom, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }

    private func tile(_ label: String, _ symbol: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(model.tint.text)
                .frame(width: 44, height: 44).background(model.tint.row, in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }

    private var closeButton: some View {
        Button { model.close() } label: {
            Image(systemName: "xmark.circle.fill").font(.system(size: 26)).foregroundStyle(.white.opacity(0.9)).shadow(radius: 3)
                .padding(16).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(L("Close"))
        #if os(macOS)
        .padding(.top, window?.styleMask.contains(.fullScreen) == true ? 0 : 28) // below the window's own buttons
        #else
        .padding(.top, PlayerView.topSafeInset)
        #endif
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        #if os(iOS)
        .keyboardShortcut(.cancelAction) // an iPad's keyboard
        #endif
    }

    private var qualities: OSDSheetContent {
        let best = model.heights.first.map { L("Best") + " (\($0)p)" } ?? L("Best")
        let rows: [(String, Int?)] = [(best, nil)] + model.heights.dropFirst().map { ("\($0)p", $0) }
        return OSDSheetContent(title: L("Quality"), rows: rows.map { label, height in
            OSDItem(id: label, label: label, selected: height == model.height) { model.pick(height); sheet = false }
        })
    }

    // MARK: Input

    private func press() {
        if sheet { sheet = false; return }
        if model.paused { model.resume(); return }
        if bar { hide?.cancel(); bar = false } else { wake() }
    }

    private func wake() {
        bar = true
        hide?.cancel()
        hide = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled { bar = false }
        }
    }

    private func openSheet() {
        guard model.heights.count > 1 else { return }
        focus = qualities.rows.firstIndex { $0.selected } ?? 0
        sheet = true
    }

    private func back() {
        if sheet { sheet = false; return }
        #if os(macOS)
        if window?.styleMask.contains(.fullScreen) == true, wentFull { toggleFullscreen(); return }
        #endif
        model.close()
    }

    #if os(macOS)
    private func toggleFullscreen() {
        guard let window else { return }
        wentFull = !window.styleMask.contains(.fullScreen)
        window.toggleFullScreen(nil)
    }

    /// Every key without Command or Control stays here: the page under the player gets none. Esc acts when it is let go, as its
    /// repeats would land in the page.
    private func installKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { e in
            guard e.window === window || window == nil, e.modifierFlags.intersection([.command, .control]).isEmpty else { return e }
            if e.type == .keyUp { if e.keyCode == 53 { back() }; return nil }
            switch e.keyCode {
            case 126 where sheet: focus = max(0, focus - 1)
            case 125 where sheet: focus = min(qualities.rows.count - 1, focus + 1)
            case 36, 76: if sheet { qualities.rows[focus].action() } else if !e.isARepeat { press() }
            case 49: if model.paused { model.resume() } else if !e.isARepeat { wake() } // no pause
            case 12: if sheet { sheet = false } else { openSheet() }
            case 3: if !e.isARepeat { toggleFullscreen() }
            case 126, 125, 123, 124: wake()
            default: break
            }
            return nil
        }
    }
    #endif
}

// MARK: The picture, the page

#if os(macOS)
private final class LiveLayerView: NSView {
    init(_ player: AVPlayer) {
        super.init(frame: .zero)
        let l = AVPlayerLayer(player: player)
        l.videoGravity = .resizeAspect
        layer = l
        wantsLayer = true
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct LivePicture: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> LiveLayerView { LiveLayerView(player) }
    func updateNSView(_ v: LiveLayerView, context: Context) {}
    static func dismantleNSView(_ v: LiveLayerView, coordinator: ()) { (v.layer as? AVPlayerLayer)?.player = nil }
}

private struct LivePageHost: NSViewRepresentable {
    let page: LivePage
    func makeNSView(context: Context) -> WKWebView { page.webView }
    func updateNSView(_ v: WKWebView, context: Context) {}
}

private struct LiveWindow: NSViewRepresentable {
    let found: (NSWindow?) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { found(v.window) }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}
#else
private final class LiveLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    private var watches: [NSObjectProtocol] = []

    init(_ player: AVPlayer) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        let l = layer as? AVPlayerLayer
        l?.player = player
        // In the background the sound goes on, as a film's does: a player with a picture layer would be paused.
        for (name, shown) in [(UIApplication.didEnterBackgroundNotification, false), (UIApplication.willEnterForegroundNotification, true)] {
            watches.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak l] _ in l?.player = shown ? player : nil })
        }
    }
    required init?(coder: NSCoder) { nil }

    func off() {
        watches.forEach(NotificationCenter.default.removeObserver)
        watches = []
        (layer as? AVPlayerLayer)?.player = nil
    }
}

private struct LivePicture: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> LiveLayerView { LiveLayerView(player) }
    func updateUIView(_ v: LiveLayerView, context: Context) {}
    static func dismantleUIView(_ v: LiveLayerView, coordinator: ()) { v.off() }
}

private struct LivePageHost: UIViewRepresentable {
    let page: LivePage
    func makeUIView(context: Context) -> WKWebView { page.webView.isUserInteractionEnabled = false; return page.webView }
    func updateUIView(_ v: WKWebView, context: Context) {}
}
#endif

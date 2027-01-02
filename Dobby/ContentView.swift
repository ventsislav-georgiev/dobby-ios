import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var playback: PlaybackCoordinator
    @State private var typingOnTv = false
    /// #614: the launch cover stays over the page until it reports its first screen drawn.
    @State private var launching = true
    /// #508: the Pi is retired, so nothing is probed and nothing is waited for: the bundled
    /// shell, straight away, under the origin its data is keyed to (ServerAddresses.origin()).
    private let origin = ServerAddresses.origin()

    var body: some View {
        ZStack {
            if let origin, BundledShell.root != nil {
                WebContainer(url: origin) { launching = false; playback.plays.speed.startShown() }
                    .ignoresSafeArea()
                    .liveList(drawn: !launching) // #1088: the live DJ's playlist, a row under the page
                    .background(Color.black)
                if launching {
                    LaunchCover().transition(.opacity)
                }
            } else {
                // #155: a build made without the sibling dobby checkout (scripts/copy-app-shell.sh),
                // or with no DOBBY_PI_HOST and nothing stored, has nothing to load. Say which.
                Text(origin == nil ? "This build has no app origin (DOBBY_PI_HOST)." : "This build has no app shell.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
            }

            if let url = playback.playURL, playback.request != nil {
                PlayerView(url: url, time: playback.player.timemodel, subtitles: playback.player.subtitleModel,
                           playback: playback)
                    .environmentObject(playback)
                    .transition(.opacity)
            }

            DubPagesView(model: playback.dubPages) // #1066
            LivePlayerView(model: playback.liveTv) // #1250

            #if os(iOS)
            // #541: the native remote player (this phone controls another device), over everything.
            RemotePlayerView(model: playback.remote)
            #endif
        }
        .animation(.easeInOut(duration: 0.2), value: playback.activeRef)
        .animation(.easeOut(duration: 0.24), value: launching)
        .onReceive(NotificationCenter.default.publisher(for: TvLink.open)) { _ in typingOnTv = true }
        .sheet(isPresented: $typingOnTv) {
            TvLinkSheet()
        }
    }
}

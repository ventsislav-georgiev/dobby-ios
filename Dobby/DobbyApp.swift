import SwiftUI

@main
struct DobbyApp: App {
    @StateObject private var playback = PlaybackCoordinator()
    @StateObject private var offline = OfflineStore()
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #else
    /// #709: the menu toggle for sharing finished downloads with TVs (on until turned off).
    @ObservedObject private var share = MacShareHost.shared
    /// #1099: the menu toggle for drawing music visuals for a TV (on until turned off; it needs the sharing server).
    @ObservedObject private var visuals = MacVisuals.shared
    /// #1112: the menu toggle for playing this Mac's music on a TV (on until turned off; it needs the sharing server too).
    @ObservedObject private var sound = MacSound.shared
    /// #464: the DMG build's self-update; a no-op in a build without update settings.
    init() {
        Updater.shared.start()
        MacShareHost.shared.visuals = MacVisuals.shared
        MacShareHost.shared.sound = MacSound.shared
        MacShareHost.shared.start()
        NSWindow.dobbyShowTitlebarInFullScreen()   // #720 (PlayerView.swift)
    }
    #endif

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(playback)
                .environmentObject(offline)
                .ignoresSafeArea()
                #if os(macOS)
                .dobbyFullScreenTitlebarOnHover()
                #endif
                #if os(iOS)
                // #695: Share to Dobby opens dobby://play-youtube?v=<id>, warm or cold (SwiftUI hands a
                // cold launch's URL here too, and the queue holds it until the page is ready). Any app
                // can open the scheme, so the id is checked again; anything else is ignored.
                .onOpenURL { url in
                    guard let id = YouTubeLink.videoId(playURL: url) else { return }
                    VoiceCommandQueue.shared.send(["action": "playVideo", "videoId": id])
                }
                #endif
        }
        #if os(macOS)
        // Standard title bar: hiddenTitleBar left no draggable region (the web view
        // fills the window and eats mouse events), so the window couldn't be moved.
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Updater.shared.checkForUpdates() }
                    .disabled(!Updater.shared.isOn)
            }
            CommandGroup(after: .appSettings) {
                Toggle("Share Downloads with TVs", isOn: $share.on)
                Toggle("Play Music Sound for TVs", isOn: $sound.on)
                    .disabled(!share.on)
                Toggle("Draw Music Visuals for TVs", isOn: $visuals.on)
                    .disabled(!share.on)
            }
        }
        #endif
    }
}

#if os(macOS)
extension View {
    /// #720: SwiftUI's window controller answers window(_:willUseFullScreenPresentationOptions:)
    /// without .autoHideToolbar by default, so in full screen the title bar strip (traffic lights,
    /// title) stayed on screen over the page while only the menu bar auto-hid. .onHover makes it add
    /// .autoHideToolbar: the page gets the whole screen and the strip slides in with the menu bar
    /// at the top edge. Windowed mode is unchanged.
    /// shortcut: macOS 14 has no such modifier and keeps the strip; upgrade only if 14 matters.
    @ViewBuilder func dobbyFullScreenTitlebarOnHover() -> some View {
        if #available(macOS 15.0, *) {
            windowToolbarFullScreenVisibility(.onHover)
        } else {
            self
        }
    }
}
#endif

#if os(iOS)
import UIKit

/// Stores the system completion handler iOS hands us when it relaunches the app to
/// finish background offline downloads; OfflineStore calls it once events drain.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        if identifier == OfflineStore.bgSessionID {
            OfflineStore.backgroundCompletion = completionHandler
        } else {
            completionHandler()
        }
    }
}
#endif

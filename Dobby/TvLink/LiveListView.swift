import SwiftUI

/// #1088: the live DJ's playlist on the phone, iOS only. The entry is a row of its own under the page (the page
/// gets that much shorter, nothing of it is covered) and is there only while a list is; the native player, the
/// source's pages and the remote player are drawn over both. The panel is a sheet, so the keyboard moves its
/// content. The look is RemotePlayerView's: dark, the Apple TV tint, OSD cards.
extension View {
    /// `drawn`: the page has shown its first screen, so its storage can be read.
    @ViewBuilder func liveList(drawn: Bool) -> some View {
        #if os(iOS)
        modifier(LiveListEntry(drawn: drawn))
        #else
        self
        #endif
    }
}

#if os(iOS)
import UIKit

private struct LiveListEntry: ViewModifier {
    let drawn: Bool
    @EnvironmentObject private var playback: PlaybackCoordinator
    @Environment(\.scenePhase) private var phase
    /// Read so a rotation draws the row again with the new insets.
    @Environment(\.verticalSizeClass) private var height
    @StateObject private var model = LiveListModel()
    private let tint = OsdTint.appleTV

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
            if let show = model.show { row(show, insets: Self.insets(height)) }
        }
        .ignoresSafeArea()
        .overlay {
            if model.ended {
                OSDToast(message: L("The live set on the TV has ended."), tint: tint)
                    .padding(.top, PlayerView.topSafeInset)
                    .onAppear { UIAccessibility.post(notification: .announcement, argument: L("The live set on the TV has ended.")) }
            }
        }
        .sheet(isPresented: $model.open) { LiveListPanel(model: model) }
        .onAppear {
            model.outside.page = { [weak playback] in
                guard let web = playback?.bridge?.webView else { return nil }
                return await withCheckedContinuation { done in
                    web.evaluateJavaScript(LiveList.pageScript) { answer, _ in done.resume(returning: answer) }
                }
            }
            follow(drawn && phase == .active)
        }
        .onChange(of: drawn && phase == .active) { follow($0) }
    }

    private func follow(_ front: Bool) {
        if front { model.start() } else { model.stop() }
    }

    private static func insets(_: UserInterfaceSizeClass?) -> UIEdgeInsets {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }?.safeAreaInsets ?? .zero
    }

    private func row(_ show: LiveList.Show, insets: UIEdgeInsets) -> some View {
        Button { model.open = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "music.note.list").font(.title3)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("Live DJ on the TV")).font(.caption).foregroundStyle(tint.text(0xB3))
                    if let song = show.current { Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(1) }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up").font(.footnote.weight(.semibold)).foregroundStyle(tint.text(0xB3))
            }
            .foregroundStyle(tint.text)
            .padding(.vertical, 8)
            .frame(minHeight: 48)
            .padding(.leading, max(16, insets.left))
            .padding(.trailing, max(16, insets.right))
            .padding(.bottom, insets.bottom)
            .background(tint.panel)
            .background(Color.black)
            .overlay(alignment: .top) { tint.accent(0x33).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(L("Opens the playlist"))
    }
}

private struct LiveListPanel: View {
    @ObservedObject var model: LiveListModel
    @State private var words = ""
    @State private var showPlayed = false
    @FocusState private var typing: Bool
    private let tint = OsdTint.appleTV

    var body: some View {
        VStack(spacing: 0) {
            header
            field
            if let note = model.note {
                Text(note).font(.footnote).foregroundStyle(tint.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.bottom, 8)
            }
            list
        }
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            LinearGradient(colors: [Color(argb: 0xFF2C2C3A), Color(argb: 0xFF101014), .black], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        .tint(tint.accent)
        .onChange(of: model.note) { if let line = $0 { UIAccessibility.post(notification: .announcement, argument: line) } }
    }

    private var header: some View {
        HStack {
            Text(L("Live DJ on the TV")).font(.headline).foregroundStyle(tint.text).accessibilityAddTraits(.isHeader)
            Spacer()
            Button { model.open = false } label: {
                Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(tint.text(0xB3))
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("Close"))
        }
        .padding(.leading, 20).padding(.trailing, 10).padding(.top, 10)
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(tint.text(0x99)).accessibilityHidden(true)
            TextField(L("Song or artist"), text: $words)
                .focused($typing)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit { model.search(words) }
            if model.searching { ProgressView().accessibilityLabel(L("Searching…")) }
        }
        .foregroundStyle(tint.text)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .osdCard(fill: tint.row, radius: 12, hairline: tint.accent(0x33))
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var list: some View {
        List {
            if let show = model.show {
                if let song = show.current { current(song).listRowSeparator(.hidden).listRowBackground(Color.clear) }
                if let results = model.results { found(results) }
                Section {
                    ForEach(show.coming) { coming($0) }
                    if show.coming.isEmpty { Text(L("Nothing is lined up yet.")).font(.subheadline).foregroundStyle(tint.text(0x99)) }
                    ForEach(show.failed) { coming($0) }
                } header: { heading(L("Coming up")) } footer: {
                    Text(L("An added song is heard after about its own length plus 5 minutes."))
                        .font(.footnote).foregroundStyle(tint.text(0x99))
                }
                .listRowBackground(Color.clear)
                if !show.played.isEmpty { played(show.played) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.footnote.weight(.semibold)).foregroundStyle(tint.text(0xB3)).textCase(nil)
    }

    private func current(_ song: LiveList.Song) -> some View {
        HStack(spacing: 16) {
            Image(systemName: "waveform")
                .font(.title)
                .foregroundStyle(tint.text)
                .frame(width: 64, height: 64)
                .osdCard(fill: tint.menuSelected, radius: 10, hairline: tint.accent(0x4D))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("Playing on the TV now")).font(.caption).foregroundStyle(tint.text(0xB3))
                Text(song.title).font(.title3.bold()).foregroundStyle(tint.text).lineLimit(3)
                Text(song.artist).font(.subheadline).foregroundStyle(tint.text(0xB3)).lineLimit(2)
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private func names(_ title: String, _ artist: String, faint: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.body.weight(.medium)).foregroundStyle(tint.text(faint ? 0x99 : 0xFF)).lineLimit(2)
            if !artist.isEmpty { Text(artist).font(.subheadline).foregroundStyle(tint.text(faint ? 0x80 : 0xB3)).lineLimit(1) }
        }
    }

    private func coming(_ song: LiveList.Song) -> some View {
        let faint = song.state == .planned || song.state == .failed
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                names(song.title, song.artist, faint: faint)
                Text(LiveList.words(song)).font(.caption).foregroundStyle(tint.text(faint ? 0x80 : 0xB3))
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if model.removing.contains(song.key) {
                ProgressView().frame(minWidth: 44, minHeight: 44)
            } else {
                Button { model.remove(song) } label: {
                    Image(systemName: "minus.circle").font(.title3).foregroundStyle(tint.text(0xB3))
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Remove"))
                .accessibilityValue(song.title)
            }
        }
        .swipeActions(edge: .trailing) {
            Button(L("Remove"), role: .destructive) { model.remove(song) }.tint(.red)
        }
    }

    private func found(_ results: [LiveList.Found]) -> some View {
        Section {
            ForEach(results) { song in
                Button { model.add(song) } label: {
                    HStack(spacing: 8) {
                        names(song.title, song.artist)
                        Spacer(minLength: 0)
                        if let seconds = song.seconds {
                            Text(LiveList.clock(seconds)).font(.footnote.monospacedDigit()).foregroundStyle(tint.text(0xB3))
                        }
                        mark(song)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.marks[song.ref] != nil)
                .accessibilityHint(L("Adds the song"))
            }
            if results.isEmpty { Text(L("Nothing found.")).font(.subheadline).foregroundStyle(tint.text(0x99)) }
        } header: { heading(L("Results")) }
        .listRowBackground(Color.clear)
    }

    @ViewBuilder private func mark(_ song: LiveList.Found) -> some View {
        switch model.marks[song.ref] {
        case .adding: ProgressView()
        case .added: Text(L("Added")).font(.footnote.weight(.semibold)).foregroundStyle(tint.text)
        case nil: Image(systemName: "plus.circle").font(.title3).foregroundStyle(tint.text).accessibilityHidden(true)
        }
    }

    private func played(_ songs: [LiveList.Song]) -> some View {
        Section {
            DisclosureGroup(isExpanded: $showPlayed) {
                ForEach(songs) { names($0.title, $0.artist, faint: true).accessibilityElement(children: .combine) }
            } label: {
                Text(L("Played")).font(.subheadline).foregroundStyle(tint.text(0xB3))
            }
        }
        .listRowBackground(Color.clear)
    }
}
#endif

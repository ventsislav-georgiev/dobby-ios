import SwiftUI
import WebKit

/// #1066: DubPages over everything: a bar that the page can never cover, with Close and the next player, and the page under it.
struct DubPagesView: View {
    @ObservedObject var model: DubPages
    #if os(macOS)
    @State private var keyMonitor: Any?
    #endif

    var body: some View {
        if let request = model.request {
            // Read again at every turn of the device; ContentView ignores the safe area.
            GeometryReader { _ in
                VStack(spacing: 0) {
                    bar(request).padding(insets)
                    if model.failed, !model.hasNext {
                        Text(request.last).font(.system(size: 15)).foregroundStyle(.white)
                            .multilineTextAlignment(.center).padding(12)
                    }
                    DubPageHost(model: model, request: request, index: model.index).id(model.index)
                }
            }
            .background(Color.black)
            .ignoresSafeArea()
            #if os(macOS)
            .onAppear { installKeys() }
            .onDisappear { if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }; keyMonitor = nil }
            #endif
        }
    }

    private func bar(_ request: DubPages.Request) -> some View {
        HStack {
            Button { model.close() } label: {
                Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).frame(width: 56, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(L("Close"))
            #if os(iOS)
            .keyboardShortcut(.cancelAction) // an iPad's keyboard; the Mac's Esc is in installKeys
            #endif
            Spacer()
            if model.hasNext {
                Button { model.next() } label: {
                    Text(request.next).font(.system(size: 15, weight: .semibold)).padding(.horizontal, 14).frame(height: 32)
                        .background(model.failed ? Color.blue : Color.white.opacity(0.16), in: Capsule())
                        .frame(height: 44).contentShape(Rectangle())
                }
                .padding(.trailing, 10)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private var insets: EdgeInsets {
        #if os(iOS)
        let i = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first { $0.isKeyWindow }?.safeAreaInsets ?? .zero
        return EdgeInsets(top: i.top, leading: i.left, bottom: 0, trailing: i.right)
        #else
        return EdgeInsets()
        #endif
    }

    #if os(macOS)
    /// Esc closes when it is let go: its repeats would land in Dobby's page underneath. In the site's own full screen it is WebKit's.
    private func installKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            guard event.keyCode == 53, model.page?.webView.fullscreenState == .notInFullscreen else { return event }
            if event.type == .keyUp { model.close() }
            return nil
        }
    }
    #endif
}

/// One DubPage for each page number (`.id` above), gone with its sound when the view goes.
private struct DubPageHost {
    let model: DubPages
    let request: DubPages.Request
    let index: Int

    @MainActor
    func makeCoordinator() -> DubPage {
        let page = DubPage(url: request.pages[index], referrer: request.referrer) { [weak model, index] in model?.fail(index) }
        model.page = page
        return page
    }
}

#if os(macOS)
extension DubPageHost: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView {
        let webView = context.coordinator.webView
        DispatchQueue.main.async { webView.window?.makeFirstResponder(webView) } // the keys are the player's, not Dobby's page's
        return webView
    }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
    static func dismantleNSView(_ nsView: WKWebView, coordinator: DubPage) { coordinator.close() }
}
#else
extension DubPageHost: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let webView = context.coordinator.webView
        // #197: the left-edge swipe is Back here too.
        let back = UIScreenEdgePanGestureRecognizer(target: model, action: #selector(DubPages.edgeBack(_:)))
        back.edges = .left
        webView.addGestureRecognizer(back)
        return webView
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    static func dismantleUIView(_ uiView: WKWebView, coordinator: DubPage) { coordinator.close() }
}
#endif

import UIKit
import UniformTypeIdentifiers

/// #695 Share to Dobby: takes the shared link (or text with one in it), finds the YouTube video
/// id (Shared/YouTubeLink.swift) and opens dobby://play-youtube?v=<id>, which the app plays in
/// its YouTube player. Anything else shows a short note and closes; nothing is opened.
final class ShareViewController: UIViewController {
    private let note = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        Task { @MainActor in
            if let id = await sharedVideoId(), let url = YouTubeLink.playURL(videoId: id), openContainingApp(url) {
                extensionContext?.completeRequest(returningItems: nil)
            } else {
                showNote("Not a YouTube video link")
            }
        }
    }

    /// The first attachment that is a URL or text with a YouTube video link in it.
    private func sharedVideoId() async -> String? {
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            for type in [UTType.url, UTType.plainText] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
                guard let item = try? await provider.loadItem(forTypeIdentifier: type.identifier) else { continue }
                let text = (item as? URL)?.absoluteString ?? (item as? String)
                    ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
                if let text, let id = YouTubeLink.videoId(in: text) { return id }
            }
        }
        return nil
    }

    /// Extensions get no public way to open their app (UIApplication.shared is unavailable and
    /// extensionContext.open works only for widgets), so this walks the responder chain to the
    /// UIApplication and calls open(_:options:completionHandler:) through the runtime; the older
    /// openURL: selector stopped opening anything in iOS 18.
    private func openContainingApp(_ url: URL) -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if let app = current as? UIApplication, app.responds(to: selector) {
                typealias Open = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                unsafeBitCast(app.method(for: selector), to: Open.self)(app, selector, url as NSURL, NSDictionary(), nil)
                return true
            }
            responder = current.next
        }
        return false
    }

    private func showNote(_ text: String) {
        note.text = text
        note.textColor = .white
        note.backgroundColor = UIColor.black.withAlphaComponent(0.8)
        note.textAlignment = .center
        note.layer.cornerRadius = 12
        note.clipsToBounds = true
        note.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(note)
        NSLayoutConstraint.activate([
            note.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            note.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            note.widthAnchor.constraint(equalToConstant: 260),
            note.heightAnchor.constraint(equalToConstant: 56),
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
    }
}

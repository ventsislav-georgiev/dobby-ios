import Foundation

/// #508: the Pi is retired and no build contacts it. What is left of the old address book is the
/// ORIGIN the bundled shell is loaded under (WebContainer, `loadSimulatedRequest`): the page's
/// localStorage, IndexedDB and service worker caches are keyed by it, so it must stay the one this
/// device has always come up on. It is read from what earlier builds stored, in their order (the last
/// address that answered, the list the web app pushed, the build's own name), and nothing writes those
/// keys any more, so it can no longer move. Never fetched: PiRequestBlock refuses it to WebKit and
/// `isPiOrigin` to the native downloads.
enum ServerAddresses {
    private static let listKey = "dobby.serverAddresses"
    private static let lastGoodKey = "dobby.serverAddresses.lastGood"
    /// #245: which stored addresses can be the origin here. Until #1254 iOS builds were app-bound
    /// (WKAppBoundDomains), so an iPhone only ever came up on https at the build's own host and its
    /// data lives there. That key is gone, the rule stays: an address that WebKit refused then would
    /// now load, and the page would come up on an empty store. Loopback is kept on the simulator
    /// only, where a dev server on the Mac lives. macOS never had the limit and keeps every address,
    /// as Android does for the same shared list.
    struct OriginRule {
        let enforced: Bool
        let loopback: Bool
        let domain: String

        #if os(iOS)
        static let enforcedHere = true
        #else
        static let enforcedHere = false
        #endif
        #if targetEnvironment(simulator)
        static let loopbackHere = true
        #else
        static let loopbackHere = false
        #endif
        static let current = OriginRule(enforced: enforcedHere, loopback: loopbackHere, domain: AppConfig.originHost)
        /// Every address, on every platform: for questions of identity (is this host the Pi),
        /// not of which address this device can load.
        static let keepAll = OriginRule(enforced: false, loopback: false, domain: "")

        /// True when `url`'s host is `domain` or a name under it, as WebKit read the old list.
        func covers(_ url: URL) -> Bool {
            let d = domain.lowercased()
            guard !d.isEmpty, let host = url.host?.lowercased() else { return false }
            return host == d || host.hasSuffix("." + d)
        }

        func keeps(_ url: URL) -> Bool {
            guard enforced else { return true }
            // ponytail: the three spellings a dev server is typed as; any other 127/8 host is dropped.
            if loopback, ["localhost", "127.0.0.1", "::1"].contains(url.host?.lowercased() ?? "") { return true }
            return url.scheme == "https" && covers(url)
        }
    }

    /// #508: the origin the bundled shell comes up on. The first candidate, the same pick every
    /// earlier build made for its Pi-less start (`continueOffline`), over keys nothing writes now.
    static func origin(_ defaults: UserDefaults = .standard, rule: OriginRule = .current) -> URL? {
        candidates(defaults, rule: rule).first
    }

    /// Origin order: last known-good, then the configured list, then the baked default.
    /// #245: on iOS an entry the platform cannot use is skipped here, not cleared: a last
    /// known-good stored before the guard stays on disk (the bundled shell's origin when it is
    /// on the build's host), it just is not picked when it is elsewhere.
    static func candidates(_ defaults: UserDefaults = .standard, rule: OriginRule = .current) -> [URL] {
        var out: [URL] = []
        append(&out, defaults.string(forKey: lastGoodKey))
        for stored in stored(defaults) { append(&out, stored.absoluteString) }
        append(&out, AppConfig.serverURL?.absoluteString)
        return out.filter(rule.keeps)
    }

    /// The configured list alone, in the order the user set, unfiltered (#245: on iOS the
    /// entries that are not on the build's host are kept here and skipped by `candidates()`).
    static func stored(_ defaults: UserDefaults = .standard) -> [URL] {
        var out: [URL] = []
        for raw in defaults.stringArray(forKey: listKey) ?? [] { append(&out, raw) }
        return out
    }

    /// #217: whether a URL the app would fetch natively points at the Pi. Its host, compared
    /// case-insensitively with the host of every candidate (last known-good, the configured
    /// list, the baked default): any scheme and any port, the rule PiRequestBlock applies to
    /// WebKit's loads. A URL with no host is page-relative, and the page always sits on a
    /// candidate, so it is the Pi. No parseable URL is nothing to fetch.
    /// #245: identity, not usability, so the candidates are unfiltered (`.keepAll`): on iOS a
    /// stored LAN address of the Pi is not loadable but is still the Pi, and the Pi-off
    /// download refusal must keep refusing it.
    static func isPiOrigin(_ raw: String?, candidates: [URL] = candidates(rule: .keepAll)) -> Bool {
        guard let raw, let url = URL(string: raw) else { return false }
        guard let host = url.host?.lowercased(), !host.isEmpty else { return true }
        return candidates.contains { $0.host?.lowercased() == host }
    }

    /// "192.0.2.31:8080" → "http://192.0.2.31:8080". Nil when unusable.
    static func normalize(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text } // bare host = a LAN box
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else { return nil }
        components.scheme = scheme
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.url
    }

    private static func append(_ out: inout [URL], _ raw: String?) {
        guard let raw, let url = normalize(raw), !out.contains(url) else { return }
        out.append(url)
    }
}

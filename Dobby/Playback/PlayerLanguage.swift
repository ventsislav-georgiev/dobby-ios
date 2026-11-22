import Foundation

/// The language the page chose for its interface (playNative `uiLanguage`), so the player's own
/// strings follow it rather than the device language. Absent or unknown (an older page): the device's.
enum PlayerLanguage {
    static let supported = ["en", "bg"]
    private(set) static var bundle: Bundle = .main

    static func set(_ code: String?) {
        guard let code, supported.contains(code),
              let path = Bundle.main.path(forResource: code, ofType: "lproj"),
              let lproj = Bundle(path: path) else { bundle = .main; return }
        bundle = lproj
    }
}

/// A player string from Localizable.xcstrings in the page's language.
func L(_ key: String.LocalizationValue) -> String {
    String(localized: key, bundle: PlayerLanguage.bundle)
}

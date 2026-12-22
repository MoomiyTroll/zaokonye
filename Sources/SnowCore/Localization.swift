import Foundation

/// The app speaks Russian and English. Every visible string is written as a pair next to its use:
/// `T("Пауза", "Pause")`.
public enum AppLanguage: String, Codable, CaseIterable, Sendable {
    case auto, russian, english
}

public enum L10n {
    /// Set on the main thread when the settings load or change.
    public static var isRussian = resolve(.auto)

    /// «Авто» takes the first of the Mac's preferred languages that the app knows; otherwise English.
    public static func resolve(_ language: AppLanguage, preferred: [String] = Locale.preferredLanguages) -> Bool {
        switch language {
        case .russian: return true
        case .english: return false
        case .auto:
            let known = preferred.lazy.map { $0.lowercased().prefix(2) }.first { $0 == "ru" || $0 == "en" }
            return known == "ru"
        }
    }
}

public func T(_ russian: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
    L10n.isRussian ? russian() : english()
}

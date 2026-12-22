import Foundation

/// The app was called «Сугроб» before it was published. Its settings live under another bundle
/// identifier; the first launch of Zaokonye copies them over and leaves the originals alone.
enum SettingsMigration {
    static let oldDomain = "local.sugrob.app"
    private static let doneKey = "Zaokonye.MigratedSettings"
    private static let keys = ["Enabled", "Paused", "Preferences.v1", "SnowGlobe.Origin"]

    static func run(defaults: UserDefaults = .standard) {
        run(defaults: defaults, old: defaults.persistentDomain(forName: oldDomain))
    }

    static func run(defaults: UserDefaults, old: [String: Any]?) {
        guard !defaults.bool(forKey: doneKey) else { return }
        defaults.set(true, forKey: doneKey)
        guard let old else { return }
        for key in keys {
            guard let value = old["Sugrob.\(key)"], defaults.object(forKey: "Zaokonye.\(key)") == nil else { continue }
            defaults.set(value, forKey: "Zaokonye.\(key)")
        }
    }
}

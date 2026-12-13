import Foundation

/// Brings settings over from the app's old name, Postwoman, the first time it runs as Rawdog HTTP.
enum LegacySettings {
    /// Defaults domains Postwoman used: the bundle id of the built app and the bare executable name
    /// (`swift run`).
    static let legacyDomains = ["local.personal.postwoman", "Postwoman"]
    private static let doneKey = "rawdog.migratedFromPostwoman"

    static func migrateIfNeeded(into defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: doneKey) else { return }
        for domain in legacyDomains {
            guard let old = defaults.persistentDomain(forName: domain) else { continue }
            for (key, value) in old {
                // The app's own settings, plus the AutoFill switch the README tells people to set.
                // Window and split-view frames are keyed by the old type names, so they're left behind.
                let newKey: String
                if key.hasPrefix("postwoman.") {
                    newKey = "rawdog." + key.dropFirst("postwoman.".count)
                } else if key == "NSAutoFillHeuristicsEnabled" {
                    newKey = key
                } else {
                    continue
                }
                if defaults.object(forKey: newKey) == nil {
                    defaults.set(value, forKey: newKey)
                }
            }
        }
        defaults.set(true, forKey: doneKey)
    }
}

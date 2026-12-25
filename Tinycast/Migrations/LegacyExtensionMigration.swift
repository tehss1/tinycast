import Foundation

enum LegacyExtensionMigration {
    /// Switches and app bookkeeping: a cleanup clears them, but they never prompt for one.
    private static let retiredFlags: Set<String> = [
        "extensionsShowInLauncher", "extensionPackageManager", "raycastBackupNoticeAcknowledged"
    ]
    /// What the user made.
    private static let retiredChoices: Set<String> = [
        "extensionCustomSearchPaths", "extensionAppearances", "boundExtensionCommandEntryIDs"
    ]
    private static let launcherLists = ["favoriteApps", "hiddenLauncherItems"]
    private static let aliases = "launcherAliases"

    private static func isChoice(_ key: String) -> Bool {
        retiredChoices.contains(key) || key.hasPrefix("hotkey.extensionCommand.extension:")
    }

    private static func isFlag(_ key: String) -> Bool {
        retiredFlags.contains(key) || (key.hasPrefix("NSStatusItem ") && key.contains(" extension:"))
    }

    /// Names what the user made that `removePreferences` would delete.
    static func userContent(in defaults: UserDefaults) -> Set<String> {
        var found = Set(
            defaults.dictionaryRepresentation().compactMap { key, value in
                isChoice(key) && !isBlank(value) ? key : nil
            })
        for list in launcherLists {
            let entries = (defaults.stringArray(forKey: list) ?? []).filter(isEntry)
            found.formUnion(entries.map { "\(list)/\($0)" })
        }
        let named = (defaults.dictionary(forKey: aliases) ?? [:]).keys.filter(isEntry)
        found.formUnion(named.map { "\(aliases)/\($0)" })
        return found
    }

    private static func isBlank(_ value: Any) -> Bool {
        switch value {
        case let value as [Any]: value.isEmpty
        case let value as [String: Any]: value.isEmpty
        case let value as String: value.isEmpty
        case let value as Data: isBlank(value)
        default: false
        }
    }

    /// The old stores left an empty JSON table behind once nothing was in it.
    static func isBlank(_ data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return ["", "{}", "[]"].contains(text)
    }

    static func isEntry(_ key: String) -> Bool {
        key.hasPrefix("extension:")
    }

    static func keepingCurrent(_ keys: [String]) -> [String] {
        keys.filter { !isEntry($0) }
    }

    static func keepingCurrent<Value>(_ values: [String: Value]) -> [String: Value] {
        values.filter { !isEntry($0.key) }
    }

    static func removePreferences(from defaults: UserDefaults) {
        for key in defaults.dictionaryRepresentation().keys
        where isChoice(key) || isFlag(key) {
            defaults.removeObject(forKey: key)
        }
        for key in launcherLists {
            removeValues(from: defaults, key: key, matching: isEntry)
        }
        if let named = defaults.dictionary(forKey: aliases), named.keys.contains(where: isEntry) {
            defaults.set(keepingCurrent(named), forKey: aliases)
        }
        removeValues(from: defaults, key: "hiddenLauncherKinds") { $0 == "extensionCommand" }
        for key in ["iCloudSyncDisabledCategories", "iCloudSyncOptedInCategories"] {
            removeValues(from: defaults, key: key) { $0 == "extensions" }
        }
    }

    private static func removeValues(
        from defaults: UserDefaults, key: String, matching matches: (String) -> Bool
    ) {
        guard let values = defaults.stringArray(forKey: key), values.contains(where: matches) else { return }
        defaults.set(values.filter { !matches($0) }, forKey: key)
    }

    /// Drops the retired switches from what an import reads; the file itself keeps them.
    static func cleanedSettings(_ data: Data) -> Data? {
        guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            var section = root["extensions"] as? [String: Any]
        else { return nil }
        let count = section.count
        section.removeValue(forKey: "showInLauncher")
        section.removeValue(forKey: "enabled")
        guard section.count != count else { return nil }
        root["extensions"] = section.isEmpty ? nil : section
        return try? JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}

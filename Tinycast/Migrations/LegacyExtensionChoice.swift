import Foundation

/// The question a build without the old extension runtime asks before its cleanup deletes anything.
struct LegacyExtensionChoice: Sendable {
    enum Removal: Int, Sendable {
        case local = 1, localAndICloud
    }

    private static let removalConfirmedKey = "legacyExtensionRemovalConfirmed"
    private static let coveredContentKey = "legacyExtensionRemovalContent"
    private static let cloudRemovalKey = "legacyExtensionCloudRemovalConfirmed"
    /// Native extensions are due by then, so the kept release resumes update checks.
    static let updateChecksResume = DateComponents(
        calendar: Calendar(identifier: .gregorian), timeZone: .gmt, year: 2027, month: 2, day: 1
    ).date!

    /// Empty when only old data, settings or shortcuts are left.
    let installs: [LegacyExtensionFiles.Install]
    /// Everything found when asking, which is all a Remove answer covers.
    let content: Set<String>
    /// The newest release on this channel that still runs them.
    let release: AvailableRelease
    let diskImage: URL

    init?(
        defaults: UserDefaults, support: URL, caches: URL? = nil, channel: ReleaseChannel,
        architecture: ReleaseArchitecture = .current
    ) {
        guard let version = Self.lastVersion(on: channel) else { return nil }
        let content = Self.userContent(defaults: defaults, support: support, caches: caches)
        guard !content.isSubset(of: Self.coveredContent(in: defaults)) else { return nil }
        let tag = "v\(version)"
        let assets = URL(string: "https://github.com/\(ReleaseFeed.repository)/releases/download/\(tag)")!
        // The plain archive may hold only Apple silicon, so Intel asks for the universal one.
        let archive =
            switch architecture {
            case .appleSilicon: "Tinycast-\(version).zip"
            case .intel: "Tinycast-Universal-\(version).zip"
            }
        self.content = content
        installs = LegacyExtensionFiles.installs(in: support)
        release = AvailableRelease(
            version: version, tag: tag, assetURL: assets.appending(path: archive), assetSize: 0,
            signatureURL: nil, publishedAt: nil)
        diskImage = assets.appending(path: "Tinycast-\(version).dmg")
    }

    static func confirmedRemoval(in defaults: UserDefaults) -> Removal? {
        Removal(rawValue: defaults.integer(forKey: removalConfirmedKey))
    }

    /// Enabling sync later must never widen the choice shown in the dialog.
    static func confirmRemoval(
        in defaults: UserDefaults, includingICloud: Bool, covering content: Set<String> = []
    ) {
        let removal: Removal = includingICloud ? .localAndICloud : .local
        defaults.set(content.sorted(), forKey: coveredContentKey)
        defaults.set(includingICloud, forKey: cloudRemovalKey)
        defaults.set(removal.rawValue, forKey: removalConfirmedKey)
    }

    /// The iCloud part of the last answer. Sync acts on it long after the local cleanup is done.
    static func confirmedCloudRemoval(in defaults: UserDefaults) -> Removal? {
        defaults.bool(forKey: cloudRemovalKey) ? .localAndICloud : nil
    }

    private static func coveredContent(in defaults: UserDefaults) -> Set<String> {
        guard confirmedRemoval(in: defaults) != nil else { return [] }
        return Set(defaults.stringArray(forKey: coveredContentKey) ?? [])
    }

    private static func userContent(defaults: UserDefaults, support: URL, caches: URL?) -> Set<String> {
        LegacyExtensionMigration.userContent(in: defaults)
            .union(LegacyExtensionFiles.userContent(in: support, caches: caches))
    }

    /// Returns the question this launch has to ask. Otherwise finishes a confirmed cleanup, before
    /// anything else opens the data; with no answer, or in a development build, deletes nothing.
    @MainActor
    static func prepareLaunch(
        defaults: UserDefaults, support: URL, caches: URL, temporary: URL, channel: ReleaseChannel
    ) -> LegacyExtensionChoice? {
        guard channel != .development else { return nil }
        if let choice = LegacyExtensionChoice(
            defaults: defaults, support: support, caches: caches, channel: channel)
        {
            return choice
        }
        guard confirmedRemoval(in: defaults) != nil else { return nil }
        LegacyExtensionMigration.removePreferences(from: defaults)
        LegacyExtensionSync.removeDeferred(in: support)
        LegacyExtensionFiles.remove(in: support, caches: caches, temporary: temporary)

        let left = userContent(defaults: defaults, support: support, caches: caches)
        if left.isEmpty {
            // One answer covers one cleanup, so extensions put back later get a new question.
            defaults.removeObject(forKey: removalConfirmedKey)
            defaults.removeObject(forKey: coveredContentKey)
        } else {
            // Retried at the next launch without asking again, for these items only.
            defaults.set(left.intersection(coveredContent(in: defaults)).sorted(), forKey: coveredContentKey)
        }
        return nil
    }

    /// Stable names this fork's own last release with the old runtime. It never shipped a beta, so
    /// keeping there fails and changes nothing; no version at all would skip the question.
    private static func lastVersion(on channel: ReleaseChannel) -> AppVersion? {
        switch channel {
        case .stable: AppVersion("0.22.0-composer.37")
        case .beta: AppVersion("0.22.0-beta.157")
        case .development: nil
        }
    }
}

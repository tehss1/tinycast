import Foundation

/// The question a build without the old extension runtime asks before its cleanup deletes anything.
struct LegacyExtensionChoice: Sendable {
    enum Removal: Sendable {
        case local, localAndICloud
    }

    /// What one Remove click led to.
    enum Outcome {
        /// Nothing the question covers is left.
        case removed
        /// Something appeared or changed since the question, so nothing was deleted.
        case changed(LegacyExtensionChoice)
        /// The cleanup ran once, and this is still there.
        case incomplete(LegacyExtensionChoice)
    }

    /// What was there when asking, down to each file, so a later addition or replacement shows.
    private struct Snapshot: Sendable {
        let content: Set<String>
        let stamps: [String: String]

        init(defaults: UserDefaults, support: URL, caches: URL?) {
            content = LegacyExtensionMigration.userContent(in: defaults)
                .union(LegacyExtensionFiles.userContent(in: support, caches: caches))
            stamps = LegacyExtensionMigration.stamps(in: defaults)
                .merging(LegacyExtensionFiles.stamps(in: support, caches: caches)) { $1 }
        }

        /// Whatever is gone since then needs no answer.
        func isCovered(by asked: Snapshot) -> Bool {
            content.isSubset(of: asked.content) && stamps.allSatisfy { asked.stamps[$0.key] == $0.value }
        }
    }

    /// Answers earlier builds saved for a later launch to act on. Never read, only discarded.
    private static let retiredAnswerKeys = [
        "legacyExtensionRemovalConfirmed", "legacyExtensionRemovalContent",
        "legacyExtensionCloudRemovalConfirmed"
    ]
    private static let cloudRemovalKey = "legacyExtensionCloudRemovalConsent"
    /// Native extensions are due by then, so the kept release resumes update checks.
    static let updateChecksResume = DateComponents(
        calendar: Calendar(identifier: .gregorian), timeZone: .gmt, year: 2027, month: 2, day: 1
    ).date!

    /// Empty when only old data, settings or shortcuts are left.
    let installs: [LegacyExtensionFiles.Install]
    private let snapshot: Snapshot
    private let channel: ReleaseChannel
    /// The newest release on this channel that still runs them.
    let release: AvailableRelease
    let diskImage: URL

    init?(
        defaults: UserDefaults, support: URL, caches: URL? = nil, channel: ReleaseChannel,
        architecture: ReleaseArchitecture = .current
    ) {
        guard let version = Self.lastVersion(on: channel) else { return nil }
        // Read before what the dialog lists, so anything newer than this is not covered.
        let snapshot = Snapshot(defaults: defaults, support: support, caches: caches)
        guard !snapshot.content.isEmpty else { return nil }
        let tag = "v\(version)"
        let assets = URL(string: "https://github.com/\(ReleaseFeed.repository)/releases/download/\(tag)")!
        // The plain archive holds only Apple silicon. No universal one was published for this version,
        // so keeping on Intel fails and changes nothing.
        let archive =
            switch architecture {
            case .appleSilicon: "Tinycast-\(version).zip"
            case .intel: "Tinycast-Universal-\(version).zip"
            }
        self.snapshot = snapshot
        self.channel = channel
        installs = LegacyExtensionFiles.installs(in: support)
        release = AvailableRelease(
            version: version, tag: tag, assetURL: assets.appending(path: archive), assetSize: 0,
            signatureURL: nil, publishedAt: nil)
        diskImage = assets.appending(path: "Tinycast-\(version).dmg")
    }

    /// Everything found when asking, by name.
    var content: Set<String> { snapshot.content }

    /// The iCloud part of the last answer. Sync acts on it long after the local cleanup is done.
    static func confirmedCloudRemoval(in defaults: UserDefaults) -> Removal? {
        defaults.bool(forKey: cloudRemovalKey) ? .localAndICloud : nil
    }

    /// Returns the question this launch has to ask. It deletes nothing itself, whatever was answered
    /// before: only `remove`, called from the dialog, does.
    static func prepareLaunch(
        defaults: UserDefaults, support: URL, caches: URL, channel: ReleaseChannel
    ) -> LegacyExtensionChoice? {
        guard channel != .development else { return nil }
        for key in retiredAnswerKeys { defaults.removeObject(forKey: key) }
        return LegacyExtensionChoice(defaults: defaults, support: support, caches: caches, channel: channel)
    }

    /// The one cleanup a Remove click allows, over in this call. Nothing local is saved, so a crash,
    /// a failed deletion or an extension put back later always leads to a new question.
    @MainActor
    func remove(
        defaults: UserDefaults, support: URL, caches: URL, temporary: URL, includingICloud: Bool
    ) -> Outcome {
        let current = { [channel] in
            LegacyExtensionChoice(defaults: defaults, support: support, caches: caches, channel: channel)
        }
        if let found = current(), !found.snapshot.isCovered(by: snapshot) { return .changed(found) }

        // An earlier iCloud answer must not outlive this one.
        defaults.removeObject(forKey: Self.cloudRemovalKey)
        LegacyExtensionMigration.removePreferences(from: defaults)
        LegacyExtensionSync.removeDeferred(in: support)
        LegacyExtensionFiles.remove(in: support, caches: caches, temporary: temporary)
        if let left = current() { return .incomplete(left) }
        // Enabling sync later must never widen the choice shown in the dialog.
        if includingICloud { defaults.set(true, forKey: Self.cloudRemovalKey) }
        return .removed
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

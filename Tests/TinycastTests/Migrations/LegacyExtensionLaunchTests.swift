import Foundation
import Testing

@testable import Tinycast

extension MigrationsSuite {
    /// What each launch asks and deletes, over scratch folders and preferences.
    @MainActor
    @Suite("Legacy Extension Launch")
    struct LegacyExtensionLaunchTests {
        private nonisolated static let command = "extension:weather/show"
        private nonisolated static let native = "extension-command:weather/show"
        private nonisolated static let syncedInstall = "extensions.0123456789abcdef0123456789abcdef01234567"
        private nonisolated static let syncedSwitch = SyncSourceID.settings.recordName(
            for: "extensions.showInLauncher")

        /// Paths of leftovers no recognized extension explains.
        private nonisolated static let leftoverFiles = [
            "Support/extension-data/orphan.json",
            "Support/extension-support/orphan/cache/file",
            "Support/extension-commands.json",
            "Support/extension-versions.json",
            "Support/CloudSync/Deferred/\(syncedInstall)",
            "Caches/CloudSync/\(syncedInstall)"
        ]
        private nonisolated static let leftoverChoices = [
            "hotkey.extensionCommand.\(command)", "boundExtensionCommandEntryIDs",
            "extensionCustomSearchPaths", "extensionAppearances", "favoriteApps", "hiddenLauncherItems",
            "launcherAliases"
        ]

        private let scratch: ScratchDirectory
        private let preferences: ScratchDefaults
        private let support: URL
        private let caches: URL
        private let files = FileManager.default
        private var defaults: UserDefaults { preferences.defaults }

        init() throws {
            scratch = try ScratchDirectory("extension-launch")
            preferences = try ScratchDefaults("extension-launch")
            support = scratch.url.appending(path: "Support")
            caches = scratch.url.appending(path: "Caches")
            for folder in [support, caches] {
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
            }
        }

        private func launch(_ channel: ReleaseChannel = .stable) -> LegacyExtensionChoice? {
            LegacyExtensionChoice.prepareLaunch(
                defaults: defaults, support: support, caches: caches, channel: channel)
        }

        @discardableResult
        private func remove(
            _ choice: LegacyExtensionChoice, includingICloud: Bool = false
        ) -> LegacyExtensionChoice.Outcome {
            choice.remove(
                defaults: defaults, support: support, caches: caches,
                temporary: scratch.url.appending(path: "Temp"), includingICloud: includingICloud)
        }

        /// The new question a Remove click led to because something was not covered.
        private func changed(_ outcome: LegacyExtensionChoice.Outcome) -> LegacyExtensionChoice? {
            guard case .changed(let choice) = outcome else { return nil }
            return choice
        }

        /// The new question a Remove click led to because something could not be deleted.
        private func incomplete(_ outcome: LegacyExtensionChoice.Outcome) -> LegacyExtensionChoice? {
            guard case .incomplete(let choice) = outcome else { return nil }
            return choice
        }

        private func isRemoved(_ outcome: LegacyExtensionChoice.Outcome) -> Bool {
            guard case .removed = outcome else { return false }
            return true
        }

        /// What an earlier build saved for its next launch to act on.
        private func saveOldAnswer(_ answer: Any, covering content: Set<String>) {
            defaults.set(answer, forKey: "legacyExtensionRemovalConfirmed")
            defaults.set(content.sorted(), forKey: "legacyExtensionRemovalContent")
            defaults.set(true, forKey: "legacyExtensionCloudRemovalConfirmed")
        }

        private var savedAnswers: [String] {
            defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("legacyExtension") }
        }

        @discardableResult
        private func write(_ path: String, _ contents: String = "fixture") throws -> URL {
            let file = scratch.url.appending(path: path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: file)
            return file
        }

        private func install(_ name: String = "weather") throws {
            try write(
                "Support/extensions/\(name)/package.json",
                #"{"name":"\#(name)","commands":[{"name":"show","title":"Show"}]}"#)
            try write("Support/extensions/\(name)/show.js")
        }

        private func choose(_ key: String) {
            switch key {
            case "launcherAliases": defaults.set([Self.command: "w"], forKey: key)
            case "extensionAppearances": defaults.set(Data(#"{"weather":{}}"#.utf8), forKey: key)
            case let key where key.hasPrefix("hotkey."): defaults.set("binding", forKey: key)
            default: defaults.set([Self.command], forKey: key)
            }
        }

        private func exists(_ path: String) -> Bool {
            files.fileExists(atPath: scratch.url.appending(path: path).path)
        }

        private func setPermissions(_ mode: Int, _ path: String) throws {
            try files.setAttributes(
                [.posixPermissions: mode], ofItemAtPath: scratch.url.appending(path: path).path)
        }

        // MARK: Asking first

        @Test(arguments: leftoverFiles)
        func aLeftoverFileAsksBeforeItIsDeleted(path: String) throws {
            try write(path)
            for _ in 0..<2 {
                let choice = try #require(launch())
                #expect(choice.installs.isEmpty)
                #expect(exists(path))
            }

            remove(try #require(launch()))
            #expect(launch() == nil)
            #expect(!exists(path))
            #expect(savedAnswers.isEmpty)
        }

        @Test(arguments: leftoverChoices)
        func aLeftoverChoiceAsksBeforeItIsDeleted(key: String) throws {
            choose(key)
            for _ in 0..<2 {
                #expect(launch() != nil)
                #expect(!LegacyExtensionMigration.userContent(in: defaults).isEmpty)
            }

            remove(try #require(launch()))
            #expect(launch() == nil)
            #expect(LegacyExtensionMigration.userContent(in: defaults).isEmpty)
        }

        @Test func launcherLearningAsksBeforeItIsDeleted() throws {
            let visit = LauncherVisit(anchor: .distantFuture, openedAt: .now, searchTerms: ["city"])
            let file = support.appending(path: "launcher-ranking.json")
            try JSONEncoder().encode([Self.command: visit, Self.native: visit]).write(to: file)
            remove(try #require(launch()))
            #expect(launch() == nil)
            let stored = try JSONDecoder().decode([String: LauncherVisit].self, from: Data(contentsOf: file))
            #expect(stored == [Self.native: visit])
        }

        @Test func aDeferredShortcutAsksBeforeItIsDeleted() throws {
            let sync = support.appending(path: "CloudSync")
            let name = SyncSourceID.launcherShortcuts.recordName(for: Self.command)
            let note = SyncSourceID.notes.recordName(for: "project")
            let store = CloudSyncStateStore(directory: sync)
            store.deferArrival(name, key: Self.command, payload: Data("old".utf8))
            store.deferArrival(note, key: "project", payload: Data("note".utf8))
            store.flush()

            let choice = try #require(launch())
            #expect(choice.content == ["CloudSync/Deferred/\(name)"])
            #expect(exists("Support/CloudSync/Deferred/\(name)"))
            remove(choice)
            #expect(launch() == nil)
            #expect(!exists("Support/CloudSync/Deferred/\(name)"))
            #expect(exists("Support/CloudSync/Deferred/\(note)"))
            #expect(Set(CloudSyncStateStore(directory: sync).state.deferred.keys) == [note])
        }

        @Test func aLinkAsksAndOnlyTheLinkIsRemoved() throws {
            let outside = try write("Outside/weather/file")
            try files.createSymbolicLink(
                at: support.appending(path: "extensions"),
                withDestinationURL: scratch.url.appending(path: "Outside"))
            remove(try #require(launch()))
            #expect(launch() == nil)
            #expect((try? files.attributesOfItem(atPath: support.appending(path: "extensions").path)) == nil)
            #expect(files.fileExists(atPath: outside.path))
        }

        // MARK: Nothing to ask about

        @Test func switchesAndEmptyFoldersNeitherAskNorChange() throws {
            for key in ["extensionsShowInLauncher", "raycastBackupNoticeAcknowledged"] {
                defaults.set(true, forKey: key)
            }
            defaults.set("npm", forKey: "extensionPackageManager")
            defaults.set(["extensionCommand"], forKey: "hiddenLauncherKinds")
            defaults.set(["extensions"], forKey: "iCloudSyncDisabledCategories")
            defaults.set([String](), forKey: "boundExtensionCommandEntryIDs")
            defaults.set(Data("{}".utf8), forKey: "extensionAppearances")
            defaults.set([Self.native, "app"], forKey: "favoriteApps")
            try write("Support/extensions/.DS_Store")
            try write("Support/extension-data/.DS_Store")
            try write("Support/extension-commands.json", "{}")
            try write("Support/CloudSync/Deferred/\(Self.syncedSwitch)")
            try files.createDirectory(
                at: support.appending(path: "extension-support/weather"), withIntermediateDirectories: true)

            #expect(launch() == nil)
            #expect(defaults.bool(forKey: "extensionsShowInLauncher"))
            #expect(defaults.bool(forKey: "raycastBackupNoticeAcknowledged"))
            #expect(defaults.string(forKey: "extensionPackageManager") == "npm")
            #expect(defaults.stringArray(forKey: "hiddenLauncherKinds") == ["extensionCommand"])
            #expect(defaults.stringArray(forKey: "iCloudSyncDisabledCategories") == ["extensions"])
            #expect(exists("Support/extensions/.DS_Store"))
            #expect(exists("Support/extension-commands.json"))
            #expect(exists("Support/extension-support/weather"))
            #expect(exists("Support/CloudSync/Deferred/\(Self.syncedSwitch)"))
        }

        @Test func aFreshMacIsNeverAsked() {
            #expect(launch() == nil)
            #expect(launch(.beta) == nil)
        }

        @Test func developmentBuildsNeitherAskNorDelete() throws {
            try install()
            for path in Self.leftoverFiles { try write(path) }
            for key in Self.leftoverChoices { choose(key) }
            let choices = LegacyExtensionMigration.userContent(in: defaults)
            // Not even an answer left in the shared folders lets one clean up.
            saveOldAnswer(2, covering: choices)

            #expect(launch(.development) == nil)
            #expect(exists("Support/extensions/weather/show.js"))
            for path in Self.leftoverFiles { #expect(exists(path)) }
            #expect(LegacyExtensionMigration.userContent(in: defaults) == choices)
        }

        // MARK: One click, one cleanup

        @Test func removeCleansUpAtOnceAndSavesNoAnswer() throws {
            try install()
            for path in Self.leftoverFiles { try write(path) }
            for key in Self.leftoverChoices { choose(key) }
            let asked = try #require(launch())
            #expect(isRemoved(remove(asked)))

            #expect(!exists("Support/extensions"))
            for path in Self.leftoverFiles { #expect(!exists(path)) }
            #expect(LegacyExtensionMigration.userContent(in: defaults).isEmpty)
            #expect(savedAnswers.isEmpty)
            #expect(launch() == nil)
        }

        @Test func anExtensionPutBackAfterRemoveAsksAgain() throws {
            try install()
            remove(try #require(launch()))
            #expect(launch() == nil)
            #expect(!exists("Support/extensions"))
            #expect(launch() == nil)

            try install()
            let choice = try #require(launch())
            #expect(choice.installs.map(\.title) == ["weather"])
            #expect(exists("Support/extensions/weather/show.js"))
        }

        @Test func aQuestionInterruptedBeforeItsCleanupAsksAgain() throws {
            try install()
            try write("Support/extension-data/weather.json")
            let asked = try #require(launch())
            #expect(savedAnswers.isEmpty)
            let again = try #require(launch())
            #expect(again.content == asked.content)
            #expect(exists("Support/extensions/weather/show.js"))
            #expect(exists("Support/extension-data/weather.json"))
        }

        @Test func anInterruptedCleanupAsksAgain() throws {
            try install()
            try write("Support/extension-data/weather.json")
            // The crash came after the script went but before the manifest or the data did.
            try files.removeItem(at: support.appending(path: "extensions/weather/show.js"))

            for _ in 0..<2 {
                let choice = try #require(launch())
                #expect(choice.content == ["extensions/weather", "extension-data/weather.json"])
                #expect(exists("Support/extensions/weather/package.json"))
                #expect(exists("Support/extension-data/weather.json"))
            }
            let asked = try #require(launch())
            #expect(isRemoved(remove(asked)))
            #expect(!exists("Support/extensions"))
            #expect(!exists("Support/extension-data"))
        }

        @Test func aFailedDeletionAsksAgainAtTheNextLaunch() throws {
            let folder = "Support/extension-support/weather"
            try write("\(folder)/file")
            try write("Support/extension-data/weather.json")
            try setPermissions(0o555, folder)
            defer { try? setPermissions(0o755, folder) }
            let asked = try #require(launch())
            let left = try #require(incomplete(remove(asked)))
            #expect(left.content == ["extension-support/weather"])
            #expect(!exists("Support/extension-data"))
            #expect(savedAnswers.isEmpty)

            // Even once the file can be deleted, a launch only asks.
            try setPermissions(0o755, folder)
            for _ in 0..<2 {
                let again = try #require(launch())
                #expect(again.content == left.content)
                #expect(exists("\(folder)/file"))
            }

            // A new file in the same folder is not part of what the first answer left behind.
            try write("\(folder)/new")
            let latest = try #require(launch())
            #expect(changed(remove(left)) != nil)
            #expect(exists("\(folder)/file"))
            #expect(exists("\(folder)/new"))
            #expect(isRemoved(remove(latest)))
            #expect(!exists(folder))
        }

        @Test func contentPutBackAfterAFailedDeletionAsksAgain() throws {
            let folder = "Support/extensions/weather"
            try install()
            try write("Support/extension-support/weather/file")
            try setPermissions(0o555, folder)
            defer { try? setPermissions(0o755, folder) }
            let asked = try #require(launch())
            let left = try #require(incomplete(remove(asked)))
            #expect(left.content == ["extensions/weather"])

            try setPermissions(0o755, folder)
            try files.removeItem(at: scratch.url.appending(path: folder))
            try install()
            try write("\(folder)/mine.txt")
            try write("Support/extension-support/weather/new")
            let again = try #require(launch())
            #expect(again.content == ["extensions/weather", "extension-support/weather"])
            // The answer given in the same session does not stretch to it either.
            #expect(changed(remove(left)) != nil)
            #expect(exists("\(folder)/mine.txt"))
            #expect(exists("\(folder)/show.js"))
            #expect(exists("Support/extension-support/weather/new"))
        }

        /// Each one changes what a question that is still open covers.
        private nonisolated static let additions = [
            "Support/extension-support/weather/cache/new", "Support/extension-support/weather/cache/file",
            "Support/extension-data/github.json", "Support/extensions/weather/assets/new.png",
            "Support/CloudSync/Deferred/\(syncedInstall)", "Caches/CloudSync/\(syncedInstall)"
        ]

        @Test(arguments: additions)
        func contentThatAppearsWhileAskingStopsTheCleanup(path: String) throws {
            try install()
            try write("Support/extension-support/weather/cache/file")
            let asked = try #require(launch())
            try write(path, "added while the question was open")

            let choice = try #require(changed(remove(asked)))
            #expect(exists(path))
            #expect(exists("Support/extensions/weather/show.js"))
            #expect(exists("Support/extension-support/weather/cache/file"))
            #expect(isRemoved(remove(choice)))
            #expect(!exists(path))
        }

        @Test func anExtensionAddedWhileAskingStopsTheCleanup() throws {
            try install()
            let asked = try #require(launch())
            try install("github")
            let choice = try #require(changed(remove(asked)))
            #expect(choice.installs.map(\.title) == ["github", "weather"])
            #expect(exists("Support/extensions/weather/show.js"))
            #expect(exists("Support/extensions/github/show.js"))
        }

        @Test func aSettingChangedWhileAskingStopsTheCleanup() throws {
            choose("launcherAliases")
            let asked = try #require(launch())
            defaults.set([Self.command: "new"], forKey: "launcherAliases")
            #expect(changed(remove(asked)) != nil)
            let aliases = defaults.dictionary(forKey: "launcherAliases") as? [String: String]
            #expect(aliases == [Self.command: "new"])
        }

        @Test func whatIsGoneSinceAskingNeedsNoNewQuestion() throws {
            try install()
            try write("Support/extension-data/weather.json")
            let asked = try #require(launch())
            try files.removeItem(at: support.appending(path: "extension-data"))
            #expect(isRemoved(remove(asked)))
            #expect(!exists("Support/extensions"))
        }

        @Test(arguments: [1, 2])
        func anAnswerFromAnEarlierBuildDeletesNothing(answer: Int) throws {
            try install()
            try write("Support/extension-data/weather.json")
            saveOldAnswer(answer, covering: ["extensions/weather", "extension-data/weather.json"])
            for _ in 0..<2 {
                #expect(launch() != nil)
                #expect(exists("Support/extensions/weather/show.js"))
                #expect(exists("Support/extension-data/weather.json"))
                #expect(LegacyExtensionChoice.confirmedCloudRemoval(in: defaults) == nil)
                #expect(savedAnswers.isEmpty)
            }
        }

        // MARK: Unreadable locations

        @Test(arguments: [
            "Support", "Support/extensions", "Support/extensions/weather", "Support/extension-data",
            "Support/extension-support", "Support/CloudSync", "Support/CloudSync/Deferred", "Caches/CloudSync"
        ])
        func anUnlistableFolderAsks(path: String) throws {
            try files.createDirectory(
                at: scratch.url.appending(path: path), withIntermediateDirectories: true)
            if path == "Support/CloudSync" { try write("Support/CloudSync/state.json", "{}") }
            try setPermissions(0o000, path)
            defer { try? setPermissions(0o755, path) }
            let choice = try #require(launch())
            #expect(choice.installs.isEmpty)
            #expect(exists(path))
        }

        @Test(arguments: [
            "Support/extensions/weather/package.json", "Support/extension-commands.json",
            "Support/launcher-ranking.json", "Support/CloudSync/state.json"
        ])
        func anUnreadableFileAsks(path: String) throws {
            try write(path, "{}")
            try setPermissions(0o000, path)
            defer { try? setPermissions(0o644, path) }
            #expect(launch() != nil)
            #expect(exists(path))
        }

        // MARK: iCloud

        @Test func aLocalAnswerNeverReachesICloud() throws {
            try install()
            remove(try #require(launch()))
            #expect(launch() == nil)
            defaults.set(true, forKey: "iCloudSyncEnabled")
            #expect(LegacyExtensionChoice.confirmedCloudRemoval(in: defaults) == nil)
        }

        @Test func anICloudAnswerOutlivesTheLocalCleanupUntilALocalOne() throws {
            try install()
            remove(try #require(launch()), includingICloud: true)
            #expect(launch() == nil)
            #expect(LegacyExtensionChoice.confirmedCloudRemoval(in: defaults) == .localAndICloud)

            // iCloud consent never stands in for the question about this Mac.
            try install()
            remove(try #require(launch()))
            #expect(LegacyExtensionChoice.confirmedCloudRemoval(in: defaults) == nil)
        }

        @Test func onlyACompletedRemoveGivesICloudConsent() throws {
            let folder = "Support/extension-support/weather"
            try write("\(folder)/file")
            let opened = try #require(launch())
            try write("\(folder)/new")
            let choice = try #require(changed(remove(opened, includingICloud: true)))
            #expect(LegacyExtensionChoice.confirmedCloudRemoval(in: defaults) == nil)

            try setPermissions(0o555, folder)
            defer { try? setPermissions(0o755, folder) }
            #expect(incomplete(remove(choice, includingICloud: true)) != nil)
            #expect(LegacyExtensionChoice.confirmedCloudRemoval(in: defaults) == nil)
        }

        @Test func forgettingSyncKeepsWhatOldExtensionsSynced() throws {
            let sync = support.appending(path: "CloudSync")
            let name = SyncSourceID.launcherShortcuts.recordName(for: Self.command)
            let note = SyncSourceID.notes.recordName(for: "project")
            try write("Support/CloudSync/Deferred/\(Self.syncedInstall)")
            let store = CloudSyncStateStore(directory: sync)
            store.deferArrival(name, key: Self.command, payload: Data("old".utf8))
            store.deferArrival(note, key: "project", payload: Data("note".utf8))
            store.reset()
            store.flush()
            #expect(exists("Support/CloudSync/Deferred/\(Self.syncedInstall)"))
            #expect(exists("Support/CloudSync/Deferred/\(name)"))
            #expect(!exists("Support/CloudSync/Deferred/\(note)"))
            #expect(Set(store.state.deferred.keys) == [name])
        }
    }
}

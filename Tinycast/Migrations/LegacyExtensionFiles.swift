import Foundation
import OSLog

enum LegacyExtensionFiles {
    struct Install: Hashable, Sendable {
        let title: String
        let icon: URL?
    }

    private struct Manifest {
        let title: String
        let icon: String?
        let scripts: Set<String>
    }

    /// An install in the order a retry needs: everything else goes before the script and manifest.
    private struct Plan {
        let details: Manifest
        let manifest: URL
        let script: URL?
        let others: [URL]
    }

    /// What `remove` does with a child of `extensions/`. Detection reads it too, so they agree.
    private enum Child {
        case kept, finderMetadata, link, unrecognized, unreadable
        case install(Plan)
    }

    private enum Kind {
        case missing, unreadable, directory, file, link, other
    }

    private static let logger = Logger(subsystem: "com.tinycast", category: "ExtensionCleanup")
    private static let dataNames = [
        "extension-data", "extension-support", "extension-commands.json", "extension-versions.json"
    ]
    private static let finderMetadata = ".DS_Store"

    /// The installs `remove` would delete, sorted for display.
    static func installs(in support: URL) -> [Install] {
        let root = support.appending(path: "extensions")
        guard kind(of: root) == .directory else { return [] }
        return contents(of: root)
            .compactMap { folder in
                guard case .install(let plan) = child(folder) else { return nil }
                return Install(
                    title: plan.details.title, icon: plan.details.icon.flatMap { icon($0, in: folder) })
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Names the user content `remove` would delete, and every location it cannot rule out.
    static func userContent(in support: URL, caches: URL?) -> Set<String> {
        var found: Set<String> = []
        switch kind(of: support) {
        case .directory:
            for name in dataNames { found.formUnion(savedData(name, in: support)) }
            found.formUnion(installContent(in: support.appending(path: "extensions")))
            let sync = support.appending(path: "CloudSync")
            switch kind(of: sync) {
            case .directory:
                let deferred = sync.appending(path: "Deferred")
                if kind(of: deferred) != .link {
                    found.formUnion(syncContent(in: deferred, label: "CloudSync/Deferred"))
                    found.formUnion(deferredContent(in: sync.appending(path: "state.json")))
                }
            case .unreadable: found.insert("CloudSync")
            default: break
            }
            found.formUnion(rankingContent(at: support.appending(path: rankingName)))
        case .unreadable: found.insert("Application Support")
        default: break
        }
        if let caches {
            switch kind(of: caches) {
            case .directory:
                found.formUnion(
                    syncContent(in: caches.appending(path: "CloudSync"), label: "Caches/CloudSync"))
            case .unreadable: found.insert("Caches")
            default: break
            }
        }
        return found
    }

    private static func savedData(_ name: String, in support: URL) -> [String] {
        let item = support.appending(path: name)
        switch kind(of: item) {
        case .missing: return []
        case .unreadable, .link, .other: return [name]
        case .file:
            guard let data = try? Data(contentsOf: item) else { return [name] }
            return LegacyExtensionMigration.isBlank(data) ? [] : [name]
        case .directory:
            guard let children = listing(of: item) else { return [name] }
            return children.filter { !isBlank($0) }.map { "\(name)/\($0.lastPathComponent)" }
        }
    }

    /// The old runtime made an empty folder for every extension it ran.
    private static func isBlank(_ item: URL) -> Bool {
        if item.lastPathComponent == finderMetadata { return true }
        guard kind(of: item) == .directory, let children = listing(of: item) else { return false }
        return children.allSatisfy { $0.lastPathComponent == finderMetadata }
    }

    private static func installContent(in root: URL) -> [String] {
        switch kind(of: root) {
        case .missing, .file, .other: return []
        case .unreadable, .link: return ["extensions"]
        case .directory:
            guard let children = listing(of: root) else { return ["extensions"] }
            return children.compactMap { url -> String? in
                switch child(url) {
                case .kept, .finderMetadata, .unrecognized: return nil
                case .link, .unreadable, .install: return "extensions/\(url.lastPathComponent)"
                }
            }
        }
    }

    private static func syncContent(in directory: URL, label: String) -> [String] {
        switch kind(of: directory) {
        case .missing, .file, .link, .other: return []
        case .unreadable: return [label]
        case .directory:
            guard let files = listing(of: directory) else { return [label] }
            return files.compactMap { file -> String? in
                let name = file.lastPathComponent
                guard LegacyExtensionSync.isRecord(name), !LegacyExtensionSync.isSwitch(name),
                    [.file, .unreadable].contains(kind(of: file))
                else { return nil }
                return "\(label)/\(name)"
            }
        }
    }

    /// Only the index names the entry behind a shortcut's hash.
    private static func deferredContent(in index: URL) -> [String] {
        guard kind(of: index) != .missing else { return [] }
        guard let data = try? Data(contentsOf: index) else { return ["CloudSync/state.json"] }
        guard let state = try? JSONDecoder().decode(CloudSyncStateStore.State.self, from: data) else {
            return []
        }
        return LegacyExtensionSync.deferredNames(in: state)
            .filter { !LegacyExtensionSync.isSwitch($0) && state.deferred[$0]?.isDeletion == false }
            .map { "CloudSync/Deferred/\($0)" }
    }

    /// Every file `remove` would delete, at any depth, with what tells it from a replacement. Empty
    /// folders and Finder metadata do not count, as in `userContent`.
    static func stamps(in support: URL, caches: URL?) -> [String: String] {
        var found: [String: String] = [:]
        if kind(of: support) == .directory {
            for name in dataNames { stamp(support.appending(path: name), as: name, into: &found) }
            let root = support.appending(path: "extensions")
            if kind(of: root) == .link { stamp(root, as: "extensions", into: &found) }
            for item in contents(of: root) {
                switch child(item) {
                case .kept, .finderMetadata, .unrecognized: break
                case .link, .unreadable, .install:
                    stamp(item, as: "extensions/\(item.lastPathComponent)", into: &found)
                }
            }
            let sync = support.appending(path: "CloudSync")
            if kind(of: sync) == .directory {
                let shortcuts = Set(deferredContent(in: sync.appending(path: "state.json")))
                for file in contents(of: sync.appending(path: "Deferred")) {
                    let name = "CloudSync/Deferred/\(file.lastPathComponent)"
                    guard shortcuts.contains(name) || LegacyExtensionSync.isRecord(file.lastPathComponent)
                    else { continue }
                    stamp(file, as: name, into: &found)
                }
            }
            if let data = try? Data(contentsOf: support.appending(path: rankingName)) {
                for (key, visit) in visits(in: data) where LegacyExtensionMigration.isEntry(key) {
                    found["\(rankingName)/\(key)"] = "\(visit)"
                }
            }
        }
        if let caches, kind(of: caches) == .directory {
            for file in contents(of: caches.appending(path: "CloudSync"))
            where LegacyExtensionSync.isRecord(file.lastPathComponent) {
                stamp(file, as: "Caches/CloudSync/\(file.lastPathComponent)", into: &found)
            }
        }
        return found
    }

    private static func stamp(_ item: URL, as name: String, into found: inout [String: String]) {
        guard item.lastPathComponent != finderMetadata else { return }
        var info = stat()
        guard lstat(item.path, &info) == 0 else {
            if errno != ENOENT, errno != ENOTDIR { found[name] = "unreadable" }
            return
        }
        // Never followed: a link is an item of its own.
        guard info.st_mode & S_IFMT == S_IFDIR else {
            let modified = info.st_mtimespec
            found[name] = "\(info.st_ino) \(info.st_size) \(modified.tv_sec).\(modified.tv_nsec)"
            return
        }
        guard let children = listing(of: item) else {
            found[name] = "unreadable"
            return
        }
        for child in children { stamp(child, as: "\(name)/\(child.lastPathComponent)", into: &found) }
    }

    /// Icons usually live in `assets/`, but a few manifests point at the extension's root.
    private static func icon(_ name: String, in folder: URL) -> URL? {
        [folder.appending(path: "assets").appending(path: name), folder.appending(path: name)]
            .first { type(of: $0) == .typeRegular }
    }

    /// Only the cleanup a Remove click allows calls this, before any store opens what it deletes.
    static func remove(in support: URL, caches: URL, temporary: URL) {
        if type(of: support) == .typeDirectory {
            for name in dataNames { removeItem(support.appending(path: name)) }
            removeRanking(at: support.appending(path: rankingName))
            removeInstalls(in: support.appending(path: "extensions"))
            // A deferred payload reaches disk before its entry in state.json.
            let sync = support.appending(path: "CloudSync")
            if type(of: sync) == .typeDirectory {
                removeSyncFiles(in: sync.appending(path: "Deferred"))
            }
        }
        if type(of: caches) == .typeDirectory {
            removeSyncFiles(in: caches.appending(path: "CloudSync"))
        }
        let prefix = "tinycast-install-"
        for file in contents(of: temporary) {
            let name = file.lastPathComponent
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                type(of: file) == .typeDirectory
            else { continue }
            removeItem(file)
        }
    }

    private static func removeSyncFiles(in directory: URL) {
        for file in contents(of: directory)
        where LegacyExtensionSync.isRecord(file.lastPathComponent) && type(of: file) == .typeRegular {
            removeItem(file)
        }
    }

    private static func removeInstalls(in directory: URL) {
        if type(of: directory) == .typeSymbolicLink {
            removeItem(directory)
            return
        }
        guard type(of: directory) == .typeDirectory else { return }
        for url in contents(of: directory) {
            switch child(url) {
            case .kept: break
            case .finderMetadata, .link: removeItem(url)
            case .unrecognized, .unreadable: removeIfEmpty(url)
            case .install(let plan):
                removeInstall(plan)
                removeIfEmpty(url)
            }
        }
        removeIfEmpty(directory)
    }

    private static func child(_ url: URL) -> Child {
        // On a case-insensitive volume the root can also be the native Extensions directory.
        guard url.pathExtension.lowercased() != "tcext" else { return .kept }
        let found = kind(of: url)
        if found == .link { return .link }
        if url.lastPathComponent == finderMetadata { return .finderMetadata }
        if found == .unreadable { return .unreadable }
        guard found == .directory else { return .kept }
        guard let files = listing(of: url) else { return .unreadable }
        guard let manifest = files.first(where: { $0.lastPathComponent == "package.json" }) else {
            return .unrecognized
        }
        let state = kind(of: manifest)
        if state == .unreadable
            || (state == .file && !FileManager.default.isReadableFile(atPath: manifest.path))
        {
            return .unreadable
        }
        guard let details = readManifest(at: manifest, folder: url.lastPathComponent) else {
            return .unrecognized
        }
        // A retry needs the manifest and one compiled command until all other files are gone.
        let script = files.first {
            details.scripts.contains($0.lastPathComponent) && type(of: $0) == .typeRegular
        }
        guard script != nil || files.count == 1 else { return .unrecognized }
        return .install(
            Plan(
                details: details, manifest: manifest, script: script,
                others: files.filter { $0 != manifest && $0 != script }))
    }

    private static func removeInstall(_ plan: Plan) {
        for file in plan.others {
            guard removeItem(file) else { return }
        }
        if let script = plan.script {
            guard removeItem(script) else { return }
        }
        removeItem(plan.manifest)
    }

    private static func readManifest(at manifest: URL, folder: String) -> Manifest? {
        guard type(of: manifest) == .typeRegular,
            let data = try? Data(contentsOf: manifest),
            let package = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let name = package["name"] as? String,
            name.replacingOccurrences(of: "/", with: "-") == folder,
            let commands = package["commands"] as? [Any]
        else { return nil }
        if let platforms = package["platforms"] as? [String],
            !platforms.contains(where: { $0.caseInsensitiveCompare("macOS") == .orderedSame })
        {
            return nil
        }
        let scripts = Set(
            commands.compactMap { command -> String? in
                guard let command = command as? [String: Any], command["title"] is String,
                    let name = command["name"] as? String
                else { return nil }
                return name + ".js"
            })
        guard !scripts.isEmpty else { return nil }
        return Manifest(
            title: package["title"] as? String ?? name, icon: package["icon"] as? String, scripts: scripts)
    }

    private static func removeIfEmpty(_ directory: URL) {
        guard rmdir(directory.path) != 0 else { return }
        let code = errno
        guard code != ENOTEMPTY, code != ENOENT else { return }
        logger.error("Unable to remove the empty legacy extensions directory: \(code)")
    }

    private static func type(of url: URL) -> FileAttributeType? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.type] as? FileAttributeType
    }

    /// Unlike `type(of:)`, tells a missing item from one that cannot be inspected.
    private static func kind(of url: URL) -> Kind {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            return errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: return .directory
        case S_IFREG: return .file
        case S_IFLNK: return .link
        default: return .other
        }
    }

    private static func contents(of directory: URL) -> [URL] {
        guard type(of: directory) == .typeDirectory else { return [] }
        return listing(of: directory) ?? []
    }

    /// Nil when the directory cannot be listed.
    private static func listing(of directory: URL) -> [URL]? {
        do {
            return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch {
            logger.error("Cannot list legacy extension files: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: Launcher learning

    private static let rankingName = "launcher-ranking.json"

    private static func rankingContent(at file: URL) -> [String] {
        guard kind(of: file) != .missing else { return [] }
        guard let data = try? Data(contentsOf: file) else { return [rankingName] }
        return visits(in: data).keys
            .filter { LegacyExtensionMigration.isEntry($0) }
            .map { "\(rankingName)/\($0)" }
    }

    private static func removeRanking(at file: URL) {
        guard let data = try? Data(contentsOf: file) else { return }
        let stored = visits(in: data)
        let current = LegacyExtensionMigration.keepingCurrent(stored)
        guard current.count != stored.count else { return }
        do {
            try JSONEncoder().encode(current).write(to: file, options: .atomic)
        } catch {
            logger.error("Cannot clean the launcher ranking: \(error.localizedDescription)")
        }
    }

    private static func visits(in data: Data) -> [String: LauncherVisit] {
        (try? JSONDecoder().decode([String: LauncherVisit].self, from: data)) ?? [:]
    }

    @discardableResult
    private static func removeItem(_ url: URL) -> Bool {
        do {
            try FileManager.default.removeItem(atPath: url.path)
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return true
        } catch {
            logger.error("Cannot remove legacy extension files: \(error.localizedDescription)")
            return false
        }
    }
}

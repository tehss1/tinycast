import CloudKit
import Foundation
import OSLog
import os

@MainActor
final class CloudSyncStateStore {
    struct State: Codable, Sendable {
        var engine: CKSyncEngine.State.Serialization?
        var ledger = SyncLedger()
        var deviceID = UUID().uuidString
        var deviceName: String?
        /// The other Macs as last fetched; the engine never fetches a record twice.
        var devices: [String: SyncDevice] = [:]
        /// What this build syncs; a change re-fetches everything older builds skipped.
        var catalog: String?
        var deferred: [String: Deferred] = [:]
        var legacyExtensionFavorites: [LegacyExtensionSync.Favorite]?

        var waitingCategories: Set<SyncCategory> {
            Set(
                deferred.compactMap { name, item in
                    SyncSourceID(recordName: name)?.category(of: item.key)
                })
        }
    }

    struct Deferred: Codable, Sendable {
        let key: String
        let isDeletion: Bool
    }

    /// A deferred arrival: a payload, or nil for a deletion.
    struct Arrival {
        let key: String
        let payload: Data?
    }

    private nonisolated static let logger = Logger(subsystem: "com.tinycast", category: "CloudSync")
    private static let saveDelay: Duration = .seconds(1)

    private(set) var state: State
    private let directory: URL
    private var saveTask: Task<Void, Never>?
    private var saveRevision = 0
    private let saveOrder = OSAllocatedUnfairLock(initialState: 0)

    init(
        directory: URL = AppPaths.applicationSupport().appending(
            path: "CloudSync", directoryHint: .isDirectory)
    ) {
        self.directory = directory
        let data = try? Data(contentsOf: directory.appending(path: "state.json"))
        state = data.flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    func update(_ change: (inout State) -> Void) {
        change(&state)
        scheduleSave()
    }

    /// Forgets everything sync knew, keeping only this Mac's identity.
    func reset() {
        let identity = (state.deviceID, state.deviceName)
        let retired = LegacyExtensionSync.deferredNames(in: state)
        let deferred = state.deferred.filter { retired.contains($0.key) }
        state = State()
        (state.deviceID, state.deviceName) = identity
        // Only a confirmed cleanup deletes what old extensions synced.
        state.deferred = deferred
        let files = (try? FileManager.default.contentsOfDirectory(atPath: deferredDirectory.path)) ?? []
        let removed = files.filter { deferred[$0] == nil && !LegacyExtensionSync.isRecord($0) }
        if removed.count == files.count {
            try? FileManager.default.removeItem(at: deferredDirectory)
        } else {
            for name in removed {
                try? FileManager.default.removeItem(at: deferredDirectory.appending(path: name))
            }
        }
        scheduleSave()
    }

    func flush() {
        guard saveTask != nil else { return }
        _ = saveImmediately()
    }

    func forgetClipboardForRebuild() -> Bool {
        state.ledger.forget(.clipboardText)
        state.ledger.forget(.clipboardImages)
        // The saved engine also holds a change cursor and pending writes from the old history.
        state.engine = nil
        return saveImmediately()
    }

    private func saveImmediately() -> Bool {
        saveTask?.cancel()
        saveTask = nil
        saveRevision += 1
        return Self.write(state, to: directory, revision: saveRevision, saveOrder: saveOrder)
    }

    // MARK: Deferred arrivals

    func clearDeferred(in category: SyncCategory) {
        let names = state.deferred.compactMap { name, entry in
            SyncSourceID(recordName: name)?.category(of: entry.key) == category ? name : nil
        }
        clearDeferred(names)
    }

    func deferArrival(_ name: String, key: String, payload: Data?) {
        if let payload {
            try? FileManager.default.createDirectory(at: deferredDirectory, withIntermediateDirectories: true)
            try? payload.write(to: deferredDirectory.appending(path: name), options: [.atomic])
        }
        update { $0.deferred[name] = Deferred(key: key, isDeletion: payload == nil) }
    }

    func hasDeferred(of source: SyncSourceID) -> Bool {
        state.deferred.keys.contains { SyncSourceID(recordName: $0) == source }
    }

    func deferredArrivals(of source: SyncSourceID) -> [String: Arrival] {
        var arrivals: [String: Arrival] = [:]
        for (name, deferred) in state.deferred where SyncSourceID(recordName: name) == source {
            let payload =
                deferred.isDeletion ? nil : try? Data(contentsOf: deferredDirectory.appending(path: name))
            guard deferred.isDeletion || payload != nil else { continue }
            arrivals[name] = Arrival(key: deferred.key, payload: payload)
        }
        return arrivals
    }

    func clearDeferred(_ names: some Collection<String>) {
        guard !names.isEmpty else { return }
        for name in names { try? FileManager.default.removeItem(at: deferredDirectory.appending(path: name)) }
        update { state in for name in names { state.deferred[name] = nil } }
    }

    // MARK: Writing

    private var deferredDirectory: URL { directory.appending(path: "Deferred", directoryHint: .isDirectory) }

    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled, let self else { return }
            saveTask = nil
            saveRevision += 1
            await Self.writeOffMain(state, to: directory, revision: saveRevision, saveOrder: saveOrder)
        }
    }

    @concurrent
    private static func writeOffMain(
        _ state: State, to directory: URL, revision: Int, saveOrder: OSAllocatedUnfairLock<Int>
    ) async {
        _ = write(state, to: directory, revision: revision, saveOrder: saveOrder)
    }

    private nonisolated static func write(
        _ state: State, to directory: URL, revision: Int, saveOrder: OSAllocatedUnfairLock<Int>
    ) -> Bool {
        saveOrder.withLock { latest in
            // An older delayed write must not put a forgotten ledger back on disk.
            guard revision > latest else { return false }
            latest = revision
            do {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                let url = directory.appending(path: "state.json")
                try JSONEncoder().encode(state).write(to: url, options: [.atomic])
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                return true
            } catch {
                logger.error("Saving sync state failed: \(String(describing: error), privacy: .public)")
                return false
            }
        }
    }
}

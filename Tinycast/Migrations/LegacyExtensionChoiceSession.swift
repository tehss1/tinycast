import AppKit
import OSLog
import SwiftUI

/// Runs instead of `TinycastApp`, so no store has opened what it asks about, before or during a cleanup.
@MainActor
final class LegacyExtensionChoiceSession {
    private static let logger = Logger(subsystem: "com.tinycast", category: "ExtensionCleanup")
    private var choice: LegacyExtensionChoice
    private let settings = AppSettings()
    private let appName = Bundle.main.appDisplayName
    private lazy var progress = MessageHUDController(
        settings: settings,
        presenter: HUDPresenter(
            anchor: .edgeInset(Theme.Size.hudEdgeOffset), dwell: Theme.Duration.messageHUD,
            screen: { .underCursor }))
    private var panel: DialogPanel?
    private var onChoose: ((Int) -> Void)?
    private var restoreTask: Task<Void, Never>?
    private var rows: [LegacyExtensionChoiceView.Row] {
        choice.installs.map { .init(title: $0.title, image: $0.icon.flatMap(NSImage.init(contentsOf:))) }
    }

    private init(choice: LegacyExtensionChoice) {
        self.choice = choice
    }

    static func run(_ choice: LegacyExtensionChoice) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let session = LegacyExtensionChoiceSession(choice: choice)
        app.appearance = session.settings.appearance.nsAppearance
        Motion.isEnabled = session.settings.animationsEnabled
        Task { session.ask() }
        withExtendedLifetime(session) { app.run() }
    }

    private var version: String { choice.release.version.description }

    private struct Wording {
        let title: String
        let message: String
        let keep: String
        let remove: String
        let keepAction: String
        let removeAction: String
    }

    private var extensionsWording: Wording {
        Wording(
            title: String(localized: "Keep your Raycast extensions?"),
            message: String(
                localized: """
                    Sorry, this version of \(appName) can’t run them. I’m building native Tinycast \
                    extensions that are more secure and use less memory.
                    """),
            keep: String(
                localized: """
                    Keep them to stay on version \(version) until native Tinycast extensions arrive.
                    """),
            remove: settings.iCloudSyncEnabled
                ? String(localized: "Remove them to delete them and their data from this Mac and iCloud.")
                : String(localized: "Remove them to delete them and their data from this Mac."),
            keepAction: String(localized: "Keep Extensions"),
            removeAction: String(localized: "Remove Extensions"))
    }

    /// For data, settings or shortcuts whose extensions are gone or cannot be recognized.
    private var leftoversWording: Wording {
        Wording(
            title: String(localized: "Keep your old Raycast extension data?"),
            message: String(
                localized: """
                    Sorry, this version of \(appName) can’t use it. I’m building native Tinycast \
                    extensions that are more secure and use less memory.
                    """),
            keep: String(
                localized: "Keep it to stay on version \(version) until native Tinycast extensions arrive."),
            remove: settings.iCloudSyncEnabled
                ? String(
                    localized: """
                        Remove it to delete old extension data, settings and shortcuts from this Mac \
                        and iCloud.
                        """)
                : String(
                    localized: """
                        Remove it to delete old extension data, settings and shortcuts from this Mac.
                        """),
            keepAction: String(localized: "Keep Data"),
            removeAction: String(localized: "Remove Data"))
    }

    private func ask() {
        let wording = choice.installs.isEmpty ? leftoversWording : extensionsWording
        present(
            DialogRequest(
                title: wording.title, message: wording.message, symbol: "puzzlepiece.extension",
                actions: [
                    DialogAction(title: wording.keepAction),
                    DialogAction(title: wording.removeAction, role: .destructive),
                    DialogAction(title: String(localized: "Quit"), role: .cancel)
                ],
                defaultIndex: 0, cancelIndex: 2),
            rows: rows,
            notes: [
                .init(symbol: "arrow.uturn.backward", text: wording.keep),
                .init(symbol: "trash", text: wording.remove)
            ]
        ) { [weak self] index in
            switch index {
            case 0: self?.restore()
            case 1: self?.remove()
            default: NSApp.terminate(nil)
            }
        }
    }

    private func restore() {
        let release = choice.release
        let installer = UpdateInstaller(
            bundleURL: Bundle.main.bundleURL,
            stagingDirectory: AppPaths.caches().appending(path: "Updates", directoryHint: .isDirectory),
            token: nil)
        progress.showProgress(
            message: String(localized: "Going back to \(appName) \(version)…"),
            onCancel: { [weak self] in self?.restoreTask?.cancel() })
        restoreTask = Task { [weak self] in
            do {
                let staged = try await installer.prepare(release) { _ in }
                try installer.install(staged)
                // Also replaces the record 0.22.0 would report as a failed install of this build.
                do {
                    try UpdateCheckStore.postponeChecks(until: LegacyExtensionChoice.updateChecksResume)
                } catch {
                    Self.logger.error("Cannot postpone update checks: \(error.localizedDescription)")
                }
                self?.relaunch()
            } catch {
                self?.progress.dismiss()
                if Task.isCancelled { self?.ask() } else { self?.reportFailure(error) }
            }
        }
    }

    private func remove() {
        let outcome = choice.remove(
            defaults: .standard, support: AppPaths.applicationSupport(), caches: AppPaths.caches(),
            temporary: FileManager.default.temporaryDirectory, includingICloud: settings.iCloudSyncEnabled)
        switch outcome {
        case .removed:
            relaunch()
        case .changed(let found):
            choice = found
            ask()
        case .incomplete(let left):
            choice = left
            reportLeftovers()
        }
    }

    /// Leads back to the question, where Quit and Keep still work if the item can never be deleted.
    private func reportLeftovers() {
        let name = choice.content.min() ?? ""
        Self.logger.error("Legacy extension items left after a cleanup: \(self.choice.content.count)")
        present(
            DialogRequest(
                title: String(localized: "Couldn’t Delete “\(name)”"), message: nil, symbol: "trash",
                tone: .danger, actions: [DialogAction(title: String(localized: "Back"), role: .cancel)],
                defaultIndex: 0, cancelIndex: 0)
        ) { [weak self] _ in self?.ask() }
    }

    private func relaunch() {
        RelaunchRunner.relaunchAfterExit(Bundle.main.bundleURL)
        NSApp.terminate(nil)
    }

    private func reportFailure(_ error: any Error) {
        let reason = [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion]
            .compactMap(\.self)
            .joined(separator: " ")
        present(
            DialogRequest(
                title: String(localized: "Couldn’t go back to version \(version)"),
                message: reason, symbol: "arrow.down.circle",
                tone: .danger,
                actions: [
                    DialogAction(title: String(localized: "Try Again")),
                    DialogAction(title: String(localized: "Download \(appName) \(version)")),
                    DialogAction(title: String(localized: "Back"), role: .cancel)
                ],
                defaultIndex: 0, cancelIndex: 2)
        ) { [weak self] index in
            switch index {
            case 0: self?.restore()
            case 1: self?.download()
            default: self?.ask()
            }
        }
    }

    private func download() {
        NSWorkspace.shared.open(choice.diskImage)
        NSApp.terminate(nil)
    }

    private func present(
        _ request: DialogRequest, rows: [LegacyExtensionChoiceView.Row] = [],
        notes: [LegacyExtensionChoiceView.Note] = [], onChoose: @escaping (Int) -> Void
    ) {
        let metrics = settings.interfaceSize.metrics
        let width = metrics.size.dialogWidth
        let host = NSHostingView(
            rootView: LegacyExtensionChoiceView(request: request, rows: rows, notes: notes) { [weak self] in
                self?.choose($0)
            }
            .environment(\.metrics, metrics)
            .motionScope())
        // Measure at the fixed width first: the message wraps, so height follows width.
        host.setFrameSize(NSSize(width: width, height: 0))
        host.setFrameSize(NSSize(width: width, height: host.fittingSize.height))
        let panel = DialogPanel(content: host, cornerRadius: metrics.radius.panel)
        // The only window of this launch, so it stays up while another app is active.
        panel.hidesOnDeactivate = false
        panel.onKey = { [weak self] key in
            switch key {
            case .cancel: self?.choose(request.cancelIndex)
            case .confirm: self?.choose(request.defaultIndex)
            case .increment, .decrement, .tab, .backtab: break
            }
        }
        self.panel = panel
        self.onChoose = onChoose
        panel.placeOnCursorScreen()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    private func choose(_ index: Int) {
        guard let onChoose else { return }
        self.onChoose = nil
        panel?.onKey = nil
        panel?.orderOut(nil)
        panel = nil
        onChoose(index)
    }
}

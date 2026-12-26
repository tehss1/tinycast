import SwiftUI
import UniformTypeIdentifiers

struct ClipboardSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(MainAppLink.self) private var mainApp
    @Environment(AppSettings.self) private var settings
    @State private var confirmingClear = false
    @State private var confirmingReset = false

    var body: some View {
        @Bindable var settings = settings
        return Form {
            Section {
                Toggle(isOn: $settings.clipboardEnabled) {
                    SettingsFeatureToggleLabel(
                        anchor: .clipboardClipboard, title: "Enable Clipboard History",
                        subtitle: "Keep copied items ready to reuse.")
                }
            }
            .settingsAnchor(.clipboardClipboard)

            if mainApp.status.clipboardUnavailable {
                storageNotice
                    .settingsEnabled(settings.clipboardEnabled)
            }

            FeatureCommandsSection(owner: .clipboard, anchor: .clipboardCommands)
                .settingsEnabled(settings.clipboardEnabled)

            Section {
                Picker(selection: $settings.clipboardRetention) {
                    ForEach(ClipboardRetention.allCases) { retention in
                        Text(retention.title).tag(retention)
                    }
                } label: {
                    SettingsRowTitle(.clipboardHistory, "Keep history for")
                }
                Toggle(isOn: $settings.clipboardTextSearchEnabled) {
                    SettingsRowTitle(.clipboardHistory, "Search text in images and PDFs")
                    Text("Recognized on this Mac while idle.")
                }
                Picker(selection: $settings.clipboardDefaultAction) {
                    ForEach(ClipboardDefaultAction.allCases) { action in
                        Text(action.title).tag(action)
                    }
                } label: {
                    SettingsRowTitle(.clipboardHistory, "Default action")
                    Text("↵ does this, and Paste takes its shortcut.")
                }
            } header: {
                SettingsSectionHeader(.clipboardHistory)
            }
            .settingsEnabled(settings.clipboardEnabled)

            DisabledApplicationsSection(
                bundleIDs: $settings.clipboardDisabledApps,
                anchor: .clipboardDisabledApplications,
                footer: String(localized: "Copies from these apps aren't recorded.")
            )
            .settingsEnabled(settings.clipboardEnabled)

            Section {
                LabeledContent {
                    Button("Clear…", role: .destructive) { confirmingClear = true }
                } label: {
                    SettingsRowTitle(.clipboardDisabledApplications, "Clear history")
                    Text("Removes every entry except pinned ones.")
                }
            }
        }
        .formStyle(.grouped)
        .settingsScrollTarget(.clipboard)
        .confirmationDialog(
            "Clear clipboard history?",
            isPresented: $confirmingClear,
            titleVisibility: .visible
        ) {
            Button("Clear History", role: .destructive) {
                mainApp.send(.clearClipboardHistory)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if core.cloudSyncCoordinator.syncsClipboard {
                Text("This also clears your other Macs and can't be undone.")
            } else {
                Text("This can't be undone.")
            }
        }
        .confirmationDialog(
            "Reset clipboard history?",
            isPresented: $confirmingReset,
            titleVisibility: .visible
        ) {
            Button("Reset History", role: .destructive) {
                mainApp.send(.resetClipboardHistory)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                """
                The unreadable database will be moved aside so you can recover it later, \
                and a fresh clipboard history will start.
                """
            )
        }
    }

    private var storageNotice: some View {
        Section {
            LabeledContent {
                Button("Reset…", role: .destructive) { confirmingReset = true }
            } label: {
                Label(
                    "Clipboard history couldn't be opened. Its database file is untouched.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .foregroundStyle(.orange)
            }
        }
    }
}

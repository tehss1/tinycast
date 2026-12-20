import Foundation

/// One case per cause: a single "nothing selected" tells a reader to select what they selected.
enum QuickActionFailure: LocalizedError, Equatable {
    case needsAccessibility(permission: String)
    case noTarget
    /// The app answered but exposes no focused text element — Chromium before its tree is built.
    case unreadableApp(String?)
    case noSelection
    case tooLong
    /// Whether the budget came from the selection, so selecting less would raise the odds.
    case replyTooLong(selectionSized: Bool)

    var errorDescription: String? {
        switch self {
        case .needsAccessibility(let permission):
            return String(localized: "Allow Tinycast under “\(permission)” in System Settings.")
        case .noTarget:
            return String(localized: "Focus a text field in another app first.")
        case .unreadableApp(let name?):
            return String(localized: "\(name) doesn't share its text with Tinycast.")
        case .unreadableApp(nil):
            return String(localized: "That app doesn't share its text with Tinycast.")
        case .noSelection:
            return String(localized: "Select some text first.")
        case .tooLong:
            return String(localized: "That selection is too long to work on.")
        case .replyTooLong(let selectionSized):
            return selectionSized
                ? String(
                    localized: """
                        The reply hit the model's length limit, so nothing was replaced. Select \
                        less text and try again.
                        """)
                : String(
                    localized: """
                        The reply hit the model's length limit, so nothing was replaced. Ask for \
                        a shorter reply.
                        """)
        }
    }

    /// The only failure with somewhere to send the reader, and so the only one worth a dialog.
    var opensAccessibilitySettings: Bool {
        if case .needsAccessibility = self { return true }
        return false
    }
}

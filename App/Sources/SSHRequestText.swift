import Foundation
import SSHAgent

/// The words for one signing request, shared by the approval window, menu bar, notch, palette and notification.
extension SSHPrompt {
    /// "Cursor wants to sign in as git".
    var headline: String {
        switch operation {
        case .login(let user, _): String(localized: "\(displayName) wants to sign in as \(SSHOperation.readable(user))")
        case .git: String(localized: "\(displayName) wants to sign a Git commit or tag")
        case .data(let namespace): String(localized: "\(displayName) wants to sign data (\(SSHOperation.readable(namespace)))")
        case .unrecognized, nil: String(localized: "\(displayName) wants to sign")
        }
    }

    /// The same without the app, for places that show its name above.
    var requestPhrase: String {
        switch operation {
        case .login(let user, _): String(localized: "wants to sign in as \(SSHOperation.readable(user))")
        case .git: String(localized: "wants to sign a Git commit or tag")
        case .data(let namespace): String(localized: "wants to sign data (\(SSHOperation.readable(namespace)))")
        case .unrecognized, nil: String(localized: "wants to sign with \(keyName)")
        }
    }

    /// "git → ssh"
    var toolChain: String { tools.joined(separator: " → ") }

    var isUnrecognized: Bool { if case .unrecognized = operation { true } else { false } }
    var needsReview: Bool { onceOnly || isUnrecognized }
}

extension SSHOperation {
    /// Follows "Triwarden is trying to" in the macOS dialog.
    func authenticationReason(app: String, key: String) -> String {
        switch self {
        case .login(let user, _): String(localized: "allow “\(app)” to sign in as “\(Self.readable(user))” with the SSH key “\(key)”")
        case .git: String(localized: "allow “\(app)” to sign a Git commit or tag with the SSH key “\(key)”")
        case .data, .unrecognized: String(localized: "allow “\(app)” to sign with the SSH key “\(key)”")
        }
    }
}

extension SSHOperationRecord {
    /// Short form for history. Nil for a kind this version doesn't know.
    var label: String? {
        switch (kind, detail) {
        case ("login", let user?): String(localized: "Sign in as \(user)")
        case ("git", _): String(localized: "Git commit or tag")
        case ("data", let namespace?): String(localized: "Data (\(namespace))")
        default: nil
        }
    }
}

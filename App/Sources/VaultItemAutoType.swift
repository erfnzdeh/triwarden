import SSHAgent
import VaultwardenAPI

// What auto-type rules read from a login (docs/auto-type.md).

extension VaultItem {
    /// The login's own rules: every custom field named "autotype".
    var autoTypeRules: [String] {
        customFields.filter {
            ($0.kind == .text || $0.kind == .hidden) && $0.name.trimmingCharacters(in: .whitespaces).lowercased() == AutoTypeRule.fieldName
        }.map(\.value)
    }

    /// Values a rule may look for in a title. Secrets stay out: a match would say the title holds one.
    func windowTitleValue(_ value: AutoTypeRule.Value) -> String? {
        switch value {
        case .name: name
        case .username: username
        case .host: websiteHost
        case .field(let field): customField(field, kinds: [.text])
        case .password, .totp: nil
        }
    }

    /// Values a rule may type.
    func autoTypeValue(_ value: AutoTypeRule.Value) -> String? {
        switch value {
        case .name: name
        case .username: username
        case .host: websiteHost
        case .password: password
        case .totp: totp?.code()
        case .field(let field): customField(field, kinds: [.text, .hidden])
        }
    }

    /// `host` is empty for a website saved without https://.
    private var websiteHost: String? { websiteURL?.host() ?? host }

    private func customField(_ name: String, kinds: [CustomField.Kind]) -> String? {
        customFields.first { kinds.contains($0.kind) && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

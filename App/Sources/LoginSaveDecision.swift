import Foundation

/// What a login submitted in the browser means for the vault.
enum LoginSaveDecision: Equatable {
    /// Already in the vault as typed.
    case unchanged
    /// Not worth asking: no username on a site that already has logins, so it is most likely a "confirm your
    /// password" step (GitHub's sudo mode and the like), and there is no telling which login it belongs to.
    case ignore
    case add
    case update(existingID: String, name: String)
}

/// The rules behind the browser's Save / Update offers, apart from the bridge so they can be tested on their own.
enum LoginSaveRules {
    /// Logins for `host`: by each website's match detection (see `EquivalentDomains.matcher`).
    /// `equivalents`: sites that share sign-ins (the account's groups in Settings), so a google.com login also
    /// belongs on youtube.com.
    static func logins(for host: String, page: URL? = nil, in items: [VaultItem], equivalents: EquivalentDomains = .none) -> [VaultItem] {
        guard !host.isEmpty else { return [] }
        let matches = equivalents.matcher(for: host, page: page)
        return items.filter { item in
            guard !item.isDeleted, !item.isArchived, item.kind == .login,
                  item.password != nil || item.signInProvider != nil else { return false }
            return matches(item)
        }
    }

    /// What the browser's search finds: every login by name, username or website, whatever site it is for. Names that
    /// start with the text come first.
    static func search(_ text: String, withCode: Bool = false, in items: [VaultItem], limit: Int = 20) -> [VaultItem] {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        let found = items.filter { item in
            guard !item.isDeleted, !item.isArchived, item.kind == .login,
                  withCode ? item.totp != nil : item.password != nil else { return false }
            let texts = [item.name, item.username ?? ""] + item.websites
            return words.allSatisfy { word in texts.contains { $0.localizedStandardContains(word) } }
        }
        func leads(_ item: VaultItem) -> Bool {
            item.name.range(of: words[0], options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
        }
        return Array(found.sorted { a, b in
            leads(a) != leads(b) ? leads(a) : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }.prefix(limit))
    }

    /// What a submitted login means for the vault. `currentPassword` is the old password on a change-password form
    /// (current, new, confirm). Those forms rarely show a username, so the old password is what names the login.
    static func decide(host: String, username: String, password: String, currentPassword: String? = nil,
                       items: [VaultItem]) -> LoginSaveDecision {
        // A "Sign in with" login has no password to compare or replace: a typed password is a separate login.
        let baseLogins = logins(for: host, in: items).filter { $0.password != nil }
        // Another subdomain's login was offered here too, so submitting it as saved is nothing new. It is never the one
        // to update: two subdomains can have separate accounts under one username.
        if !username.isEmpty, baseLogins.contains(where: {
            $0.password == password && ($0.username ?? "").caseInsensitiveCompare(username) == .orderedSame
        }) { return .unchanged }
        let siteLogins = baseLogins.filter { item in
            item.hosts.contains { EquivalentDomains.none.matches(itemHost: $0, site: host) }
        }
        func sameUser(_ item: VaultItem) -> Bool {
            username.isEmpty || (item.username ?? "").caseInsensitiveCompare(username) == .orderedSame
        }
        let changing = currentPassword.map { !$0.isEmpty && $0 != password } ?? false
        if changing {
            let owners = siteLogins.filter { $0.password == currentPassword && sameUser($0) }
            if owners.count == 1, let owner = owners.first { return .update(existingID: owner.id, name: owner.name) }
        }
        guard !username.isEmpty else {
            if siteLogins.contains(where: { $0.password == password }) { return .unchanged }
            // A password change on a site with one login is that login's, even when the old password saved here
            // was already out of date.
            if changing, siteLogins.count == 1, let only = siteLogins.first { return .update(existingID: only.id, name: only.name) }
            return siteLogins.isEmpty ? .add : .ignore
        }
        guard let existing = siteLogins.first(where: sameUser) else { return .add }
        return existing.password == password ? .unchanged : .update(existingID: existing.id, name: existing.name)
    }

    /// What a "Sign in with" on the site means for the vault: already remembered (same provider, and the same account
    /// when the page showed one), or new. The only change to an existing login: an email for one saved without it
    /// (the provider skipped its chooser that time), so the same account is not saved twice.
    static func decide(host: String, username: String, provider: SignInProvider, items: [VaultItem]) -> LoginSaveDecision {
        let known = logins(for: host, in: items).filter { $0.signInProvider == provider }
        if known.contains(where: { username.isEmpty || ($0.username ?? "").caseInsensitiveCompare(username) == .orderedSame }) {
            return .unchanged
        }
        if let bare = known.first(where: { ($0.username ?? "").isEmpty }) { return .update(existingID: bare.id, name: bare.name) }
        return .add
    }
}

extension VaultItem {
    /// The provider this login signs in with, from its "Sign in with" text field.
    var signInProvider: SignInProvider? {
        customFields.lazy
            .filter { $0.kind == .text && $0.name.caseInsensitiveCompare(SignInProvider.fieldName) == .orderedSame }
            .compactMap { SignInProvider(fieldValue: $0.value) }.first
    }
}

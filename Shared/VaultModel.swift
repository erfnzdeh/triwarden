import TriCrypto
import Foundation
import VaultwardenAPI

// Shared by the app and the AutoFill extension.

struct VaultItem: Identifiable, Hashable {
    enum Kind: Int {
        case unsupported = 0, login = 1, note = 2, card = 3, identity = 4, sshKey = 5
        case bankAccount = 6, driversLicense = 7, passport = 8
    }

    let id: String
    /// Which saved account this item belongs to (several can be unlocked at once).
    var accountId = ""
    var kind: Kind = .login
    /// The server's type, retained even when this client cannot interpret it.
    var unsupportedType: Int?
    var isSupported: Bool { kind != .unsupported }
    var name: String
    var username: String?
    let host: String?
    let password: String?
    let totp: TOTP?
    let notes: String?
    var totpSecret: String?
    /// The first website. The full list is `uris`.
    var uri: String?
    /// Every website on the login, in order.
    var uris: [String] = []
    /// Match detection of the websites that have one set. The others use the default, the base domain.
    var uriMatches: [String: URIMatch] = [:]
    var favorite: Bool
    var hasPasskey = false
    var folderId: String?
    /// Decrypted folder name, e.g. "Work/Servers" (nested by "/").
    var folderName: String?
    var isDeleted = false
    /// When it went to the Trash.
    var deleted: Date?
    /// When it was archived; archived items stay in the vault but out of the lists, search and AutoFill.
    var archived: Date?
    var isArchived: Bool { archived != nil }
    var organizationId: String?
    var collectionIds: [String] = []
    /// When the item was last changed and first created (from the server).
    var revised: Date?
    var created: Date?
    /// When the password was last changed, as the server recorded it.
    var passwordRevised: Date?
    /// Filled in after sync: how many other items share this password.
    var reuseCount = 0
    /// Ask for the master password before showing or using its secrets.
    var reprompt = false
    /// Earlier passwords, newest first.
    var passwordHistory: [PastPassword] = []

    struct PastPassword: Hashable, Sendable {
        var password: String
        var date: Date?
    }

    var hasTOTP: Bool { totp != nil }

    /// Websites to show and edit. Falls back to `uri` for an item decoded before the list was kept.
    var websites: [String] {
        let list = uris.filter { !$0.isEmpty }
        if !list.isEmpty { return list }
        if let uri, !uri.isEmpty { return [uri] }
        return []
    }

    /// The item's website as a URL to open or copy, adding https:// to a bare host. Nil when it has none.
    var websiteURL: URL? {
        guard let address = uri ?? host, !address.isEmpty else { return nil }
        return Self.link(address)
    }

    /// Where the login connects when its first website is `ssh://root@web-1`: a server, not a page.
    var sshURL: URL? {
        guard let url = websiteURL, url.scheme == "ssh" else { return nil }
        return url
    }

    /// A website as a link. An `ssh://` one ends up in a terminal and may come from a shared login, so it's rebuilt from a
    /// plain user, host and port; anything ssh or a shell could read as more than that (`-oProxyCommand=…`, `;`) gives nil.
    static func link(_ address: String) -> URL? {
        guard let url = URL(string: address.contains("://") ? address : "https://" + address) else { return nil }
        guard url.scheme?.lowercased() == "ssh" else { return url }
        func isPlain(_ text: String, _ others: String) -> Bool {
            !text.isEmpty && !text.hasPrefix("-") && text.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || others.contains($0) }
        }
        guard let host = url.host(percentEncoded: false), isPlain(host, ".-_:") else { return nil }
        var link = "ssh://"
        if let user = url.user(percentEncoded: false) {
            guard isPlain(user, ".-_") else { return nil }
            link += user + "@"
        }
        link += host.contains(":") ? "[\(host)]" : host
        if let port = url.port { link += ":\(port)" }
        return URL(string: link)
    }

    /// Host of each web page, for matching a page to this login. A server's `ssh://` address isn't one: its password
    /// has no place on a site with the same host.
    var hosts: [String] {
        var seen = Set<String>()
        let out = websites.compactMap { Self.websiteURL($0)?.host()?.lowercased() }.filter { seen.insert($0).inserted }
        if websites.isEmpty, let host = host?.lowercased() { return [host] }
        return out
    }

    /// A saved web page as a URL, adding https:// to a bare host. Non-web addresses such as `ssh://` return nil.
    static func websiteURL(_ website: String) -> URL? {
        guard let url = URL(string: website.contains("://") ? website : "https://" + website),
              ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return url
    }

    /// Extra fields for non-login kinds (card, identity, SSH key, documents), in display order.
    var fields: [ItemField] = []
    /// Raw card / identity / SSH-key / document properties by API name, for editing.
    var properties: [String: String] = [:]
    /// Custom fields (text, hidden, boolean, linked).
    var customFields: [CustomField] = []
    /// Decrypted passkeys (ES256) on this login.
    var passkeys: [PasskeyCredential] = []
    var attachments: [Attachment] = []

    /// File metadata; contents are fetched and decrypted on demand.
    struct Attachment: Identifiable, Hashable, Sendable {
        var id: String
        var fileName: String
        var size: Int
        var sizeName: String
        var url: String?
        /// Decrypts the file contents.
        var fileKey: SymmetricKeyPair
        static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.fileName == b.fileName && a.size == b.size }
        func hash(into h: inout Hasher) { h.combine(id) }
    }

    /// Equal when everything shown is the same — not just the id: SwiftUI compares views' inputs with this, and an
    /// id-only check made it skip redrawing after a favorite, archive or edit. (Hashing stays by id, for identity.)
    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.revised == b.revised && a.favorite == b.favorite && a.isDeleted == b.isDeleted
            && a.archived == b.archived && a.name == b.name && a.username == b.username && a.password == b.password
            && a.notes == b.notes && a.totpSecret == b.totpSecret && a.uri == b.uri && a.uris == b.uris && a.uriMatches == b.uriMatches && a.folderId == b.folderId
            && a.folderName == b.folderName && a.organizationId == b.organizationId && a.collectionIds == b.collectionIds
            && a.reprompt == b.reprompt && a.properties == b.properties && a.customFields == b.customFields
            && a.attachments == b.attachments && a.passwordHistory == b.passwordHistory && a.passwordRevised == b.passwordRevised && a.deleted == b.deleted && a.reuseCount == b.reuseCount
            && a.passkeys.map(\.credentialId) == b.passkeys.map(\.credentialId) && a.accountId == b.accountId
    }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// A folder, organization or collection shown in the sidebar.
struct Grouping: Identifiable, Hashable {
    let id: String
    let name: String
    var children: [Grouping] = []
    var accountId: String? = nil
    var canWrite = false
    var canManage = false
}

extension Array where Element == Grouping {
    /// The folder a new item goes in when there is no real choice: the only one this account can write to.
    /// Nil when there are several (the user picks) or none, which is when the checklist starts empty.
    var soleWritableCollection: String? {
        let writable = filter(\.canWrite)
        return writable.count == 1 ? writable[0].id : nil
    }
}

struct ItemField: Hashable, Identifiable {
    /// Unique among an item's fields so two custom fields with the same name can both render.
    var id: String
    let label: String
    let value: String
    var secret = false
    var monospaced = false

    init(label: String, value: String, secret: Bool = false, monospaced: Bool = false, id: String? = nil) {
        self.id = id ?? label
        self.label = label
        self.value = value
        self.secret = secret
        self.monospaced = monospaced
    }

    /// Keeps the row's identity when the detail pane shows a friendlier label.
    func withLabel(_ label: String) -> ItemField {
        ItemField(label: label, value: value, secret: secret, monospaced: monospaced, id: id)
    }
}

extension Array where Element == ItemField {
    /// Rows for the item detail pane. Blank values are omitted so leftover empty custom fields
    /// (several "Account ID" rows with nothing in them) don't stack. Same-named fields that do
    /// have values keep distinct identities so SwiftUI can draw each one.
    func forDetailDisplay() -> [ItemField] {
        enumerated().compactMap { index, field in
            guard !field.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            var row = field
            row.id = "\(index)\u{1E}\(field.label)"
            return row
        }
    }
}

extension TOTP: @retroactive Hashable {
    public func hash(into h: inout Hasher) { h.combine(secret) }

    /// "621 115" — grouped for reading aloud and typing.
    func displayCode(at date: Date = .now) -> String {
        let c = code(at: date)
        return c.prefix(c.count / 2) + " " + c.suffix(c.count - c.count / 2)
    }
}


extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }

    /// Groups a card number for reading: Visa-style 4-4-4-4, Amex 4-6-5. Non-digits are stripped first.
    var formattedAsCardNumber: String {
        let digits = filter(\.isNumber)
        guard !digits.isEmpty else { return self }
        let groups: [Int]
        if digits.count == 15 { groups = [4, 6, 5] } // Amex
        else if digits.count == 14 { groups = [4, 6, 4] } // Diners
        else { groups = Array(repeating: 4, count: (digits.count + 3) / 4) }
        var i = digits.startIndex
        var parts: [Substring] = []
        for n in groups where i < digits.endIndex {
            let end = digits.index(i, offsetBy: n, limitedBy: digits.endIndex) ?? digits.endIndex
            parts.append(digits[i..<end])
            i = end
        }
        if i < digits.endIndex { parts.append(digits[i...]) }
        return parts.joined(separator: " ")
    }
}

/// A decrypted Send owned by one of the accounts.
struct SendItem: Identifiable, Hashable, Sendable {
    enum Kind: Sendable { case text, file, item }
    var id: String
    var accountId: String
    var accessId: String
    var kind: Kind
    var name: String
    var notes: String?
    var text: String?
    var hideText: Bool
    var fileName: String?
    var sizeName: String?
    /// The server's id for a file Send's contents, needed to download them.
    var fileId: String?
    /// Decrypted fields for an Item Send (`type == 2`), unsealed from `send.data.data`.
    var itemFields: [ItemField] = []
    /// Goes in the link's fragment; derives the Send key.
    var keyMaterial: Data
    var accessCount: Int
    var maxAccessCount: Int?
    var hasPassword: Bool
    /// Vaultwarden 1.38 `authType`: 0 email, 1 password, 2 none. Older servers omit it; inferred from the hash.
    var authType: Int = SendAuthType.none
    var hideEmail = false
    var disabled: Bool
    var deletionDate: Date?
    var expirationDate: Date?

    var isExpired: Bool { expirationDate.map { $0 < .now } ?? false }
    var isUsedUp: Bool { maxAccessCount.map { accessCount >= $0 } ?? false }

    /// The server hands out a Send's file only the way a recipient gets it, so one that no longer opens can't be
    /// downloaded by its owner either, nor can one that asks for an emailed code.
    var canDownloadFile: Bool {
        kind == .file && fileId != nil && !disabled && !isExpired && !isUsedUp
            && (authType == SendAuthType.none || authType == SendAuthType.password)
    }
}

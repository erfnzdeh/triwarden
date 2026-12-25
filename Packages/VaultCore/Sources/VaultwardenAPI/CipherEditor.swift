import TriCrypto
import Foundation

/// What the user can change on an item. `nil` means "leave as is"; an empty string clears the field.
public struct CipherEdit: Sendable, Equatable {
    public static func == (a: Self, b: Self) -> Bool {
        a.name == b.name && a.notes == b.notes && a.username == b.username && a.password == b.password && a.totp == b.totp
            && a.uri == b.uri && a.uris == b.uris && a.uriMatches == b.uriMatches && a.favorite == b.favorite && a.folderId == b.folderId && a.properties == b.properties
            && a.customFields == b.customFields && a.passkey == b.passkey
            && a.passkeyCounter?.credentialId == b.passkeyCounter?.credentialId && a.passkeyCounter?.counter == b.passkeyCounter?.counter
            && a.reprompt == b.reprompt
    }

    public var name: String?
    public var notes: String?
    public var username: String?
    public var password: String?
    public var totp: String?
    public var uri: String?
    /// Replaces every website. Nil leaves them as they are. An empty list clears them.
    public var uris: [String]?
    /// With `uris`: the match detection of each website that isn't on the default. Nil keeps what each one has.
    public var uriMatches: [String: URIMatch]?
    public var favorite: Bool?
    /// `.some(nil)` moves the item out of any folder.
    public var folderId: String??
    /// Card / identity / SSH-key / document properties by their API names (e.g. "number", "firstName", "iban").
    /// Only the keys present are changed; an empty string clears that property.
    public var properties: [String: String] = [:]
    /// Replaces text/hidden/boolean custom fields; linked fields (type 3) are kept as they are.
    public var customFields: [CustomField]?
    /// Replaces the login's passkey (Bitwarden keeps one per login).
    public var passkey: PasskeyCredential?
    /// Updates only the signature counter of the passkey with this credential id.
    public var passkeyCounter: (credentialId: String, counter: Int)?
    /// Ask for the master password before showing or using the item's secrets.
    public var reprompt: Bool?

    public init(name: String? = nil, notes: String? = nil, username: String? = nil, password: String? = nil,
                totp: String? = nil, uri: String? = nil, favorite: Bool? = nil, folderId: String?? = nil) {
        self.name = name; self.notes = notes; self.username = username; self.password = password
        self.totp = totp; self.uri = uri; self.favorite = favorite; self.folderId = folderId
    }
}

public struct CustomField: Sendable, Equatable, Hashable, Identifiable {
    public enum Kind: Int, Sendable, CaseIterable { case text = 0, hidden = 1, boolean = 2, linked = 3 }
    public var id = UUID()
    public var name: String
    public var value: String
    public var kind: Kind
    public init(name: String, value: String, kind: Kind) { self.name = name; self.value = value; self.kind = kind }
    public static func == (a: Self, b: Self) -> Bool { a.name == b.name && a.value == b.value && a.kind == b.kind }
    public func hash(into h: inout Hasher) { h.combine(name); h.combine(value); h.combine(kind) }
}

/// Edits ciphers by patching the server's own JSON, so fields we don't model — the per-item `key`,
/// passkeys (`fido2Credentials`), custom fields, attachments — survive an edit untouched.
public enum CipherEditor {
    public enum Kind: Int, Sendable, CaseIterable {
        case login = 1, secureNote = 2, card = 3, identity = 4, sshKey = 5
        /// Bitwarden's document types (server 2026.7 / Vaultwarden 1.37+).
        case bankAccount = 6, driversLicense = 7, passport = 8

        /// The JSON object holding this kind's properties, or nil for logins and notes.
        public var propertyObject: String? {
            switch self {
            case .card: "card"; case .identity: "identity"; case .sshKey: "sshKey"
            case .bankAccount: "bankAccount"; case .driversLicense: "driversLicense"; case .passport: "passport"
            case .login, .secureNote: nil
            }
        }
    }
    public enum CompatibilityError: Error, Equatable, Sendable { case unsupportedType(Int), unavailableFields }

    /// Unknown cipher types are read-only until their schema is understood, including metadata-only writes.
    public static func requireSupportedType(_ type: Int, hasFieldData: Bool = true) throws {
        guard Kind(rawValue: type) != nil else { throw CompatibilityError.unsupportedType(type) }
        guard hasFieldData else { throw CompatibilityError.unavailableFields }
    }

    /// The JSON object holding each kind's properties.
    static func propertyObject(for type: Int) -> String? { Kind(rawValue: type)?.propertyObject }

    /// A brand-new personal (or organization) item.
    /// Personal items on V2 accounts (`key.isV2 == true`) use Bitwarden's `SealedCipherBlob` format with a fresh
    /// per-item cipher key; legacy V1 accounts and organization vaults (`key.isV2 == false`) use field-level encryption.
    public static func newCipher(kind: Kind, edit: CipherEdit, key: SymmetricKeyPair, now: Date = .now) throws -> Data {
        var dict: [String: Any] = ["type": kind.rawValue, "favorite": edit.favorite ?? false, "reprompt": edit.reprompt == true ? 1 : 0]
        if let folder = edit.folderId { dict["folderId"] = folder ?? NSNull() }
        if key.isV2 {
            var rawItemKey = Data(count: 64)
            let rc = rawItemKey.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 64, $0.baseAddress!) }
            guard rc == errSecSuccess else { throw CryptoError.commonCrypto(rc) }
            let itemKey = try SymmetricKeyPair(combined: rawItemKey)
            dict["key"] = try EncString.wrap(rawItemKey, with: key).description
            dict["data"] = try CipherBlob(kind: kind, edit: edit, now: now).seal(key: itemKey)
            return try JSONSerialization.data(withJSONObject: dict)
        }
        if kind == .login { dict["login"] = [String: Any]() }
        if kind == .secureNote { dict["secureNote"] = ["type": 0] }
        if let object = propertyObject(for: kind.rawValue) { dict[object] = [String: Any]() }
        try apply(edit, to: &dict, key: key, now: now)
        return try JSONSerialization.data(withJSONObject: dict)
    }

    /// Patches one cipher from a sync payload. Returns the PUT body.
    public static func updatedCipher(raw: Data, edit: CipherEdit, key: SymmetricKeyPair, now: Date = .now) throws -> Data {
        guard var dict = normalize(try JSONSerialization.jsonObject(with: raw)) as? [String: Any] else {
            throw APIError.http(status: -1, message: "Malformed cipher")
        }
        let sealedData = dict["data"] as? String
        let isBlob = CipherBlob.isSealedBlob(sealedData)
        try requireSupportedType(dict["type"] as? Int ?? 0, hasFieldData: (dict["name"] as? String)?.isEmpty == false || isBlob)
        // Optimistic concurrency: the server rejects the edit if someone changed it meanwhile.
        if let revision = dict["revisionDate"] { dict["lastKnownRevisionDate"] = revision }
        if isBlob, let sealedData {
            let blob = try CipherBlob.unseal(sealedData, key: key).applying(edit, now: now)
            dict["data"] = try blob.seal(key: key)
            if let favorite = edit.favorite { dict["favorite"] = favorite }
            if let reprompt = edit.reprompt { dict["reprompt"] = reprompt ? 1 : 0 }
            if let folder = edit.folderId { dict["folderId"] = folder ?? NSNull() }
            return try JSONSerialization.data(withJSONObject: dict)
        }
        // Bitwarden's server also returns the item's fields as one `data` blob. Sent back, it wins over the fields we
        // changed: the server answers 200 and keeps the old password and passkey (issue #294). We edit the fields
        // themselves, so the stale copy never goes back.
        dict.removeValue(forKey: "data")
        try apply(edit, to: &dict, key: key, now: now)
        return try JSONSerialization.data(withJSONObject: dict)
    }

    /// A personal item re-encrypted for an organization, as `PUT /ciphers/{id}/share` takes it: every field decrypted
    /// with the item's current key and encrypted again with the organization's key (the per-item key is dropped).
    /// Attachments move with it (their keys re-wrapped), except very old ones without a key of their own.
    public static func sharedCipher(raw: Data, key: SymmetricKeyPair, organizationKey: SymmetricKeyPair,
                                    organizationId: String) throws -> [String: Any] {
        guard let dict = normalize(try JSONSerialization.jsonObject(with: raw)) as? [String: Any] else {
            throw APIError.http(status: -1, message: "Malformed cipher")
        }
        let sealedData = dict["data"] as? String
        let isBlob = CipherBlob.isSealedBlob(sealedData)
        try requireSupportedType(dict["type"] as? Int ?? 0, hasFieldData: (dict["name"] as? String)?.isEmpty == false || isBlob)
        // Attachments keep their files: each one's own key is unwrapped and wrapped again with the organization key
        // (`attachments2`). Very old attachments have no key of their own (the file is encrypted with the item's key);
        // those would need re-uploading, so the move is refused.
        var attachments2: [String: Any] = [:]
        for case let attachment as [String: Any] in dict["attachments"] as? [Any] ?? [] {
            guard let id = attachment["id"] as? String, let wrapped = attachment["key"] as? String,
                  let raw = try? EncString(wrapped).decrypt(with: key) else { throw ShareError.hasAttachments }
            let name = (attachment["fileName"] as? String).flatMap { try? EncString($0).decryptString(with: key) } ?? "attachment"
            attachments2[id] = [
                "fileName": try EncString.encrypt(Data(name.utf8), with: organizationKey).description,
                "key": try EncString.wrap(raw, with: organizationKey).description,
            ]
        }
        let fields = ["type", "folderId", "name", "notes", "fields", "login", "card", "identity", "secureNote", "sshKey",
                      "bankAccount", "driversLicense", "passport", "favorite", "reprompt", "passwordHistory"]
        var plain: [String: Any] = [:]
        if isBlob, let sealedData {
            let projected = try CipherBlob.unseal(sealedData, key: key).plainDictionary(metadata: dict)
            for k in fields { if let v = projected[k], !(v is NSNull) { plain[k] = v } }
        } else {
            for k in fields { if let v = dict[k], !(v is NSNull) { plain[k] = CipherFields.decrypt(v, key: key, field: k) } }
        }
        guard var out = try CipherFields.encrypt(plain, key: organizationKey) as? [String: Any] else {
            throw APIError.http(status: -1, message: "encode")
        }
        out["organizationId"] = organizationId
        out["key"] = NSNull()
        if !attachments2.isEmpty { out["attachments2"] = attachments2 }
        if let revision = dict["revisionDate"] { out["lastKnownRevisionDate"] = revision }
        return out
    }

    public enum ShareError: Error { case hasAttachments } // only legacy attachments, without their own key

    private static func rawCipherData(_ c: [String: Any]) -> Data? {
        let type = (c["type"] ?? c["Type"]) as? Int
        // Unknown schemas are opaque: even changing the casing of a nested key can corrupt them.
        let named = ((c["name"] ?? c["Name"]) as? String)?.isEmpty == false
        let sealed = CipherBlob.isSealedBlob((c["data"] ?? c["Data"]) as? String)
        let raw = (!named && !sealed) || type.flatMap(Kind.init(rawValue:)) == nil ? c : (normalize(c) as? [String: Any] ?? c)
        return try? JSONSerialization.data(withJSONObject: raw)
    }

    /// Extracts one cipher's raw JSON from a sync payload on demand, avoiding normalizing every cipher during sync.
    public static func rawCipher(id: String, fromSync data: Data) -> Data? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let ciphers = (root["ciphers"] ?? root["Ciphers"]) as? [[String: Any]],
              let c = ciphers.first(where: { (($0["id"] ?? $0["Id"]) as? String) == id }) else { return nil }
        return rawCipherData(c)
    }

    /// Extracts each cipher's raw JSON from a sync payload, keyed by id.
    public static func rawCiphers(fromSync data: Data) -> [String: Data] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let ciphers = (root["ciphers"] ?? root["Ciphers"]) as? [[String: Any]] else { return [:] }
        var out: [String: Data] = [:]
        for c in ciphers {
            if let id = (c["id"] ?? c["Id"]) as? String, let d = rawCipherData(c) { out[id] = d }
        }
        return out
    }

    private static func apply(_ edit: CipherEdit, to dict: inout [String: Any], key: SymmetricKeyPair, now: Date) throws {
        func enc(_ s: String) throws -> Any { s.isEmpty ? NSNull() : try EncString.encrypt(Data(s.utf8), with: key).description }
        func dec(_ any: Any?) -> String? { (any as? String).flatMap { try? EncString($0).decryptString(with: key) } }

        if let name = edit.name { dict["name"] = try enc(name) }
        if let notes = edit.notes { dict["notes"] = try enc(notes) }
        if let favorite = edit.favorite { dict["favorite"] = favorite }
        if let reprompt = edit.reprompt { dict["reprompt"] = reprompt ? 1 : 0 }
        if let folder = edit.folderId { dict["folderId"] = folder ?? NSNull() }

        if let object = propertyObject(for: dict["type"] as? Int ?? 0), !edit.properties.isEmpty {
            var props = dict[object] as? [String: Any] ?? [:]
            for (key, value) in edit.properties { props[key] = try enc(value) }
            dict[object] = props
        }
        if let custom = edit.customFields {
            let linked = (dict["fields"] as? [[String: Any]] ?? []).filter { ($0["type"] as? Int) == CustomField.Kind.linked.rawValue }
            dict["fields"] = linked + (try custom.filter { $0.kind != .linked }.map { field -> [String: Any] in
                ["name": try enc(field.name), "value": try enc(field.value), "type": field.kind.rawValue, "linkedId": NSNull()]
            })
        }

        guard (dict["type"] as? Int) == Kind.login.rawValue else { return }
        var login = dict["login"] as? [String: Any] ?? [:]
        if let username = edit.username { login["username"] = try enc(username) }
        if let totp = edit.totp { login["totp"] = try enc(totp) }
        if let password = edit.password {
            let old = dec(login["password"])
            if let old, old != password {
                // Keep what was there: the previous password goes to history (newest first, capped at 5).
                var history = dict["passwordHistory"] as? [[String: Any]] ?? []
                history.insert(["password": try enc(old), "lastUsedDate": ISO8601DateFormatter().string(from: now)], at: 0)
                dict["passwordHistory"] = Array(history.prefix(5))
                login["passwordRevisionDate"] = ISO8601DateFormatter().string(from: now)
            }
            login["password"] = try enc(password)
        }
        if let uris = edit.uris {
            let existing = login["uris"] as? [[String: Any]] ?? []
            var matchFor: [String: Any] = [:]
            for row in existing {
                if let plain = dec(row["uri"]) { matchFor[plain] = row["match"] ?? NSNull() }
            }
            if let matches = edit.uriMatches { matchFor = matches.mapValues(\.rawValue) }
            let cleaned = uris.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            login["uris"] = try cleaned.map { plain -> [String: Any] in
                ["uri": try enc(plain), "match": matchFor[plain] ?? NSNull()]
            }
        } else if let uri = edit.uri {
            var uris = login["uris"] as? [[String: Any]] ?? []
            if uri.isEmpty {
                if !uris.isEmpty { uris.removeFirst() }
            } else if uris.isEmpty {
                uris = [["uri": try enc(uri), "match": NSNull()]]
            } else {
                uris[0]["uri"] = try enc(uri)
                uris[0].removeValue(forKey: "uriChecksum") // stale after the change
            }
            login["uris"] = uris
        }
        if let passkey = edit.passkey {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            login["fido2Credentials"] = [[
                "credentialId": try enc(passkey.credentialId), "keyType": try enc("public-key"),
                "keyAlgorithm": try enc("ECDSA"), "keyCurve": try enc("P-256"), "keyValue": try enc(passkey.keyValue),
                "rpId": try enc(passkey.rpId), "rpName": try passkey.rpName.map(enc) ?? NSNull(),
                "userHandle": try passkey.userHandle.map(enc) ?? NSNull(),
                "userName": try passkey.userName.map(enc) ?? NSNull(),
                "userDisplayName": try passkey.userDisplayName.map(enc) ?? NSNull(),
                "counter": try enc(String(passkey.counter)), "discoverable": try enc(passkey.discoverable ? "true" : "false"),
                "creationDate": iso.string(from: passkey.creationDate),
            ] as [String: Any]]
        }
        if let (id, counter) = edit.passkeyCounter, var creds = login["fido2Credentials"] as? [[String: Any]] {
            for i in creds.indices where dec(creds[i]["credentialId"]) == id { creds[i]["counter"] = try enc(String(counter)) }
            login["fido2Credentials"] = creds
        }
        dict["login"] = login
    }

    /// Older Vaultwarden returns PascalCase; send camelCase everywhere (all servers accept it).
    static func normalize(_ any: Any?) -> Any? {
        switch any {
        case let d as [String: Any]:
            var out: [String: Any] = [:]
            for (k, v) in d {
                let key = k.first.map { $0.lowercased() + k.dropFirst() } ?? k
                out[key] = normalize(v) ?? NSNull()
            }
            return out
        case let a as [Any]:
            return a.map { normalize($0) ?? NSNull() }
        default:
            return any
        }
    }
}

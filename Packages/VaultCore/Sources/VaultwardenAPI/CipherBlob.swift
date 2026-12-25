import Foundation
import TriCrypto

/// Decrypted Bitwarden V2 `CipherBlobV1` (`format_version: 1` inside `Cipher.data`).
///
/// Retains the underlying CBOR maps for `content` and `typeData` so fields Triwarden does not edit
/// (such as `autofillOnPageLoad`, `httpAuthenticationEnabled`, URI `match`, linked field IDs, or future fields)
/// survive an edit untouched.
public struct CipherBlob: Sendable, Equatable {
    public struct Login: Sendable, Equatable {
        public let username: String?
        public let password: String?
        public let totp: String?
        public let uris: [String]
        /// Each entry of `uris`' match detection (see `URIMatch`).
        public let uriMatches: [Int?]
        public let passwordRevisionDate: String?
        public let hasPasskeys: Bool
        public let passkeys: [PasskeyCredential]
    }

    public struct Field: Sendable, Equatable {
        public let name: String?
        public let value: String?
        public let type: Int
        public let linkedId: Int?
    }

    public struct PasswordHistoryEntry: Sendable, Equatable {
        public let password: String
        public let lastUsedDate: String?
    }

    /// Raw `content` CBOR map from `{"version": "1", "content": ...}`.
    public private(set) var content: [(CBORValue, CBORValue)]

    public static func == (lhs: CipherBlob, rhs: CipherBlob) -> Bool {
        CBORValue.map(lhs.content) == CBORValue.map(rhs.content)
    }

    /// Returns `true` when `data` is a `SealedCipherBlob` v1 container (`format_version == 1`, `wrapped_cek`, `envelope`).
    public static func isSealedBlob(_ data: String?) -> Bool {
        guard let data, let raw = data.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
              (obj["format_version"] as? Int) == 1,
              obj["wrapped_cek"] is String,
              obj["envelope"] is String else {
            return false
        }
        return true
    }

    /// Unseals a `SealedCipherBlob` JSON string using the cipher's key.
    public static func unseal(_ opaqueJSON: String, key: SymmetricKeyPair) throws -> CipherBlob {
        let root = try DataEnvelope.unsealBlob(opaqueJSON, wrappingKey: key, expectedContentNamespace: DataEnvelope.vaultItemNamespace)
        return try CipherBlob(cbor: root)
    }

    /// Parses an already-unsealed `CipherBlob` CBOR value (`{"version": "1", "content": {...}}`).
    public init(cbor: CBORValue) throws {
        guard cbor["version"]?.stringValue == "1",
              let contentMap = cbor["content"]?.mapValue else {
            throw CryptoError.malformedEncString
        }
        self.content = contentMap
    }

    /// Creates a brand-new `CipherBlobV1` for `kind` populated with `edit`.
    public init(kind: CipherEditor.Kind, edit: CipherEdit, now: Date = .now) {
        let typeData: [(CBORValue, CBORValue)]
        switch kind {
        case .login:
            typeData = [
                (.text("type"), .text("login")),
                (.text("username"), .null),
                (.text("password"), .null),
                (.text("passwordRevisionDate"), .null),
                (.text("totp"), .null),
                (.text("autofillOnPageLoad"), .null),
                (.text("httpAuthenticationEnabled"), .bool(false)),
            ]
        case .secureNote:
            typeData = [
                (.text("type"), .text("secureNote")),
                (.text("secureNoteType"), .int(0)),
            ]
        case .card:
            typeData = [
                (.text("type"), .text("card")),
                (.text("cardholderName"), .null),
                (.text("expMonth"), .null),
                (.text("expYear"), .null),
                (.text("code"), .null),
                (.text("brand"), .null),
                (.text("number"), .null),
            ]
        case .identity:
            typeData = [
                (.text("type"), .text("identity")),
                (.text("title"), .null), (.text("firstName"), .null), (.text("middleName"), .null),
                (.text("lastName"), .null), (.text("address1"), .null), (.text("address2"), .null),
                (.text("address3"), .null), (.text("city"), .null), (.text("state"), .null),
                (.text("postalCode"), .null), (.text("country"), .null), (.text("company"), .null),
                (.text("email"), .null), (.text("phone"), .null), (.text("ssn"), .null),
                (.text("username"), .null), (.text("passportNumber"), .null), (.text("licenseNumber"), .null),
            ]
        case .sshKey:
            typeData = [
                (.text("type"), .text("sshKey")),
                (.text("privateKey"), .text("")),
                (.text("publicKey"), .text("")),
                (.text("fingerprint"), .text("")),
            ]
        case .bankAccount:
            typeData = [
                (.text("type"), .text("bankAccount")),
                (.text("bankName"), .null), (.text("nameOnAccount"), .null), (.text("accountType"), .null),
                (.text("accountNumber"), .null), (.text("routingNumber"), .null), (.text("branchNumber"), .null),
                (.text("pin"), .null), (.text("swiftCode"), .null), (.text("iban"), .null),
                (.text("bankContactPhone"), .null),
            ]
        case .driversLicense:
            typeData = [
                (.text("type"), .text("driversLicense")),
                (.text("firstName"), .null), (.text("middleName"), .null), (.text("lastName"), .null),
                (.text("dateOfBirth"), .null), (.text("licenseNumber"), .null), (.text("issuingCountry"), .null),
                (.text("issuingState"), .null), (.text("issueDate"), .null), (.text("expirationDate"), .null),
                (.text("issuingAuthority"), .null), (.text("licenseClass"), .null),
            ]
        case .passport:
            typeData = [
                (.text("type"), .text("passport")),
                (.text("surname"), .null), (.text("givenName"), .null), (.text("dateOfBirth"), .null),
                (.text("sex"), .null), (.text("birthPlace"), .null), (.text("nationality"), .null),
                (.text("issuingCountry"), .null), (.text("passportNumber"), .null), (.text("passportType"), .null),
                (.text("nationalIdentificationNumber"), .null), (.text("issuingAuthority"), .null),
                (.text("issueDate"), .null), (.text("expirationDate"), .null),
            ]
        }
        let base = CipherBlob(content: [
            (.text("name"), .text("")),
            (.text("notes"), .null),
            (.text("typeData"), .map(typeData)),
        ])
        self = base.applying(edit, now: now)
    }

    private init(content: [(CBORValue, CBORValue)]) {
        self.content = content
    }

    /// Seals this `CipherBlob` into a `SealedCipherBlob` v1 JSON string using a fresh AES-256-GCM CEK wrapped under `key`.
    public func seal(key: SymmetricKeyPair) throws -> String {
        let root = CBORValue.map([
            (.text("version"), .text("1")),
            (.text("content"), .map(content)),
        ])
        return try DataEnvelope.sealBlob(root, wrappingKey: key, contentNamespace: DataEnvelope.vaultItemNamespace)
    }

    // MARK: - Read accessors

    private func value(for key: String, in pairs: [(CBORValue, CBORValue)]) -> CBORValue? {
        pairs.first { $0.0 == .text(key) }?.1
    }

    private func nonEmptyString(_ key: String, in pairs: [(CBORValue, CBORValue)]) -> String? {
        value(for: key, in: pairs)?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    }

    public var name: String {
        value(for: "name", in: content)?.stringValue ?? ""
    }

    public var notes: String? {
        nonEmptyString("notes", in: content)
    }

    public var typeDataMap: [(CBORValue, CBORValue)] {
        value(for: "typeData", in: content)?.mapValue ?? []
    }

    public var typeTag: String? {
        value(for: "type", in: typeDataMap)?.stringValue
    }

    public var kind: CipherEditor.Kind? {
        switch typeTag {
        case "login": .login
        case "secureNote": .secureNote
        case "card": .card
        case "identity": .identity
        case "sshKey": .sshKey
        case "bankAccount": .bankAccount
        case "driversLicense": .driversLicense
        case "passport": .passport
        default: nil
        }
    }

    public var login: Login? {
        guard kind == .login else { return nil }
        let m = typeDataMap
        let websites = (value(for: "uris", in: m)?.arrayValue ?? []).filter { $0["uri"]?.stringValue?.isEmpty == false }
        let rawCreds = value(for: "fido2Credentials", in: m)?.arrayValue ?? []
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        let passkeys: [PasskeyCredential] = rawCreds.compactMap { c in
            guard let id = c["credentialId"]?.stringValue, !id.isEmpty,
                  let keyValue = c["keyValue"]?.stringValue, !keyValue.isEmpty,
                  let rpId = c["rpId"]?.stringValue, !rpId.isEmpty,
                  (c["keyAlgorithm"]?.stringValue ?? "ECDSA") == "ECDSA",
                  (c["keyCurve"]?.stringValue ?? "P-256") == "P-256" else { return nil }
            let createdStr = c["creationDate"]?.stringValue
            let created = createdStr.flatMap { iso.date(from: $0) ?? isoPlain.date(from: $0) } ?? .distantPast
            let counter = c["counter"]?.intValue.map { Int($0) } ?? 0
            return PasskeyCredential(
                credentialId: id,
                keyValue: keyValue,
                rpId: rpId,
                rpName: c["rpName"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
                userHandle: c["userHandle"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
                userName: c["userName"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
                userDisplayName: c["userDisplayName"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
                counter: counter,
                discoverable: c["discoverable"]?.boolValue ?? true,
                creationDate: created
            )
        }
        return Login(
            username: nonEmptyString("username", in: m),
            password: nonEmptyString("password", in: m),
            totp: nonEmptyString("totp", in: m),
            uris: websites.compactMap { $0["uri"]?.stringValue },
            uriMatches: websites.map { $0["match"]?.intValue.map { Int($0) } },
            passwordRevisionDate: nonEmptyString("passwordRevisionDate", in: m),
            hasPasskeys: !rawCreds.isEmpty,
            passkeys: passkeys
        )
    }

    /// String properties of card, identity, SSH key, or document items, keyed by Triwarden's API property names.
    /// Maps `SshKeyDataV1.fingerprint` to `"keyFingerprint"` so callers match legacy `SyncResponse.SSHKey`.
    public var stringProperties: [String: String] {
        let isSSH = kind == .sshKey
        var out: [String: String] = [:]
        for (k, v) in typeDataMap {
            guard let rawKey = k.stringValue, rawKey != "type", let str = v.stringValue, !str.isEmpty else { continue }
            let apiKey = (isSSH && rawKey == "fingerprint") ? "keyFingerprint" : rawKey
            out[apiKey] = str
        }
        return out
    }

    public var fields: [Field] {
        (value(for: "fields", in: content)?.arrayValue ?? []).compactMap { entry in
            guard let rawType = entry["type"]?.intValue else { return nil }
            let type = Int(rawType)
            return Field(
                name: entry["name"]?.stringValue,
                value: entry["value"]?.stringValue,
                type: type,
                linkedId: entry["linkedId"]?.intValue.map { Int($0) }
            )
        }
    }

    public var passwordHistory: [PasswordHistoryEntry] {
        (value(for: "passwordHistory", in: content)?.arrayValue ?? []).compactMap { entry in
            guard let pw = entry["password"]?.stringValue, !pw.isEmpty else { return nil }
            return PasswordHistoryEntry(password: pw, lastUsedDate: entry["lastUsedDate"]?.stringValue)
        }
    }

    // MARK: - Editing

    /// Applies `edit` to this blob, preserving all unedited or unknown CBOR fields.
    public func applying(_ edit: CipherEdit, now: Date = .now) -> CipherBlob {
        var copy = self
        if let name = edit.name {
            Self.set(.text("name"), to: .text(name), in: &copy.content)
        }
        if let notes = edit.notes {
            Self.set(.text("notes"), to: notes.isEmpty ? .null : .text(notes), in: &copy.content)
        }
        if let custom = edit.customFields {
            let existing = copy.value(for: "fields", in: copy.content)?.arrayValue ?? []
            let linked = existing.filter { $0["type"]?.intValue == Int64(CustomField.Kind.linked.rawValue) }
            let updated: [CBORValue] = linked + custom.filter { $0.kind != .linked }.map { field in
                .map([
                    (.text("name"), field.name.isEmpty ? .null : .text(field.name)),
                    (.text("value"), field.value.isEmpty ? .null : .text(field.value)),
                    (.text("type"), .int(Int64(field.kind.rawValue))),
                    (.text("linkedId"), .null),
                ])
            }
            if updated.isEmpty {
                Self.remove(.text("fields"), in: &copy.content)
            } else {
                Self.set(.text("fields"), to: .array(updated), in: &copy.content)
            }
        }

        var td = copy.typeDataMap
        let itemKind = copy.kind
        if let itemKind, itemKind.propertyObject != nil, !edit.properties.isEmpty {
            for (apiKey, val) in edit.properties {
                let blobKey = (itemKind == .sshKey && apiKey == "keyFingerprint") ? "fingerprint" : apiKey
                if itemKind == .sshKey {
                    // SshKeyDataV1 fields are non-optional strings.
                    Self.set(.text(blobKey), to: .text(val), in: &td)
                } else {
                    Self.set(.text(blobKey), to: val.isEmpty ? .null : .text(val), in: &td)
                }
            }
        }

        if itemKind == .login {
            if let username = edit.username {
                Self.set(.text("username"), to: username.isEmpty ? .null : .text(username), in: &td)
            }
            if let totp = edit.totp {
                Self.set(.text("totp"), to: totp.isEmpty ? .null : .text(totp), in: &td)
            }
            if let password = edit.password {
                let old = copy.nonEmptyString("password", in: td)
                if let old, old != password {
                    let nowStr = ISO8601DateFormatter().string(from: now)
                    var history = copy.value(for: "passwordHistory", in: copy.content)?.arrayValue ?? []
                    history.insert(.map([
                        (.text("password"), .text(old)),
                        (.text("lastUsedDate"), .text(nowStr)),
                    ]), at: 0)
                    Self.set(.text("passwordHistory"), to: .array(Array(history.prefix(5))), in: &copy.content)
                    Self.set(.text("passwordRevisionDate"), to: .text(nowStr), in: &td)
                }
                Self.set(.text("password"), to: password.isEmpty ? .null : .text(password), in: &td)
            }
            if let uris = edit.uris {
                let existing = copy.value(for: "uris", in: td)?.arrayValue ?? []
                var matchFor: [String: CBORValue] = [:]
                for row in existing {
                    if let plain = row["uri"]?.stringValue {
                        matchFor[plain] = row["match"] ?? .null
                    }
                }
                if let matches = edit.uriMatches { matchFor = matches.mapValues { .unsigned(UInt64($0.rawValue)) } }
                let cleaned = uris.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                let encodedUris: [CBORValue] = cleaned.map { plain in
                    .map([(.text("uri"), .text(plain)), (.text("match"), matchFor[plain] ?? .null)])
                }
                if encodedUris.isEmpty {
                    Self.remove(.text("uris"), in: &td)
                } else {
                    Self.set(.text("uris"), to: .array(encodedUris), in: &td)
                }
            } else if let uri = edit.uri {
                var uris = copy.value(for: "uris", in: td)?.arrayValue ?? []
                if uri.isEmpty {
                    if !uris.isEmpty { uris.removeFirst() }
                } else if uris.isEmpty {
                    uris = [.map([(.text("uri"), .text(uri)), (.text("match"), .null)])]
                } else if var first = uris[0].mapValue {
                    Self.set(.text("uri"), to: .text(uri), in: &first)
                    uris[0] = .map(first)
                }
                if uris.isEmpty {
                    Self.remove(.text("uris"), in: &td)
                } else {
                    Self.set(.text("uris"), to: .array(uris), in: &td)
                }
            }
            if let passkey = edit.passkey {
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                let cred = CBORValue.map([
                    (.text("credentialId"), .text(passkey.credentialId)),
                    (.text("keyType"), .text("public-key")),
                    (.text("keyAlgorithm"), .text("ECDSA")),
                    (.text("keyCurve"), .text("P-256")),
                    (.text("keyValue"), .text(passkey.keyValue)),
                    (.text("rpId"), .text(passkey.rpId)),
                    (.text("userHandle"), passkey.userHandle.map(CBORValue.text) ?? .null),
                    (.text("userName"), passkey.userName.map(CBORValue.text) ?? .null),
                    (.text("counter"), .unsigned(UInt64(max(0, passkey.counter)))),
                    (.text("rpName"), passkey.rpName.map(CBORValue.text) ?? .null),
                    (.text("userDisplayName"), passkey.userDisplayName.map(CBORValue.text) ?? .null),
                    (.text("discoverable"), .bool(passkey.discoverable)),
                    (.text("creationDate"), .text(iso.string(from: passkey.creationDate))),
                ])
                Self.set(.text("fido2Credentials"), to: .array([cred]), in: &td)
            }
            if let (id, counter) = edit.passkeyCounter,
               var creds = copy.value(for: "fido2Credentials", in: td)?.arrayValue {
                for i in creds.indices where creds[i]["credentialId"]?.stringValue == id {
                    if var m = creds[i].mapValue {
                        Self.set(.text("counter"), to: .unsigned(UInt64(max(0, counter))), in: &m)
                        creds[i] = .map(m)
                    }
                }
                Self.set(.text("fido2Credentials"), to: .array(creds), in: &td)
            }
        }

        if !td.isEmpty {
            Self.set(.text("typeData"), to: .map(td), in: &copy.content)
        }
        return copy
    }

    // MARK: - Plain Bitwarden JSON projection (for export and org sharing)

    /// Produces a decrypted Bitwarden cipher dictionary matching `CipherFields.decrypt` output.
    public func plainDictionary(metadata: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for k in ["id", "organizationId", "folderId", "type", "reprompt", "favorite",
                  "revisionDate", "creationDate", "deletedDate", "collectionIds"] {
            if let v = metadata[k] { out[k] = v }
        }
        out["name"] = name
        out["notes"] = notes ?? NSNull()
        let flds = fields
        if !flds.isEmpty {
            out["fields"] = flds.map { f -> [String: Any] in
                ["name": f.name ?? NSNull(), "value": f.value ?? NSNull(),
                 "type": f.type, "linkedId": f.linkedId ?? NSNull()]
            }
        }
        let hist = passwordHistory
        if !hist.isEmpty {
            out["passwordHistory"] = hist.map { h -> [String: Any] in
                ["password": h.password, "lastUsedDate": h.lastUsedDate ?? NSNull()]
            }
        }
        switch kind {
        case .login:
            let m = typeDataMap
            var loginDict: [String: Any] = [
                "username": nonEmptyString("username", in: m) ?? NSNull(),
                "password": nonEmptyString("password", in: m) ?? NSNull(),
                "totp": nonEmptyString("totp", in: m) ?? NSNull(),
            ]
            if let rev = nonEmptyString("passwordRevisionDate", in: m) {
                loginDict["passwordRevisionDate"] = rev
            }
            if let uris = value(for: "uris", in: m)?.arrayValue, !uris.isEmpty {
                loginDict["uris"] = uris.map { u -> [String: Any] in
                    ["uri": u["uri"]?.stringValue ?? NSNull(),
                     "match": u["match"]?.intValue.map { Int($0) } ?? NSNull()]
                }
            }
            if let creds = value(for: "fido2Credentials", in: m)?.arrayValue, !creds.isEmpty {
                loginDict["fido2Credentials"] = creds.map { c -> [String: Any] in
                    [
                        "credentialId": c["credentialId"]?.stringValue ?? NSNull(),
                        "keyType": c["keyType"]?.stringValue ?? NSNull(),
                        "keyAlgorithm": c["keyAlgorithm"]?.stringValue ?? NSNull(),
                        "keyCurve": c["keyCurve"]?.stringValue ?? NSNull(),
                        "keyValue": c["keyValue"]?.stringValue ?? NSNull(),
                        "rpId": c["rpId"]?.stringValue ?? NSNull(),
                        "rpName": c["rpName"]?.stringValue ?? NSNull(),
                        "userHandle": c["userHandle"]?.stringValue ?? NSNull(),
                        "userName": c["userName"]?.stringValue ?? NSNull(),
                        "userDisplayName": c["userDisplayName"]?.stringValue ?? NSNull(),
                        "counter": c["counter"]?.intValue.map(String.init) ?? "0",
                        "discoverable": (c["discoverable"]?.boolValue ?? true) ? "true" : "false",
                        "creationDate": c["creationDate"]?.stringValue ?? NSNull(),
                    ]
                }
            }
            out["login"] = loginDict
        case .secureNote:
            let noteType = value(for: "secureNoteType", in: typeDataMap)?.intValue.map { Int($0) } ?? 0
            out["secureNote"] = ["type": noteType]
        case let k?:
            if let propObj = k.propertyObject {
                out[propObj] = stringProperties
            }
        case nil:
            break
        }
        return out
    }

    // MARK: - CBOR map helpers

    private static func set(_ key: CBORValue, to value: CBORValue, in pairs: inout [(CBORValue, CBORValue)]) {
        if let idx = pairs.firstIndex(where: { $0.0 == key }) {
            pairs[idx] = (key, value)
        } else {
            pairs.append((key, value))
        }
    }

    private static func remove(_ key: CBORValue, in pairs: inout [(CBORValue, CBORValue)]) {
        pairs.removeAll { $0.0 == key }
    }
}

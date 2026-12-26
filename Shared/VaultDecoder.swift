import TriCrypto
import Foundation
import VaultwardenAPI

/// The decrypted, display-ready vault. Shared by the app and the AutoFill extension.
struct DecodedVault {
    var items: [VaultItem]
    var folders: [Grouping]
    var organizations: [Grouping]
    var hiddenCount: Int
    var keyring: Keyring
    /// The raw sync payload; individual raw ciphers are extracted on demand when editing or sharing.
    var payload: Data
    var equivalents: EquivalentDomains
    var domainRules: DomainRules?
    /// Fingerprints of decoded items keyed by cipher id, for skipping decryption of unchanged items on the next sync.
    var fingerprints: [String: VaultDecoder.CipherFingerprint] = [:]
    var sends: [SendItem] = []
    /// The payload as parsed, still encrypted.
    var sync: SyncResponse

    func rawCipher(id: String) -> Data? { CipherEditor.rawCipher(id: id, fromSync: payload) }
    var rawCiphers: [String: Data] { CipherEditor.rawCiphers(fromSync: payload) }
}

enum VaultDecoder {
    /// Identifies a cipher's encrypted state and key so a full sync can reuse the already-decrypted item when nothing changed.
    struct CipherFingerprint: Equatable, Sendable {
        let revisionDate: String
        let type: Int
        let encryptedName: String
        let sealedData: String?
        let organizationId: String?
        let itemKey: String?
        let folderId: String?
        let collectionIds: [String]
        let attachmentIds: [String]
        let favorite: Bool
        let deletedDate: String?
        let archivedDate: String?
        let reprompt: Int?
        let key: SymmetricKeyPair

        init?(cipher: SyncResponse.Cipher, key: SymmetricKeyPair) {
            guard let revisionDate = cipher.revisionDate else { return nil }
            self.revisionDate = revisionDate
            self.type = cipher.type
            self.encryptedName = cipher.name
            self.sealedData = cipher.data
            self.organizationId = cipher.organizationId
            self.itemKey = cipher.key
            self.folderId = cipher.folderId
            self.collectionIds = cipher.collectionIds ?? []
            self.attachmentIds = (cipher.attachments ?? []).map(\.id)
            self.favorite = cipher.favorite ?? false
            self.deletedDate = cipher.deletedDate
            self.archivedDate = cipher.archivedDate
            self.reprompt = cipher.reprompt
            self.key = key
        }
    }
    /// Server timestamps, with or without fractional seconds (Vaultwarden sends six digits).
    static func date(_ string: String?) -> Date? { string.flatMap(ServerDate.parse) }

    /// - Parameter unchanged: items known to be the same as in `data` (after a one-item update); they're kept as they
    ///   are instead of being decrypted again. Reuse counts and folder names are worked out afresh either way.
    /// - Parameter reusable: previously decoded items keyed by id with their fingerprint; reused on a full sync when
    ///   the cipher's revision, metadata and key are unchanged.
    static func decode(_ data: Data, userKey: SymmetricKeyPair, accountId: String = "",
                       unchanged: [String: VaultItem] = [:],
                       reusable: [String: (fingerprint: CipherFingerprint, item: VaultItem)] = [:]) throws -> DecodedVault {
        let sync = try SyncResponse.decode(data)
        try sync.profile.validate(userKey: userKey)
        return try decodeItems(data, sync: sync, userKey: userKey, accountId: accountId,
                               unchanged: unchanged, reusable: reusable)
    }

    /// Emergency access returns personal ciphers only, without the owner's account proof or organization keys.
    static func emergencyItems(_ data: Data, userKey: SymmetricKeyPair) throws -> [VaultItem] {
        let sync = try SyncResponse.decode(data)
        guard sync.profile.privateKey == nil, sync.profile.accountKeys == nil,
              sync.profile.organizations?.isEmpty != false else { throw APIError.accountVerificationFailed }
        return try decodeItems(data, sync: sync, userKey: userKey, accountId: "", unchanged: [:], reusable: [:]).items
    }

    private static func decodeItems(_ data: Data, sync: SyncResponse, userKey: SymmetricKeyPair,
                                    accountId: String, unchanged: [String: VaultItem],
                                    reusable: [String: (fingerprint: CipherFingerprint, item: VaultItem)]) throws -> DecodedVault {
        let keyring = Keyring(userKey: userKey, profile: sync.profile)
        var hidden = 0
        var fingerprints: [String: CipherFingerprint] = [:]
        fingerprints.reserveCapacity(sync.ciphers.count)
        var items: [VaultItem] = sync.ciphers.compactMap { cipher in
            if let kept = unchanged[cipher.id] {
                if let key = keyring.key(for: cipher), let fp = CipherFingerprint(cipher: cipher, key: key) {
                    fingerprints[cipher.id] = fp
                }
                return kept
            }
            guard let key = keyring.key(for: cipher) else { hidden += 1; return nil }
            if let fp = CipherFingerprint(cipher: cipher, key: key) {
                fingerprints[cipher.id] = fp
                if let cached = reusable[cipher.id], cached.fingerprint == fp {
                    return cached.item
                }
            }
            func dec(_ s: String?) -> String? {
                s.flatMap { try? EncString($0).decryptString(with: key) }.flatMap { $0.isEmpty ? nil : $0 }
            }
            let blob: CipherBlob? = cipher.isSealedBlob ? cipher.data.flatMap { try? CipherBlob.unseal($0, key: key) } : nil
            let kind: VaultItem.Kind = if let blob {
                blob.kind.flatMap { VaultItem.Kind(rawValue: $0.rawValue) } ?? .unsupported
            } else if !cipher.name.isEmpty {
                VaultItem.Kind(rawValue: cipher.type) ?? .unsupported
            } else {
                .unsupported
            }
            if kind == .unsupported {
                // Only interpret shared metadata. Unknown payloads must never become login credentials,
                // custom fields, attachments or editable forms. The encrypted sync/raw cipher stays intact.
                var item = VaultItem(id: cipher.id, accountId: accountId, kind: .unsupported,
                                     unsupportedType: cipher.type, name: dec(cipher.name) ?? "—",
                                     username: nil, host: nil, password: nil, totp: nil, notes: nil,
                                     favorite: cipher.favorite ?? false, folderId: cipher.folderId,
                                     isDeleted: cipher.deletedDate != nil, organizationId: cipher.organizationId,
                                     collectionIds: cipher.collectionIds ?? [])
                item.revised = Self.date(cipher.revisionDate)
                item.created = Self.date(cipher.creationDate)
                item.deleted = Self.date(cipher.deletedDate)
                item.archived = Self.date(cipher.archivedDate)
                item.reprompt = cipher.reprompt == 1
                return item
            }
            let websites: [(uri: String, match: Int?)] = blob?.login.map { Array(zip($0.uris, $0.uriMatches)) }
                ?? (cipher.login?.uris ?? []).compactMap { entry in dec(entry.uri).map { ($0, entry.match) } }
            let uris = websites.map(\.uri)
            let fullURI = uris.first
            let totpSecret = blob != nil ? blob?.login?.totp : dec(cipher.login?.totp)
            let itemName = blob.map { $0.name.isEmpty ? "—" : $0.name } ?? (dec(cipher.name) ?? "—")
            var item = VaultItem(
                id: cipher.id,
                accountId: accountId,
                kind: kind,
                name: itemName,
                username: blob != nil ? blob?.login?.username : dec(cipher.login?.username),
                host: fullURI.flatMap { URL(string: $0)?.host() },
                password: blob != nil ? blob?.login?.password : dec(cipher.login?.password),
                totp: totpSecret.flatMap(TOTP.init),
                notes: blob != nil ? blob?.notes : dec(cipher.notes),
                totpSecret: totpSecret,
                uri: fullURI,
                uris: uris,
                favorite: cipher.favorite ?? false,
                hasPasskey: blob != nil ? (blob?.login?.hasPasskeys ?? false) : !(cipher.login?.fido2Credentials ?? []).isEmpty,
                folderId: cipher.folderId,
                isDeleted: cipher.deletedDate != nil,
                organizationId: cipher.organizationId,
                collectionIds: cipher.collectionIds ?? []
            )
            item.uriMatches = Dictionary(websites.compactMap { site in site.match.flatMap(URIMatch.init).map { (site.uri, $0) } },
                                         uniquingKeysWith: { first, _ in first })
            item.revised = Self.date(cipher.revisionDate)
            item.deleted = Self.date(cipher.deletedDate)
            item.created = Self.date(cipher.creationDate)
            item.passwordRevised = Self.date(blob != nil ? blob?.login?.passwordRevisionDate : cipher.login?.passwordRevisionDate)
            item.archived = Self.date(cipher.archivedDate)
            item.reprompt = cipher.reprompt == 1
            if let blob {
                item.passwordHistory = blob.passwordHistory.map {
                    VaultItem.PastPassword(password: $0.password, date: Self.date($0.lastUsedDate))
                }
            } else {
                item.passwordHistory = (cipher.passwordHistory ?? []).compactMap { entry in
                    dec(entry.password).map { VaultItem.PastPassword(password: $0, date: Self.date(entry.lastUsedDate)) }
                }
            }
            // Raw values for the editor, by API name.
            func raw(_ pairs: [(String, String?)]) -> [String: String] {
                Dictionary(pairs.compactMap { k, v in dec(v).map { (k, $0) } }, uniquingKeysWith: { a, _ in a })
            }
            switch kind {
            case .unsupported: break
            case .card:
                if let blob {
                    let props = blob.stringProperties
                    item.properties = props
                    let number = props["number"], month = props["expMonth"], year = props["expYear"]
                    item.username = number.map { "•••• " + $0.suffix(4) } ?? props["brand"]
                    item.fields = [
                        number.map { ItemField(label: String(localized: "Card number"), value: $0, secret: true, monospaced: true) },
                        props["cardholderName"].map { ItemField(label: String(localized: "Cardholder"), value: $0) },
                        (month != nil || year != nil) ? ItemField(label: String(localized: "Expires"), value: "\(month ?? "--")/\(year ?? "----")") : nil,
                        props["code"].map { ItemField(label: String(localized: "Security code"), value: $0, secret: true, monospaced: true) },
                    ].compactMap { $0 }
                } else {
                    let c = cipher.card
                    let props = raw([("cardholderName", c?.cardholderName), ("brand", c?.brand), ("number", c?.number),
                                     ("expMonth", c?.expMonth), ("expYear", c?.expYear), ("code", c?.code)])
                    item.properties = props
                    let number = props["number"]
                    let month = props["expMonth"], year = props["expYear"]
                    item.username = number.map { "•••• " + $0.suffix(4) } ?? props["brand"]
                    item.fields = [
                        number.map { ItemField(label: String(localized: "Card number"), value: $0, secret: true, monospaced: true) },
                        props["cardholderName"].map { ItemField(label: String(localized: "Cardholder"), value: $0) },
                        (month != nil || year != nil) ? ItemField(label: String(localized: "Expires"), value: "\(month ?? "--")/\(year ?? "----")") : nil,
                        props["code"].map { ItemField(label: String(localized: "Security code"), value: $0, secret: true, monospaced: true) },
                    ].compactMap { $0 }
                }
            case .identity:
                if let blob {
                    let props = blob.stringProperties
                    item.properties = props
                    let name = [props["title"], props["firstName"], props["middleName"], props["lastName"]].compactMap { $0 }.joined(separator: " ")
                    item.username = name.isEmpty ? props["email"] : name
                    item.fields = [
                        name.isEmpty ? nil : ItemField(label: String(localized: "Name"), value: name),
                        props["email"].map { ItemField(label: String(localized: "Email"), value: $0) },
                        props["phone"].map { ItemField(label: String(localized: "Phone"), value: $0) },
                        props["company"].map { ItemField(label: String(localized: "Company"), value: $0) },
                        props["username"].map { ItemField(label: String(localized: "Username"), value: $0) },
                        [props["address1"], props["address2"], props["city"], props["state"], props["postalCode"], props["country"]]
                            .compactMap { $0 }.joined(separator: ", ")
                            .nilIfEmpty.map { ItemField(label: String(localized: "Address"), value: $0) },
                        props["ssn"].map { ItemField(label: String(localized: "National ID / SSN"), value: $0, secret: true) },
                        props["passportNumber"].map { ItemField(label: String(localized: "Passport number"), value: $0, secret: true) },
                        props["licenseNumber"].map { ItemField(label: String(localized: "Licence number"), value: $0, secret: true) },
                    ].compactMap { $0 }
                } else {
                    let i = cipher.identity
                    let props = raw([
                        ("title", i?.title), ("firstName", i?.firstName), ("middleName", i?.middleName), ("lastName", i?.lastName),
                        ("company", i?.company), ("email", i?.email), ("phone", i?.phone), ("username", i?.username),
                        ("address1", i?.address1), ("address2", i?.address2), ("city", i?.city), ("state", i?.state),
                        ("postalCode", i?.postalCode), ("country", i?.country), ("ssn", i?.ssn),
                        ("passportNumber", i?.passportNumber), ("licenseNumber", i?.licenseNumber),
                    ])
                    item.properties = props
                    let name = [props["title"], props["firstName"], props["middleName"], props["lastName"]].compactMap { $0 }.joined(separator: " ")
                    item.username = name.isEmpty ? props["email"] : name
                    item.fields = [
                        name.isEmpty ? nil : ItemField(label: String(localized: "Name"), value: name),
                        props["email"].map { ItemField(label: String(localized: "Email"), value: $0) },
                        props["phone"].map { ItemField(label: String(localized: "Phone"), value: $0) },
                        props["company"].map { ItemField(label: String(localized: "Company"), value: $0) },
                        props["username"].map { ItemField(label: String(localized: "Username"), value: $0) },
                        [props["address1"], props["address2"], props["city"], props["state"], props["postalCode"], props["country"]]
                            .compactMap { $0 }.joined(separator: ", ")
                            .nilIfEmpty.map { ItemField(label: String(localized: "Address"), value: $0) },
                        props["ssn"].map { ItemField(label: String(localized: "National ID / SSN"), value: $0, secret: true) },
                        props["passportNumber"].map { ItemField(label: String(localized: "Passport number"), value: $0, secret: true) },
                        props["licenseNumber"].map { ItemField(label: String(localized: "Licence number"), value: $0, secret: true) },
                    ].compactMap { $0 }
                }
            case .sshKey:
                if let blob {
                    let props = blob.stringProperties
                    item.properties = props
                    item.username = props["keyFingerprint"]
                    item.fields = [
                        props["publicKey"].map { ItemField(label: String(localized: "Public key"), value: $0, monospaced: true) },
                        props["keyFingerprint"].map { ItemField(label: String(localized: "Fingerprint"), value: $0, monospaced: true) },
                        props["privateKey"].map { ItemField(label: String(localized: "Private key"), value: $0, secret: true, monospaced: true) },
                    ].compactMap { $0 }
                } else {
                    let k = cipher.sshKey
                    let props = raw([("privateKey", k?.privateKey), ("publicKey", k?.publicKey), ("keyFingerprint", k?.keyFingerprint)])
                    item.properties = props
                    item.username = props["keyFingerprint"]
                    item.fields = [
                        props["publicKey"].map { ItemField(label: String(localized: "Public key"), value: $0, monospaced: true) },
                        props["keyFingerprint"].map { ItemField(label: String(localized: "Fingerprint"), value: $0, monospaced: true) },
                        props["privateKey"].map { ItemField(label: String(localized: "Private key"), value: $0, secret: true, monospaced: true) },
                    ].compactMap { $0 }
                }
            case .bankAccount, .driversLicense, .passport:
                // Every string property the server sent, known or not, so an edit never loses one.
                if let blob {
                    item.setDocumentProperties(blob.stringProperties)
                } else {
                    item.setDocumentProperties((cipher.document?.values ?? [:]).compactMapValues { dec($0) })
                }
            case .note:
                item.username = item.notes.map { String($0.prefix(60)) }
            case .login:
                item.passkeys = blob?.login?.passkeys ?? (cipher.login?.fido2Credentials ?? []).compactMap { $0.decrypted(with: key) }
            }
            item.attachments = (cipher.attachments ?? []).compactMap { a in
                guard let fileKey = try? a.fileKey(itemKey: key) else { return nil }
                let size = a.size.flatMap(Int.init) ?? 0
                return VaultItem.Attachment(id: a.id, fileName: dec(a.fileName) ?? "attachment", size: size,
                                            sizeName: a.sizeName ?? ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file),
                                            url: a.url, fileKey: fileKey)
            }
            if let blob {
                item.customFields = blob.fields.map { f in
                    CustomField(name: f.name ?? "", value: f.value ?? "", kind: CustomField.Kind(rawValue: f.type) ?? .text)
                }
            } else {
                item.customFields = (cipher.fields ?? []).map { f in
                    CustomField(name: dec(f.name) ?? "", value: dec(f.value) ?? "", kind: CustomField.Kind(rawValue: f.type) ?? .text)
                }
            }
            item.fields += item.customFields.filter { $0.kind != .linked }.enumerated().map { index, f in
                let id = "custom-\(index)"
                switch f.kind {
                case .boolean: return ItemField(label: f.name, value: f.value == "true" ? String(localized: "Yes") : String(localized: "No"), id: id)
                case .hidden: return ItemField(label: f.name, value: f.value, secret: true, id: id)
                default: return ItemField(label: f.name, value: f.value, id: id)
                }
            }
            return item
        }
        .sortedByName()
        let counts = Dictionary(items.filter { !$0.isDeleted }.compactMap(\.password).map { ($0, 1) }, uniquingKeysWith: +)
        for i in items.indices {
            if let pw = items[i].password { items[i].reuseCount = (counts[pw] ?? 1) - 1 }
        }
        let folders = (sync.folders ?? []).compactMap { f in
            (try? EncString(f.name).decryptString(with: userKey)).map { Grouping(id: f.id, name: $0, accountId: accountId, canWrite: true) }
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let organizations: [Grouping] = (sync.profile.organizations ?? []).compactMap { org -> Grouping? in
            guard let orgKey = keyring.orgKeys[org.id] else { return nil }
            let collections = (sync.collections ?? []).filter { $0.organizationId == org.id }.compactMap { c in
                (try? EncString(c.name).decryptString(with: orgKey)).map { Grouping(id: c.id, name: $0, accountId: accountId, canWrite: c.readOnly == false || (c.readOnly == nil && (org.type == 0 || org.type == 1)), canManage: c.manage == true || org.type == 0 || org.type == 1) }
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return Grouping(id: org.id, name: org.name ?? String(localized: "Shared vault"), children: collections, accountId: accountId, canManage: org.type == 0 || org.type == 1)
        }
        let folderNames = Dictionary(folders.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        for i in items.indices { items[i].folderName = items[i].folderId.flatMap { folderNames[$0] } }
        return DecodedVault(items: items, folders: folders, organizations: organizations, hiddenCount: hidden,
                            keyring: keyring, payload: data,
                            equivalents: EquivalentDomains(domains: sync.domains),
                            domainRules: sync.domains.map(DomainRules.init(domains:)),
                            fingerprints: fingerprints,
                            sends: decodeSends(sync.sends ?? [], userKey: userKey, accountId: accountId), sync: sync)
    }

    static func decodeSends(_ sends: [SendResponse], userKey: SymmetricKeyPair, accountId: String) -> [SendItem] {
        guard !sends.isEmpty else { return [] }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func date(_ s: String?) -> Date? { s.flatMap { iso.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) } }
        return sends.compactMap { send in
            guard let accessId = send.accessId, let material = send.key.flatMap({ try? EncString($0).decrypt(with: userKey) }),
                  let key = try? SendCrypto.key(from: material) else { return nil }
            func dec(_ s: String?) -> String? { s.flatMap { try? EncString($0).decryptString(with: key) } }
            let kind: SendItem.Kind = send.type == 1 ? .file : send.type == 2 ? .item : .text
            var itemFields: [ItemField] = []
            if kind == .item, let sealed = send.data?.data, CipherBlob.isSealedBlob(sealed),
               let blob = try? CipherBlob.unseal(sealed, key: key) {
                if !blob.name.isEmpty { itemFields.append(ItemField(label: String(localized: "Name"), value: blob.name)) }
                if let login = blob.login {
                    if let u = login.username { itemFields.append(ItemField(label: String(localized: "Username"), value: u)) }
                    if let p = login.password { itemFields.append(ItemField(label: String(localized: "Password"), value: p, secret: true, monospaced: true)) }
                    if let t = login.totp { itemFields.append(ItemField(label: String(localized: "Authenticator key"), value: t, secret: true, monospaced: true)) }
                    for (idx, uri) in login.uris.enumerated() {
                        itemFields.append(ItemField(label: String(localized: "Website"), value: uri, id: "uri-\(idx)"))
                    }
                } else {
                    for (k, v) in blob.stringProperties.sorted(by: { $0.key < $1.key }) {
                        let isSecret = ["number", "code", "pin", "privateKey", "ssn", "passportNumber", "licenseNumber"].contains(k)
                        itemFields.append(ItemField(label: k, value: v, secret: isSecret, monospaced: isSecret, id: "prop-\(k)"))
                    }
                }
                if let n = blob.notes { itemFields.append(ItemField(label: String(localized: "Notes"), value: n)) }
                for (idx, f) in blob.fields.enumerated() where f.type != CustomField.Kind.linked.rawValue {
                    if let val = f.value, !val.isEmpty {
                        itemFields.append(ItemField(label: f.name ?? String(localized: "Field"), value: val,
                                                    secret: f.type == CustomField.Kind.hidden.rawValue, id: "custom-\(idx)"))
                    }
                }
            }
            var item = SendItem(id: send.id, accountId: accountId, accessId: accessId, kind: kind,
                            name: dec(send.name) ?? "—", notes: dec(send.notes), text: dec(send.text?.text),
                            hideText: send.text?.hidden ?? false, fileName: dec(send.file?.fileName), sizeName: send.file?.sizeName,
                            itemFields: itemFields,
                            keyMaterial: material, accessCount: send.accessCount ?? 0, maxAccessCount: send.maxAccessCount,
                            hasPassword: send.password != nil,
                            authType: SendAuthType.stored(reported: send.authType, hasPassword: send.password != nil),
                            disabled: send.disabled ?? false,
                            deletionDate: date(send.deletionDate), expirationDate: date(send.expirationDate))
            item.hideEmail = send.hideEmail ?? false
            item.fileId = send.file?.id
            return item
        }
        .sorted { ($0.deletionDate ?? .distantFuture) < ($1.deletionDate ?? .distantFuture) }
    }
}

private extension [VaultItem] {
    /// In name order, the way the Finder orders names. A `VaultItem` is several hundred bytes of counted references,
    /// so this sorts positions and copies each item once at the end instead of moving items through every merge.
    func sortedByName() -> [VaultItem] {
        let names = map(\.name)
        return indices.sorted { names[$0].localizedStandardCompare(names[$1]) == .orderedAscending }.map { self[$0] }
    }
}

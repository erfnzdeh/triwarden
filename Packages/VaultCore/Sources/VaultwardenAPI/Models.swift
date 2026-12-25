import TriCrypto
import Foundation

public struct PreloginResponse: Decodable, Sendable {
    public let kdf: Int
    public let kdfIterations: Int
    public let kdfMemory: Int?
    public let kdfParallelism: Int?

    public let salt: String?

    public init(from decoder: any Decoder) throws {
        struct Settings: Decodable {
            let kdfType: Int
            let iterations: Int
            let memory: Int?
            let parallelism: Int?
        }
        enum Keys: CodingKey { case kdfSettings, kdf, kdfIterations, kdfMemory, kdfParallelism, salt }
        let c = try decoder.container(keyedBy: Keys.self)
        salt = try c.decodeIfPresent(String.self, forKey: .salt)
        if let settings = try c.decodeIfPresent(Settings.self, forKey: .kdfSettings) {
            kdf = settings.kdfType
            kdfIterations = settings.iterations
            kdfMemory = settings.memory
            kdfParallelism = settings.parallelism
        } else {
            kdf = try c.decode(Int.self, forKey: .kdf)
            kdfIterations = try c.decode(Int.self, forKey: .kdfIterations)
            kdfMemory = try c.decodeIfPresent(Int.self, forKey: .kdfMemory)
            kdfParallelism = try c.decodeIfPresent(Int.self, forKey: .kdfParallelism)
        }
    }

    public func config() throws(APIError) -> KDFConfig {
        switch kdf {
        case 0: return .pbkdf2(iterations: kdfIterations)
        case 1: return .argon2id(iterations: kdfIterations, memoryMiB: kdfMemory ?? 0, parallelism: kdfParallelism ?? 0)
        default: throw .unsupportedKDF(kdf)
        }
    }
}

public struct TokenResponse: Decodable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresIn: Int
    /// The user key, encrypted with the stretched master key.
    public let key: String?

    public let accountKeys: AccountKeys?
    public let privateKey: String?

    enum CodingKeys: String, CodingKey {
        case accountKeys, privateKey
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case key
    }
}

/// Error body of a failed `connect/token` call; 2FA challenges arrive this way.
public struct TokenErrorResponse: Decodable, Sendable {
    public let error: String?
    public let errorDescription: String?
    public let message: String?
    public let twoFactorProviders: [String]?

    enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
        case message
        case twoFactorProviders
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        errorDescription = try c.decodeIfPresent(String.self, forKey: .errorDescription)
        message = try c.decodeIfPresent(String.self, forKey: .message)
        // Provider ids arrive as strings or ints depending on server version.
        if let ints = try? c.decodeIfPresent([Int].self, forKey: .twoFactorProviders) {
            twoFactorProviders = ints.map(String.init)
        } else {
            twoFactorProviders = try c.decodeIfPresent([String].self, forKey: .twoFactorProviders)
        }
    }
}

public struct SyncResponse: Decodable, Sendable {
    public let profile: Profile
    public let ciphers: [Cipher]
    public let folders: [Folder]?
    public let collections: [Collection]?
    /// Decoded tolerantly so a malformed Send never breaks the vault.
    public let sends: [SendResponse]?
    /// Decoded tolerantly so malformed domain rules never break the vault.
    public let domains: Domains?

    public struct Domains: Decodable, Sendable, Equatable {
        public struct Global: Decodable, Sendable, Equatable {
            public let type: Int?
            public let domains: [String]?
            public let excluded: Bool?
        }

        public let equivalentDomains: [[String]]?
        public let globalEquivalentDomains: [Global]?
    }

    enum CodingKeys: String, CodingKey { case profile, ciphers, folders, collections, sends, domains }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profile = try c.decode(Profile.self, forKey: .profile)
        ciphers = try c.decode([Cipher].self, forKey: .ciphers)
        folders = try c.decodeIfPresent([Folder].self, forKey: .folders)
        collections = try c.decodeIfPresent([Collection].self, forKey: .collections)
        sends = try? c.decodeIfPresent([SendResponse].self, forKey: .sends)
        domains = try? c.decodeIfPresent(Domains.self, forKey: .domains)
    }

    public struct Folder: Decodable, Sendable {
        public let id: String
        /// Encrypted with the user key.
        public let name: String
    }

    public struct Collection: Decodable, Sendable {
        public let id: String
        public let organizationId: String
        /// Encrypted with the organization key.
        public let name: String
        public var readOnly: Bool? = nil
        public var manage: Bool? = nil
    }

    /// Decodes a raw (possibly cached) sync payload.
    public static func decode(_ data: Data) throws(APIError) -> SyncResponse {
        do { return try JSONDecoder.vaultwarden.decode(SyncResponse.self, from: data) } catch {
            throw .http(status: -1, message: "Unexpected sync payload: \(error)")
        }
    }

    public struct Profile: Decodable, Sendable {
        public let id: String
        public let email: String
        public let key: String
        /// PKCS#8 RSA private key, encrypted with the user key.
        public let privateKey: String?
        public let organizations: [Organization]?
        public var accountKeys: AccountKeys? = nil

        public func validate(userKey: SymmetricKeyPair) throws(APIError) {
            guard userKey.isV2 else { return }
            guard let accountKeys else { throw .accountVerificationFailed }
            do { try accountKeys.validate(userKey: userKey, privateKey: privateKey) }
            catch { throw .accountVerificationFailed }
        }
    }

    public struct Organization: Decodable, Sendable {
        public let id: String
        public let name: String?
        /// Org symmetric key, RSA-encrypted to the user's public key.
        public let key: String?
        /// 0 owner, 1 admin, 2 user, 3 manager, 4 custom.
        public var type: Int? = nil
        public var permissions: Permissions? = nil

        public struct Permissions: Decodable, Sendable {
            public var accessImportExport: Bool? = nil
        }

        /// Owners and admins (or custom roles with the permission) may import and export the organization vault.
        public var canImportExport: Bool { type == 0 || type == 1 || permissions?.accessImportExport == true }
    }

    public struct Cipher: Decodable, Sendable, Identifiable {
        public let id: String
        public let type: Int
        public let organizationId: String?
        /// Optional per-item key, encrypted with the user or org key.
        public let key: String?
        public let folderId: String?
        public let collectionIds: [String]?
        public let name: String
        /// Sealed V2 cipher blob JSON (`{"format_version":1,"wrapped_cek":…,"envelope":…}`), when present.
        public let data: String?
        /// True when `data` holds a supported Bitwarden V2 `SealedCipherBlob`.
        public var isSealedBlob: Bool { CipherBlob.isSealedBlob(data) }
        /// A null or absent field-level name can signal an unsupported sealed blob or a restricted item.
        /// Keep it in the raw sync without interpreting any fields as credentials.
        public var hasFieldData: Bool { !name.isEmpty || isSealedBlob }
        public let notes: String?
        public let login: Login?
        public let card: Card?
        public let identity: Identity?
        public let sshKey: SSHKey?
        /// A bank account, driver's licence or passport (types 6–8): its properties by API name.
        public let document: DocumentProperties?
        public let fields: [Field]?
        public let attachments: [Attachment]?
        public let favorite: Bool?
        public let deletedDate: String?
        public var revisionDate: String? = nil
        public var creationDate: String? = nil
        /// Set while the item is archived (out of search and AutoFill, still in the vault).
        public var archivedDate: String? = nil
        /// 1: ask for the master password before showing or using its secrets.
        public var reprompt: Int? = nil
        public var passwordHistory: [PasswordHistoryEntry]? = nil

        enum CodingKeys: String, CodingKey {
            case id, type, organizationId, key, folderId, collectionIds, name, data, notes, login, card, identity, sshKey
            case bankAccount, driversLicense, passport
            case fields, attachments, favorite, deletedDate, revisionDate, creationDate, archivedDate, reprompt, passwordHistory
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            type = try c.decode(Int.self, forKey: .type)
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
            // Older servers (e.g. Vaultwarden 1.30.5) send `data` as a legacy JSON object rather than a sealed string.
            data = (try? c.decodeIfPresent(String.self, forKey: .data)) ?? nil
            organizationId = try c.decodeIfPresent(String.self, forKey: .organizationId)
            key = try c.decodeIfPresent(String.self, forKey: .key)
            folderId = try c.decodeIfPresent(String.self, forKey: .folderId)
            collectionIds = try c.decodeIfPresent([String].self, forKey: .collectionIds)
            favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite)
            deletedDate = try c.decodeIfPresent(String.self, forKey: .deletedDate)
            revisionDate = try c.decodeIfPresent(String.self, forKey: .revisionDate)
            creationDate = try c.decodeIfPresent(String.self, forKey: .creationDate)
            archivedDate = try c.decodeIfPresent(String.self, forKey: .archivedDate)
            reprompt = try c.decodeIfPresent(Int.self, forKey: .reprompt)
            // Unknown payloads are opaque even if they reuse one of today's property names with a new shape.
            // Keep them in the raw sync data without making the rest of the vault fail to decode.
            let knownType = CipherEditor.Kind(rawValue: type) != nil
            let legacyFields = !name.isEmpty && knownType
            let supported = (legacyFields || CipherBlob.isSealedBlob(data)) && knownType
            notes = legacyFields ? try c.decodeIfPresent(String.self, forKey: .notes) : nil
            login = legacyFields ? try c.decodeIfPresent(Login.self, forKey: .login) : nil
            card = legacyFields ? try c.decodeIfPresent(Card.self, forKey: .card) : nil
            identity = legacyFields ? try c.decodeIfPresent(Identity.self, forKey: .identity) : nil
            sshKey = legacyFields ? try c.decodeIfPresent(SSHKey.self, forKey: .sshKey) : nil
            document = switch legacyFields ? CipherEditor.Kind(rawValue: type) : nil {
            case .bankAccount: try c.decodeIfPresent(DocumentProperties.self, forKey: .bankAccount)
            case .driversLicense: try c.decodeIfPresent(DocumentProperties.self, forKey: .driversLicense)
            case .passport: try c.decodeIfPresent(DocumentProperties.self, forKey: .passport)
            default: nil
            }
            fields = legacyFields ? try c.decodeIfPresent([Field].self, forKey: .fields) : nil
            attachments = supported ? try c.decodeIfPresent([Attachment].self, forKey: .attachments) : nil
            passwordHistory = legacyFields ? try c.decodeIfPresent([PasswordHistoryEntry].self, forKey: .passwordHistory) : nil
        }
    }

    public struct PasswordHistoryEntry: Decodable, Sendable {
        public let password: String?
        public let lastUsedDate: String?
    }

    public struct Login: Decodable, Sendable {
        public let username: String?
        public let password: String?
        public let totp: String?
        public let uris: [URI]?
        public let fido2Credentials: [Fido2Credential]?
        /// When the password was last changed (the server keeps it; nil until it first changes).
        public var passwordRevisionDate: String? = nil
    }

    public struct Card: Decodable, Sendable {
        public let cardholderName: String?
        public let brand: String?
        public let number: String?
        public let expMonth: String?
        public let expYear: String?
        public let code: String?
    }

    public struct Identity: Decodable, Sendable {
        public let title: String?
        public let firstName: String?
        public let middleName: String?
        public let lastName: String?
        public let company: String?
        public let email: String?
        public let phone: String?
        public let username: String?
        public let address1: String?
        public let address2: String?
        public let city: String?
        public let state: String?
        public let postalCode: String?
        public let country: String?
        public let ssn: String?
        public let passportNumber: String?
        public let licenseNumber: String?
    }

    /// File metadata. `fileName` and `key` are EncStrings under the item key; `key` (absent on very old
    /// attachments) is the attachment's own key, which encrypts the file contents.
    public struct Attachment: Decodable, Sendable {
        public let id: String
        public let url: String?
        public let fileName: String?
        public let key: String?
        public let size: String?
        public let sizeName: String?

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            url = try c.decodeIfPresent(String.self, forKey: .url)
            fileName = try c.decodeIfPresent(String.self, forKey: .fileName)
            key = try c.decodeIfPresent(String.self, forKey: .key)
            // Size arrives as a string or a number depending on server version.
            if let n = try? c.decodeIfPresent(Int.self, forKey: .size) { size = String(n) } else {
                size = try c.decodeIfPresent(String.self, forKey: .size)
            }
            sizeName = try c.decodeIfPresent(String.self, forKey: .sizeName)
        }

        enum CodingKeys: String, CodingKey { case id, url, fileName, key, size, sizeName }

        /// The key that decrypts the file: its own key, or the item key for legacy attachments.
        public func fileKey(itemKey: SymmetricKeyPair) throws -> SymmetricKeyPair {
            guard let key else { return itemKey }
            return try SymmetricKeyPair(combined: EncString(key).decrypt(with: itemKey))
        }
    }

    /// Custom field. `type`: 0 text, 1 hidden, 2 boolean, 3 linked.
    public struct Field: Decodable, Sendable {
        public let name: String?
        public let value: String?
        public let type: Int
    }

    /// A document's properties (EncStrings) by API name. Values that aren't strings — a shape a newer server might
    /// send — are skipped here and stay as they are in the raw cipher.
    public struct DocumentProperties: Decodable, Sendable {
        public let values: [String: String]

        public init(values: [String: String]) { self.values = values }

        public subscript(key: String) -> String? { values[key] }

        struct Key: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            var out: [String: String] = [:]
            for key in c.allKeys {
                guard let value = try? c.decodeIfPresent(String.self, forKey: key) else { continue }
                // Older Vaultwarden sends PascalCase; the editor patches camelCase.
                let name = key.stringValue.first.map { $0.lowercased() + key.stringValue.dropFirst() } ?? key.stringValue
                out[name] = value
            }
            values = out
        }
    }

    public struct SSHKey: Decodable, Sendable {
        public let privateKey: String?
        public let publicKey: String?
        public let keyFingerprint: String?
    }

    /// A stored passkey; every field but `creationDate` is an EncString.
    public struct Fido2Credential: Decodable, Sendable {
        public let credentialId: String?
        public let keyType: String?
        public let keyAlgorithm: String?
        public let keyCurve: String?
        public let keyValue: String?
        public let rpId: String?
        public let rpName: String?
        public let userHandle: String?
        public let userName: String?
        public let userDisplayName: String?
        public let counter: String?
        public let discoverable: String?
        public let creationDate: String?
    }

    public struct URI: Decodable, Sendable {
        public let uri: String?
        /// See `URIMatch`.
        public var match: Int? = nil
    }
}

/// `GET /api/config` — public, no auth. Used to show server health before login.
public struct ServerConfig: Decodable, Sendable, Equatable {
    public let version: String?
    public let server: Server?
    let featureStates: FeatureStates?

    public struct Server: Decodable, Sendable, Equatable {
        public let name: String?
    }

    /// One flag from `featureStates`; other keys and non-bool values are ignored.
    struct FeatureStates: Decodable, Sendable, Equatable {
        let passwordPreloginFromSdk: Bool?

        enum CodingKeys: String, CodingKey {
            case passwordPreloginFromSdk = "pm-27060-password-prelogin-from-sdk"
        }

        init(from decoder: any Decoder) throws {
            guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
                passwordPreloginFromSdk = nil
                return
            }
            passwordPreloginFromSdk = try? c.decodeIfPresent(Bool.self, forKey: .passwordPreloginFromSdk)
        }
    }

    /// "Vaultwarden" for self-hosted Vaultwarden, otherwise "Bitwarden".
    public var productName: String { server?.name ?? "Bitwarden" }
}

public enum APIError: Error, Sendable, Equatable {
    case invalidServerURL
    case http(status: Int, message: String?)
    case twoFactorRequired(providers: [String])
    /// Official cloud: a code was emailed; retry login with `newDeviceOTP`.
    case newDeviceVerificationRequired
    /// Official cloud asked for a captcha; password login from this client can't continue.
    case captchaRequired
    /// Server refused the request (`invalid_client_version`): this account's encryption needs a newer client.
    case invalidClientVersion
    case accountVerificationFailed
    case unsupportedKDF(Int)
    case missingUserKey
    case crypto(CryptoError)
}

extension APIError {
    /// The server refused a two-step login change because its short-lived `userVerificationToken` ran out. Vaultwarden
    /// has no code for this, only its message.
    public var isExpiredVerification: Bool {
        guard case .http(_, let message?) = self else { return false }
        return message.localizedCaseInsensitiveContains("decode verification token")
    }
}

extension APIError: LocalizedError {
    /// Readable text for `localizedDescription`. Without it, Foundation only shows
    /// "The operation couldn't be completed. (VaultwardenAPI.APIError error 0.)".
    /// Plain language for the person reading it; HTTP failures keep the status and the server's message, so a
    /// report still says what went wrong.
    /// Looked up in the app's (or AutoFill's) string catalog (Bundle.main), where these keys are added by hand because
    /// Xcode only extracts strings from the target's own sources. Outside the app they stay in English.
    public var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return String(localized: "The server address isn't valid. Check it and try again.", bundle: .main)
        case .http(let status, let message):
            let serverMessage = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // -1: the request never got an answer; the message is the system's own (already localized) reason.
            if status == -1 {
                return serverMessage.isEmpty ? String(localized: "Couldn't reach the server.", bundle: .main) : serverMessage
            }
            return serverMessage.isEmpty
                ? String(localized: "Server error (\(status)).", bundle: .main)
                : String(localized: "Server error (\(status)): \(serverMessage)", bundle: .main)
        case .twoFactorRequired:
            return String(localized: "This account needs a two-step login code.", bundle: .main)
        case .newDeviceVerificationRequired:
            return String(localized: "The server emailed a code to verify this Mac. Enter it to continue.", bundle: .main)
        case .captchaRequired:
            return String(localized: "Bitwarden asked for a captcha. Log in once at vault.bitwarden.com from this network, then try again.", bundle: .main)
        case .accountVerificationFailed:
            return String(localized: "Triwarden couldn’t verify this account’s encryption keys. Try signing in again or use the Bitwarden web vault.", bundle: .main)
        case .invalidClientVersion:
            return String(localized: "This account uses newer encryption. Update Triwarden or use the Bitwarden web vault.", bundle: .main)
        case .unsupportedKDF(let kdf):
            return String(localized: "The server uses a key-derivation setting Triwarden doesn't support (\(kdf)).", bundle: .main)
        case .missingUserKey:
            return String(localized: "The server didn't send this account's encryption key.", bundle: .main)
        case .crypto(let error):
            return String(localized: "Couldn't decrypt data from the server (\(String(describing: error))).", bundle: .main)
        }
    }
}

public extension SyncResponse.Fido2Credential {
    /// Decrypts a stored passkey. Nil when it isn't one we can sign with (ES256 / P-256).
    func decrypted(with key: SymmetricKeyPair) -> PasskeyCredential? {
        func dec(_ s: String?) -> String? { s.flatMap { try? EncString($0).decryptString(with: key) }.flatMap { $0.isEmpty ? nil : $0 } }
        guard let id = dec(credentialId), let value = dec(keyValue), let rp = dec(rpId),
              (dec(keyAlgorithm) ?? "ECDSA") == "ECDSA", (dec(keyCurve) ?? "P-256") == "P-256" else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let created = creationDate.flatMap { iso.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) } ?? .distantPast
        return PasskeyCredential(credentialId: id, keyValue: value, rpId: rp, rpName: dec(rpName), userHandle: dec(userHandle),
                                 userName: dec(userName), userDisplayName: dec(userDisplayName),
                                 counter: dec(counter).flatMap(Int.init) ?? 0, discoverable: dec(discoverable) != "false",
                                 creationDate: created)
    }
}

/// A file ready to upload: fresh 512-bit attachment key, everything encrypted.
public struct SealedAttachment: Sendable {
    public let fileName: String   // EncString under the item key
    public let key: String        // attachment key, EncString under the item key
    public let encrypted: Data    // EncArrayBuffer under the attachment key

    public init(name: String, contents: Data, itemKey: SymmetricKeyPair) throws {
        var raw = Data(count: 64)
        let rc = raw.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 64, $0.baseAddress!) }
        guard rc == errSecSuccess else { throw CryptoError.commonCrypto(rc) }
        let attachmentKey = try SymmetricKeyPair(combined: raw)
        fileName = try EncString.encrypt(Data(name.utf8), with: itemKey).description
        key = try EncString.wrap(raw, with: itemKey).description
        encrypted = try EncArrayBuffer.encrypt(contents, with: attachmentKey)
    }
}

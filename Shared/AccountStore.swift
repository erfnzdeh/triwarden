import TriCrypto
import CryptoKit
import Foundation
import LocalAuthentication
import Security
import VaultwardenAPI

/// What we keep on disk to unlock an account without the network. Nothing here decrypts the vault on its
/// own: `protectedUserKey` needs the master password (or the Secure Enclave, for Touch ID).
struct SavedAccount: Codable, Equatable, Identifiable {
    /// Stable per server + email, so logging in again replaces rather than duplicates.
    var id: String
    var email: String
    var serverKind: String
    var serverURL: String
    var kdf: KDFConfig
    /// Older accounts use the normalized email when no password salt is stored.
    var passwordSalt: String?
    var protectedUserKey: String
    var addedAt = Date()
    /// Self-hosted "Custom environment" overrides; nil when every service derives from `serverURL`.
    var customURLs: CustomURLs?
    /// The letters in the account's avatar (1–3 characters), chosen in Settings › Accounts; nil = automatic.
    var badgeLabel: String?
    /// The avatar's tint, a key of `AccountIdentity.colors`; nil = automatic.
    var badgeColor: String?

    static func makeID(serverKind: String, serverURL: String, email: String, customURLs: CustomURLs? = nil) -> String {
        let anchor = customURLs.flatMap { ($0.base ?? $0.webVault ?? $0.api)?.absoluteString } ?? serverURL
        let server = serverKind == "selfHosted" ? anchor.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) : serverKind
        let digest = SHA256.hash(data: Data("\(server)|\(KDF.normalizedEmail(email))".utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    var serverSummary: String {
        switch serverKind {
        case "bitwardenUS": "bitwarden.com"
        case "bitwardenEU": "bitwarden.eu"
        default: (customURLs.flatMap { $0.webVault ?? $0.base ?? $0.api }?.host()) ?? URL(string: serverURL)?.host() ?? serverURL
        }
    }

    var environment: ServerEnvironment? {
        switch serverKind {
        case "bitwardenUS": .bitwardenUS
        case "bitwardenEU": .bitwardenEU
        default:
            if let customURLs { .custom(customURLs) } else { URL(string: serverURL).map(ServerEnvironment.selfHosted) }
        }
    }
}

/// Per-account storage in the App Group (shared with the AutoFill extension):
/// `Accounts/<id>/{account,vault,biometric}.json`, refresh token in the Keychain.
enum AccountStore {
    /// Team-prefixed group: no provisioning needed on macOS.
    static let appGroup = "FX3VR69P5K.io.github.sinhong2011.triwarden"

    // macOS can return a group URL even when an ad hoc build cannot access it.
    // Decide once from signing entitlements, never switch stores after a transient I/O error.
    static let localBuild: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let groups = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String]
        return groups?.contains(appGroup) != true
    }()

    static let storageBase: URL = {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        if localBuild { return support.appending(path: "Triwarden-Local", directoryHint: .isDirectory) }
        return fm.containerURL(forSecurityApplicationGroupIdentifier: appGroup) ?? support
    }()

    /// Keep ad hoc refresh tokens and local unlock credentials separate from signed builds.
    nonisolated(unsafe) static var namespace = localBuild ? "LocalAccounts" : "Accounts"

    private static var root: URL {
        let fm = FileManager.default
        let base = storageBase
        let d = base.appending(path: namespace, directoryHint: .isDirectory)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Non-secret metadata shared by the app and its extensions, kept beside this namespace's account folders.
    /// Tests use a separate namespace, so their indexes can never affect real AutoFill requests.
    static func metadataURL(_ name: String) -> URL { root.appending(path: name) }

    /// Files must be writable while the screen is locked (background sync). Their contents are already
    /// encrypted with vault keys, so "until first unlock" protection is the right class; "complete" protection
    /// makes atomic writes fail while the Mac is locked.
    private static let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    private static func dir(_ id: String) -> URL {
        let d = root.appending(path: id, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    // MARK: Accounts

    /// All saved accounts, oldest first.
    static func accounts() -> [SavedAccount] {
        if namespace == "Accounts" { migrateSingleAccountLayout() }
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return ids.compactMap(load).sorted { $0.addedAt < $1.addedAt }
    }

    static func load(_ id: String) -> SavedAccount? {
        let url = root.appending(path: id).appending(path: "account.json")
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SavedAccount.self, from: $0) }
    }

    static func save(_ account: SavedAccount) {
        try? write(retainingAppearance(account))
    }

    /// Login writes the account so it can be unlocked later, keeping its badge and list order, then checks it is there.
    static func saveForLogin(_ account: SavedAccount) throws {
        let account = retainingAppearance(account)
        do {
            try write(account)
        } catch {
            throw SaveFailure()
        }
        guard accounts().contains(where: { $0.id == account.id && $0.protectedUserKey == account.protectedUserKey }) else {
            throw SaveFailure()
        }
    }

    /// Sets (or, with nil, resets to automatic) the letters and tint of the account's avatar.
    static func setBadge(label: String?, color: String?, _ id: String) {
        guard var account = load(id) else { return }
        account.badgeLabel = label
        account.badgeColor = color
        try? write(account)
    }

    /// Existing accounts keep their list order and avatar when rewritten.
    private static func retainingAppearance(_ account: SavedAccount) -> SavedAccount {
        var account = account
        if let existing = load(account.id) {
            account.addedAt = existing.addedAt // keep its place in the list
            // Signing in again or changing the password rewrites the account: keep how it looks.
            account.badgeLabel = existing.badgeLabel
            account.badgeColor = existing.badgeColor
        }
        return account
    }

    private static func write(_ account: SavedAccount) throws {
        try JSONEncoder().encode(account).write(to: dir(account.id).appending(path: "account.json"), options: writeOptions)
    }

    /// Generic — never a path, email, or key.
    private struct SaveFailure: LocalizedError {
        var errorDescription: String? {
            String(localized: "Triwarden couldn’t save this account on your Mac. Check available disk space and file permissions, then sign in again.")
        }
    }

    static func erase(_ id: String) {
        endAppSession(id)
        setSessionPIN(nil, for: id)
        try? FileManager.default.removeItem(at: root.appending(path: id))
        Keychain.delete(service: refreshService(id))
    }

    /// Offline unlock: re-derive the master key; the MAC on the protected user key proves the password.
    static func unlock(_ id: String, password: String) -> SymmetricKeyPair? {
        guard let saved = load(id),
              let mk = try? KDF.masterKey(password: password, email: saved.email, config: saved.kdf, salt: saved.passwordSalt),
              let stretched = try? SymmetricKeyPair.stretched(masterKey: mk),
              let raw = try? EncString(saved.protectedUserKey).decrypt(with: stretched) else { return nil }
        return try? SymmetricKeyPair(combined: raw)
    }

    // MARK: Encrypted vault cache

    /// The sync payload exactly as the server sent it (every secret still encrypted).
    static func loadCache(_ id: String) -> Data? { try? Data(contentsOf: root.appending(path: id).appending(path: "vault.json")) }
    static func saveCache(_ data: Data, _ id: String) {
        try? data.write(to: dir(id).appending(path: "vault.json"), options: writeOptions)
    }

    // MARK: Refresh token (Keychain)

    private static func refreshService(_ id: String) -> String {
        namespace == "Accounts" ? "io.github.sinhong2011.triwarden.refresh.\(id)" : "io.github.sinhong2011.triwarden.\(namespace).refresh.\(id)"
    }
    static func refreshToken(_ id: String) -> String? {
        Keychain.read(service: refreshService(id)).flatMap { String(data: $0, encoding: .utf8) }
    }
    static func setRefreshToken(_ token: String?, _ id: String) {
        if let token { Keychain.write(Data(token.utf8), service: refreshService(id)) } else { Keychain.delete(service: refreshService(id)) }
    }

    // MARK: Touch ID (Secure Enclave)

    /// The user key, sealed with a key derived from a biometry-gated Secure Enclave key.
    private struct BiometricBlob: Codable {
        var enclaveKey: Data      // SecureEnclave key handle (useless off this Mac / without Touch ID)
        var ephemeralPublic: Data // peer for key agreement
        var sealed: Data          // AES-GCM(userKey)
        /// Set when the enclave key also opens with the Mac login password or Apple Watch (a Mac without Touch ID).
        var macPassword: Bool?
    }

    /// How quick unlock confirms it's the owner on this Mac. Touch ID where a finger is enrolled; otherwise (a Mac mini,
    /// a closed MacBook) the Mac login password or a paired Apple Watch, so nobody is left with only the master password.
    enum QuickUnlockMethod {
        case touchID, macPassword

        /// "Unlock with …", "Use … to unlock".
        var name: String {
            switch self {
            case .touchID: String(localized: "Touch ID")
            case .macPassword: String(localized: "Mac Password")
            }
        }
        var symbol: String {
            switch self {
            case .touchID: "touchid"
            case .macPassword: "person.badge.key"
            }
        }
    }

    /// The method this Mac offers right now, or nil when it has no Secure Enclave (or no login password).
    static var quickUnlockMethod: QuickUnlockMethod? {
        guard SecureEnclave.isAvailable else { return nil }
        let context = LAContext()
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) { return .touchID }
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) ? .macPassword : nil
    }

    /// The method that opens this account: Touch ID blobs need a finger, Mac-password ones take either.
    static func quickUnlockMethod(_ id: String) -> QuickUnlockMethod? {
        guard let blob = try? JSONDecoder().decode(BiometricBlob.self, from: Data(contentsOf: biometricURL(id))) else { return nil }
        return blob.macPassword == true ? .macPassword : .touchID
    }

    private static func biometricURL(_ id: String) -> URL { root.appending(path: id).appending(path: "biometric.json") }

    static func isTouchIDEnabled(_ id: String) -> Bool { FileManager.default.fileExists(atPath: biometricURL(id).path) }

    static var isTouchIDAvailable: Bool { quickUnlockMethod != nil }

    /// For explaining why quick unlock is missing: without a Secure Enclave, neither Touch ID nor the Mac password can open a vault.
    static var hasSecureEnclave: Bool { SecureEnclave.isAvailable }

    static func enableTouchID(userKey: SymmetricKeyPair, _ id: String) throws {
        let method = quickUnlockMethod ?? .touchID
        // Touch ID keeps the strictest rule (a new fingerprint invalidates it). Without it, the enclave key opens with
        // the login password or a paired Apple Watch: still on this Mac only, still a system prompt every time.
        let flags: SecAccessControlCreateFlags = method == .touchID
            ? [.privateKeyUsage, .biometryCurrentSet] : [.privateKeyUsage, .or, .devicePasscode, .companion]
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           flags, &error) else {
            throw error!.takeRetainedValue() as Error
        }
        let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let ephemeral = P256.KeyAgreement.PrivateKey()
        // Wrapping only needs the enclave *public* key, so no prompt here.
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: enclave.publicKey)
        let sealed = try AES.GCM.seal(userKey.combined, using: wrapKey(shared)).combined!
        let blob = BiometricBlob(enclaveKey: enclave.dataRepresentation,
                                 ephemeralPublic: ephemeral.publicKey.rawRepresentation, sealed: sealed,
                                 macPassword: method == .macPassword ? true : nil)
        try JSONEncoder().encode(blob).write(to: dir(id).appending(path: "biometric.json"), options: writeOptions)
    }

    static func disableTouchID(_ id: String) { try? FileManager.default.removeItem(at: biometricURL(id)) }

    /// Unseals one account's user key. Pass an already-evaluated `LAContext` to avoid a second prompt.
    static func unlockWithTouchID(_ id: String, context: LAContext) throws -> SymmetricKeyPair {
        let blob = try JSONDecoder().decode(BiometricBlob.self, from: Data(contentsOf: biometricURL(id)))
        let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob.enclaveKey,
                                                                      authenticationContext: context)
        let peer = try P256.KeyAgreement.PublicKey(rawRepresentation: blob.ephemeralPublic)
        let raw = try AES.GCM.open(AES.GCM.SealedBox(combined: blob.sealed),
                                   using: wrapKey(try enclave.sharedSecretFromKeyAgreement(with: peer)))
        return try SymmetricKeyPair(combined: raw)
    }

    /// One Touch ID prompt, then every enrolled account in `ids` is unsealed with the same context.
    @MainActor
    static func unlockAllWithTouchID(_ ids: [String], reason: String, context: LAContext = LAContext()) async -> [String: SymmetricKeyPair] {
        await attemptUnlockAllWithTouchID(ids, reason: reason, context: context).keys
    }

    /// The keys opened by one Touch ID prompt, plus enough failure detail for an interactive caller to recover from
    /// a prompt that raced the app or its window becoming usable. Deliberate cancellation is not retryable.
    struct TouchIDUnlockAttempt {
        var keys: [String: SymmetricKeyPair]
        var failure: LAError.Code?

        var shouldRetryWhenInteractive: Bool {
            switch failure {
            case .notInteractive?, .appCancel?, .systemCancel?: true
            default: false
            }
        }
    }

    /// The result-bearing form used by the main unlock screen. Other callers only need the opened keys above.
    @MainActor
    static func attemptUnlockAllWithTouchID(_ ids: [String], reason: String,
                                            context: LAContext = LAContext()) async -> TouchIDUnlockAttempt {
        let enrolled = ids.filter(isTouchIDEnabled)
        guard !enrolled.isEmpty else { return TouchIDUnlockAttempt(keys: [:], failure: nil) }
        // Any Mac-password account means the prompt must accept the password (or Watch); a Touch ID account
        // opened that way just stays locked, as it would have been without a finger.
        let policy: LAPolicy = enrolled.contains { quickUnlockMethod($0) == .macPassword }
            ? .deviceOwnerAuthentication : .deviceOwnerAuthenticationWithBiometrics
        do {
            guard try await context.evaluatePolicy(policy, localizedReason: reason) else {
                return TouchIDUnlockAttempt(keys: [:], failure: nil)
            }
        } catch {
            return TouchIDUnlockAttempt(keys: [:], failure: (error as? LAError)?.code)
        }
        var keys: [String: SymmetricKeyPair] = [:]
        for id in enrolled { keys[id] = try? unlockWithTouchID(id, context: context) }
        return TouchIDUnlockAttempt(keys: keys, failure: nil)
    }

    private static func wrapKey(_ shared: SharedSecret) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("triwarden-touchid".utf8),
                                       sharedInfo: Data(), outputByteCount: 32)
    }

    // MARK: AutoFill while the app is unlocked

    /// While Triwarden has an account open, AutoFill (passwords, codes, passkeys) uses that account without asking
    /// again: the app hands the user key to the extension through the shared data-protection Keychain (this Mac, this
    /// app's signature, only while the Mac is unlocked) and takes it back when the account locks. The expiry is a
    /// backstop for an app that quit without cleaning up; the app keeps pushing it forward while it stays open.
    static var autoFillFollowsApp: Bool {
        get { Connection.defaults.object(forKey: "autoFillFollowsApp") as? Bool ?? true }
        set {
            Connection.defaults.set(newValue, forKey: "autoFillFollowsApp")
            if !newValue { accounts().forEach { endAppSession($0.id) } }
        }
    }

    private struct AppSessionGrant: Codable {
        var key: Data
        var expires: Date
    }

    private static func appSessionService(_ id: String) -> String {
        "io.github.sinhong2011.triwarden.\(namespace).autofill-session.\(id)"
    }

    /// The app has `id` open until `expires` (or until it locks it, whichever comes first).
    static func shareAppSession(_ key: SymmetricKeyPair, _ id: String, until expires: Date) {
        guard autoFillFollowsApp,
              let data = try? JSONEncoder().encode(AppSessionGrant(key: key.combined, expires: expires))
        else { return }
        Keychain.writeSharedOnly(data, service: appSessionService(id))
    }

    /// The user key of an account the app has open right now, for AutoFill to use without a prompt.
    static func appSessionKey(_ id: String) -> SymmetricKeyPair? {
        guard autoFillFollowsApp, let data = Keychain.readSharedOnly(service: appSessionService(id)),
              let grant = try? JSONDecoder().decode(AppSessionGrant.self, from: data) else { return nil }
        guard grant.expires > .now else { endAppSession(id); return nil }
        return try? SymmetricKeyPair(combined: grant.key)
    }

    static func endAppSession(_ id: String) { Keychain.delete(service: appSessionService(id)) }

    // MARK: PIN

    /// The user key sealed with a key made from the PIN (stretched with the account's own KDF) and, where the Mac
    /// has one, a Secure Enclave key: the blob is useless anywhere but on this Mac. Five wrong PINs erase it.
    private struct PINBlob: Codable {
        var enclaveKey: Data?      // Secure Enclave key handle, no biometry needed
        var ephemeralPublic: Data?
        var sealed: Data           // AES-GCM(userKey)
        var failures = 0
    }

    static let pinAttempts = 5

    private static func pinURL(_ id: String) -> URL { root.appending(path: id).appending(path: "pin.json") }
    private static let sessionPINLock = NSLock()
    /// PINs that last only until the app quits (the default: after a restart, the master password).
    nonisolated(unsafe) private static var sessionPINs: [String: Data] = [:]
    /// Called when a session PIN is erased (for example after five wrong attempts in AutoFill).
    nonisolated(unsafe) static var onSessionPINChange: (@Sendable () -> Void)?

    private static func sessionPIN(_ id: String) -> Data? {
        sessionPINLock.withLock { sessionPINs[id] }
    }

    private static func setSessionPIN(_ data: Data?, for id: String) {
        let hasAny = sessionPINLock.withLock { () -> Bool in
            sessionPINs[id] = data
            return !sessionPINs.isEmpty
        }
        SessionPINBridge.syncServer(hasSessionPINs: hasAny)
    }

    static func hasLocalSessionPIN(_ id: String) -> Bool {
        sessionPIN(id) != nil
    }

    static func isPINEnabled(_ id: String) -> Bool {
        sessionPIN(id) != nil
            || FileManager.default.fileExists(atPath: pinURL(id).path)
            || SessionPINBridge.hasPIN(id)
    }
    /// Whether the PIN survives a restart (kept on disk) rather than living only in this run.
    static func isPINPersistent(_ id: String) -> Bool { FileManager.default.fileExists(atPath: pinURL(id).path) }

    static func enablePIN(_ pin: String, userKey: SymmetricKeyPair, persistent: Bool, _ id: String) throws {
        guard let saved = load(id) else { throw CocoaError(.fileNoSuchFile) }
        let stretched = try pinSecret(pin, saved)
        var blob = PINBlob(sealed: Data())
        var secret = stretched
        if SecureEnclave.isAvailable {
            var error: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                               [.privateKeyUsage], &error) else {
                throw error!.takeRetainedValue() as Error
            }
            let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
            let ephemeral = P256.KeyAgreement.PrivateKey()
            let shared = try ephemeral.sharedSecretFromKeyAgreement(with: enclave.publicKey)
            secret += shared.withUnsafeBytes { Data($0) }
            blob.enclaveKey = enclave.dataRepresentation
            blob.ephemeralPublic = ephemeral.publicKey.rawRepresentation
        }
        blob.sealed = try AES.GCM.seal(userKey.combined, using: pinWrapKey(secret)).combined!
        disablePIN(id)
        let data = try JSONEncoder().encode(blob)
        if persistent { try data.write(to: dir(id).appending(path: "pin.json"), options: writeOptions) } else { setSessionPIN(data, for: id) }
    }

    /// Moves the PIN between this run only and disk (surviving restarts), without asking for it again.
    static func setPINPersistent(_ persistent: Bool, _ id: String) {
        guard isPINEnabled(id), persistent != isPINPersistent(id) else { return }
        if persistent, let data = sessionPIN(id) {
            try? data.write(to: dir(id).appending(path: "pin.json"), options: writeOptions)
            setSessionPIN(nil, for: id)
        } else if !persistent, let data = try? Data(contentsOf: pinURL(id)) {
            setSessionPIN(data, for: id)
            try? FileManager.default.removeItem(at: pinURL(id))
        }
    }

    static func disablePIN(_ id: String) {
        setSessionPIN(nil, for: id)
        try? FileManager.default.removeItem(at: pinURL(id))
    }

    enum PINResult { case unlocked(SymmetricKeyPair), wrong(left: Int), erased }

    /// Opens the user key with the PIN. A wrong one counts; the fifth erases the PIN.
    static func unlockWithPIN(_ id: String, pin: String) -> PINResult? {
        if isPINPersistent(id) {
            return unlockPINData(try? Data(contentsOf: pinURL(id)), id: id, pin: pin, persistent: true)
        }
        if let local = sessionPIN(id) {
            return unlockPINData(local, id: id, pin: pin, persistent: false)
        }
        return SessionPINBridge.unlock(id, pin: pin)
    }

    /// Used by `SessionPINBridge` in the host app to verify a session PIN on behalf of AutoFill.
    static func unlockLocalSessionPIN(_ id: String, pin: String) -> PINResult? {
        guard let data = sessionPIN(id) else { return nil }
        let result = unlockPINData(data, id: id, pin: pin, persistent: false)
        if case .erased? = result { onSessionPINChange?() }
        return result
    }

    private static func unlockPINData(_ data: Data?, id: String, pin: String, persistent: Bool) -> PINResult? {
        guard let saved = load(id), let data,
              var blob = try? JSONDecoder().decode(PINBlob.self, from: data),
              var secret = try? pinSecret(pin, saved) else { return nil }
        if let handle = blob.enclaveKey, let peerData = blob.ephemeralPublic,
           let enclave = try? SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: handle),
           let peer = try? P256.KeyAgreement.PublicKey(rawRepresentation: peerData),
           let shared = try? enclave.sharedSecretFromKeyAgreement(with: peer) {
            secret += shared.withUnsafeBytes { Data($0) }
        }
        if let box = try? AES.GCM.SealedBox(combined: blob.sealed),
           let raw = try? AES.GCM.open(box, using: pinWrapKey(secret)), let key = try? SymmetricKeyPair(combined: raw) {
            if blob.failures > 0 { blob.failures = 0; store(blob, id, persistent: persistent) }
            return .unlocked(key)
        }
        blob.failures += 1
        if blob.failures >= pinAttempts {
            disablePIN(id)
            return .erased
        }
        store(blob, id, persistent: persistent)
        return .wrong(left: pinAttempts - blob.failures)
    }

    private static func store(_ blob: PINBlob, _ id: String, persistent: Bool) {
        guard let data = try? JSONEncoder().encode(blob) else { return }
        if persistent { try? data.write(to: dir(id).appending(path: "pin.json"), options: writeOptions) } else { setSessionPIN(data, for: id) }
    }

    /// The PIN stretched with the account's KDF (salted apart from the master password's use of the email).
    private static func pinSecret(_ pin: String, _ saved: SavedAccount) throws -> Data {
        try KDF.masterKey(password: pin, email: saved.email + "|triwarden-pin", config: saved.kdf)
    }

    private static func pinWrapKey(_ secret: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: Data("triwarden-pin".utf8),
                               info: Data(), outputByteCount: 32)
    }

    // MARK: Migration

    /// Moves the earlier single-account layout (`Account/` in the group or Application Support) into
    /// `Accounts/<id>/`, carrying the refresh token along.
    private static func migrateSingleAccountLayout() {
        let fm = FileManager.default
        var candidates = [fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Account")]
        if let group = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroup) {
            candidates.insert(group.appending(path: "Account"), at: 0)
        }
        struct Legacy: Codable { var email: String; var serverKind: String; var serverURL: String; var kdf: KDFConfig; var protectedUserKey: String }
        for old in candidates where fm.fileExists(atPath: old.path) {
            defer { try? fm.removeItem(at: old) }
            guard let data = try? Data(contentsOf: old.appending(path: "account.json")),
                  let legacy = try? JSONDecoder().decode(Legacy.self, from: data) else { continue }
            let id = SavedAccount.makeID(serverKind: legacy.serverKind, serverURL: legacy.serverURL, email: legacy.email)
            let target = root.appending(path: id)
            guard !fm.fileExists(atPath: target.path) else { continue }
            try? fm.moveItem(at: old, to: target)
            save(SavedAccount(id: id, email: legacy.email, serverKind: legacy.serverKind, serverURL: legacy.serverURL,
                              kdf: legacy.kdf, protectedUserKey: legacy.protectedUserKey))
            let oldService = "io.github.sinhong2011.triwarden.refresh"
            if let token = Keychain.read(service: oldService) {
                Keychain.write(token, service: refreshService(id))
                Keychain.delete(service: oldService)
            }
        }
    }
}

/// Minimal generic-password Keychain helper. Items live in the data-protection keychain under the App
/// Group, so the AutoFill extension can use them too; items from the older per-app (file) keychain are
/// moved over on first read.
enum Keychain {
    /// Keychain Sharing group of the app and its AutoFill extension.
    static let accessGroup = "FX3VR69P5K.io.github.sinhong2011.triwarden.shared"

    private static func base(_ service: String, shared: Bool) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if shared {
            q[kSecUseDataProtectionKeychain as String] = true
            q[kSecAttrAccessGroup as String] = accessGroup
        }
        return q
    }

    private static func copy(_ service: String, shared: Bool) -> Data? {
        var q = base(service, shared: shared)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    @discardableResult
    private static func add(_ data: Data, _ service: String, shared: Bool) -> Bool {
        var q = base(service, shared: shared)
        q[kSecValueData as String] = data
        // Same as the vault files: readable while the screen is locked (background sync), never off this Mac.
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func read(service: String) -> Data? {
        if let data = copy(service, shared: true) { return data }
        guard let legacy = copy(service, shared: false) else { return nil }
        if add(legacy, service, shared: true) { SecItemDelete(base(service, shared: false) as CFDictionary) }
        return legacy
    }

    static func write(_ data: Data, service: String) {
        delete(service: service)
        if !add(data, service, shared: true) { add(data, service, shared: false) }
    }

    /// Shared keychain only, never the login-keychain fallback, and only readable while the Mac is unlocked:
    /// for a key that opens the vault without a prompt.
    @discardableResult
    static func writeSharedOnly(_ data: Data, service: String) -> Bool {
        delete(service: service)
        var q = base(service, shared: true)
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func readSharedOnly(service: String) -> Data? { copy(service, shared: true) }

    /// True when the item lives in the shared (App Group) keychain.
    static func isShared(service: String) -> Bool { copy(service, shared: true) != nil }

    static func delete(service: String) {
        SecItemDelete(base(service, shared: true) as CFDictionary)
        SecItemDelete(base(service, shared: false) as CFDictionary)
    }
}

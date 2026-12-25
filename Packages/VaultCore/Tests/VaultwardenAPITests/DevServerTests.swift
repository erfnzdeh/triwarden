import TriCrypto
import Foundation
import Testing
@testable import VaultwardenAPI

/// Integration tests against the seeded dev servers (see DevServer/README.md).
///
///     TRIWARDEN_DEV_HOST=192.168.1.50 \
///     TRIWARDEN_DEV_CA=$PWD/../../DevServer/data/root.crt swift test
enum DevServer {
    static let env = ProcessInfo.processInfo.environment
    static let host = env["TRIWARDEN_DEV_HOST"]
    static let password = env["TRIWARDEN_DEV_PASSWORD"] ?? "chiikawa-dev-password"
    static let totpSecret = "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"

    /// Momonga's 2FA secret. Vaultwarden 1.37+ issues its own key, which seed.py saves as
    /// `$TRIWARDEN_DEV_TOTP_DIR/<port>.totp`; older servers use the fixed demo secret.
    static func twoFactorSecret(port: Int) -> String {
        guard let dir = env["TRIWARDEN_DEV_TOTP_DIR"],
              let saved = try? String(contentsOf: URL(filePath: dir).appending(path: "\(port).totp"), encoding: .utf8)
        else { return totpSecret }
        let key = saved.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? totpSecret : key
    }
    static var enabled: Bool { host != nil }

    /// Servers that store Bitwarden's document types (6–8); none of the CI pins do yet.
    static let documentPorts: [Int] = env["TRIWARDEN_DEV_DOCUMENT_PORTS"]?
        .split(separator: ",").compactMap { Int($0) } ?? []

    /// Latest Vaultwarden and a 1.30.x build, to cover older API shapes.
    static let ports: [Int] = env["TRIWARDEN_DEV_PORTS"]?
        .split(separator: ",").compactMap { Int($0) } ?? [18843, 18844]

    static func client(port: Int) throws -> VaultClient {
        let ca = try env["TRIWARDEN_DEV_CA"].map { try Data(contentsOf: URL(filePath: $0)) }
        let trust = ServerTrust(certificates: ca.map { [$0] } ?? [])
        // `TRIWARDEN_DEV_SCHEME=http` for a plain local server (e.g. Vaultwarden in Docker on localhost).
        let scheme = env["TRIWARDEN_DEV_SCHEME"] ?? "https"
        return VaultClient(environment: .selfHosted(URL(string: "\(scheme)://\(host!):\(port)")!),
                                 deviceIdentifier: "6b0e4a3c-1d2e-4f50-8a6b-7c8d9e0f1a2b",
                                 session: trust.makeSession())
    }
}

@Suite(.enabled(if: DevServer.enabled, "set TRIWARDEN_DEV_HOST to run"), .serialized)
struct DevServerTests {
    @Test(.enabled(if: DevServer.env["TRIWARDEN_DEV_V2_PORT"] != nil))
    func v2LoginSyncAndUnlock() async throws {
        let port = try #require(DevServer.env["TRIWARDEN_DEV_V2_PORT"].flatMap(Int.init))
        let client = try DevServer.client(port: port)
        let email = "v2@chiikawarden.test"
        let result = try await client.loginDetailed(email: email, password: DevServer.password)
        try #require(result.userKey.isV2)
        let sync = try await client.sync()
        try sync.profile.validate(userKey: result.userKey)
        let local = VaultClient.SSOSession(email: email, kdf: result.kdf, salt: result.salt,
                                           protectedUserKey: result.protectedUserKey, refreshToken: nil)
        #expect(try client.unlockSSO(local, password: DevServer.password) == result.userKey)

        // Create, read, edit, and delete a V2 sealed-blob login against Vaultwarden 1.38.0.
        let createdId = try await client.createCipher(CipherEditor.newCipher(
            kind: .login,
            edit: CipherEdit(name: "V2 Sealed", notes: "note", username: "v2user", password: "pw1", uri: "https://example.com"),
            key: result.userKey
        ))
        let firstSyncData = try await client.syncData()
        let firstSync = try SyncResponse.decode(firstSyncData)
        let keyring = Keyring(userKey: result.userKey, profile: firstSync.profile)
        let created = try #require(firstSync.ciphers.first { $0.id == createdId })
        #expect(created.isSealedBlob)
        let itemKey = try #require(keyring.key(for: created))
        let unsealed = try CipherBlob.unseal(try #require(created.data), key: itemKey)
        #expect(unsealed.name == "V2 Sealed" && unsealed.login?.password == "pw1")

        let raw = try #require(CipherEditor.rawCiphers(fromSync: firstSyncData)[createdId])
        try await client.updateCipher(id: createdId, CipherEditor.updatedCipher(
            raw: raw, edit: CipherEdit(name: "V2 Sealed Edited", password: "pw2"), key: itemKey
        ))
        let secondSync = try await client.sync()
        let edited = try #require(secondSync.ciphers.first { $0.id == createdId })
        let reopened = try CipherBlob.unseal(try #require(edited.data), key: itemKey)
        #expect(reopened.name == "V2 Sealed Edited" && reopened.login?.password == "pw2")
        #expect(reopened.passwordHistory.first?.password == "pw1")
        try await client.deleteCipher(id: createdId)
    }

    /// Sites that share sign-ins: what Settings saves comes back from `settings/domains` and in sync (which matching
    /// reads), then the account's original rules are put back.
    @Test(arguments: DevServer.ports)
    func equivalentDomainsRoundTrip(port: Int) async throws {
        let client = try DevServer.client(port: port)
        _ = try await client.login(email: "hachiware@chiikawarden.test", password: DevServer.password)
        let original = try await client.domainRules()
        #expect(!original.builtIn.isEmpty)
        let off = try #require(original.builtIn.first { !$0.excluded })
        var edited = original
        edited.custom = [["https://www.Chiikawa-Shop.example/login", "chiikawa-market.example", "CHIIKAWA-market.example"],
                         ["only-one.example"]]
        for i in edited.builtIn.indices where edited.builtIn[i].type == off.type { edited.builtIn[i].excluded = true }
        do {
            try await client.saveDomainRules(edited)
            let saved = try await client.domainRules()
            #expect(saved.custom == [["chiikawa-shop.example", "chiikawa-market.example"]])
            #expect(saved.excludedBuiltInTypes.contains(off.type))
            #expect(saved.builtIn.count == original.builtIn.count)
            // Sync is what matching reads: your groups as saved, and a turned-off built-in group left out entirely
            // (Vaultwarden drops excluded ones from sync rather than marking them).
            let synced = try #require(DomainRules(syncData: try await client.syncData()))
            #expect(synced.custom == saved.custom)
            #expect(!synced.builtIn.contains { $0.type == off.type && !$0.excluded })
            #expect(synced.builtIn.contains { $0.type != off.type })
        } catch {
            try? await client.saveDomainRules(original)
            throw error
        }
        try await client.saveDomainRules(original)
        let restored = try await client.domainRules()
        #expect(restored.custom == DomainRules.cleaned(original.custom))
        #expect(restored.excludedBuiltInTypes == original.excludedBuiltInTypes)
    }

    /// Two-step login by authenticator: on with a code, then off. Old and new servers confirm it's you differently.
    @Test(arguments: DevServer.ports)
    func authenticatorOnAndOff(port: Int) async throws {
        let client = try DevServer.client(port: port)
        let email = "hachiware@chiikawarden.test"
        let login = try await client.loginDetailed(email: email, password: DevServer.password)
        let hash = try KDF.masterPasswordHash(masterKey: KDF.masterKey(password: DevServer.password, email: email, config: login.kdf),
                                              password: DevServer.password)
        let setup = try await client.authenticatorSetup(masterPasswordHash: hash)
        try #require(!setup.enabled)
        let code = try #require(TOTP(setup.key)).code()
        if setup.verificationToken != nil {
            // An expired token fails the same way as one the server can't read.
            let stale = try #require(AuthenticatorSetup(["key": setup.key, "userVerificationToken": "stale"]))
            let refusal = await #expect(throws: APIError.self) {
                try await client.enableAuthenticator(stale, code: code, masterPasswordHash: hash)
            }
            #expect(refusal?.isExpiredVerification == true)
        }
        do {
            try await client.enableAuthenticator(setup, code: code, masterPasswordHash: hash)
            #expect(try await client.twoFactorProviders()[0] == true)
        } catch {
            try? await client.disableTwoFactor(type: 0, masterPasswordHash: hash)
            throw error
        }
        try await client.disableTwoFactor(type: 0, masterPasswordHash: hash)
        #expect(try await client.twoFactorProviders()[0] != true)
    }

    /// Two-step login by email: the code comes from Mailpit (`TRIWARDEN_DEV_MAILPIT`, such as http://127.0.0.1:18826).
    @Test(.enabled(if: DevServer.env["TRIWARDEN_DEV_MAILPIT"] != nil), arguments: DevServer.ports)
    func emailCodesOnAndOff(port: Int) async throws {
        let mailpit = try #require(DevServer.env["TRIWARDEN_DEV_MAILPIT"])
        let client = try DevServer.client(port: port)
        let account = "hachiware@chiikawarden.test"
        let login = try await client.loginDetailed(email: account, password: DevServer.password)
        let hash = try KDF.masterPasswordHash(masterKey: KDF.masterKey(password: DevServer.password, email: account, config: login.kdf),
                                              password: DevServer.password)
        try #require(try await client.twoFactorProviders()[1] != true)
        // An address of its own, so the only message there is this one.
        let address = "codes-\(UUID().uuidString.lowercased())@chiikawarden.test"
        try await client.sendTwoFactorEmail(to: address, masterPasswordHash: hash)

        func get(_ path: String) async throws -> [String: Any] {
            let (data, _) = try await URLSession.shared.data(from: #require(URL(string: "\(mailpit)/api/v1/\(path)")))
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        var code: String?
        for _ in 0..<20 where code == nil {
            if let id = (try await get("search?query=to:\(address)")["messages"] as? [[String: Any]])?.first?["ID"] as? String {
                code = (try await get("message/\(id)")["Text"] as? String)?.firstMatch(of: /\b\d{6}\b/).map { String($0.output) }
            }
            if code == nil { try await Task.sleep(for: .milliseconds(250)) }
        }
        do {
            try await client.enableEmailTwoFactor(email: address, code: #require(code), masterPasswordHash: hash)
            #expect(try await client.twoFactorProviders()[1] == true)
        } catch {
            try? await client.disableTwoFactor(type: 1, masterPasswordHash: hash)
            throw error
        }
        try await client.disableTwoFactor(type: 1, masterPasswordHash: hash)
        #expect(try await client.twoFactorProviders()[1] != true)
    }

    @Test(arguments: DevServer.ports)
    func pbkdf2LoginAndSync(port: Int) async throws {
        let client = try DevServer.client(port: port)
        let userKey = try await client.login(email: "usagi@chiikawarden.test", password: DevServer.password)
        let sync = try await client.sync()
        let names = Set(sync.ciphers.filter { $0.organizationId == nil }.compactMap {
            try? EncString($0.name).decryptString(with: userKey)
        })
        #expect(names.contains("GitHub"))
        #expect(names.contains("ちいかわ ショップ"))
    }

    @Test(arguments: DevServer.ports)
    func serverConfig(port: Int) async throws {
        let config = try await DevServer.client(port: port).config()
        #expect(config.version != nil)
    }

    @Test(arguments: DevServer.ports)
    func passwordHintRequestSucceeds(port: Int) async throws {
        // Local dev servers email through Mailpit; disposable CI servers return a synthetic hint.
        let hint = try await DevServer.client(port: port).requestPasswordHint(email: "usagi@chiikawarden.test")
        if let expected = DevServer.env["TRIWARDEN_DEV_HINT"] { #expect(hint == expected) }
    }

    @Test(arguments: DevServer.ports)
    func organizationItemsDecrypt(port: Int) async throws {
        let client = try DevServer.client(port: port)
        let userKey = try await client.login(email: "usagi@chiikawarden.test", password: DevServer.password)
        let sync = try await client.sync()
        let keyring = Keyring(userKey: userKey, profile: sync.profile)
        #expect(keyring.failedOrgs.isEmpty)
        let orgNames = sync.ciphers.filter { $0.organizationId != nil }.compactMap { cipher in
            keyring.key(for: cipher).flatMap { try? EncString(cipher.name).decryptString(with: $0) }
        }
        #expect(orgNames.contains("Family Netflix"))
        let collections = (sync.collections ?? []).compactMap { c in
            keyring.orgKeys[c.organizationId].flatMap { try? EncString(c.name).decryptString(with: $0) }
        }
        #expect(collections.contains("Shared"))
        #expect(sync.ciphers.contains { !($0.collectionIds ?? []).isEmpty })
    }

    @Test(arguments: DevServer.ports)
    func createInExistingCollection(port: Int) async throws {
        let client = try DevServer.client(port: port)
        let userKey = try await client.login(email: "usagi@chiikawarden.test", password: DevServer.password)
        let sync = try await client.sync()
        let collection = try #require(sync.collections?.first)
        let orgKey = try #require(Keyring(userKey: userKey, profile: sync.profile).orgKeys[collection.organizationId])
        var body = try #require(JSONSerialization.jsonObject(with: CipherEditor.newCipher(kind: .secureNote,
            edit: CipherEdit(name: "Sidebar collection test", notes: "org encrypted"), key: orgKey)) as? [String: Any])
        body["organizationId"] = collection.organizationId
        let id = try await client.createOrganizationCipher(JSONSerialization.data(withJSONObject: body), collectionIds: [collection.id])
        do {
            let back = try #require(try await client.sync().ciphers.first { $0.id == id })
            #expect(back.organizationId == collection.organizationId)
            #expect(back.collectionIds?.contains(collection.id) == true)
            #expect(try EncString(back.name).decryptString(with: orgKey) == "Sidebar collection test")
            #expect(try EncString(try #require(back.notes)).decryptString(with: orgKey) == "org encrypted")
        } catch {
            try? await client.deleteCipher(id: id)
            throw error
        }
        try await client.deleteCipher(id: id)
    }

    @Test(arguments: DevServer.ports)
    func offlineUnlockAndRefreshToken(port: Int) async throws {
        // Log in once, keep only what an app stores on disk…
        let first = try await DevServer.client(port: port).loginDetailed(email: "usagi@chiikawarden.test", password: DevServer.password)
        let refresh = try #require(first.refreshToken)
        // …unlock offline: re-derive the master key and open the protected user key.
        let mk = try KDF.masterKey(password: DevServer.password, email: "usagi@chiikawarden.test", config: first.kdf)
        let userKey = try SymmetricKeyPair(combined: EncString(first.protectedUserKey).decrypt(with: .stretched(masterKey: mk)))
        #expect(userKey == first.userKey)
        // …and resume the session with a fresh client using the refresh token.
        let resumed = try DevServer.client(port: port)
        await resumed.restore(refreshToken: refresh)
        try await resumed.refreshAccessToken()
        let names = try await resumed.sync().ciphers.compactMap { try? EncString($0.name).decryptString(with: userKey) }
        #expect(names.contains("GitHub"))
    }

    @Test(.enabled(if: DevServer.ports.contains(18843)), arguments: [18843]) // unified websocket endpoint on modern servers
    func liveSyncNotifiesOnChange(port: Int) async throws {
        let client = try DevServer.client(port: port)
        let userKey = try await client.login(email: "usagi@chiikawarden.test", password: DevServer.password)
        let token = try #require(await client.currentAccessToken)
        let ca = try DevServer.env["TRIWARDEN_DEV_CA"].map { try Data(contentsOf: URL(filePath: $0)) }
        let session = ServerTrust(certificates: ca.map { [$0] } ?? []).makeSession()
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        let live = LiveSync(environment: .selfHosted(URL(string: "https://\(DevServer.host!):\(port)")!),
                            accessToken: token, session: session) { _ in continuation.yield() }
        try await live.start()
        let folder = try await client.createFolder(encryptedName: EncString.encrypt(Data("live-test".utf8), with: userKey).description)
        let notified = await withTaskGroup(of: Bool.self) { group in
            group.addTask { for await _ in stream { return true }; return false }
            group.addTask { try? await Task.sleep(for: .seconds(8)); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        try await client.deleteFolder(id: folder)
        await live.stop()
        #expect(notified)
    }

    @Test(arguments: DevServer.ports)
    func createEditTrashRestoreDelete(port: Int) async throws {
        let client = try DevServer.client(port: port)
        let userKey = try await client.login(email: "hachiware@chiikawarden.test", password: DevServer.password)
        func find(_ id: String) async throws -> (SyncResponse.Cipher?, Data?) {
            let data = try await client.syncData()
            return (try SyncResponse.decode(data).ciphers.first { $0.id == id }, CipherEditor.rawCiphers(fromSync: data)[id])
        }
        func name(_ c: SyncResponse.Cipher?) -> String? { c.flatMap { try? EncString($0.name).decryptString(with: userKey) } }

        // Create
        let id = try await client.createCipher(CipherEditor.newCipher(
            kind: .login, edit: CipherEdit(name: "Test ✏️", username: "a", password: "old-pass", uri: "https://example.com"), key: userKey))
        var (cipher, raw) = try await find(id)
        #expect(name(cipher) == "Test ✏️")

        // Edit: password change goes to history; untouched fields stay
        let original = try #require(raw)
        try await client.updateCipher(id: id, CipherEditor.updatedCipher(raw: original,
            edit: CipherEdit(name: "Test edited", password: "new-pass"), key: userKey))
        (cipher, raw) = try await find(id)
        #expect(name(cipher) == "Test edited")
        let pw = cipher?.login?.password.flatMap { try? EncString($0).decryptString(with: userKey) }
        #expect(pw == "new-pass")
        let user = cipher?.login?.username.flatMap { try? EncString($0).decryptString(with: userKey) }
        #expect(user == "a")
        let rawData = try #require(raw)
        let rawObject = try #require(CipherEditor.normalize(try JSONSerialization.jsonObject(with: rawData)) as? [String: Any])
        let history = rawObject["passwordHistory"] as? [[String: Any]] ?? []
        let firstHistory = (history.first?["password"] as? String).flatMap { try? EncString($0).decryptString(with: userKey) }
        #expect(firstHistory == "old-pass")

        // Trash → restore → delete forever
        try await client.trashCipher(id: id)
        (cipher, _) = try await find(id)
        #expect(cipher?.deletedDate != nil)
        try await client.restoreCipher(id: id)
        (cipher, _) = try await find(id)
        #expect(cipher?.deletedDate == nil)
        try await client.deleteCipher(id: id)
        (cipher, _) = try await find(id)
        #expect(cipher == nil)
    }

    @Test(arguments: DevServer.ports)
    func cardPropertiesAndCustomFields(port: Int) async throws {
        let client = try DevServer.client(port: port)
        let key = try await client.login(email: "hachiware@chiikawarden.test", password: DevServer.password)
        func dec(_ s: String?) -> String? { s.flatMap { try? EncString($0).decryptString(with: key) } }
        var edit = CipherEdit(name: "Test card")
        edit.properties = ["number": "4111111111111111", "cardholderName": "Hachiware", "code": "123"]
        edit.customFields = [CustomField(name: "PIN", value: "0000", kind: .hidden)]
        let id = try await client.createCipher(CipherEditor.newCipher(kind: .card, edit: edit, key: key))
        var data = try await client.syncData()
        let raw = try #require(CipherEditor.rawCiphers(fromSync: data)[id])

        var change = CipherEdit()
        change.properties = ["number": "5555444433331111"]
        change.customFields = [CustomField(name: "PIN", value: "9999", kind: .hidden), CustomField(name: "Bank", value: "Pochi", kind: .text)]
        try await client.updateCipher(id: id, CipherEditor.updatedCipher(raw: raw, edit: change, key: key))
        data = try await client.syncData()
        let cipher = try #require(try SyncResponse.decode(data).ciphers.first { $0.id == id })
        #expect(dec(cipher.card?.number) == "5555444433331111")
        #expect(dec(cipher.card?.cardholderName) == "Hachiware") // untouched property kept
        let fields = (cipher.fields ?? []).map { "\(dec($0.name) ?? "")=\(dec($0.value) ?? "")/\($0.type)" }
        #expect(fields == ["PIN=9999/1", "Bank=Pochi/0"])
        try await client.deleteCipher(id: id)
    }

    /// Bank account, driver's licence and passport items (Bitwarden types 6–8). Only on servers that store them —
    /// list their ports in `TRIWARDEN_DEV_DOCUMENT_PORTS` (comma-separated); older pins don't.
    @Test(.enabled(if: !DevServer.documentPorts.isEmpty, "set TRIWARDEN_DEV_DOCUMENT_PORTS to run"),
          arguments: DevServer.documentPorts)
    func documentTypesRoundTrip(port: Int) async throws {
        let client = try DevServer.client(port: port)
        let key = try await client.login(email: "hachiware@chiikawarden.test", password: DevServer.password)
        func dec(_ s: String?) -> String? { s.flatMap { try? EncString($0).decryptString(with: key) } }
        let samples: [(CipherEditor.Kind, [String: String], (key: String, value: String))] = [
            (.bankAccount, ["bankName": "Pochi Bank", "accountNumber": "004417720193", "iban": "GB82 WEST 1234 5698 7654 32",
                            "pin": "0420"], ("accountNumber", "009988776655")),
            (.driversLicense, ["firstName": "Hachi", "lastName": "Ware", "licenseNumber": "D4410228", "issuingState": "Tokyo",
                               "expirationDate": "2030-04-12"], ("licenseNumber", "D9990001")),
            (.passport, ["givenName": "Hachi", "surname": "Ware", "passportNumber": "TR1234567", "issuingCountry": "Japan",
                         "nationalIdentificationNumber": "1234-5678"], ("passportNumber", "TR7654321")),
        ]
        for (kind, properties, change) in samples {
            var edit = CipherEdit(name: "E2E \(kind)", notes: "e2e")
            edit.properties = properties
            edit.customFields = [CustomField(name: "Branch", value: "Shibuya", kind: .text)]
            let id = try await client.createCipher(CipherEditor.newCipher(kind: kind, edit: edit, key: key))

            var data = try await client.syncData()
            var cipher = try #require(try SyncResponse.decode(data).ciphers.first { $0.id == id })
            #expect(cipher.type == kind.rawValue, "server kept the type")
            for (name, value) in properties { #expect(dec(cipher.document?[name]) == value, "\(kind).\(name) stored") }

            // Edit one property; the rest, the custom field and the notes stay; the edit carries the revision.
            let raw = try #require(CipherEditor.rawCiphers(fromSync: data)[id])
            try await Task.sleep(for: .seconds(2.5))
            var patch = CipherEdit()
            patch.properties = [change.key: change.value]
            let body = try CipherEditor.updatedCipher(raw: raw, edit: patch, key: key)
            #expect((try JSONSerialization.jsonObject(with: body) as? [String: Any])?["lastKnownRevisionDate"] != nil)
            try await client.updateCipher(id: id, body)
            data = try await client.syncData()
            cipher = try #require(try SyncResponse.decode(data).ciphers.first { $0.id == id })
            #expect(dec(cipher.document?[change.key]) == change.value, "\(kind) edit saved")
            for (name, value) in properties where name != change.key {
                #expect(dec(cipher.document?[name]) == value, "\(kind).\(name) untouched by the edit")
            }
            #expect(dec(cipher.notes) == "e2e" && dec(cipher.fields?.first?.value) == "Shibuya")

            // A stale edit (old revision) is refused rather than overwriting the newer one. Vaultwarden refuses it only when
            // the item changed more than one whole second after that copy, hence the pause before the first edit.
            var stale = CipherEdit()
            stale.properties = [change.key: "stale"]
            await #expect(throws: (any Error).self) {
                try await client.updateCipher(id: id, CipherEditor.updatedCipher(raw: raw, edit: stale, key: key))
            }

            // The personal export carries it under Bitwarden's object name.
            let export = try VaultExport.plainVault(syncData: data, userKey: key)
            let item = try #require(export.items.first { $0["id"] as? String == id })
            #expect((item[kind.propertyObject!] as? [String: Any])?[change.key] as? String == change.value)
            try await client.deleteCipher(id: id)
        }
    }

    @Test(arguments: DevServer.ports)
    func passkeyRoundTrip(port: Int) async throws {
        let client = try DevServer.client(port: port)
        let key = try await client.login(email: "hachiware@chiikawarden.test", password: DevServer.password)
        let hash = Data(repeating: 7, count: 32)
        let reg = try Passkey.register(rpId: "webauthn.io", rpName: "WebAuthn.io", userName: "hachiware",
                                       userHandle: Data("hw-1".utf8), clientDataHash: hash)
        var edit = CipherEdit(name: "Passkey test", username: "hachiware", uri: "https://webauthn.io")
        edit.passkey = reg.credential
        let id = try await client.createCipher(CipherEditor.newCipher(kind: .login, edit: edit, key: key))

        var data = try await client.syncData()
        var cipher = try #require(try SyncResponse.decode(data).ciphers.first { $0.id == id })
        let stored = try #require(cipher.login?.fido2Credentials?.first?.decrypted(with: key))
        #expect(stored.credentialId == reg.credential.credentialId && stored.keyValue == reg.credential.keyValue)
        #expect(stored.rpId == "webauthn.io" && stored.userHandle == reg.credential.userHandle && stored.discoverable)
        #expect(abs(stored.creationDate.timeIntervalSince(reg.credential.creationDate)) < 1)
        let assertion = try Passkey.assert(stored, clientDataHash: hash)
        #expect(assertion.credentialID == reg.credentialID)

        // Counter update touches nothing else.
        var bump = CipherEdit()
        bump.passkeyCounter = (stored.credentialId, 5)
        let raw = try #require(CipherEditor.rawCiphers(fromSync: data)[id])
        try await client.updateCipher(id: id, CipherEditor.updatedCipher(raw: raw, edit: bump, key: key))
        data = try await client.syncData()
        cipher = try #require(try SyncResponse.decode(data).ciphers.first { $0.id == id })
        let after = try #require(cipher.login?.fido2Credentials?.first?.decrypted(with: key))
        #expect(after.counter == 5 && after.keyValue == stored.keyValue)
        #expect((try? EncString(cipher.login?.username ?? "").decryptString(with: key)) == "hachiware")
        try await client.deleteCipher(id: id)
    }

    @Test(arguments: DevServer.ports)
    func attachmentRoundTrip(port: Int) async throws {
        let client = try DevServer.client(port: port)
        let key = try await client.login(email: "hachiware@chiikawarden.test", password: DevServer.password)
        let id = try await client.createCipher(CipherEditor.newCipher(kind: .secureNote, edit: CipherEdit(name: "Attachment test"), key: key))
        let contents = Data("recovery codes: 1234-5678\n".utf8) + Data(repeating: 0xAB, count: 70_000)
        let sealed = try SealedAttachment(name: "recovery 碼.txt", contents: contents, itemKey: key)
        let attachmentId = try await client.uploadAttachment(cipherId: id, fileName: sealed.fileName, key: sealed.key,
                                                             encrypted: sealed.encrypted)
        let cipher = try #require(try await client.sync().ciphers.first { $0.id == id })
        let meta = try #require(cipher.attachments?.first { $0.id == attachmentId })
        #expect(try EncString(meta.fileName ?? "").decryptString(with: key) == "recovery 碼.txt")
        let downloaded = try await client.downloadAttachment(cipherId: id, attachmentId: attachmentId, syncedURL: meta.url)
        #expect(try EncArrayBuffer.decrypt(downloaded, with: meta.fileKey(itemKey: key)) == contents)
        try await client.deleteAttachment(cipherId: id, attachmentId: attachmentId)
        #expect(try await client.sync().ciphers.first { $0.id == id }?.attachments?.isEmpty ?? true)
        try await client.deleteCipher(id: id)
    }

    @Test(arguments: DevServer.ports)
    func sendRoundTrip(port: Int) async throws {
        let client = try DevServer.client(port: port)
        let key = try await client.login(email: "hachiware@chiikawarden.test", password: DevServer.password)
        let recipient = try DevServer.client(port: port) // no login: opens Sends like a stranger

        // Text Send with a password.
        var draft = SendDraft(name: "Wi-Fi", content: .text("pochi-net / yaha-1234", hidden: true),
                              deletionDate: .now.addingTimeInterval(86_400))
        draft.password = "open sesame"
        draft.maxAccessCount = 3
        let sealed = try draft.seal(userKey: key)
        let created = try await client.createSend(sealed)
        let accessId = try #require(created.accessId)
        let link = try #require(ServerEnvironment.selfHosted(URL(string: "https://vault.example")!)
            .sendLink(accessId: accessId, keyMaterial: sealed.keyMaterial))
        #expect(link.absoluteString.hasPrefix("https://vault.example/#/send/\(accessId)/"))

        // The recipient only has the link: key material comes from its fragment.
        let material = try #require(Data(base64URL: String(link.absoluteString.split(separator: "/").last!)))
        let sendKey = try SendCrypto.key(from: material)
        await #expect(throws: APIError.self) { _ = try await recipient.accessSend(accessId: accessId) }
        let opened = try await recipient.accessSend(accessId: accessId,
                                                    passwordHash: SendCrypto.passwordHash("open sesame", keyMaterial: material))
        #expect(try EncString(opened.name ?? "").decryptString(with: sendKey) == "Wi-Fi")
        #expect(try EncString(opened.text?.text ?? "").decryptString(with: sendKey) == "pochi-net / yaha-1234")
        #expect(opened.text?.hidden == true)

        // The owner sees it in sync with the key material under the user key.
        let synced = try #require(SyncResponse.sends(try await client.syncData()).first { $0.id == created.id })
        #expect(try EncString(synced.key ?? "").decrypt(with: key) == sealed.keyMaterial)
        #expect(synced.accessCount == 1 && synced.maxAccessCount == 3 && synced.password != nil)

        // Editing without typing a password must keep the existing password restriction (including on 1.38).
        var editDraft = SendDraft(name: "Wi-Fi (guest)", content: .text("pochi-net / yaha-1234", hidden: true),
                                  deletionDate: .now.addingTimeInterval(86_400))
        editDraft.maxAccessCount = 3
        let edited = try editDraft.seal(
            userKey: key,
            keyMaterial: sealed.keyMaterial,
            existingAuthType: SendAuthType.stored(reported: synced.authType, hasPassword: synced.password != nil)
        )
        try await client.updateSend(id: created.id, body: edited.body)
        await #expect(throws: APIError.self) { _ = try await recipient.accessSend(accessId: accessId) }
        let reopened = try await recipient.accessSend(accessId: accessId,
                                                      passwordHash: SendCrypto.passwordHash("open sesame", keyMaterial: material))
        #expect(try EncString(reopened.name ?? "").decryptString(with: sendKey) == "Wi-Fi (guest)")

        // Removing the password explicitly opens the link without one.
        try await client.removeSendPassword(id: created.id)
        let unlocked = try await recipient.accessSend(accessId: accessId)
        #expect(try EncString(unlocked.name ?? "").decryptString(with: sendKey) == "Wi-Fi (guest)")

        // File Send.
        let contents = Data("ssh config backup\n".utf8) + Data(repeating: 0x5A, count: 50_000)
        let fileSealed = try SendDraft(name: "config", content: .file(name: "config.txt", contents: contents),
                                       deletionDate: .now.addingTimeInterval(3_600)).seal(userKey: key)
        let fileSend = try await client.createSend(fileSealed)
        let fileOpened = try await recipient.accessSend(accessId: try #require(fileSend.accessId))
        let fileKey = try SendCrypto.key(from: fileSealed.keyMaterial)
        #expect(try EncString(fileOpened.file?.fileName ?? "").decryptString(with: fileKey) == "config.txt")
        let encrypted = try await recipient.accessSendFile(sendId: fileOpened.id, fileId: try #require(fileOpened.file?.id))
        #expect(try EncArrayBuffer.decrypt(encrypted, with: fileKey) == contents)

        try await client.deleteSend(id: created.id)
        try await client.deleteSend(id: fileSend.id)
        #expect(SyncResponse.sends(try await client.syncData()).allSatisfy { $0.id != created.id && $0.id != fileSend.id })
    }

    /// The server commits a request, but the caller loses its response. Delivery must not resend it or send later batches.
    @MainActor @Test(arguments: DevServer.ports)
    func acceptedImportWithLostResponseIsNotResent(port: Int) async throws {
        let client = try DevServer.client(port: port)
        let key = try await client.login(email: "hachiware@chiikawarden.test", password: DevServer.password)
        let marker = "import-delivery-" + UUID().uuidString
        let bodies = try (0..<3).map { index in
            let item = ImportedItem(json: ["type": 1, "name": marker + "-\(index)",
                                           "login": ["username": "delivery-test", "password": "test-only"]], folder: nil)
            return (body: try VaultImport.requestBody(items: [item], folders: [], key: key), count: 1)
        }
        var requests = 0
        do {
            try await ImportDelivery.send(bodies) { body in
                requests += 1
                try await client.importCiphers(body)
                if requests == 2 { throw URLError(.networkConnectionLost) }
            }
            Issue.record("Expected ambiguous delivery failure")
        } catch let error as ImportDeliveryError {
            #expect(error.confirmed == 1)
            #expect(error.uncertain == 1)
            #expect(error.notSent == 1)
        }
        let imported = try await client.sync().ciphers.filter { cipher in
            (try? EncString(cipher.name).decryptString(with: key))?.hasPrefix(marker) == true
        }
        // Clean up before assertions so failed expectations leave no imported test items.
        for cipher in imported { try await client.deleteCipher(id: cipher.id) }
        #expect(requests == 2)
        #expect(imported.count == 2)
        let names = try imported.map { try EncString($0.name).decryptString(with: key) }
        #expect(Set(names) == [marker + "-0", marker + "-1"])
    }

    @MainActor @Test(arguments: DevServer.ports)
    func expiredAccountDoesNotBlockHealthyAccount(port: Int) async throws {
        let expired = try DevServer.client(port: port)
        await expired.restore(refreshToken: "expired-integration-test-token")
        let healthy = try DevServer.client(port: port)
        _ = try await healthy.login(email: "usagi@chiikawarden.test", password: DevServer.password)
        var healthySynced = false
        do {
            try await SyncBatch.run([expired, healthy]) { client in
                if client === expired { try await client.refreshAccessToken() }
                else { healthySynced = !(try await client.sync().ciphers).isEmpty }
            }
            Issue.record("Expected expired account to fail")
        } catch {
            #expect(error is APIError)
        }
        #expect(healthySynced)
    }

    @Test(arguments: DevServer.ports)
    func wrongPasswordIsRejected(port: Int) async throws {
        let client = try DevServer.client(port: port)
        await #expect(throws: APIError.self) {
            _ = try await client.login(email: "usagi@chiikawarden.test", password: "nope")
        }
    }

    @Test(arguments: DevServer.ports)
    func totpChallengeThenSuccess(port: Int) async throws {
        let client = try DevServer.client(port: port)
        await #expect(throws: APIError.twoFactorRequired(providers: ["0"])) {
            _ = try await client.login(email: "momonga@chiikawarden.test", password: DevServer.password)
        }
        // Vaultwarden rejects a code already used in this time step (e.g. by a test run seconds ago),
        // so fall back to the next step, which its drift window accepts.
        let totp = TOTP(DevServer.twoFactorSecret(port: port))!
        do {
            _ = try await client.login(email: "momonga@chiikawarden.test", password: DevServer.password,
                                       twoFactor: ("0", totp.code()))
        } catch {
            _ = try await client.login(email: "momonga@chiikawarden.test", password: DevServer.password,
                                       twoFactor: ("0", totp.code(at: .now.addingTimeInterval(30))))
        }
    }

    @Test(arguments: DevServer.ports)
    func argon2idLoginAndSync(port: Int) async throws {
        let client = try DevServer.client(port: port)
        let userKey = try await client.login(email: "hachiware@chiikawarden.test", password: DevServer.password)
        let names = try await client.sync().ciphers.compactMap { try? EncString($0.name).decryptString(with: userKey) }
        #expect(names.contains("GitHub"))
    }
}

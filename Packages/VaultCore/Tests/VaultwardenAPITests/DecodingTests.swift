import Foundation
import Testing
import TriCrypto
@testable import VaultwardenAPI

@Suite struct DecodingTests {
    @Test func decodesPascalCaseSync() throws {
        let json = #"""
        {"Profile":{"Id":"u1","Email":"usagi@example.com","Key":"2.a|b|c"},
         "Ciphers":[{"Id":"c1","Type":1,"OrganizationId":null,"Name":"2.x|y|z",
                     "Login":{"Username":"2.u|u|u","Password":null,"Totp":null,"Uris":[{"Uri":"2.q|q|q"}]},
                     "Favorite":true,"DeletedDate":null}]}
        """#
        let sync = try JSONDecoder.vaultwarden.decode(SyncResponse.self, from: Data(json.utf8))
        #expect(sync.profile.email == "usagi@example.com")
        #expect(sync.ciphers.first?.login?.uris?.first?.uri == "2.q|q|q")
    }

    /// Keys that are already camelCase skip the String work. Whatever the key, the result has to be what
    /// lowercasing its first Character gives (and keys with an underscore are left alone).
    @Test func keyCasingMatchesLowercasingTheFirstCharacter() throws {
        struct Keys: Decodable {
            struct Key: CodingKey {
                var stringValue: String
                var intValue: Int? { nil }
                init(stringValue: String) { self.stringValue = stringValue }
                init?(intValue: Int) { nil }
            }
            let names: [String]
            init(from decoder: any Decoder) throws { names = try decoder.container(keyedBy: Key.self).allKeys.map(\.stringValue) }
        }
        func reference(_ key: String) -> String {
            guard let first = key.first, !key.contains("_") else { return key }
            return first.lowercased() + key.dropFirst()
        }
        let keys = [
            "", "a", "A", "z", "Z", "id", "Id", "ID", "revisionDate", "RevisionDate", "access_token", "Access_Token", "_x", "X_",
            "1st", "@odata", "[x]", "`x", "{x", "aÉ", "Éa", "éa", "Öl", "ǅx", "Σίσυφος", "🔑Key", "a🔑",
            "a\u{301}b", "A\u{301}b", "a\u{301}_b", "\u{301}A", "\r\nA", "a\u{200D}B",
        ]
        for key in keys {
            let json = try JSONSerialization.data(withJSONObject: [key: 1])
            let decoded = try JSONDecoder.vaultwarden.decode(Keys.self, from: json).names
            #expect(decoded == [reference(key)], "\(key.debugDescription)")
        }
    }

    @Test func decodesTokenAndTwoFactorChallenge() throws {
        let token = try JSONDecoder.vaultwarden.decode(TokenResponse.self, from: Data(
            #"{"access_token":"a","refresh_token":"r","expires_in":7200,"Key":"2.k|k|k"}"#.utf8))
        #expect(token.key == "2.k|k|k")
        let err = try JSONDecoder.vaultwarden.decode(TokenErrorResponse.self, from: Data(
            #"{"error":"invalid_grant","error_description":"Two factor required.","TwoFactorProviders":[0]}"#.utf8))
        #expect(err.twoFactorProviders == ["0"])
        let stale = try JSONDecoder.vaultwarden.decode(TokenErrorResponse.self, from: Data(
            #"{"error":"invalid_client_version"}"#.utf8))
        #expect(stale.error == "invalid_client_version")
        #expect(stale.twoFactorProviders == nil)
    }

    @Test func kdfMapping() throws {
        let p = try JSONDecoder.vaultwarden.decode(PreloginResponse.self, from: Data(
            #"{"Kdf":1,"KdfIterations":3,"KdfMemory":64,"KdfParallelism":4}"#.utf8))
        #expect(try p.config() == .argon2id(iterations: 3, memoryMiB: 64, parallelism: 4))
    }

    @Test func compactCipherMetadataResolvesTheSameKey() throws {
        let userKey = try SymmetricKeyPair(combined: Data((0..<64).map(UInt8.init)))
        let itemKey = try SymmetricKeyPair(combined: Data((0..<64).map { UInt8(255 - $0) }))
        let wrapped = try EncString.encrypt(Data((0..<64).map { UInt8(255 - $0) }), with: userKey).description
        let sync = try SyncResponse.decode(Data(#"{"profile":{"id":"u","email":"u@example.com","key":""},"ciphers":[]}"#.utf8))
        let keyring = Keyring(userKey: userKey, profile: sync.profile)

        #expect(keyring.key(organizationId: nil, itemKey: nil) == userKey)
        #expect(keyring.key(organizationId: nil, itemKey: wrapped) == itemKey)
        #expect(keyring.key(organizationId: "missing", itemKey: nil) == nil)
    }

    @Test func syncDecodesDomainsAndSendsTolerantlyInOnePass() throws {
        let valid = #"""
        {"Profile":{"Id":"u1","Email":"u@example.com","Key":""},"Ciphers":[],
         "Domains":{"EquivalentDomains":[["Apple.com","icloud.com"]],
                    "GlobalEquivalentDomains":[{"Type":0,"Domains":["Google.com","YouTube.com"],"Excluded":false}]},
         "Sends":[{"Id":"s1","AccessId":"a1","Type":0,"Name":"2.a|b|c","Key":"2.k|k|k"}]}
        """#
        let sync = try SyncResponse.decode(Data(valid.utf8))
        #expect(sync.sends?.map(\.id) == ["s1"])
        let rules = try #require(sync.domains.map(DomainRules.init(domains:)))
        #expect(rules.custom == [["apple.com", "icloud.com"]])
        #expect(rules.builtIn == [.init(type: 0, domains: ["google.com", "youtube.com"], excluded: false)])

        // Malformed sends or domains must not break vault decoding.
        let malformed = #"""
        {"profile":{"id":"u1","email":"u@example.com","key":""},"ciphers":[],
         "domains":"unexpected","sends":[{"id":123}]}
        """#
        let fallback = try SyncResponse.decode(Data(malformed.utf8))
        #expect(fallback.profile.id == "u1")
        #expect(fallback.domains == nil)
        #expect(fallback.sends == nil)
    }

    @Test func rawCipherExtractsSingleItemLosslessly() throws {
        let data = Data(#"""
        {"Profile":{"Id":"u1","Email":"u@example.com","Key":""},
         "Ciphers":[
           {"Id":"c1","Type":1,"Name":"2.a|b|c","Login":{"Username":"2.u|u|u"}},
           {"Id":"future","Type":99,"Name":"2.f|f|f","CustomNested":{"KeepCase":true}}
         ]}
        """#.utf8)
        let known = try #require(CipherEditor.rawCipher(id: "c1", fromSync: data))
        let knownObj = try #require(JSONSerialization.jsonObject(with: known) as? [String: Any])
        #expect(knownObj["id"] as? String == "c1")
        #expect((knownObj["login"] as? [String: Any])?["username"] as? String == "2.u|u|u")

        let unknown = try #require(CipherEditor.rawCipher(id: "future", fromSync: data))
        let unknownObj = try #require(JSONSerialization.jsonObject(with: unknown) as? [String: Any])
        #expect((unknownObj["CustomNested"] as? [String: Any])?["KeepCase"] as? Bool == true)
        #expect(CipherEditor.rawCipher(id: "missing", fromSync: data) == nil)
    }
}

@Suite struct SendSealTests {
    let key = try! SymmetricKeyPair(combined: Data((0..<64).map(UInt8.init)))
    let existingKey = Data(repeating: 7, count: 16)

    private func body(_ draft: SendDraft, keyMaterial: Data?, existingAuthType: Int? = nil) throws -> [String: Any] {
        let sealed = try draft.seal(userKey: key, keyMaterial: keyMaterial, existingAuthType: existingAuthType)
        return try #require(JSONSerialization.jsonObject(with: sealed.body) as? [String: Any])
    }

    private func authType(_ json: [String: Any]) -> Int? {
        json["authType"] as? Int ?? (json["authType"] as? NSNumber)?.intValue
    }

    /// Editing with the field left blank must not touch the server's hash: sending null would wipe the password and
    /// leave the link open to anyone holding it. Vaultwarden 1.38 would also drop the hash if `authType` were none.
    @Test func editingWithoutTypingAPasswordLeavesTheHashAlone() throws {
        let draft = SendDraft(name: "Wi-Fi", content: .text("pochi-net", hidden: true),
                              deletionDate: .now.addingTimeInterval(86_400))
        let json = try body(draft, keyMaterial: existingKey, existingAuthType: SendAuthType.password)
        #expect(json["password"] == nil)
        #expect(authType(json) == SendAuthType.password)
    }

    /// A new Send has no hash to keep, so it states plainly that there is none.
    @Test func aNewSendWithNoPasswordSaysSo() throws {
        let draft = SendDraft(name: "Wi-Fi", content: .text("pochi-net", hidden: true),
                              deletionDate: .now.addingTimeInterval(86_400))
        let json = try body(draft, keyMaterial: nil)
        #expect(json["password"] is NSNull)
        #expect(authType(json) == SendAuthType.none)
    }

    /// Typing a new one replaces it, on a new Send and on an edit alike — and what travels is a hash, not the text.
    @Test func typingAPasswordHashesIt() throws {
        let editing = existingKey
        for material in [nil, editing] as [Data?] {
            var draft = SendDraft(name: "Wi-Fi", content: .text("pochi-net", hidden: true),
                                  deletionDate: .now.addingTimeInterval(86_400))
            draft.password = "open sesame"
            let json = try body(draft, keyMaterial: material, existingAuthType: material == nil ? nil : SendAuthType.none)
            let stored = try #require(json["password"] as? String)
            #expect(stored != "open sesame")
            #expect(authType(json) == SendAuthType.password)
            // Editing hashes against the Send's own key material, so the hash the server already holds still matches.
            if let material {
                #expect(stored == (try SendCrypto.passwordHash("open sesame", keyMaterial: material)))
            }
        }
    }

    /// File Sends use the same create body as text Sends; 1.38 refuses either without `authType`.
    @Test func aNewFileSendNamesItsRestriction() throws {
        let open = try body(SendDraft(name: "config", content: .file(name: "config.txt", contents: Data("a".utf8)),
                                      deletionDate: .now.addingTimeInterval(86_400)), keyMaterial: nil)
        #expect(authType(open) == SendAuthType.none)
        #expect((open["type"] as? NSNumber)?.intValue == 1)

        var locked = SendDraft(name: "config", content: .file(name: "config.txt", contents: Data("a".utf8)),
                               deletionDate: .now.addingTimeInterval(86_400))
        locked.password = "open sesame"
        #expect(authType(try body(locked, keyMaterial: nil)) == SendAuthType.password)
    }

    @Test func editingASendWithNoRestrictionStaysOpen() throws {
        let json = try body(SendDraft(name: "Wi-Fi", content: .text("pochi-net", hidden: true),
                                      deletionDate: .now.addingTimeInterval(86_400)),
                            keyMaterial: existingKey, existingAuthType: SendAuthType.none)
        #expect(authType(json) == SendAuthType.none)
        #expect(json["password"] == nil)
    }

    @Test func anEditDoesNotDowngradeEmailOrUnknownRestrictions() {
        let draft = SendDraft(name: "Wi-Fi", content: .text("pochi-net", hidden: true),
                              deletionDate: .now.addingTimeInterval(86_400))
        #expect(throws: SendDraft.CompatibilityError.protectedRestriction(SendAuthType.email)) {
            _ = try body(draft, keyMaterial: existingKey, existingAuthType: SendAuthType.email)
        }
        #expect(throws: SendDraft.CompatibilityError.protectedRestriction(3)) {
            _ = try body(draft, keyMaterial: existingKey, existingAuthType: 3)
        }
        var withPassword = draft
        withPassword.password = "open sesame"
        #expect(throws: SendDraft.CompatibilityError.protectedRestriction(SendAuthType.email)) {
            _ = try body(withPassword, keyMaterial: existingKey, existingAuthType: SendAuthType.email)
        }
    }

    @Test func oldServersWithoutAuthTypeStillRoundTripFromThePasswordHash() {
        #expect(SendAuthType.stored(reported: nil, hasPassword: true) == SendAuthType.password)
        #expect(SendAuthType.stored(reported: nil, hasPassword: false) == SendAuthType.none)
        #expect(SendAuthType.stored(reported: SendAuthType.email, hasPassword: false) == SendAuthType.email)
        #expect(SendAuthType.stored(reported: 3, hasPassword: true) == 3)
    }

    @Test func sendResponseReadsAuthTypeFromEitherSpelling() throws {
        let camel = try JSONDecoder.vaultwarden.decode(SendResponse.self, from: Data(
            #"{"id":"s1","type":0,"authType":1,"password":"hash"}"#.utf8))
        #expect(camel.authType == SendAuthType.password)
        let pascal = try JSONDecoder.vaultwarden.decode(SendResponse.self, from: Data(
            #"{"Id":"s1","Type":0,"AuthType":0}"#.utf8))
        #expect(pascal.authType == SendAuthType.email)
        let legacy = try JSONDecoder.vaultwarden.decode(SendResponse.self, from: Data(
            #"{"id":"s1","type":0,"password":"hash"}"#.utf8))
        #expect(legacy.authType == nil)
        #expect(SendAuthType.stored(reported: legacy.authType, hasPassword: legacy.password != nil) == SendAuthType.password)
    }
}

// Vaultwarden may return the wrapped private key without a public key for a legacy user.
// Decode both response shapes first. Only a V2 user key requires a complete signed proof.
@Test(arguments: [
    "", #","accountKeys":null"#, #","accountKeys":{}"#,
    #","accountKeys":{"publicKeyEncryptionKeyPair":{"wrappedPrivateKey":"2.fake","publicKey":null}}"#,
    #","accountKeys":{"publicKeyEncryptionKeyPair":{"wrappedPrivateKey":"2.fake"}}"#,
    #","accountKeys":{"signatureKeyPair":null,"publicKeyEncryptionKeyPair":{"wrappedPrivateKey":"2.fake","publicKey":"YWJj","signedPublicKey":null},"securityState":null}"#
])
func accountProofDependsOnUserKey(_ fields: String) throws {
    let data = Data(#"{"profile":{"id":"a","email":"test@example.com","key":"2.fake"\#(fields)},"ciphers":[]}"#.utf8)
    let sync = try SyncResponse.decode(data)
    let legacy = try SymmetricKeyPair(combined: Data(repeating: 5, count: 64))
    try sync.profile.validate(userKey: legacy)
    let tokenFields = fields.replacingOccurrences(of: "accountKeys", with: "AccountKeys")
    let token = Data(#"{"access_token":"test","expires_in":10\#(tokenFields)}"#.utf8)
    _ = try JSONDecoder.vaultwarden.decode(TokenResponse.self, from: token)

    // SDK account fixture from bitwarden-core/src/key_management/crypto.rs.
    let raw = try #require(Data(base64Encoded: "pQEEAlCxZkKFDpp70P5mWPmOjf3xAzoAARF5BIQDBAUGIFggCFcd6XLISUfLaITyU9yimrYHacdS5XhBayO2663jdSUB"))
    let key = try SymmetricKeyPair(combined: raw)
    #expect(throws: APIError.accountVerificationFailed) { try sync.profile.validate(userKey: key) }
}

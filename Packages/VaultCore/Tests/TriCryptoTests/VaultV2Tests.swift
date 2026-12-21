import Foundation
import Testing
@testable import TriCrypto

// Bitwarden sdk-internal 20eab3e9, bitwarden-core/src/key_management/crypto.rs
// Public V2 interoperability fixtures (GPL-3.0-only).
struct VaultV2Tests {
    let encoded: String
    let proof: String

    init() throws {
        let url = try #require(Bundle.module.url(forResource: "VaultV2", withExtension: "json"))
        let fixture = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        encoded = try #require(fixture["userKey"] as? String)
        let keys = try #require(fixture["accountKeys"] as? [String: Any])
        proof = String(decoding: try JSONSerialization.data(withJSONObject: keys, options: .withoutEscapingSlashes), as: UTF8.self)
    }

    @Test func officialAccountKeys() throws {
        let key = try SymmetricKeyPair(combined: #require(Data(base64Encoded: encoded)))
        #expect(key.combined.base64EncodedString() == encoded)
        let account = try JSONDecoder().decode(AccountKeys.self, from: Data(proof.utf8))
        try account.validate(userKey: key, privateKey: nil)
    }
}

extension VaultV2Tests {
    @Test func rejectsChangedProof() throws {
        let key = try SymmetricKeyPair(combined: #require(Data(base64Encoded: encoded)))
        let valid = try JSONDecoder().decode(AccountKeys.self, from: Data(proof.utf8))
        let state = try #require(valid.securityState?.securityState)
        let publicKey = try #require(valid.publicKeyEncryptionKeyPair?.signedPublicKey)
        for value in [state, publicKey] {
            var bytes = try #require(Data(base64Encoded: value))
            bytes[bytes.count - 1] ^= 1
            let altered = proof.replacingOccurrences(of: value, with: bytes.base64EncodedString())
            let account = try JSONDecoder().decode(AccountKeys.self, from: Data(altered.utf8))
            #expect(throws: CryptoError.self) { try account.validate(userKey: key, privateKey: nil) }
        }
        #expect(throws: CryptoError.self) { try valid.validate(userKey: key, privateKey: "wrong") }
    }

    @Test func textAndKeyRoundTrip() throws {
        let raw = try #require(Data(base64Encoded: encoded))
        let key = try SymmetricKeyPair(combined: raw)
        let legacy = try SymmetricKeyPair(combined: Data(repeating: 9, count: 64))
        for text in ["", "🔑測試", String(repeating: "x", count: 32), String(repeating: "a", count: 65536)] {
            let sealed = try EncString.encrypt(Data(text.utf8), with: key)
            #expect(sealed.description.hasPrefix("7."))
            let parsed = try EncString(sealed.description)
            #expect(try parsed.decryptString(with: key) == text)
            #expect(throws: CryptoError.self) { try parsed.decrypt(with: legacy) }
            var changed = sealed.ciphertext
            changed[changed.count - 1] ^= 1
            #expect(throws: CryptoError.self) { try EncString("7." + changed.base64EncodedString()).decrypt(with: key) }
        }
        let wrapped = try EncString.wrap(legacy.combined, with: key)
        #expect(try wrapped.decrypt(with: key) == legacy.combined)
        let protected = try EncString.encrypt(raw, with: legacy)
        #expect(try SymmetricKeyPair(combined: protected.decrypt(with: legacy)) == key)
        let binary = try EncArrayBuffer.encrypt(raw, with: key)
        #expect(try EncArrayBuffer.decrypt(binary, with: key) == raw)
        #expect(throws: CryptoError.self) { try SymmetricKeyPair(combined: raw.dropLast()) }
        var wrongID = raw
        wrongID[5] ^= 1
        let other = try SymmetricKeyPair(combined: wrongID)
        #expect(throws: CryptoError.self) { try wrapped.decrypt(with: other) }
        for n in 0..<wrapped.ciphertext.count {
            let truncated = "7." + wrapped.ciphertext.prefix(n).base64EncodedString()
            #expect(throws: CryptoError.self) { try EncString(truncated).decrypt(with: key) }
        }
    }
}

import Foundation
import Security
import SwiftDilithium

/// Bitwarden's V2 account proof. The verification key is anchored in the
/// authenticated signing key, never trusted solely because it came from sync.
public struct AccountKeys: Decodable, Sendable {
    struct SignatureKeys: Decodable, Sendable {
        let wrappedSigningKey: String
        let verifyingKey: String
    }
    struct EncryptionKeys: Decodable, Sendable {
        let wrappedPrivateKey: String
        let publicKey: String?
        let signedPublicKey: String?
    }
    struct State: Decodable, Sendable {
        let securityState: String
        let securityVersion: Int
    }
    let signatureKeyPair: SignatureKeys?
    let publicKeyEncryptionKeyPair: EncryptionKeys?
    let securityState: State?

    public var wrappedPrivateKey: String? { publicKeyEncryptionKeyPair?.wrappedPrivateKey }

    public func validate(userKey: SymmetricKeyPair, privateKey: String?) throws(CryptoError) {
        guard let pair = publicKeyEncryptionKeyPair, let signatureKeyPair, let state = securityState, state.securityVersion == 2,
              let signedPublicKey = pair.signedPublicKey, let publicKey = pair.publicKey, let spki = Data(base64Encoded: publicKey),
              privateKey == nil || privateKey == pair.wrappedPrivateKey else { throw .malformedEncString }
        let signing = try EncString(signatureKeyPair.wrappedSigningKey)
        let (raw, format) = try VaultV2.open(signing.ciphertext, key: userKey)
        // COSE_Key AKP, ML-DSA-44, sign, public key and 32-byte private seed.
        var reader = VaultV2.Reader(rest: raw)
        guard format == .coseKey else { throw .malformedEncString }
        try reader.consume(Data([0xa6, 1, 7, 2]))
        let id = try reader.bytes()
        try reader.consume(Data([3, 0x38, 47, 4, 0x81, 1, 0x20]))
        let pub = try reader.bytes()
        try reader.consume(Data([0x21]))
        guard try reader.bytes().count == 32, reader.rest.isEmpty, id.count == 16, pub.count == 1312,
              let verifier = try? SwiftDilithium.PublicKey(keyBytes: Array(pub)) else { throw .malformedEncString }
        let expected = Data([0xa5, 1, 7, 2]) + VaultV2.bytes(id) + Data([3, 0x38, 47, 4, 0x81, 2, 0x20]) + VaultV2.bytes(pub)
        guard Data(base64Encoded: signatureKeyPair.verifyingKey) == expected else { throw .macMismatch }

        func verify(_ encoded: String, namespace: UInt8, payload: Data) throws(CryptoError) {
            guard let message = Data(base64Encoded: encoded) else { throw .malformedEncString }
            var input = VaultV2.Reader(rest: message)
            try input.consume(Data([0x84]))
            let header = try input.bytes()
            // COSE_Sign1: ML-DSA-44, CBOR, kid, Bitwarden signing namespace.
            let prefix = Data([0xa4, 1, 0x38, 47, 3, 0x18, 60, 4])
            guard header == prefix + VaultV2.bytes(id) + Data([0x3a, 0, 1, 0x38, 0x7f, namespace]) else {
                throw .malformedEncString
            }
            try input.consume(Data([0xa0]))
            guard try input.bytes() == payload else { throw .macMismatch }
            let signature = try input.bytes()
            var signed = Data([0x84, 0x6a]) + Data("Signature1".utf8)
            signed += VaultV2.bytes(header) + Data([0x40]) + VaultV2.bytes(payload)
            guard input.rest.isEmpty, verifier.Verify(message: Array(signed), signature: Array(signature)) else {
                throw .macMismatch
            }
        }
        try verify(state.securityState, namespace: 2, payload: Data([0xa1, 0x67]) + Data("version".utf8) + Data([2]))
        var payload = Data([0xa3, 0x69]) + Data("algorithm".utf8) + Data([0, 0x6d])
        payload += Data("contentFormat".utf8) + Data([0, 0x69]) + Data("publicKey".utf8) + VaultV2.bytes(spki)
        try verify(signedPublicKey, namespace: 1, payload: payload)
        let wrapped = try EncString(pair.wrappedPrivateKey)
        let (der, kind) = try VaultV2.open(wrapped.ciphertext, key: userKey)
        let rsa = try RSAPrivateKey(pkcs8: der)
        let trusted = try RSAPublicKey(spki: spki)
        guard kind == .privateKey, let derived = SecKeyCopyPublicKey(rsa.key),
              CFEqual(derived, trusted.key) else { throw .macMismatch }
    }
}

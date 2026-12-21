import CryptoKit
import Foundation

/// Content-encryption algorithms supported by Bitwarden's `DataEnvelope` (COSE_Encrypt0).
public enum DataEnvelopeAlgorithm: Int64, Sendable, Equatable {
    case aes256Gcm = 3
    case xaes256Gcm = -70010
    case xchacha20Poly1305 = -70000
}

/// A single-use COSE_Key used to seal or open a Bitwarden `DataEnvelope`.
public struct ContentEncryptionKey: Sendable, Equatable {
    public let algorithm: DataEnvelopeAlgorithm
    public let keyID: Data
    public let key: Data

    public init(algorithm: DataEnvelopeAlgorithm, keyID: Data, key: Data) throws(CryptoError) {
        guard keyID.count == 16, key.count == 32 else { throw .invalidKeyLength(key.count) }
        self.algorithm = algorithm
        self.keyID = keyID
        self.key = key
    }

    /// Parses a padded COSE_Key emitted by Bitwarden's `SymmetricCryptoKey::to_encoded()`.
    public init(encoded: Data) throws(CryptoError) {
        let unpadded = try DataEnvelope.unpadBytes(encoded)
        let cbor = try CBORValue.decode(unpadded)
        guard cbor[1]?.intValue == 4, // kty: Symmetric
              let kid = cbor[2]?.bytesValue, kid.count == 16,
              let algRaw = cbor[3]?.intValue, let alg = DataEnvelopeAlgorithm(rawValue: algRaw),
              let secret = cbor[-1]?.bytesValue, secret.count == 32 else {
            throw .malformedEncString
        }
        self.algorithm = alg
        self.keyID = kid
        self.key = secret
    }

    /// Generates a fresh AES-256-GCM content-encryption key with a random 16-byte key ID.
    public static func generateAES256GCM() throws(CryptoError) -> ContentEncryptionKey {
        var kid = Data(count: 16)
        var secret = Data(count: 32)
        let rc1 = kid.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        let rc2 = secret.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard rc1 == errSecSuccess, rc2 == errSecSuccess else { throw .commonCrypto(rc1 != errSecSuccess ? rc1 : rc2) }
        return try ContentEncryptionKey(algorithm: .aes256Gcm, keyID: kid, key: secret)
    }

    /// Encodes as a decrypt-only COSE_Key padded to Bitwarden's 65-byte minimum (distinct from 64-byte legacy keys).
    public func encodedForDecryption() throws(CryptoError) -> Data {
        let coseKey = CBORValue.map([
            (.int(1), .int(4)),                        // kty: Symmetric
            (.int(2), .bytes(keyID)),                  // kid
            (.int(3), .int(algorithm.rawValue)),       // alg
            (.int(4), .array([.int(4)])),              // key_ops: [Decrypt]
            (.int(-1), .bytes(key)),                   // k
        ]).encode()
        return try DataEnvelope.padBytes(coseKey, minLength: 65)
    }
}

/// Bitwarden `DataEnvelope` (COSE_Encrypt0 over 64-byte-padded CBOR) and `SealedCipherBlob` container.
public enum DataEnvelope {
    public static let vaultItemNamespace: Int64 = 1

    static let safeObjectNamespaceLabel: Int64 = -80002
    static let safeContentNamespaceLabel: Int64 = -80001
    static let safeObjectNamespaceDataEnvelope: Int64 = 2
    static let contentTypePaddedCBOR = "application/x.bitwarden.cbor-padded"
    static let paddingSize = 64

    /// PKCS7-like padding to `minLength` (at least 1 byte, at most 255 bytes).
    static func padBytes(_ data: Data, minLength: Int) throws(CryptoError) -> Data {
        let padLen = max(1, minLength - data.count)
        guard padLen <= 255 else { throw .malformedEncString }
        var out = data
        out.append(Data(repeating: UInt8(padLen), count: padLen))
        return out
    }

    /// Removes PKCS7-like padding written by `padBytes`.
    static func unpadBytes(_ padded: Data) throws(CryptoError) -> Data {
        guard let last = padded.last else { throw .malformedEncString }
        let padLen = Int(last)
        guard padLen >= 1, padLen <= padded.count else { throw .malformedEncString }
        return Data(padded.dropLast(padLen))
    }

    /// Opens a Base64-encoded `DataEnvelope` using its unwrapped CEK and returns the inner CBOR value.
    public static func unseal(
        _ base64Envelope: String,
        cek: ContentEncryptionKey,
        expectedContentNamespace: Int64 = vaultItemNamespace
    ) throws(CryptoError) -> CBORValue {
        guard let raw = Data(base64Encoded: base64Envelope) else { throw .malformedEncString }
        let top = try CBORValue.decode(raw)
        guard let parts = top.arrayValue, parts.count == 3,
              let protectedBytes = parts[0].bytesValue,
              let unprotected = parts[1].mapValue,
              let ciphertext = parts[2].bytesValue,
              ciphertext.count >= 16 else {
            throw .malformedEncString
        }

        let protectedHeader = try CBORValue.decode(protectedBytes)
        // Enforce exact algorithm match with the typed CEK.
        guard protectedHeader[1]?.intValue == cek.algorithm.rawValue else { throw .malformedEncString }
        guard protectedHeader[3]?.stringValue == contentTypePaddedCBOR else { throw .malformedEncString }
        guard protectedHeader[4]?.bytesValue == cek.keyID else { throw .malformedEncString }

        // Validate domain-separation namespaces when present (missing allowed for backwards compatibility).
        if let objNS = protectedHeader[safeObjectNamespaceLabel] {
            guard objNS.intValue == safeObjectNamespaceDataEnvelope else { throw .malformedEncString }
        }
        if let contentNS = protectedHeader[safeContentNamespaceLabel] {
            guard contentNS.intValue == expectedContentNamespace else { throw .malformedEncString }
        }

        guard let iv = unprotected.first(where: { $0.0 == .int(5) })?.1.bytesValue else {
            throw .malformedEncString
        }
        let aad = CBORValue.array([.text("Encrypt0"), .bytes(protectedBytes), .bytes(Data())]).encode()

        let plain: Data
        switch cek.algorithm {
        case .aes256Gcm:
            guard iv.count == 12 else { throw .malformedEncString }
            do {
                let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv),
                                                ciphertext: ciphertext.dropLast(16), tag: ciphertext.suffix(16))
                plain = try AES.GCM.open(box, using: SymmetricKey(data: cek.key), authenticating: aad)
            } catch { throw .macMismatch }
        case .xaes256Gcm:
            guard iv.count == 24 else { throw .malformedEncString }
            let derived = try VaultV2.subkey(cek.key, nonce: iv)
            do {
                let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv.suffix(12)),
                                                ciphertext: ciphertext.dropLast(16), tag: ciphertext.suffix(16))
                plain = try AES.GCM.open(box, using: derived, authenticating: aad)
            } catch { throw .macMismatch }
        case .xchacha20Poly1305:
            guard iv.count == 24 else { throw .malformedEncString }
            let subkey = hChaCha20(key: cek.key, nonce16: Data(iv.prefix(16)))
            let chachaNonce = Data([0, 0, 0, 0]) + iv.suffix(8)
            do {
                let box = try ChaChaPoly.SealedBox(nonce: ChaChaPoly.Nonce(data: chachaNonce),
                                                   ciphertext: ciphertext.dropLast(16), tag: ciphertext.suffix(16))
                plain = try ChaChaPoly.open(box, using: SymmetricKey(data: subkey), authenticating: aad)
            } catch { throw .macMismatch }
        }

        let unpadded = try unpadBytes(plain)
        return try CBORValue.decode(unpadded)
    }

    /// Seals a CBOR value into a Base64-encoded AES-256-GCM `DataEnvelope` with a fresh single-use CEK.
    public static func seal(
        _ value: CBORValue,
        contentNamespace: Int64 = vaultItemNamespace
    ) throws(CryptoError) -> (envelope: String, cek: ContentEncryptionKey) {
        let cek = try ContentEncryptionKey.generateAES256GCM()
        let padded = try padBytes(value.encode(), minLength: paddingSize)
        let protectedBytes = CBORValue.map([
            (.int(1), .int(DataEnvelopeAlgorithm.aes256Gcm.rawValue)),
            (.int(3), .text(contentTypePaddedCBOR)),
            (.int(4), .bytes(cek.keyID)),
            (.int(safeObjectNamespaceLabel), .int(safeObjectNamespaceDataEnvelope)),
            (.int(safeContentNamespaceLabel), .int(contentNamespace)),
        ]).encode()
        var iv = Data(count: 12)
        let rc = iv.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 12, $0.baseAddress!) }
        guard rc == errSecSuccess else { throw .commonCrypto(rc) }
        let aad = CBORValue.array([.text("Encrypt0"), .bytes(protectedBytes), .bytes(Data())]).encode()
        let sealed: AES.GCM.SealedBox
        do {
            sealed = try AES.GCM.seal(padded, using: SymmetricKey(data: cek.key),
                                      nonce: AES.GCM.Nonce(data: iv), authenticating: aad)
        } catch { throw .malformedEncString }

        let coseEncrypt0 = CBORValue.array([
            .bytes(protectedBytes),
            .map([(.int(5), .bytes(iv))]),
            .bytes(sealed.ciphertext + sealed.tag),
        ]).encode()
        return (coseEncrypt0.base64EncodedString(), cek)
    }

    /// Unseals a `SealedCipherBlob` JSON string (`{"format_version":1,"wrapped_cek":…,"envelope":…}`).
    public static func unsealBlob(
        _ opaqueJSON: String,
        wrappingKey: SymmetricKeyPair,
        expectedContentNamespace: Int64 = vaultItemNamespace
    ) throws(CryptoError) -> CBORValue {
        guard let raw = opaqueJSON.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
              let version = obj["format_version"] as? Int, version == 1,
              let wrappedCek = obj["wrapped_cek"] as? String,
              let envelope = obj["envelope"] as? String else {
            throw .malformedEncString
        }
        let cekBytes = try EncString(wrappedCek).decrypt(with: wrappingKey)
        let cek = try ContentEncryptionKey(encoded: cekBytes)
        return try unseal(envelope, cek: cek, expectedContentNamespace: expectedContentNamespace)
    }

    /// Seals a CBOR value into a `SealedCipherBlob` JSON string wrapped under `wrappingKey`.
    public static func sealBlob(
        _ value: CBORValue,
        wrappingKey: SymmetricKeyPair,
        contentNamespace: Int64 = vaultItemNamespace
    ) throws(CryptoError) -> String {
        let (envelope, cek) = try seal(value, contentNamespace: contentNamespace)
        let wrappedCek = try EncString.wrapCoseKey(cek.encodedForDecryption(), with: wrappingKey).description
        let dict: [String: Any] = [
            "format_version": 1,
            "wrapped_cek": wrappedCek,
            "envelope": envelope,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.withoutEscapingSlashes]),
              let json = String(data: data, encoding: .utf8) else {
            throw .malformedEncString
        }
        return json
    }

    /// HChaCha20 subkey derivation (draft-irtf-cfrg-xchacha) for legacy XChaCha20-Poly1305 envelopes.
    private static func hChaCha20(key: Data, nonce16: Data) -> Data {
        func words(_ d: Data) -> [UInt32] {
            let b = [UInt8](d)
            var out: [UInt32] = []
            out.reserveCapacity(b.count / 4)
            var i = 0
            while i < b.count {
                var w = UInt32(b[i])
                w |= UInt32(b[i + 1]) << 8
                w |= UInt32(b[i + 2]) << 16
                w |= UInt32(b[i + 3]) << 24
                out.append(w)
                i += 4
            }
            return out
        }
        var x: [UInt32] = [0x6170_7865, 0x3320_646E, 0x7962_2D32, 0x6B20_6574] + words(key) + words(nonce16)
        @inline(__always) func quarter(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
            x[a] &+= x[b]; x[d] ^= x[a]; x[d] = (x[d] << 16) | (x[d] >> 16)
            x[c] &+= x[d]; x[b] ^= x[c]; x[b] = (x[b] << 12) | (x[b] >> 20)
            x[a] &+= x[b]; x[d] ^= x[a]; x[d] = (x[d] << 8) | (x[d] >> 24)
            x[c] &+= x[d]; x[b] ^= x[c]; x[b] = (x[b] << 7) | (x[b] >> 25)
        }
        for _ in 0..<10 {
            quarter(0, 4, 8, 12); quarter(1, 5, 9, 13); quarter(2, 6, 10, 14); quarter(3, 7, 11, 15)
            quarter(0, 5, 10, 15); quarter(1, 6, 11, 12); quarter(2, 7, 8, 13); quarter(3, 4, 9, 14)
        }
        var out = Data(capacity: 32)
        for i in [0, 1, 2, 3, 12, 13, 14, 15] {
            var le = x[i].littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        return out
    }
}

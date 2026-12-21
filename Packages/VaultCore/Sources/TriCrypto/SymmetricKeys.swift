import CryptoKit
import Foundation

/// A legacy CBC/HMAC key pair or a V2 XAES key with its COSE identifier.
public struct SymmetricKeyPair: Sendable, Equatable {
    public let encryptionKey: Data
    public let macKey: Data
    let keyID: Data?
    public var isV2: Bool { keyID != nil }
    public var combined: Data {
        guard let keyID else { return encryptionKey + macKey }
        return VaultV2.keyPrefix + keyID + VaultV2.keyParameters + encryptionKey + Data([1])
    }

    public init(encryptionKey: Data, macKey: Data) throws(CryptoError) {
        guard encryptionKey.count == 32 else { throw .invalidKeyLength(encryptionKey.count) }
        guard macKey.count == 32 else { throw .invalidKeyLength(macKey.count) }
        self.encryptionKey = encryptionKey
        self.macKey = macKey
        keyID = nil
    }

    public init(combined: Data) throws(CryptoError) {
        if combined.count == 64 {
            encryptionKey = Data(combined.prefix(32))
            macKey = Data(combined.suffix(32))
            keyID = nil
        } else {
            let parsed = try VaultV2.parseKey(combined)
            encryptionKey = parsed.secret
            keyID = parsed.id
            macKey = Data()
        }
    }

    /// Stretches a 32-byte master key with HKDF-Expand ("enc" / "mac"), as Bitwarden clients do.
    public static func stretched(masterKey: Data) throws(CryptoError) -> SymmetricKeyPair {
        guard masterKey.count == 32 else { throw .invalidKeyLength(masterKey.count) }
        let prk = SymmetricKey(data: masterKey)
        func expand(_ info: String) -> Data {
            HKDF<SHA256>.expand(pseudoRandomKey: prk, info: Data(info.utf8), outputByteCount: 32)
                .withUnsafeBytes { Data($0) }
        }
        return try SymmetricKeyPair(encryptionKey: expand("enc"), macKey: expand("mac"))
    }
}

import CommonCrypto
import CryptoKit
import Foundation

/// A Bitwarden encrypted string: `<type>.<b64 iv>|<b64 ciphertext>|<b64 mac>`.
///
/// Supports type 2 (AES-256-CBC + HMAC-SHA256) and V2 type 7 (COSE Encrypt0). Legacy
/// MAC-less types are rejected on purpose.
public struct EncString: Sendable, Equatable, CustomStringConvertible {
    public static let aesCbc256HmacSha256 = 2

    public let type: Int
    public let iv: Data
    public let ciphertext: Data
    public let mac: Data

    public init(_ string: String) throws(CryptoError) {
        guard let dot = string.firstIndex(of: "."), let type = Int(string[..<dot]) else {
            throw .malformedEncString
        }
        if type == 7 {
            guard let data = Data(base64Encoded: String(string.dropFirst(2))), data.first == 0x83 else {
                throw .malformedEncString
            }
            self.init(cose: data)
            return
        }
        guard type == Self.aesCbc256HmacSha256 else { throw .unsupportedEncType(type) }
        guard let parts = Self.parts(string[string.index(after: dot)...]), parts.iv.count == 16, parts.mac.count == 32
        else { throw .malformedEncString }
        self.init(iv: parts.iv, ciphertext: parts.ciphertext, mac: parts.mac)
    }

    /// Splits `<b64 iv>|<b64 ciphertext>|<b64 mac>` on its bytes and decodes each part in place. A vault decodes
    /// thousands of these on every unlock, and splitting by `Character` cost more than the decryption that followed.
    /// Base64 is ASCII, so a byte split accepts exactly the strings the `Character` split did.
    private static func parts(_ body: Substring) -> (iv: Data, ciphertext: Data, mac: Data)? {
        var body = body
        return body.withUTF8 { bytes -> (iv: Data, ciphertext: Data, mac: Data)? in
            let separator = UInt8(ascii: "|")
            guard let first = bytes.firstIndex(of: separator),
                  let second = bytes[(first + 1)...].firstIndex(of: separator),
                  !bytes[(second + 1)...].contains(separator)
            else { return nil }
            func decode(_ range: Range<Int>) -> Data? {
                guard let base = bytes.baseAddress, !range.isEmpty else { return Data() }
                // The bytes are only read, and only for the length of this call.
                return Data(base64Encoded: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base + range.lowerBound),
                                                count: range.count, deallocator: .none))
            }
            guard let iv = decode(0..<first), let ciphertext = decode((first + 1)..<second),
                  let mac = decode((second + 1)..<bytes.count)
            else { return nil }
            return (iv, ciphertext, mac)
        }
    }

    private init(cose: Data) {
        type = 7
        iv = Data()
        ciphertext = cose
        mac = Data()
    }

    init(iv: Data, ciphertext: Data, mac: Data) {
        self.type = Self.aesCbc256HmacSha256
        self.iv = iv
        self.ciphertext = ciphertext
        self.mac = mac
    }

    public var description: String {
        if type == 7 { return "7." + ciphertext.base64EncodedString() }
        return "\(type).\(iv.base64EncodedString())|\(ciphertext.base64EncodedString())|\(mac.base64EncodedString())"
    }

    public func decrypt(with key: SymmetricKeyPair) throws(CryptoError) -> Data {
        if type == 7 { return try VaultV2.open(ciphertext, key: key).0 }
        guard !key.isV2 else { throw .malformedEncString }
        let expected = Self.hmac(key: key.macKey, iv: iv, ciphertext: ciphertext)
        // Constant-time comparison before touching the ciphertext.
        guard Self.constantTimeEqual(expected, mac) else { throw .macMismatch }
        return try Self.aesCBC(CCOperation(kCCDecrypt), key: key.encryptionKey, iv: iv, input: ciphertext)
    }

    public func decryptString(with key: SymmetricKeyPair) throws(CryptoError) -> String {
        guard let s = String(data: try decrypt(with: key), encoding: .utf8) else { throw .malformedEncString }
        return s
    }

    public static func encrypt(_ plaintext: Data, with key: SymmetricKeyPair) throws(CryptoError) -> EncString {
        if key.isV2 { return try EncString(cose: VaultV2.seal(plaintext, key: key, format: .text)) }
        var iv = Data(count: 16)
        let rc = iv.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard rc == errSecSuccess else { throw .commonCrypto(rc) }
        let ct = try aesCBC(CCOperation(kCCEncrypt), key: key.encryptionKey, iv: iv, input: plaintext)
        return EncString(iv: iv, ciphertext: ct, mac: hmac(key: key.macKey, iv: iv, ciphertext: ct))
    }

    public static func encryptBytes(_ data: Data, with key: SymmetricKeyPair) throws(CryptoError) -> EncString {
        guard key.isV2 else { return try encrypt(data, with: key) }
        return try EncString(cose: VaultV2.seal(data, key: key, format: .binary))
    }

    public static func wrap(_ data: Data, with key: SymmetricKeyPair) throws(CryptoError) -> EncString {
        guard key.isV2 else { return try encrypt(data, with: key) }
        return try EncString(cose: VaultV2.seal(data, key: key, format: .legacyKey))
    }

    public static func wrapCoseKey(_ data: Data, with key: SymmetricKeyPair) throws(CryptoError) -> EncString {
        guard key.isV2 else { return try encrypt(data, with: key) }
        return try EncString(cose: VaultV2.seal(data, key: key, format: .coseKey))
    }

    static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return a.withUnsafeBytes { x in
            b.withUnsafeBytes { y in timingsafe_bcmp(x.baseAddress, y.baseAddress, x.count) == 0 }
        }
    }

    /// HMAC-SHA256 over `iv || ciphertext`. This runs once per encrypted field and the fields are tens of bytes, so
    /// the cost is in setting up the MAC rather than in hashing; CommonCrypto's context lives on the stack.
    static func hmac(key: Data, iv: Data, ciphertext: Data) -> Data {
        var context = CCHmacContext()
        // The context holds state derived from the key, so it's wiped before it goes out of scope.
        defer { withUnsafeMutableBytes(of: &context) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        key.withUnsafeBytes { CCHmacInit(&context, CCHmacAlgorithm(kCCHmacAlgSHA256), $0.baseAddress, $0.count) }
        iv.withUnsafeBytes { CCHmacUpdate(&context, $0.baseAddress, $0.count) }
        ciphertext.withUnsafeBytes { CCHmacUpdate(&context, $0.baseAddress, $0.count) }
        var mac = Data(count: Int(CC_SHA256_DIGEST_LENGTH))
        mac.withUnsafeMutableBytes { CCHmacFinal(&context, $0.baseAddress) }
        return mac
    }

    static func aesCBC(_ op: CCOperation, key: Data, iv: Data, input: Data) throws(CryptoError) -> Data {
        var out = Data(count: input.count + kCCBlockSizeAES128)
        var moved = 0
        let outCapacity = out.count
        let status = out.withUnsafeMutableBytes { o in
            input.withUnsafeBytes { i in
                key.withUnsafeBytes { k in
                    iv.withUnsafeBytes { v in
                        CCCrypt(op, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                k.baseAddress, key.count, v.baseAddress,
                                i.baseAddress, input.count, o.baseAddress, outCapacity, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw .commonCrypto(status) }
        return out.prefix(moved)
    }
}

/// Binary form of a type-2 EncString used for attachment and Send file contents:
/// `[type: 1 byte][iv: 16][mac: 32][ciphertext]`.
public enum EncArrayBuffer {
    public static func encrypt(_ plaintext: Data, with key: SymmetricKeyPair) throws(CryptoError) -> Data {
        if key.isV2 { return try Data([7]) + VaultV2.seal(plaintext, key: key, format: .binary) }
        let e = try EncString.encrypt(plaintext, with: key)
        return Data([UInt8(EncString.aesCbc256HmacSha256)]) + e.iv + e.mac + e.ciphertext
    }

    public static func decrypt(_ buffer: Data, with key: SymmetricKeyPair) throws(CryptoError) -> Data {
        if buffer.first == 7 { return try VaultV2.open(Data(buffer.dropFirst()), key: key).0 }
        guard !key.isV2 else { throw .malformedEncString }
        let b = Data(buffer) // rebase indices to 0
        guard b.count > 49, Int(b[0]) == EncString.aesCbc256HmacSha256 else { throw .malformedEncString }
        let iv = b[1..<17], mac = b[17..<49], ct = b[49...]
        let expected = EncString.hmac(key: key.macKey, iv: Data(iv), ciphertext: Data(ct))
        guard EncString.constantTimeEqual(expected, Data(mac)) else { throw .macMismatch }
        return try EncString.aesCBC(CCOperation(kCCDecrypt), key: key.encryptionKey, iv: Data(iv), input: Data(ct))
    }
}

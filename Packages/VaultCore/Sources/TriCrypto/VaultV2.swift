import CommonCrypto
import CryptoKit
import Foundation

/// The definite-length COSE encodings emitted by Bitwarden's SDK. Match the complete
/// protected header (including algorithm, content type and key ID) before opening.
enum VaultV2 {
    static let algorithm = Data([0x3a, 0, 1, 0x11, 0x79]) // -70010, XAES-256-GCM
    static let keyPrefix = Data([0xa5, 1, 4, 2, 0x50])
    static let keyParameters = Data([3]) + algorithm + Data([4, 0x84, 3, 4, 5, 6, 0x20, 0x58, 32])

    static func parseKey(_ data: Data) throws(CryptoError) -> (id: Data, secret: Data) {
        // COSE_Key, symmetric, 16-byte kid, encrypt/decrypt/wrap/unwrap,
        // 32-byte key material and one byte of Bitwarden legacy-key padding.
        guard data.count == 69, data.starts(with: keyPrefix),
              data.dropFirst(21).starts(with: keyParameters), data.last == 1 else {
            throw .invalidKeyLength(data.count)
        }
        return (Data(data.dropFirst(5).prefix(16)), Data(data.dropLast().suffix(32)))
    }

    static func bytes(_ data: Data) -> Data {
        let n = data.count
        if n < 24 { return Data([0x40 + UInt8(n)]) + data }
        let width = n <= 255 ? 1 : n <= 65535 ? 2 : n <= UInt32.max ? 4 : 8
        let prefix: UInt8 = width == 1 ? 0x58 : width == 2 ? 0x59 : width == 4 ? 0x5a : 0x5b
        return Data([prefix]) + withUnsafeBytes(of: UInt64(n).bigEndian) { Data($0.suffix(width)) } + data
    }

    struct Reader {
        var rest: Data

        mutating func consume(_ prefix: Data) throws(CryptoError) {
            guard rest.starts(with: prefix) else { throw .malformedEncString }
            rest.removeFirst(prefix.count)
        }

        mutating func bytes() throws(CryptoError) -> Data {
            guard let first = rest.popFirst(), (0x40...0x5a).contains(first) else { throw .malformedEncString }
            var length = Int(first - 0x40)
            if length >= 24 {
                let width = 1 << (length - 24)
                guard rest.count >= width else { throw .malformedEncString }
                length = rest.prefix(width).reduce(0) { ($0 << 8) | Int($1) }
                rest.removeFirst(width)
            }
            guard length <= rest.count else { throw .malformedEncString }
            defer { rest.removeFirst(length) }
            return Data(rest.prefix(length))
        }
    }

    enum Format: CaseIterable {
        case text, binary, legacyKey, coseKey, privateKey, cbor

        var encoded: Data {
            switch self {
            case .text, .legacyKey:
                let name = self == .text ? "application/x.bitwarden.utf8-padded" : "application/x.bitwarden.legacy-key"
                return Data([0x78, UInt8(name.utf8.count)]) + Data(name.utf8)
            case .binary: return Data([0x18, 42])
            case .coseKey: return Data([0x18, 101])
            case .privateKey: return Data([0x19, 1, 28])
            case .cbor: return Data([0x18, 60])
            }
        }

        func header(_ id: Data) -> Data {
            Data([0xa3, 1]) + algorithm + Data([3]) + encoded + Data([4]) + bytes(id)
        }
    }

    /// C2SP XAES-256-GCM v1.0.1. CommonCrypto performs the three single-block
    /// AES operations for the CMAC KDF. CryptoKit handles authenticated encryption.
    static func subkey(_ key: Data, nonce: Data) throws(CryptoError) -> SymmetricKey {
        guard key.count == 32, nonce.count == 24 else { throw .malformedEncString }
        func block(_ input: [UInt8]) throws(CryptoError) -> [UInt8] {
            var result = [UInt8](repeating: 0, count: 16)
            var moved = 0
            let status = key.withUnsafeBytes { k in
                CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                        k.baseAddress, 32, nil, input, 16, &result, 16, &moved)
            }
            guard status == kCCSuccess, moved == 16 else { throw .commonCrypto(status) }
            return result
        }
        let l = try block([UInt8](repeating: 0, count: 16))
        var k1 = zip(l, l.dropFirst() + [0]).map { ($0 << 1) | ($1 >> 7) }
        k1[15] ^= (0 &- (l[0] >> 7)) & 0x87
        var derived = [UInt8]()
        for counter: UInt8 in [1, 2] {
            let input: [UInt8] = [0, counter, 0x58, 0] + nonce.prefix(12)
            derived += try block(zip(input, k1).map(^))
        }
        return SymmetricKey(data: derived)
    }

    static func aad(_ header: Data) -> Data {
        Data([0x83, 0x68]) + Data("Encrypt0".utf8) + bytes(header) + Data([0x40])
    }

    static func open(_ message: Data, key: SymmetricKeyPair) throws(CryptoError) -> (Data, Format) {
        guard let id = key.keyID else { throw .malformedEncString }
        var reader = Reader(rest: message)
        try reader.consume(Data([0x83]))
        let header = try reader.bytes()
        guard let format = Format.allCases.first(where: { $0.header(id) == header }) else { throw .malformedEncString }
        try reader.consume(Data([0xa1, 5]))
        let nonce = try reader.bytes()
        let body = try reader.bytes()
        guard reader.rest.isEmpty, body.count >= 16 else { throw .malformedEncString }
        let derived = try subkey(key.encryptionKey, nonce: nonce)
        let plain: Data
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce.suffix(12)),
                                            ciphertext: body.dropLast(16), tag: body.suffix(16))
            plain = try AES.GCM.open(box, using: derived, authenticating: aad(header))
        } catch { throw .macMismatch }
        guard format == .text else { return (plain, format) }
        guard let n = plain.last, (1...32).contains(n), plain.count.isMultiple(of: 32),
              plain.suffix(Int(n)).allSatisfy({ $0 == n }) else { throw .malformedEncString }
        return (Data(plain.dropLast(Int(n))), format)
    }

    static func seal(_ data: Data, key: SymmetricKeyPair, format: Format) throws(CryptoError) -> Data {
        guard let id = key.keyID else { throw .malformedEncString }
        let header = format.header(id)
        let nonce = SymmetricKey(size: .init(bitCount: 192)).withUnsafeBytes { Data($0) }
        let derived = try subkey(key.encryptionKey, nonce: nonce)
        var plain = data
        if format == .text {
            let count = 32 - data.count % 32
            plain.append(Data(repeating: UInt8(count), count: count))
        }
        do {
            let box = try AES.GCM.seal(plain, using: derived, nonce: AES.GCM.Nonce(data: nonce.suffix(12)),
                                       authenticating: aad(header))
            return Data([0x83]) + bytes(header) + Data([0xa1, 5]) + bytes(nonce) + bytes(box.ciphertext + box.tag)
        } catch { throw .malformedEncString }
    }
}

import Foundation

/// Minimal RFC 8949 CBOR value, decoder, and deterministic encoder for Bitwarden V2 envelopes and blobs.
public indirect enum CBORValue: Sendable, Equatable {
    case unsigned(UInt64)
    case negative(Int64)
    case bytes(Data)
    case text(String)
    case array([CBORValue])
    case map([(CBORValue, CBORValue)])
    case bool(Bool)
    case null
    case float(Double)
    case tagged(UInt64, CBORValue)

    public static func == (lhs: CBORValue, rhs: CBORValue) -> Bool {
        switch (lhs, rhs) {
        case (.unsigned(let a), .unsigned(let b)): a == b
        case (.negative(let a), .negative(let b)): a == b
        case (.bytes(let a), .bytes(let b)): a == b
        case (.text(let a), .text(let b)): a == b
        case (.array(let a), .array(let b)): a == b
        case (.map(let a), .map(let b)):
            a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        case (.bool(let a), .bool(let b)): a == b
        case (.null, .null): true
        case (.float(let a), .float(let b)): a.bitPattern == b.bitPattern
        case (.tagged(let ta, let va), .tagged(let tb, let vb)): ta == tb && va == vb
        default: false
        }
    }

    public static func int(_ value: Int64) -> CBORValue {
        value >= 0 ? .unsigned(UInt64(value)) : .negative(value)
    }

    public var intValue: Int64? {
        switch self {
        case .unsigned(let u) where u <= UInt64(Int64.max): Int64(u)
        case .negative(let n): n
        default: nil
        }
    }

    public var uint64Value: UInt64? {
        if case .unsigned(let u) = self { return u }
        return nil
    }

    public var bytesValue: Data? {
        if case .bytes(let d) = self { return d }
        return nil
    }

    public var stringValue: String? {
        if case .text(let s) = self { return s }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var arrayValue: [CBORValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var mapValue: [(CBORValue, CBORValue)]? {
        if case .map(let m) = self { return m }
        return nil
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    public subscript(_ key: String) -> CBORValue? {
        guard case .map(let pairs) = self else { return nil }
        return pairs.first { $0.0 == .text(key) }?.1
    }

    public subscript(_ key: Int64) -> CBORValue? {
        guard case .map(let pairs) = self else { return nil }
        let target = CBORValue.int(key)
        return pairs.first { $0.0 == target }?.1
    }

    // MARK: - Decode

    public static func decode(_ data: Data) throws(CryptoError) -> CBORValue {
        var cursor = Decoder(data: data)
        let value = try cursor.readValue(depth: 0)
        guard cursor.isAtEnd else { throw .malformedEncString }
        return value
    }

    private struct Decoder {
        let bytes: [UInt8]
        var index = 0

        init(data: Data) { self.bytes = [UInt8](data) }

        var isAtEnd: Bool { index == bytes.count }

        mutating func nextByte() throws(CryptoError) -> UInt8 {
            guard index < bytes.count else { throw .malformedEncString }
            defer { index += 1 }
            return bytes[index]
        }

        mutating func take(_ count: Int) throws(CryptoError) -> Data {
            guard count >= 0, index <= bytes.count - count else { throw .malformedEncString }
            let slice = Data(bytes[index..<(index + count)])
            index += count
            return slice
        }

        mutating func readArgument(_ info: UInt8) throws(CryptoError) -> UInt64 {
            if info < 24 { return UInt64(info) }
            let width: Int
            switch info {
            case 24: width = 1
            case 25: width = 2
            case 26: width = 4
            case 27: width = 8
            default: throw .malformedEncString
            }
            guard index <= bytes.count - width else { throw .malformedEncString }
            var value: UInt64 = 0
            for _ in 0..<width {
                value = (value << 8) | UInt64(bytes[index])
                index += 1
            }
            return value
        }

        mutating func readValue(depth: Int) throws(CryptoError) -> CBORValue {
            guard depth < 64 else { throw .malformedEncString }
            let initial = try nextByte()
            let major = initial >> 5
            let info = initial & 0x1F

            switch major {
            case 0:
                return .unsigned(try readArgument(info))
            case 1:
                let arg = try readArgument(info)
                // Value is -1 - arg.
                guard arg <= UInt64(Int64.max) else { throw .malformedEncString }
                return .negative(-1 - Int64(arg))
            case 2:
                if info == 31 {
                    var combined = Data()
                    while true {
                        guard index < bytes.count else { throw .malformedEncString }
                        if bytes[index] == 0xFF { index += 1; break }
                        let chunk = try readValue(depth: depth + 1)
                        guard case .bytes(let b) = chunk else { throw .malformedEncString }
                        combined.append(b)
                    }
                    return .bytes(combined)
                }
                let len = try readArgument(info)
                guard len <= UInt64(bytes.count - index) else { throw .malformedEncString }
                return .bytes(try take(Int(len)))
            case 3:
                if info == 31 {
                    var combined = ""
                    while true {
                        guard index < bytes.count else { throw .malformedEncString }
                        if bytes[index] == 0xFF { index += 1; break }
                        let chunk = try readValue(depth: depth + 1)
                        guard case .text(let s) = chunk else { throw .malformedEncString }
                        combined.append(s)
                    }
                    return .text(combined)
                }
                let len = try readArgument(info)
                guard len <= UInt64(bytes.count - index) else { throw .malformedEncString }
                let raw = try take(Int(len))
                guard let str = String(data: raw, encoding: .utf8) else { throw .malformedEncString }
                return .text(str)
            case 4:
                var items: [CBORValue] = []
                if info == 31 {
                    while true {
                        guard index < bytes.count else { throw .malformedEncString }
                        if bytes[index] == 0xFF { index += 1; break }
                        items.append(try readValue(depth: depth + 1))
                    }
                } else {
                    let count = try readArgument(info)
                    guard count <= UInt64(bytes.count - index) else { throw .malformedEncString }
                    items.reserveCapacity(Int(count))
                    for _ in 0..<count {
                        items.append(try readValue(depth: depth + 1))
                    }
                }
                return .array(items)
            case 5:
                var pairs: [(CBORValue, CBORValue)] = []
                if info == 31 {
                    while true {
                        guard index < bytes.count else { throw .malformedEncString }
                        if bytes[index] == 0xFF { index += 1; break }
                        let k = try readValue(depth: depth + 1)
                        let v = try readValue(depth: depth + 1)
                        pairs.append((k, v))
                    }
                } else {
                    let count = try readArgument(info)
                    guard count <= UInt64((bytes.count - index) / 2) else { throw .malformedEncString }
                    pairs.reserveCapacity(Int(count))
                    for _ in 0..<count {
                        let k = try readValue(depth: depth + 1)
                        let v = try readValue(depth: depth + 1)
                        pairs.append((k, v))
                    }
                }
                return .map(pairs)
            case 6:
                let tag = try readArgument(info)
                let inner = try readValue(depth: depth + 1)
                return .tagged(tag, inner)
            case 7:
                switch info {
                case 20: return .bool(false)
                case 21: return .bool(true)
                case 22, 23: return .null
                case 25:
                    let bits = try UInt16(readArgument(25))
                    return .float(Self.decodeFloat16(bits))
                case 26:
                    let bits = try UInt32(readArgument(26))
                    return .float(Double(Float(bitPattern: bits)))
                case 27:
                    let bits = try readArgument(27)
                    return .float(Double(bitPattern: bits))
                default:
                    throw .malformedEncString
                }
            default:
                throw .malformedEncString
            }
        }
        private static func decodeFloat16(_ bits: UInt16) -> Double {
            let sign: Double = (bits & 0x8000) != 0 ? -1.0 : 1.0
            let exp = Int((bits >> 10) & 0x1F)
            let frac = Int(bits & 0x03FF)
            switch exp {
            case 0: return sign * scalbn(Double(frac), -24)
            case 0x1F: return frac == 0 ? sign * .infinity : .nan
            default: return sign * scalbn(Double(frac + 1024), exp - 25)
            }
        }
    }

    // MARK: - Encode

    public func encode() -> Data {
        var out = Data()
        encode(into: &out)
        return out
    }

    private func encode(into out: inout Data) {
        switch self {
        case .unsigned(let u):
            Self.writeHeader(major: 0, value: u, into: &out)
        case .negative(let n):
            // Encodes -1 - arg; for Int64.min, UInt64(bitPattern: -(n + 1)) == 0x7FFF_FFFF_FFFF_FFFF.
            let arg: UInt64 = n == Int64.min ? UInt64(Int64.max) : UInt64(-1 - n)
            Self.writeHeader(major: 1, value: arg, into: &out)
        case .bytes(let d):
            Self.writeHeader(major: 2, value: UInt64(d.count), into: &out)
            out.append(d)
        case .text(let s):
            let utf8 = Data(s.utf8)
            Self.writeHeader(major: 3, value: UInt64(utf8.count), into: &out)
            out.append(utf8)
        case .array(let items):
            Self.writeHeader(major: 4, value: UInt64(items.count), into: &out)
            for item in items { item.encode(into: &out) }
        case .map(let pairs):
            Self.writeHeader(major: 5, value: UInt64(pairs.count), into: &out)
            for (k, v) in pairs {
                k.encode(into: &out)
                v.encode(into: &out)
            }
        case .bool(let b):
            out.append(b ? 0xF5 : 0xF4)
        case .null:
            out.append(0xF6)
        case .float(let d):
            out.append(0xFB)
            var bits = d.bitPattern.bigEndian
            withUnsafeBytes(of: &bits) { out.append(contentsOf: $0) }
        case .tagged(let tag, let inner):
            Self.writeHeader(major: 6, value: tag, into: &out)
            inner.encode(into: &out)
        }
    }

    private static func writeHeader(major: UInt8, value: UInt64, into out: inout Data) {
        let prefix = major << 5
        if value < 24 {
            out.append(prefix | UInt8(value))
        } else if value <= UInt64(UInt8.max) {
            out.append(prefix | 24)
            out.append(UInt8(value))
        } else if value <= UInt64(UInt16.max) {
            out.append(prefix | 25)
            var v = UInt16(value).bigEndian
            withUnsafeBytes(of: &v) { out.append(contentsOf: $0) }
        } else if value <= UInt64(UInt32.max) {
            out.append(prefix | 26)
            var v = UInt32(value).bigEndian
            withUnsafeBytes(of: &v) { out.append(contentsOf: $0) }
        } else {
            out.append(prefix | 27)
            var v = value.bigEndian
            withUnsafeBytes(of: &v) { out.append(contentsOf: $0) }
        }
    }
}

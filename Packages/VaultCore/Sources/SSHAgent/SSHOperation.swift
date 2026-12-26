import CryptoKit
import Foundation

/// What a signature is for, read from the bytes being signed. The caller can't claim one thing and get another:
/// a signature made for one user, server key or namespace is not valid for a different one.
public enum SSHOperation: Hashable, Sendable {
    /// `hostKey` is the server's public key. Only host-bound requests (OpenSSH 8.9 and later on both ends) carry it.
    case login(user: String, hostKey: Data?)
    case git
    /// `ssh-keygen -Y sign` with any other namespace, such as "file".
    case data(namespace: String)
    /// Not a format Triwarden knows. The digest keeps two different requests apart.
    case unrecognized(digest: Data)

    /// `keyBlob` is the public key asked to sign. A login naming another key is not recognized.
    public init(signing payload: Data, keyBlob: Data) {
        self = Self.sshsig(payload) ?? Self.login(payload, keyBlob: keyBlob)
            ?? .unrecognized(digest: Data(SHA256.hash(data: payload)))
    }

    /// PROTOCOL.sshsig: "SSHSIG", namespace, reserved, hash algorithm, hash of the message.
    private static func sshsig(_ payload: Data) -> SSHOperation? {
        var r = SSHReader(payload)
        guard let magic = try? r.bytes(6), magic == Data("SSHSIG".utf8),
              let namespace = strictText(&r), !namespace.isEmpty,
              (try? r.string()) != nil, let hash = strictText(&r), ["sha256", "sha512"].contains(hash),
              let digest = try? r.string(), digest.count == (hash == "sha256" ? 32 : 64), r.isAtEnd else { return nil }
        return namespace == "git" ? .git : .data(namespace: namespace)
    }

    /// RFC 4252 §7, and OpenSSH's host-bound variant, which adds the server's host key at the end.
    private static func login(_ payload: Data, keyBlob: Data) -> SSHOperation? {
        var r = SSHReader(payload)
        guard let session = try? r.string(), !session.isEmpty, (try? r.uint8()) == 50,
              let user = strictText(&r), strictText(&r) == "ssh-connection", let method = strictText(&r),
              (try? r.uint8()) == 1, strictText(&r) != nil, (try? r.string()) == keyBlob else { return nil }
        switch method {
        case "publickey":
            return r.isAtEnd ? .login(user: user, hostKey: nil) : nil
        case "publickey-hostbound-v00@openssh.com":
            guard let hostKey = try? r.string(), !hostKey.isEmpty, r.isAtEnd else { return nil }
            return .login(user: user, hostKey: hostKey)
        default:
            return nil
        }
    }

    private static func strictText(_ r: inout SSHReader) -> String? {
        (try? r.string()).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Tells requests apart for sharing a card and for Allow Once. The free text comes last, so it can't imitate another field.
    public var scopeID: String {
        switch self {
        case .login(let user, let hostKey): "login:\(hostKey?.base64EncodedString() ?? ""):\(user)"
        case .git: "git"
        case .data(let namespace): "data:\(namespace)"
        case .unrecognized(let digest): "unrecognized:\(digest.base64EncodedString())"
        }
    }

    /// The server key as `ssh` prints it: "SHA256:…".
    public var hostKeyFingerprint: String? {
        guard case .login(_, let hostKey?) = self else { return nil }
        return "SHA256:" + Data(SHA256.hash(data: hostKey)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    /// Text from the request, safe to put in a sentence: one line, no invisible or direction-changing characters, not endless.
    public static func readable(_ text: String, limit: Int = 64) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate:
                out += "\\u{\(String(scalar.value, radix: 16))}"
            default: out.unicodeScalars.append(scalar)
            }
            if out.count > limit { return out.prefix(limit) + "…" }
        }
        return out
    }

    /// What the local history keeps. Nil when the request wasn't recognized.
    public var record: SSHOperationRecord? {
        switch self {
        case .login(let user, _): SSHOperationRecord(kind: "login", detail: Self.readable(user))
        case .git: SSHOperationRecord(kind: "git")
        case .data(let namespace): SSHOperationRecord(kind: "data", detail: Self.readable(namespace))
        case .unrecognized: nil
        }
    }
}

/// Plain strings rather than an enum, so an older app version can still read a newer history file.
public struct SSHOperationRecord: Codable, Equatable, Sendable {
    public var kind: String
    public var detail: String?
    public init(kind: String, detail: String? = nil) {
        self.kind = kind
        self.detail = detail
    }
}

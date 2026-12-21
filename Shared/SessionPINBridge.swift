import CryptoKit
import Darwin
import Foundation
import TriCrypto

/// Lets the AutoFill extension use an in-memory session PIN while Triwarden is running, without ever
/// writing that PIN to disk. Only starts when at least one account has a session-only PIN, and stops
/// as soon as the last one is cleared or Triwarden quits.
enum SessionPINBridge {
    private struct Request: Codable {
        enum Kind: String, Codable { case hasPIN, unlock }
        var kind: Kind
        var accountID: String
        var pin: String?
    }

    private struct Response: Codable {
        enum Outcome: String, Codable { case yes, no, unlocked, wrong, erased, unavailable }
        var outcome: Outcome
        var key: Data?
        var left: Int?
    }

    private final class Server: @unchecked Sendable {
        let socketURL: URL
        private let lock = NSLock()
        private var listener: Int32 = -1

        init(socketURL: URL) {
            self.socketURL = socketURL
        }

        var isRunning: Bool { lock.withLock { listener >= 0 } }

        func start() -> Bool {
            if isRunning { return true }
            let path = socketURL.path
            var addr = sockaddr_un()
            guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { return false }
            unlink(path)
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return false }
            addr.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &addr.sun_path) { buf in
                buf.copyBytes(from: path.utf8)
                buf[path.utf8.count] = 0
            }
            let size = socklen_t(MemoryLayout<sockaddr_un>.size)
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
            }
            guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
                close(fd)
                unlink(path)
                return false
            }
            lock.withLock { listener = fd }
            let thread = Thread { [weak self] in self?.acceptLoop(fd) }
            thread.name = "session-pin-bridge"
            thread.start()
            return true
        }

        func stop() {
            let fd = lock.withLock { () -> Int32 in defer { listener = -1 }; return listener }
            guard fd >= 0 else { return }
            shutdown(fd, SHUT_RDWR)
            close(fd)
            unlink(socketURL.path)
        }

        deinit { stop() }

        private func acceptLoop(_ fd: Int32) {
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 {
                    if errno == EINTR { continue }
                    return
                }
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                let thread = Thread { [weak self] in
                    self?.serve(client)
                    close(client)
                }
                thread.name = "session-pin-client"
                thread.start()
            }
        }

        private func serve(_ fd: Int32) {
            setTimeouts(fd, seconds: 5)
            guard SessionPINBridge.isTrustedPeer(fd),
                  let raw = readFrame(fd, max: 4096),
                  let request = try? JSONDecoder().decode(Request.self, from: raw) else { return }
            let response: Response
            switch request.kind {
            case .hasPIN:
                response = Response(outcome: AccountStore.hasLocalSessionPIN(request.accountID) ? .yes : .no)
            case .unlock:
                guard let pin = request.pin else {
                    response = Response(outcome: .unavailable)
                    break
                }
                switch AccountStore.unlockLocalSessionPIN(request.accountID, pin: pin) {
                case .unlocked(let key)?:
                    response = Response(outcome: .unlocked, key: key.combined)
                case .wrong(let left)?:
                    response = Response(outcome: .wrong, left: left)
                case .erased?:
                    response = Response(outcome: .erased)
                case nil:
                    response = Response(outcome: .unavailable)
                }
            }
            if let encoded = try? JSONEncoder().encode(response) {
                _ = writeFrame(fd, encoded)
            }
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var server: Server?

    static var isServerRunning: Bool { lock.withLock { server?.isRunning == true } }

    /// App Group root (`pin.sock` for real accounts; short hash suffix for isolated test namespaces).
    static var socketURL: URL {
        let fm = FileManager.default
        let base = AccountStore.storageBase
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        if AccountStore.namespace == "Accounts" {
            return base.appending(path: "pin.sock")
        }
        let digest = SHA256.hash(data: Data(AccountStore.namespace.utf8))
        let tag = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        return base.appending(path: "pin-\(tag).sock")
    }

    static func syncServer(hasSessionPINs: Bool) {
        if hasSessionPINs {
            start()
        } else {
            stop()
        }
    }

    static func start() {
        let url = socketURL
        lock.withLock {
            if let existing = server, existing.socketURL == url, existing.isRunning { return }
            server?.stop()
            let next = Server(socketURL: url)
            if next.start() { server = next }
        }
    }

    static func stop() {
        let current = lock.withLock { () -> Server? in defer { server = nil }; return server }
        current?.stop()
    }

    // MARK: Client (used by AutoFill extension)

    static func hasPIN(_ accountID: String) -> Bool {
        guard !isServerRunning else { return false }
        return clientHasPIN(accountID)
    }

    static func unlock(_ accountID: String, pin: String) -> AccountStore.PINResult? {
        guard !isServerRunning else { return nil }
        return clientUnlock(accountID, pin: pin)
    }

    /// Directly queries the socket even from the host process (for self-tests).
    static func clientHasPIN(_ accountID: String) -> Bool {
        guard let response = send(Request(kind: .hasPIN, accountID: accountID), timeout: 2) else { return false }
        return response.outcome == .yes
    }

    /// Directly unlocks via the socket even from the host process (for self-tests).
    static func clientUnlock(_ accountID: String, pin: String) -> AccountStore.PINResult? {
        guard let response = send(Request(kind: .unlock, accountID: accountID, pin: pin), timeout: 15) else { return nil }
        switch response.outcome {
        case .unlocked:
            guard let data = response.key, let key = try? SymmetricKeyPair(combined: data) else { return nil }
            return .unlocked(key)
        case .wrong:
            return .wrong(left: response.left ?? 0)
        case .erased:
            return .erased
        default:
            return nil
        }
    }

    private static func send(_ request: Request, timeout: Int) -> Response? {
        let path = socketURL.path
        var addr = sockaddr_un()
        guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setTimeouts(fd, seconds: timeout)
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.copyBytes(from: path.utf8)
            buf[path.utf8.count] = 0
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, size) }
        }
        guard ok == 0,
              let body = try? JSONEncoder().encode(request),
              writeFrame(fd, body),
              let reply = readFrame(fd, max: 4096),
              let decoded = try? JSONDecoder().decode(Response.self, from: reply) else { return nil }
        return decoded
    }

    // MARK: Peer verification & framing

    /// Only accept the same user's own Triwarden bundle (the AutoFill extension inside Triwarden.app,
    /// or Triwarden itself during self-tests).
    private static func isTrustedPeer(_ fd: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return false }
        var pid: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) == 0, pid > 0 else { return false }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
        let peerPath = URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
        let appRoot = Bundle.main.bundleURL.resolvingSymlinksInPath().path + "/"
        return peerPath.hasPrefix(appRoot)
    }

    private static func setTimeouts(_ fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, size)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, size)
    }

    private static func readExactly(_ fd: Int32, _ n: Int) -> Data? {
        var out = Data(count: n)
        var got = 0
        while got < n {
            let k = out.withUnsafeMutableBytes { read(fd, $0.baseAddress! + got, n - got) }
            if k < 0, errno == EINTR { continue }
            guard k > 0 else { return nil }
            got += k
        }
        return out
    }

    private static func readFrame(_ fd: Int32, max: Int) -> Data? {
        guard let header = readExactly(fd, 4) else { return nil }
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, length <= max else { return nil }
        return readExactly(fd, length)
    }

    private static func writeFrame(_ fd: Int32, _ body: Data) -> Bool {
        let n = UInt32(body.count)
        let frame = Data([UInt8(n >> 24), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)]) + body
        var sent = 0
        while sent < frame.count {
            let k = frame.withUnsafeBytes { write(fd, $0.baseAddress! + sent, frame.count - sent) }
            if k < 0, errno == EINTR { continue }
            guard k > 0 else { return false }
            sent += k
        }
        return true
    }
}

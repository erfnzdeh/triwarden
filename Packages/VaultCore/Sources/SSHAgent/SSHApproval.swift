import Foundation

public struct ProcessNode: Equatable, Sendable {
    public var pid: Int32
    public var parent: Int32
    public var path: String?
    public init(pid: Int32, parent: Int32, path: String?) {
        self.pid = pid
        self.parent = parent
        self.path = path
    }
}

/// Whether macOS could confirm the code signature of the running app that asked.
public enum SSHSignatureState: Equatable, Sendable {
    case verified
    /// Nothing to check: no signature, or the sandbox can't read the app (outside /Applications). Its path identifies it.
    case unknown
    /// Signed, but the check failed: changed on disk since it opened, by an update or tampering.
    case invalid
}

public struct SSHRequester: Equatable, Sendable {
    public var displayName: String
    public var via: String
    /// The programs between the app and the agent, outermost first ("git", "ssh"). Shells are left out.
    public var tools: [String]
    public var signature: SSHSignatureState = .unknown
    public var peerPath: String?
    public var appPath: String?
    public var appPID: Int32?
    public var trustKey: String
    public init(displayName: String, via: String, peerPath: String?, appPath: String?, appPID: Int32?, trustKey: String, tools: [String]? = nil) {
        self.displayName = displayName
        self.via = via
        self.tools = tools ?? [via]
        self.peerPath = peerPath
        self.appPath = appPath
        self.appPID = appPID
        self.trustKey = trustKey
    }
}

public enum SSHRequesterResolver {
    /// The first `.app` bundle walking from `pid` toward its parents, at most eight steps.
    /// Pid 0 and 1 stop the walk. A display name is the bundle's file name, or the peer name.
    public static func resolve(pid: Int32, peerPath: String?, peerName: String, lookup: (Int32) -> ProcessNode?) -> SSHRequester {
        var current = pid
        var appPath: String?
        var appPID: Int32?
        var names: [String] = []
        for _ in 0..<8 where current > 1 {
            guard let node = lookup(current) else { break }
            if let path = node.path, isTool(path) { names.append(URL(fileURLWithPath: path).lastPathComponent) }
            if let path = node.path, let bundle = hostBundle(in: path) {
                appPath = bundle
                appPID = node.pid
                break
            }
            current = node.parent
        }
        let trustKey = appPath.map { "path:\($0)" } ?? peerPath.map { "path:\($0)" } ?? "name:\(peerName)"
        let displayName = appPath.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? peerName
        return SSHRequester(displayName: displayName, via: peerName, peerPath: peerPath, appPath: appPath, appPID: appPID, trustKey: trustKey,
                            tools: chain(peerName: peerName, names: names))
    }

    private static let shells: Set<String> = ["login", "sh", "bash", "zsh", "fish", "dash", "tcsh", "csh", "ksh"]

    /// An app's own program lives in `Contents/MacOS`. A tool shipped inside one (Xcode's `git`) is still a tool.
    private static func isTool(_ path: String) -> Bool { !path.contains(".app/Contents/MacOS/") }

    /// `names` runs from the peer toward the app. The peer always stays, even when it is a shell.
    private static func chain(peerName: String, names: [String]) -> [String] {
        var out = [peerName]
        for name in names.dropFirst(names.first == peerName ? 1 : 0) where !shells.contains(name) && name != out.last { out.append(name) }
        return out.reversed()
    }

    /// The outermost `.app` that is not a helper. Cursor's plugin host lives inside
    /// `Cursor Helper (Plugin).app`, which itself lives inside `Cursor.app`.
    static func hostBundle(in path: String) -> String? {
        var built = ""
        var helper: String?
        for component in path.split(separator: "/") where !component.isEmpty {
            built += "/\(component)"
            guard component.hasSuffix(".app") else { continue }
            if component.range(of: "helper", options: .caseInsensitive) == nil { return built }
            helper = helper ?? built
        }
        return helper
    }
}

public enum SSHTrustKey {
    /// A signed bundle beats a path. An unsigned bundle keeps its own path so a copied app cannot inherit a grant.
    public static func make(bundleID: String?, teamID: String?, appPath: String?, peerPath: String?, peerName: String,
                            signature: SSHSignatureState = .verified) -> String {
        // Never matches permission given to the same app, or the same path, while its identity was known.
        if signature == .invalid { return "unverified:\(appPath ?? peerPath ?? peerName)" }
        if let bundleID, let teamID, !bundleID.isEmpty, !teamID.isEmpty {
            return "bundle:\(bundleID):\(teamID)"
        }
        if let appPath { return "path:\(appPath)" }
        if let peerPath { return "path:\(peerPath)" }
        return "name:\(peerName)"
    }
}

public struct SSHTrust: Equatable, Sendable, Identifiable {
    public var id: String { "\(trustKey)|\(keyID)|\(operation?.scopeID ?? "")" }
    public var trustKey: String
    public var keyID: String
    public var displayName: String
    public var keyName: String
    /// Nil lasts until `reset` (the vault locking).
    public var until: Date?
    /// Allow Once covers only the request that was reviewed. Nil covers everything this app signs with this key.
    public var operation: SSHOperation?
    public init(trustKey: String, keyID: String, displayName: String, keyName: String, until: Date?, operation: SSHOperation? = nil) {
        self.operation = operation
        self.trustKey = trustKey
        self.keyID = keyID
        self.displayName = displayName
        self.keyName = keyName
        self.until = until
    }
}

public struct SSHTrustStore: Sendable {
    public private(set) var entries: [SSHTrust] = []
    public init() {}

    public func allows(trustKey: String, keyID: String, operation: SSHOperation? = nil, now: Date) -> SSHTrust? {
        entries.first {
            $0.trustKey == trustKey && $0.keyID == keyID && ($0.operation == nil || $0.operation == operation)
                && ($0.until.map { $0 > now } ?? true)
        }
    }

    public var untilLock: [SSHTrust] { entries.filter { $0.until == nil } }

    public mutating func grant(_ trust: SSHTrust) {
        entries.removeAll { $0.id == trust.id }
        entries.append(trust)
    }

    public mutating func revoke(id: String) { entries.removeAll { $0.id == id } }
    public mutating func revoke(trustKey: String) { entries.removeAll { $0.trustKey == trustKey } }

    public mutating func expire(now: Date) {
        entries.removeAll { $0.until.map { $0 <= now } ?? false }
    }

    public mutating func reset() { entries.removeAll() }
}

public enum SSHChoice: Equatable, Sendable {
    case deny
    case allow(SSHGrant)
    case timedOut
    /// Permission given to another request, while this one waited, already covers it.
    case covered
}

public enum SSHGrant: String, Equatable, Sendable {
    case once
    case tenMinutes
    case untilLock
    /// Remember the app. Later signatures are allowed whenever the vault is unlocked, with no further prompt.
    case always
}

public enum SSHApprovalEmphasis {
    /// The first ask in an unlock leads with a short grant. A repeat ask leads with trust until lock.
    public static func leadsWithUntilLock(priorAsks: Int) -> Bool { priorAsks > 0 }
}

public struct SSHPrompt: Equatable, Sendable, Identifiable {
    public var id: UUID
    public var trustKey: String
    public var displayName: String
    public var via: String
    public var path: String?
    public var appPath: String?
    public var keyID: String
    public var keyName: String
    public var waitingCount: Int
    /// The vault was just unlocked for this signature, so allowing it needs no second Touch ID or password.
    public var confirmedByUnlock: Bool
    public var operation: SSHOperation?
    public var tools: [String]
    public var signature: SSHSignatureState
    /// An app whose signature can't be confirmed gets no permission that lasts.
    public var onceOnly: Bool { signature == .invalid }
    public init(id: UUID, trustKey: String, displayName: String, via: String, path: String?, keyID: String, keyName: String, appPath: String? = nil, waitingCount: Int = 1,
                confirmedByUnlock: Bool = false, operation: SSHOperation? = nil, tools: [String]? = nil, signature: SSHSignatureState = .verified) {
        self.operation = operation
        self.tools = tools ?? [via]
        self.signature = signature
        self.id = id
        self.trustKey = trustKey
        self.displayName = displayName
        self.via = via
        self.path = path
        self.appPath = appPath
        self.keyID = keyID
        self.keyName = keyName
        self.waitingCount = waitingCount
        self.confirmedByUnlock = confirmedByUnlock
    }
}

public actor SSHApprovalQueue {
    public static let timeout: Duration = .seconds(60)
    private struct Waiting {
        var prompt: SSHPrompt
        var deadline: ContinuousClock.Instant?
        var resume: CheckedContinuation<SSHChoice, Never>
    }
    private var order: [UUID] = []
    private var waiting: [UUID: Waiting] = [:]

    public init() {}

    public func snapshot() -> (current: SSHPrompt?, count: Int, deadline: ContinuousClock.Instant?) {
        let front = order.first.flatMap { waiting[$0] }
        return (front?.prompt, order.count, front?.deadline)
    }

    public func ask(_ prompt: SSHPrompt) async -> SSHChoice {
        await withCheckedContinuation { continuation in
            waiting[prompt.id] = Waiting(prompt: prompt, deadline: order.isEmpty ? .now.advanced(by: Self.timeout) : nil, resume: continuation)
            order.append(prompt.id)
        }
    }

    /// Another signature for the prompt already on screen. The card can show how many joined.
    public func noteJoined(_ id: UUID) {
        guard var item = waiting[id] else { return }
        item.prompt.waitingCount += 1
        waiting[id] = item
    }

    /// A decision belongs only to the card that was reviewed, including close and Escape.
    public func resolve(_ choice: SSHChoice, for id: UUID, now: ContinuousClock.Instant = .now) {
        guard order.first == id else { return }
        let expired = waiting[id]?.deadline.map { now >= $0 } ?? true
        resolveFront(expired ? .timedOut : choice, now: now)
    }

    public func resolveFront(_ choice: SSHChoice, now: ContinuousClock.Instant = .now) {
        guard let id = order.first, let item = waiting.removeValue(forKey: id) else { return }
        order.removeFirst()
        revealFront(now: now)
        // Resuming inline deadlocks: the waiter re-enters this actor before resolveFront returns.
        let resume = item.resume
        Task.detached { resume.resume(returning: choice) }
    }

    /// Answers every waiting prompt that `matches`, in front or not. The next one left gets its full time.
    public func settle(_ choice: SSHChoice, now: ContinuousClock.Instant = .now, where matches: @Sendable (SSHPrompt) -> Bool) {
        let settled = order.filter { id in waiting[id].map { matches($0.prompt) } ?? false }
        guard !settled.isEmpty else { return }
        order.removeAll { settled.contains($0) }
        let resumes = settled.compactMap { waiting.removeValue(forKey: $0)?.resume }
        revealFront(now: now)
        Task.detached { resumes.forEach { $0.resume(returning: choice) } }
    }

    /// The vault locked: every prompt still waiting is a denial.
    public func denyAll() {
        while !order.isEmpty { resolveFront(.deny) }
    }

    public func expire(now: ContinuousClock.Instant = .now) {
        guard let id = order.first, let deadline = waiting[id]?.deadline, now >= deadline else { return }
        resolveFront(.timedOut, now: now)
    }

    private func revealFront(now: ContinuousClock.Instant) {
        guard let id = order.first, var item = waiting[id] else { return }
        item.deadline = item.deadline ?? now.advanced(by: Self.timeout)
        waiting[id] = item
    }
}

public enum SSHAccessOutcome: String, Codable, Equatable, Sendable {
    case allowedOnce
    case allowedForTenMinutes
    case allowedUntilLock
    case allowlisted
    case denied
    case timedOut
    case locked
    case reusedTrust
}

/// Apps allowed to sign whenever the vault is unlocked. Membership survives lock and quit.
public struct SSHAllowlistEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: String { trustKey }
    public var trustKey: String
    public var displayName: String
    public init(trustKey: String, displayName: String) {
        self.trustKey = trustKey
        self.displayName = displayName
    }
}

public struct SSHAllowlist: Codable, Equatable, Sendable {
    public private(set) var entries: [SSHAllowlistEntry] = []
    public init() {}

    public func contains(_ trustKey: String) -> Bool { entries.contains { $0.trustKey == trustKey } }

    public mutating func add(_ entry: SSHAllowlistEntry) {
        entries.removeAll { $0.trustKey == entry.trustKey }
        entries.append(entry)
    }

    public mutating func remove(trustKey: String) { entries.removeAll { $0.trustKey == trustKey } }

    public static func load(from url: URL) -> SSHAllowlist {
        guard let data = try? Data(contentsOf: url), let list = try? JSONDecoder().decode(SSHAllowlist.self, from: data) else {
            return SSHAllowlist()
        }
        return list
    }

    public func save(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

public struct SSHAccessEvent: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var appName: String
    public var via: String
    public var path: String?
    public var keyName: String
    public var outcome: SSHAccessOutcome
    public var trustKey: String
    /// Missing in records from earlier versions and for requests that weren't recognized.
    public var operation: SSHOperationRecord?
    public init(id: UUID, date: Date, appName: String, via: String, path: String?, keyName: String, outcome: SSHAccessOutcome, trustKey: String = "",
                operation: SSHOperationRecord? = nil) {
        self.operation = operation
        self.id = id
        self.date = date
        self.appName = appName
        self.via = via
        self.path = path
        self.keyName = keyName
        self.outcome = outcome
        self.trustKey = trustKey
    }
}

public struct SSHAccessLog: Codable, Equatable, Sendable {
    public static let capacity = 200
    public private(set) var events: [SSHAccessEvent] = []
    public init() {}

    public mutating func append(_ event: SSHAccessEvent) {
        events.insert(event, at: 0)
        if events.count > Self.capacity { events.removeLast(events.count - Self.capacity) }
    }

    public mutating func clear() { events.removeAll() }

    /// Asks for this trust key at or after `since` (the current unlock), ignoring grants that were reused or refused because the vault was locked.
    public func priorAsks(trustKey: String, since: Date) -> Int {
        events.filter {
            $0.trustKey == trustKey && $0.date >= since && $0.outcome != .reusedTrust && $0.outcome != .locked && $0.outcome != .allowlisted
        }.count
    }

    public static func load(from url: URL) -> SSHAccessLog {
        guard let data = try? Data(contentsOf: url), let log = try? JSONDecoder().decode(SSHAccessLog.self, from: data) else {
            return SSHAccessLog()
        }
        return log
    }

    public func save(to url: URL) throws {
        let data = try JSONEncoder().encode(self)
        try data.write(to: url, options: .atomic)
    }
}

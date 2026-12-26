import Foundation
import Testing
@testable import SSHAgent

private let key = Data("public key".utf8)

private func login(user: Data = Data("git".utf8), service: String = "ssh-connection", method: String = "publickey",
                   key named: Data = key, hostKey: Data? = nil, trailing: Data = Data()) -> Data {
    var w = SSHWriter()
    w.string(Data(repeating: 7, count: 32)); w.uint8(50); w.string(user); w.string(service); w.string(method)
    w.uint8(1); w.string("ssh-ed25519"); w.string(named)
    if let hostKey { w.string(hostKey) }
    return w.data + trailing
}

private func sshsig(_ namespace: String, digest: Int = 64) -> Data {
    var w = SSHWriter()
    w.string(namespace); w.string(""); w.string("sha512"); w.string(Data(repeating: 1, count: digest))
    return Data("SSHSIG".utf8) + w.data
}

private func isUnrecognized(_ payload: Data) -> Bool {
    if case .unrecognized = SSHOperation(signing: payload, keyBlob: key) { true } else { false }
}

@Test func readsWhatASignatureIsFor() {
    #expect(SSHOperation(signing: login(), keyBlob: key) == .login(user: "git", hostKey: nil))
    let bound = SSHOperation(signing: login(user: Data("root".utf8), method: "publickey-hostbound-v00@openssh.com", hostKey: Data([1, 2])), keyBlob: key)
    #expect(bound == .login(user: "root", hostKey: Data([1, 2])))
    #expect(bound.hostKeyFingerprint?.hasPrefix("SHA256:") == true)
    #expect(SSHOperation(signing: sshsig("git"), keyBlob: key) == .git)
    #expect(SSHOperation(signing: sshsig("file"), keyBlob: key) == .data(namespace: "file"))
}

// Anything that only resembles a known request must not be described as one.
@Test func malformedRequestsAreNotRecognized() {
    #expect(isUnrecognized(Data()))
    #expect(isUnrecognized(Data("tree 1234".utf8)))
    #expect(isUnrecognized(login(trailing: Data([0]))))
    #expect(isUnrecognized(login(key: Data("another key".utf8))))
    #expect(isUnrecognized(login(service: "ssh-userauth")))
    #expect(isUnrecognized(login(method: "password")))
    #expect(isUnrecognized(login(method: "publickey-hostbound-v00@openssh.com")))
    #expect(isUnrecognized(login(user: Data([0xFF, 0xFE]))))
    #expect(isUnrecognized(sshsig("git", digest: 20)))
    #expect(isUnrecognized(sshsig("git") + Data([0])))
    for length in 0..<login().count { #expect(isUnrecognized(login().prefix(length))) }
    #expect(SSHOperation(signing: Data([1]), keyBlob: key) != SSHOperation(signing: Data([2]), keyBlob: key))
}

@Test func requestTextCannotDisguiseItself() {
    #expect(SSHOperation.readable("git") == "git")
    #expect(SSHOperation.readable("a\nb\u{202E}c") == "a\\u{a}b\\u{202e}c")
    #expect(SSHOperation.readable(String(repeating: "x", count: 500)).count == 65)
    let host = SSHOperation.login(user: "git", hostKey: Data([1])).scopeID
    #expect(SSHOperation.login(user: host, hostKey: nil).scopeID != host)
}

@Test func allowOnceCoversOnlyTheReviewedRequest() {
    var store = SSHTrustStore()
    let now = Date.now
    let git = SSHOperation.login(user: "git", hostKey: Data([1]))
    store.grant(SSHTrust(trustKey: "t", keyID: "k", displayName: "Terminal", keyName: "work", until: now.addingTimeInterval(15), operation: git))
    #expect(store.allows(trustKey: "t", keyID: "k", operation: git, now: now) != nil)
    #expect(store.allows(trustKey: "t", keyID: "k", operation: .login(user: "root", hostKey: Data([1])), now: now) == nil)
    #expect(store.allows(trustKey: "t", keyID: "k", operation: .login(user: "git", hostKey: Data([2])), now: now) == nil)
    #expect(store.allows(trustKey: "t", keyID: "k", operation: .git, now: now) == nil)
    store.grant(SSHTrust(trustKey: "t", keyID: "k", displayName: "Terminal", keyName: "work", until: nil))
    #expect(store.allows(trustKey: "t", keyID: "k", operation: .git, now: now) != nil)
}

@Test func aBroadGrantAnswersTheCardsItCovers() async {
    let queue = SSHApprovalQueue()
    func prompt(_ trustKey: String) -> SSHPrompt {
        SSHPrompt(id: UUID(), trustKey: trustKey, displayName: trustKey, via: "ssh", path: nil, keyID: "k", keyName: "work")
    }
    let prompts = [prompt("a"), prompt("b"), prompt("a")]
    var answers: [Task<SSHChoice, Never>] = []
    for (n, prompt) in prompts.enumerated() {
        answers.append(Task { await queue.ask(prompt) })
        while await queue.snapshot().count <= n { await Task.yield() }
    }
    let now = ContinuousClock.now
    await queue.settle(.covered, now: now) { $0.trustKey == "a" }
    #expect(await answers[0].value == .covered)
    #expect(await answers[2].value == .covered)
    let left = await queue.snapshot()
    #expect(left.current?.id == prompts[1].id && left.count == 1)
    #expect(left.deadline == now.advanced(by: SSHApprovalQueue.timeout))
    await queue.resolveFront(.deny)
    #expect(await answers[1].value == .deny)
}

@Test func namesTheToolsBetweenTheAppAndTheAgent() {
    func tools(_ paths: [String]) -> [String] {
        let nodes = paths.enumerated().map { ProcessNode(pid: Int32(100 + $0.offset), parent: Int32(101 + $0.offset), path: $0.element) }
        return SSHRequesterResolver.resolve(pid: 100, peerPath: paths[0], peerName: URL(fileURLWithPath: paths[0]).lastPathComponent) { pid in
            nodes.first { $0.pid == pid }
        }.tools
    }
    let terminal = "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"
    #expect(tools(["/usr/bin/ssh", "/opt/homebrew/bin/git", "/opt/homebrew/bin/git", "/bin/zsh", "/usr/bin/login", terminal]) == ["git", "ssh"])
    #expect(tools(["/usr/bin/ssh", "/Applications/Xcode.app/Contents/Developer/usr/bin/git"]) == ["git", "ssh"])
    #expect(tools(["/bin/zsh", terminal]) == ["zsh"])
}

@Test func anUnconfirmedAppNeverMatchesEarlierPermission() {
    func trustKey(_ state: SSHSignatureState, team: String?) -> String {
        SSHTrustKey.make(bundleID: "com.example.App", teamID: team, appPath: "/Applications/App.app", peerPath: nil, peerName: "ssh", signature: state)
    }
    let invalid = trustKey(.invalid, team: "TEAM")
    #expect(invalid != trustKey(.verified, team: "TEAM"))
    #expect(invalid != trustKey(.unknown, team: nil))
}

@Test func historyFromEarlierVersionsStillLoads() throws {
    let old = #"{"events":[{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","date":0,"appName":"Terminal","via":"ssh","keyName":"work","outcome":"denied","trustKey":"t"}]}"#
    let log = try JSONDecoder().decode(SSHAccessLog.self, from: Data(old.utf8))
    #expect(log.events.count == 1 && log.events[0].operation == nil)
    #expect(SSHOperation.login(user: "git", hostKey: nil).record == SSHOperationRecord(kind: "login", detail: "git"))
}

import AppKit
import Darwin
import SSHAgent

/// Typing a login into another app, through the bundled helper (Triwarden Auto-Type): only the helper holds
/// Accessibility, so Triwarden itself stays sandboxed. The helper starts on first use and quits with us.
enum AutoType {
    typealias Step = AutoTypeProtocol.Request.Step

    enum Outcome { case typed, needsPermission, failed }

    static var helperURL: URL { Bundle.main.bundleURL.appending(path: "Contents/Library/Helpers/Triwarden Auto-Type.app") }

    private static var socketPath: String {
        UnixSocketLocation.connectPath(kind: .autotype)
    }

    /// Types `steps` into the app `pid` (brought forward first). Without Accessibility for the helper yet, macOS's
    /// prompt is shown and the caller falls back to the clipboard.
    static func type(_ steps: [Step], into pid: pid_t) async -> Outcome {
        guard let reply = await send(.init(action: .type, pid: pid, steps: steps)) else { return .failed }
        switch reply.failure {
        case nil: return .typed
        case .permission:
            _ = await send(.init(action: .askPermission))
            return .needsPermission
        default: return .failed
        }
    }

    /// Whether the helper may type (Accessibility allowed); starts it to find out. nil when it doesn't answer.
    static func isAllowed() async -> Bool? {
        guard let reply = await send(.init(action: .status)), reply.failure == nil else { return nil }
        return reply.trusted
    }

    /// Shows macOS's Accessibility prompt for the helper.
    static func askPermission() async { _ = await send(.init(action: .askPermission)) }

    /// The title of the app's focused window; nil without Accessibility (nothing is asked for here).
    static func windowTitle(of pid: pid_t) async -> String? {
        guard let reply = await send(.init(action: .windowTitle, pid: pid)), reply.failure == nil else { return nil }
        return reply.title
    }

    // MARK: Talking to the helper

    private static func send(_ request: AutoTypeProtocol.Request) async -> AutoTypeProtocol.Response? {
        guard let body = try? JSONEncoder().encode(request) else { return nil }
        if let reply = await exchange(socketPath, body) { return reply }
        guard await launchHelper() else { return nil }
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(50))
            if let reply = await exchange(socketPath, body) { return reply }
        }
        return nil
    }

    private static func exchange(_ path: String, _ body: Data) async -> AutoTypeProtocol.Response? {
        await Task.detached {
            guard isSocketDirectoryOwnedByCurrentUser(path),
                  let fd = FramedSocketServer.connect(to: path) else { return nil }
            defer { close(fd) }
            guard isPeerOwnedByCurrentUser(fd),
                  FramedSocketServer.writeFrame(fd, body),
                  let data = FramedSocketServer.readFrame(fd) else { return nil }
            return try? JSONDecoder().decode(AutoTypeProtocol.Response.self, from: data)
        }.value
    }

    private static func isSocketDirectoryOwnedByCurrentUser(_ path: String) -> Bool {
        let dirPath = URL(fileURLWithPath: path).deletingLastPathComponent().path
        var info = stat()
        guard lstat(dirPath, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == getuid() else { return false }
        if UnixSocketLocation.isManaged(URL(fileURLWithPath: path)) {
            return (info.st_mode & 0o777) == 0o700
        }
        return true
    }

    private static func isPeerOwnedByCurrentUser(_ fd: Int32) -> Bool {
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        return getpeereid(fd, &peerUID, &peerGID) == 0 && peerUID == getuid()
    }

    @MainActor private static func launchHelper() async -> Bool {
        guard FileManager.default.fileExists(atPath: helperURL.path) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.arguments = ["--parent", String(ProcessInfo.processInfo.processIdentifier)]
        return (try? await NSWorkspace.shared.openApplication(at: helperURL, configuration: configuration)) != nil
    }
}

extension AppModel {
    /// Types into the app the palette was called from; if that can't happen (no permission yet, or the helper
    /// is missing), copies `fallback` instead and goes back there so it can be pasted.
    func autoType(_ steps: [AutoType.Step], into context: ForegroundContext, fallback: (value: String, label: String)?) {
        Task {
            await handFocus(to: context.pid)
            let outcome = await AutoType.type(steps, into: context.pid)
            noteActivity()
            guard outcome != .typed else { return }
            if let fallback { copy(fallback.value, label: fallback.label) }
            if outcome == .failed { returnToForeground() }
        }
    }

    /// Gives the keyboard back to the app being typed into before the helper types. Only the active app may hand
    /// activation on (the helper can't take it from us), and after one of our panels held the keyboard that app's
    /// window needs a moment to take it back; typing sooner lands nowhere (a beep).
    private func handFocus(to pid: pid_t) async {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return }
        // Our floating panels (the menu bar's, the palette's) step aside first.
        for window in NSApp.windows where window.isVisible && window is NSPanel { window.orderOut(nil) }
        if NSApp.isActive { NSApp.yieldActivation(to: app) }
        app.activate()
        for _ in 0..<40 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, !NSApp.isActive, NSApp.keyWindow == nil { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        try? await Task.sleep(for: .milliseconds(120)) // its window takes focus
    }
}

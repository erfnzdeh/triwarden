import AppKit
import Observation

/// Whether the vault window shows its item list and sidebar as standard macOS lists (AppKit tables and outlines)
/// instead of the app's own drawn ones.
///
/// The drawn lists carry the app's motion (groups folding like an accordion, rows slipping out), but VoiceOver can't
/// read them as a table: it never hears how many items there are, and it doesn't follow the arrow keys. The standard
/// lists read like Mail's message list and Finder's sidebar. So they come on by themselves when VoiceOver or Switch
/// Control starts (and go again when it stops), and anyone can keep them on, or turn them off, in Settings › General.
@MainActor @Observable
final class AssistiveTech {
    static let shared = AssistiveTech()

    /// VoiceOver or Switch Control is running right now.
    private(set) var assistiveTechRunning = false

    /// The user's own choice in Settings (stored under `Pref.systemLists`).
    var userPrefersSystemLists: Bool {
        didSet { UserDefaults.standard.set(userPrefersSystemLists, forKey: Pref.systemLists) }
    }

    /// The user turned the standard lists off while VoiceOver or Switch Control was running. Kept until the next time
    /// one of them starts, so the switch in Settings always does what it says.
    private var userOptedOut = false

    /// What the switch in Settings shows.
    var systemListsOn: Bool {
        get { (assistiveTechRunning && !userOptedOut) || userPrefersSystemLists }
        set {
            userPrefersSystemLists = newValue
            userOptedOut = !newValue && assistiveTechRunning
        }
    }

    /// `--native-lists` forces them on and `--drawn-lists` off (UI tests, comparing the two).
    private let forcedOn = CommandLine.arguments.contains("--native-lists")
    private let forcedOff = CommandLine.arguments.contains("--drawn-lists")

    /// Show the standard lists.
    var prefersNativeLists: Bool { !forcedOff && (forcedOn || systemListsOn) }

    @ObservationIgnored private var observers: [NSKeyValueObservation] = []

    private init() {
        userPrefersSystemLists = UserDefaults.standard.bool(forKey: Pref.systemLists)
        refresh()
        // Both are KVO-observable, so turning VoiceOver on (⌘F5) mid-session swaps the lists right away.
        let workspace = NSWorkspace.shared
        observers = [
            workspace.observe(\.isVoiceOverEnabled) { _, _ in Task { @MainActor in AssistiveTech.shared.refresh() } },
            workspace.observe(\.isSwitchControlEnabled) { _, _ in Task { @MainActor in AssistiveTech.shared.refresh() } },
        ]
    }

    /// A pending switch back to the drawn lists (see `refresh`).
    @ObservationIgnored private var pendingOff: Task<Void, Never>?

    private static var detected: Bool {
        NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled
    }

    /// On at once; off only once VoiceOver or Switch Control has stayed off for a moment. The lists swapping under a
    /// VoiceOver user is the worst outcome here, so a passing "off" (the flag can flicker while VoiceOver restarts or
    /// opens its own menus) must not do it.
    private func refresh() {
        if Self.detected {
            pendingOff?.cancel(); pendingOff = nil
            if !assistiveTechRunning { userOptedOut = false; assistiveTechRunning = true }  // a fresh start turns them back on
            return
        }
        guard assistiveTechRunning, pendingOff == nil else { return }
        pendingOff = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            pendingOff = nil
            if !Self.detected { assistiveTechRunning = false }
        }
    }
}

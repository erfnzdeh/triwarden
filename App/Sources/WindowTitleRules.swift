import AppKit
import SSHAgent
import SwiftUI

// Auto-type by window title: which logins a window's title names, and what ↵ types for them (docs/auto-type.md).

/// A login whose rule matched the front window's title.
struct WindowTitleMatch {
    /// Its place in the vault, never a copy of the item: nothing decrypted may outlive a lock here.
    let index: Int
    let rule: AutoTypeRule
}

extension AppModel {
    /// Off until the user turns it on. A login's own rules need it too: a shared login can be edited by others.
    static var matchesWindowTitles: Bool { UserDefaults.standard.bool(forKey: Pref.matchWindowTitle) }

    /// The rule for every login, when it has no mistakes.
    private static var generalTitleRule: AutoTypeRule? {
        try? AutoTypeRule(forEveryItem: UserDefaults.standard.string(forKey: Pref.windowTitleRule) ?? AutoTypeRule.suggested)
    }

    /// Asks the helper for the front window's title. The palette opens at once and the matching login moves to the top
    /// when the answer comes; one that takes too long is dropped, so rows don't move late. A web page picks its own
    /// title, so browsers are never asked.
    func readWindowTitle() {
        windowTitleRead?.cancel()
        windowTitleRead = nil
        guard !foregroundPinned, isUnlocked, Self.matchesWindowTitles, let context = foreground, !context.showsWebPages else { return }
        let pid = context.pid
        foreground?.title = nil
        foreground?.titlePending = true
        windowTitleRead = Task { [weak self] in
            let (answers, answer) = AsyncStream.makeStream(of: String?.self)
            let read = Task { answer.yield(await AutoType.windowTitle(of: pid)) }
            // Long enough for the helper to start.
            let deadline = Task { try? await Task.sleep(for: .milliseconds(2500)); answer.yield(nil) }
            var iterator = answers.makeAsyncIterator()
            let title = await iterator.next() ?? nil
            read.cancel()
            deadline.cancel()
            guard !Task.isCancelled, let self, foreground?.pid == pid else { return }
            foreground?.title = title
            foreground?.titlePending = false
        }
    }

    /// The logins the window's title names, the closest match first.
    func titleMatches(in context: ForegroundContext) -> [WindowTitleMatch] {
        guard let title = context.title, !title.isEmpty else { return [] }
        let items = items // observed on cache hits too
        let general = Self.generalTitleRule
        if let cached = titleMatchCache, cached.title == title, cached.general == general { return cached.matches }
        var found: [(match: WindowTitleMatch, length: Int)] = []
        for (index, item) in items.enumerated() where item.kind == .login && !item.isDeleted && !item.isArchived {
            guard let best = AutoTypeRule.best(title: title, own: item.autoTypeRules, general: general,
                                               value: item.windowTitleValue) else { continue }
            found.append((WindowTitleMatch(index: index, rule: best.rule), best.length))
        }
        // Equal matches keep the vault's order.
        found.sort { ($1.length, $0.match.index) < ($0.length, $1.match.index) }
        let matches = found.map(\.match)
        titleMatchCache = (title, general, matches)
        return matches
    }

    /// The rule that matched this login to the window it's about to be typed into.
    func titleRule(for item: VaultItem, in context: ForegroundContext) -> AutoTypeRule? {
        titleMatches(in: context).first { items[$0.index].id == item.id }?.rule
    }
}

extension AutoTypeRule.Problem {
    var message: String {
        switch self {
        case .missingArrow: String(localized: "Write the rule as: window => keys")
        case .emptyWindow: String(localized: "Say what to look for in the window's title")
        case .windowNamesNoItem: String(localized: "Name the login in the window part, for example with {name} or {host}")
        case .unknownPlaceholder(let text): String(localized: "Unknown placeholder: \(text)")
        case .noKeys: String(localized: "Say which keys to press")
        case .unknownKey(let text): String(localized: "Unknown key: \(text)")
        }
    }
}

/// Settings › Shortcuts: the rule for every login.
struct WindowTitleSettings: View {
    @AppStorage(Pref.matchWindowTitle) private var enabled = false
    @AppStorage(Pref.windowTitleRule) private var rule = AutoTypeRule.suggested

    private var problem: AutoTypeRule.Problem? {
        do throws(AutoTypeRule.Problem) { _ = try AutoTypeRule(forEveryItem: rule); return nil } catch { return error }
    }

    var body: some View {
        Section {
            Toggle("Match the window's title", isOn: $enabled)
                .onChange(of: enabled) { _, on in
                    // Without Accessibility the helper can't read titles, and nothing would ever match.
                    guard on else { return }
                    Task { if await AutoType.isAllowed() == false { await AutoType.askPermission() } }
                }
            if enabled {
                LabeledContent {
                    TextField("Rule", text: $rule, prompt: Text(verbatim: AutoTypeRule.suggested))
                        .labelsHidden()
                        .font(.system(size: 12, design: .monospaced))
                        .autocorrectionDisabled()
                } label: {
                    Text("Rule")
                    if let problem {
                        Text(verbatim: problem.message).font(.caption).foregroundStyle(.orange)
                    }
                }
            }
        } header: {
            Text("By window title")
        } footer: {
            Text("The login named in the front window's title comes first in the palette, and ↵ presses the rule's keys. With “@{name} => password enter”, a terminal titled “root@web-1” finds the login named web-1 and answers sudo. A login can have its own rule in a custom field named autotype.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

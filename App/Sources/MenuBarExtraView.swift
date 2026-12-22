import AppKit
import TriCrypto
import SwiftUI

/// The menu bar panel: search right here, your favorites, codes and recent items one click from the clipboard,
/// quick actions into the app, a fresh password, the SSH agent, and sync / Watchtower at a glance. Same cards, capsules and type as the main window.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.reduceTransparency) private var reduceTransparency
    @State private var query = ""
    @FocusState private var searching: Bool
    /// Footer state text: measured so it can slide in on hover without reflowing the row, and kept for trouble.
    @State private var footerHovering = false
    @State private var footerLabelWidth: CGFloat = 0

    private var footerLabelShown: Bool { footerHovering || model.hasSyncError || model.isSyncing }

    /// The account in focus (from the switcher) is open; with none in focus, any is.
    private var focusedOpen: Bool { model.focusedAccountID.map(model.isUnlocked) ?? true }

    var body: some View {
        VStack(spacing: 8) {
            if let pending = model.sshAgent.pending {
                SSHApprovalCard(prompt: pending, leadsWithUntilLock: model.sshAgent.pendingLeadsWithUntilLock) { choice in
                    model.sshAgent.choose(choice, promptID: pending.id)
                }
            }
            topRow
            Group {
                if model.hasOpenVault, focusedOpen {
                    if query.trimmingCharacters(in: .whitespaces).isEmpty {
                        PendingSavesCard()
                        FrontTabMatchPrompt()
                        SiteCard()
                        ShelfCard()
                        QuickActions()
                        GeneratorCard()
                        SSHRow()
                    } else {
                        SearchResults(query: query)
                    }
                } else if model.isSignedOut {
                    SignedOutCard()
                } else {
                    // Locked: unlock in the panel (account + password / PIN / Touch ID). Don't force the main window.
                    LockedCard()
                    // Making a new password never needs the vault: signing up somewhere shouldn't wait on an unlock.
                    GeneratorCard()
                }
            }
            .transition(.blurReplace)
            footer
        }
        .padding(10)
        .frame(width: 380)
        // Light: a soft grey wash over the system's near-white glass, so the white cards have something to stand on.
        .background(reduceTransparency
            ? (scheme == .dark ? Color(red: 0.13, green: 0.135, blue: 0.155) : Color(red: 0.94, green: 0.943, blue: 0.96))
            : Color.menuWash)
        .background { MenuBarPanelProbe().allowsHitTesting(false) }
        .onAppear { model.captureForeground() }
        .animation(.snappy(duration: 0.22), value: query.isEmpty)
        // Unlocking, locking and signing out swap whole cards; ease them rather than snap.
        .animation(.snappy(duration: 0.3), value: model.hasOpenVault)
        .animation(.snappy(duration: 0.3), value: focusedOpen)
        .animation(.snappy(duration: 0.3), value: model.isSignedOut)
    }

    @ViewBuilder private var topRow: some View {
        if model.hasOpenVault {
            HStack(spacing: 8) {
                searchField
                if model.accounts.count > 1 { AccountMenu() }
                if model.isUnlocked {
                    CircleButton(symbol: "lock", help: "Lock Vault") { model.lock(animated: true) }
                }
            }
            .transition(.opacity)
        } else if !model.accounts.isEmpty {
            // Locked: there is nothing to search yet, so the account switcher takes the row, centred.
            AccountMenu()
                .frame(maxWidth: .infinity)
                .transition(.scale(scale: 0.85).combined(with: .opacity))
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search vault", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($searching)
                .onSubmit {
                    // Return fills the top login into the app the panel was opened over, else copies its password.
                    guard let first = SearchResults.matches(model.focusedItems, query).first else { return }
                    if QuickCopy.canFill(first, model) { QuickCopy.fill(first, model) } else { QuickCopy.primary(first, model) }
                }
            if query.isEmpty {
                Button {
                    NSApp.keyWindow?.orderOut(nil) // the palette takes the panel's place
                    DispatchQueue.main.async { model.openPalette() }
                } label: {
                    ShortcutKeycaps(keys: (Shortcut.current(for: .palette) ?? .paletteDefault).parts)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(Text("Open the command palette"))
                .accessibilityLabel(Text("Open the command palette"))
            } else {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(Text("Clear"))
                .accessibilityLabel(Text("Clear"))
            }
        }
        .padding(.horizontal, 12).frame(height: 36)
        .background(Color.menuCard, in: .capsule)
        .overlay(Capsule().strokeBorder(searching ? Color.primary.opacity(0.3) : Color.menuEdge, lineWidth: searching ? 1.5 : 1))
        .animation(.easeOut(duration: 0.15), value: searching)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            // The dot carries the state for VoiceOver too: the word beside it is hidden until hover.
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                Circle().fill(model.isOnline ? Color.green : Color.secondary).frame(width: 7, height: 7)
                    .accessibilityElement()
                    .accessibilityLabel(Text(verbatim: statusSpoken))
                    .accessibilityAddTraits(.isStaticText)
            }
            // The state word only on hover: the dot already says it, and the row stays quiet the rest of the time.
            // Trouble (a sync error) always shows, hover or not.
            Text(verbatim: statusString)
            .accessibilityHidden(true)
            .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { footerLabelWidth = $0 }
            .opacity(footerLabelShown ? 1 : 0)
            .frame(width: footerLabelShown ? footerLabelWidth + 6 : 0, alignment: .leading)
            .clipped()
            .help(Text(verbatim: model.serverDisplayName))
            if model.isUnlocked {
                FooterButton(symbol: "arrow.triangle.2.circlepath", help: "Sync Now", spinning: model.isSyncing) {
                    Task { try? await model.refresh() }
                }
                .disabled(model.isSyncing)
            }
            Spacer()
            if model.secrets.activeGrantCount > 0 || !model.sshAgent.activeTrusts.isEmpty {
                FooterButton(symbol: "checkmark.shield", help: "Show Active Access") { model.revealAccessStatus() }
            }
            FooterButton(symbol: "macwindow", help: "Open Triwarden") { model.bringToFront() }
            FooterButton(symbol: "gearshape", help: "Settings…") { model.showSettings() }
            FooterButton(symbol: "power", help: "Quit Triwarden") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .padding(.horizontal, 6)
        .contentShape(.rect)
        .onHover { hovering in footerHovering = hovering }
        .animation(.easeOut(duration: 0.18), value: footerLabelShown)
    }

    private var statusString: String {
        if model.isSyncing { return String(localized: "Syncing…") }
        if model.hasSyncError { return String(localized: "Couldn't sync") }
        if let synced = model.lastSynced { return String(localized: "Synced \(synced.formatted(.relative(presentation: .named)))") }
        if model.isSignedOut { return String(localized: "Not signed in") }
        return model.hasOpenVault ? String(localized: "Offline · saved vault") : String(localized: "Locked")
    }

    /// What VoiceOver reads on the dot: the state word, "Offline" when the dot says so and the word doesn't, and the server.
    private var statusSpoken: String {
        let offlineWord = !model.isOnline && (model.lastSynced != nil || model.isSyncing || model.hasSyncError)
        return ([offlineWord ? String(localized: "Offline") : nil, statusString, model.serverDisplayName] as [String?])
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// A shortcut as keycaps, one per key (⇧ ⌘ Space), like the palette's hints; it brightens on hover.
private struct ShortcutKeycaps: View {
    let keys: [String]
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(verbatim: key)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(hovering ? .primary : .secondary)
                    .padding(.horizontal, key.count > 1 ? 6 : 0)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(Color.primary.opacity(scheme == .dark ? (hovering ? 0.16 : 0.10) : (hovering ? 0.10 : 0.06)),
                                in: .rect(cornerRadius: 5, style: .continuous))
                    .fixedSize()
            }
        }
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// What a click copies (or fills), and how the panel says so.
enum QuickCopy {
    /// A login, and an app or page to type it into.
    @MainActor static func canFill(_ item: VaultItem, _ model: AppModel) -> Bool {
        model.foreground != nil && item.kind == .login && (item.username != nil || item.password != nil)
    }

    /// Closes the panel and types the login into the app it was opened over.
    @MainActor static func fill(_ item: VaultItem, _ model: AppModel) {
        guard let context = model.foreground else { return }
        NSApp.keyWindow?.orderOut(nil)
        model.fillLogin(item, into: context)
    }

    /// The most useful secret: the password, else the code, else the username.
    @MainActor static func primary(_ item: VaultItem, _ model: AppModel) {
        if item.password != nil { model.copyPassword(item) }
        else if let totp = item.totp { model.guarded(item) { model.copy(totp.code(), label: String(localized: "Code")) } }
        else if let username = item.username { model.copy(username, label: String(localized: "Username")) }
    }
}

/// A card on the panel: the window's raised surface.
private struct PanelCard<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.menuCard, in: .rect(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.menuEdge))
            .shadow(color: .menuShadow, radius: 5, y: 1)
    }
}

private struct CircleButton: View {
    let symbol: String
    let help: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .frame(width: 36, height: 36)
                .background(Color.menuCard, in: .circle)
                .overlay(Circle().strokeBorder(Color.menuEdge))
        }
        .buttonStyle(.hover)
        .help(Text(help))
        .accessibilityLabel(Text(help))
    }
}

private struct FooterButton: View {
    @Environment(\.reduceMotion) private var reduceMotion
    let symbol: String
    let help: LocalizedStringKey
    var spinning = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                .symbolEffect(.rotate, isActive: spinning && Motion.plays && !reduceMotion)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.hover)
        .foregroundStyle(.secondary)
        .help(Text(help))
        .accessibilityLabel(Text(help))
    }
}

/// A small icon button that copies, and flashes a check.
private struct CopyIcon: View {
    let symbol: String
    let help: LocalizedStringKey
    let action: () -> Void
    @State private var done = false

    var body: some View {
        Button {
            action()
            withAnimation(.snappy) { done = true }
            Task { try? await Task.sleep(for: .seconds(1.2)); withAnimation(.snappy) { done = false } }
        } label: {
            Image(systemName: done ? "checkmark" : symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(done ? Color.primary : .secondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(0.06), in: .circle)
        }
        .buttonStyle(.hover)
        .help(Text(help))
        .accessibilityLabel(Text(help))
    }
}


/// The logins for the page (or app) the panel was opened over; a click types it in there.
/// Logins the browser extension caught, waiting for Save or Not Now. Opening the panel is when you see them.
private struct PendingSavesCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let saves = Array(model.cli.pendingSaves.reversed())
        if !saves.isEmpty {
            PanelCard(padding: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("From your browser")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.top, 2)
                    ForEach(saves) { save in
                        HStack(spacing: 8) {
                            Image(systemName: save.isUpdate ? "key.horizontal" : "key.fill")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: save.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                Text(verbatim: save.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            Button("Not Now") { Task { await model.cli.answerSave(save.id, save: false) } }
                                .buttonStyle(.appSecondarySmall)
                            Button(save.isUpdate ? String(localized: "Update") : String(localized: "Save")) { Task { await model.cli.answerSave(save.id, save: true) } }
                                .buttonStyle(.appPrimarySmall)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                    }
                }
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }
}

private struct SiteCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let context = model.foreground {
            let focus = model.focusedAccountID
            let items = context.items(in: model).filter { focus == nil || $0.accountId == focus }
            if !items.isEmpty {
                PanelCard(padding: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            if let icon = NSRunningApplication(processIdentifier: context.pid)?.icon {
                                Image(nsImage: icon).resizable().frame(width: 14, height: 14).accessibilityHidden(true)
                            }
                            Text(context.host != nil ? "On \(context.label)" : "For \(context.label)")
                                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            Spacer()
                            Text("Click to fill").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8).padding(.top, 2)
                        VStack(spacing: 0) {
                            ForEach(items) { item in
                                QuickRow(item: item, fillsOnClick: true)
                            }
                        }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

/// Favorites, codes and recently changed items, a tab each; a click copies, hover shows the rest.
private struct ShelfCard: View {
    enum Tab: Hashable { case favorites, codes, recent }
    @Environment(AppModel.self) private var model
    @AppStorage("menuBarShelf") private var tabRaw = "codes"

    private var tab: Binding<Tab> {
        Binding(get: { switch tabRaw { case "favorites": .favorites; case "recent": .recent; default: .codes } },
                set: { tabRaw = switch $0 { case .favorites: "favorites"; case .recent: "recent"; case .codes: "codes" } })
    }

    private var items: [VaultItem] {
        let live = model.focusedItems.filter { !$0.isDeleted && !$0.isArchived }
        switch tab.wrappedValue {
        case .favorites: return Array(live.filter(\.favorite).prefix(6))
        case .codes: return Array(live.filter { $0.totp != nil }.prefix(6))
        case .recent: return Array(live.sorted { ($0.revised ?? .distantPast) > ($1.revised ?? .distantPast) }.prefix(6))
        }
    }

    var body: some View {
        PanelCard(padding: 8) {
            VStack(spacing: 6) {
                AppSegmented(options: [(Tab.favorites, LocalizedStringKey("Favorites")), (.codes, "Codes"), (.recent, "Recent")],
                             selection: tab)
                    .accessibilityLabel(Text("Items"))
                if items.isEmpty {
                    Text(tab.wrappedValue == .favorites ? "Star items to keep them here." : tab.wrappedValue == .codes
                         ? "Add a code secret to a login to see it here." : "Nothing yet.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 64)
                } else {
                    VStack(spacing: 0) {
                        ForEach(items) { item in
                            QuickRow(item: item, preferCode: tab.wrappedValue == .codes)
                        }
                    }
                }
            }
        }
        .animation(.snappy(duration: 0.2), value: tabRaw)
    }
}

/// One item: icon and name; its code when it has one; copy buttons on hover. A click copies the main thing.
private struct QuickRow: View {
    @Environment(AppModel.self) private var model
    let item: VaultItem
    var preferCode = false
    /// A click types the login into the app the panel was opened over (the site card), rather than copying.
    var fillsOnClick = false
    @State private var hovering = false
    /// Keyboard focus on the row reveals its buttons, as hover does. The row is one Tab stop; its buttons stay off
    /// the Tab loop (Return does the click, VoiceOver gets each button as an action).
    @FocusState private var focused: Bool
    private var revealed: Bool { hovering || focused }

    var body: some View {
        HStack(spacing: 10) {
            ItemIcon(item: item, size: 30)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if let username = item.username, !preferCode || item.totp == nil {
                    Text(verbatim: username).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if revealed {
                HStack(spacing: 4) {
                    if QuickCopy.canFill(item, model), !fillsOnClick, let context = model.foreground {
                        CopyIcon(symbol: "keyboard", help: "Fill into \(context.app)") { QuickCopy.fill(item, model) }
                            .focusable(false)
                    }
                    if let username = item.username {
                        CopyIcon(symbol: "person", help: "Copy Username") { model.copy(username, label: String(localized: "Username")) }
                            .focusable(false)
                    }
                    if item.password != nil {
                        CopyIcon(symbol: "key", help: "Copy Password") { model.copyPassword(item) }
                            .focusable(false)
                    }
                    if let host = item.host, let url = URL(string: "https://\(host)") {
                        CopyIcon(symbol: "arrow.up.right", help: "Open Website") { NSWorkspace.shared.open(url) }
                            .focusable(false)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
            if let totp = item.totp {
                Button { model.guarded(item) { model.copy(totp.code(), label: String(localized: "Code")) } } label: {
                    // On the app's shared clock: only the code and ring refresh, never the list around them.
                    HStack(spacing: 8) {
                        LiveOTPCode(totp: totp, size: 14)
                        LiveCountdownRing(totp: totp, size: 22).accessibilityHidden(true)
                    }
                    .fixedSize() // the code keeps its width; the name truncates instead
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(Text("Copy code"))
                .accessibilityLabel(Text("Copy code"))
                .focusable(false)
            }
        }
        .padding(.horizontal, 8).frame(height: 44)
        .background(revealed ? Color.primary.opacity(0.05) : .clear, in: .rect(cornerRadius: 11, style: .continuous))
        .contentShape(.rect)
        .onTapGesture(perform: activate)
        .onHover { inside in withAnimation(.snappy(duration: 0.15)) { hovering = inside } }
        .pointerStyle(.link)
        // Reachable by Tab (with Keyboard navigation on; a click never focuses it); Return or Space does what a click
        // does. The ring follows the row's rounded shape.
        .contentShape(.focusEffect, .rect(cornerRadius: 11, style: .continuous))
        .focusable(interactions: .activate)
        .focused($focused)
        .onKeyPress(keys: [.return, .space]) { _ in activate(); return .handled }
        .animation(.snappy(duration: 0.15), value: focused)
        .appContextMenu(model.itemContextActions(item))
        // One element for VoiceOver: activating it does the click; the hover buttons are its actions.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
        .accessibilityHint(Text(hint))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, activate)
        .accessibilityActions {
            if QuickCopy.canFill(item, model), !fillsOnClick, let context = model.foreground {
                Button("Fill into \(context.app)") { QuickCopy.fill(item, model) }
            }
            if let username = item.username {
                Button("Copy Username") { model.copy(username, label: String(localized: "Username")) }
            }
            if item.password != nil {
                Button("Copy Password") { model.copyPassword(item) }
            }
            if let totp = item.totp {
                Button("Copy code") { model.guarded(item) { model.copy(totp.code(), label: String(localized: "Code")) } }
            }
            if let host = item.host, let url = URL(string: "https://\(host)") {
                Button("Open Website") { NSWorkspace.shared.open(url) }
            }
        }
    }

    /// "GitHub, alexchen, code 2 6 2 8 4 3": all in the label, since VoiceOver on macOS reads a value before the
    /// name. The code is spelled out digit by digit and read from the shared clock, so it's never an expired one.
    /// ponytail: a code row so redraws once a second, not only its code; fine for the panel's handful of rows.
    private var spokenLabel: Text {
        var label = Text(verbatim: item.name)
        if let username = item.username { label = label + Text(verbatim: ", \(username)") }
        if let totp = item.totp {
            let code = totp.code(at: Date(timeIntervalSince1970: TimeInterval(OTPClock.shared.second)))
            label = label + Text(verbatim: ", ") + Text("Code") + Text(verbatim: " ") + Text(verbatim: code).speechSpellsOutCharacters()
        }
        return label
    }

    /// What a click (or Return, or VoiceOver's activate) does.
    private func activate() {
        if fillsOnClick, QuickCopy.canFill(item, model) {
            QuickCopy.fill(item, model)
        } else if preferCode, let totp = item.totp {
            model.guarded(item) { model.copy(totp.code(), label: String(localized: "Code")) }
        } else {
            QuickCopy.primary(item, model)
        }
    }

    private var hint: LocalizedStringKey {
        if fillsOnClick, QuickCopy.canFill(item, model), let context = model.foreground { return "Fills the login into \(context.app)" }
        if preferCode, item.totp != nil { return "Copies the code" }
        if item.password != nil { return "Copies the password" }
        if item.totp != nil { return "Copies the code" }
        if item.username != nil { return "Copies the username" }
        return ""
    }
}

/// Typing in the panel's search: the best matches, each a click from the clipboard.
private struct SearchResults: View {
    @Environment(AppModel.self) private var model
    let query: String

    /// Ranked like the command palette (name, word, website, username, then loose matches).
    static func matches(_ items: [VaultItem], _ query: String) -> [VaultItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return Array(PaletteRank.rank(items.filter { !$0.isDeleted && !$0.isArchived }, q, recents: PaletteRecents.ids).prefix(8))
    }

    var body: some View {
        let results = Self.matches(model.focusedItems, query)
        PanelCard(padding: 8) {
            if results.isEmpty {
                Text("No results").font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 64)
            } else {
                VStack(spacing: 0) {
                    ForEach(results) { QuickRow(item: $0) }
                    Text(model.foreground != nil && results.first.map { QuickCopy.canFill($0, model) } == true
                         ? "Return fills the first login · hover for more" : "Return copies the first password · hover for more")
                        .font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 6)
                }
            }
        }
        .transition(.opacity)
    }
}

/// Into the app, straight to the thing: new login, new Send, the generator, Watchtower.
private struct QuickActions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            tile("plus", "New Login") {
                model.bringToFront()
                model.beginEditing(EditRequest(mode: .create(.login)))
            }
            tile("paperplane", "New Send") {
                model.bringToFront()
                model.composeNewSend()
            }
            tile("clock.badge.checkmark", "Codes") {
                model.bringToFront()
                model.requestedSection = .codes
            }
            tile("checkmark.shield", "Watchtower", badge: model.watchtowerIssueCount) {
                model.bringToFront()
                model.requestedSection = .watchtower
            }
        }
    }

    private func tile(_ symbol: String, _ title: LocalizedStringKey, badge: Int = 0, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(.primary)
                    .frame(height: 18)
                    // The label says it all; and a "checkmark…" symbol made VoiceOver call the tile "selected".
                    .accessibilityHidden(true)
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 {
                            Text(verbatim: "\(badge)").font(.system(size: 10, weight: .bold)).foregroundStyle(.black) // black on orange reads at about 10:1; white was 2:1
                                .padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15)
                                // sRGB, not .orange: the system colour picks up the panel's vibrancy and reads translucent.
                                .background(Color(.sRGB, red: 1, green: 0.584, blue: 0, opacity: 1), in: .capsule)
                                .fixedSize() // its own width: laid out in the icon's, "56" came out as "5…"
                                .offset(x: 12, y: -7)
                        }
                    }
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity).frame(height: 58)
            .background(Color.menuCard, in: .rect(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.menuEdge))
            .shadow(color: .menuShadow, radius: 5, y: 1)
        }
        .buttonStyle(.hover(cornerRadius: 14))
        // "Watchtower, 1 issue": the count in the label, since VoiceOver on macOS reads a value before the name.
        .accessibilityLabel(badge > 0 ? Text(title) + Text(verbatim: ", ") + Text("^[\(badge) issue](inflect: true)") : Text(title))
    }
}

/// A fresh password, passphrase or PIN: switch the kind, regenerate, copy. Works while the vault is locked (nothing
/// here touches the vault). The dice opens the same generator popover as a password field, with every option; both
/// share the saved settings and the kind, so what you tune there is what this card makes. SSH keys stay on the
/// Generator page, where there is room to show the public key and save the pair.
private struct GeneratorCard: View {
    @Environment(AppModel.self) private var model
    @AppStorage("generatorMode") private var storedMode = GeneratorView.Mode.password.rawValue
    @AppStorage("generator") private var storedPassword = Data()
    @AppStorage("passphraseGenerator") private var storedPassphrase = Data()
    @AppStorage("pinGenerator") private var storedPIN = Data()
    @State private var value = ""
    @State private var showGenerator = false

    private static let kinds: [GeneratorView.Mode] = [.password, .passphrase, .pin]
    /// Username and SSH key (chosen on the page) show as Password here.
    private var kind: GeneratorView.Mode {
        let mode = GeneratorView.Mode(rawValue: storedMode) ?? .password
        return Self.kinds.contains(mode) ? mode : .password
    }
    private var password: PasswordGenerator {
        (try? JSONDecoder().decode(PasswordGenerator.self, from: storedPassword)) ?? PasswordGenerator()
    }
    private var phrase: PassphraseGenerator {
        (try? JSONDecoder().decode(PassphraseGenerator.self, from: storedPassphrase)) ?? PassphraseGenerator()
    }
    private var pin: PINGenerator {
        (try? JSONDecoder().decode(PINGenerator.self, from: storedPIN)) ?? PINGenerator()
    }

    var body: some View {
        PanelCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("Generator").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Button { showGenerator = true } label: {
                        Image(systemName: "dice").font(.system(size: 12, weight: .medium))
                            .foregroundStyle(showGenerator ? Color.primary : .secondary)
                            .frame(width: 28, height: 28)
                            .background(Color.primary.opacity(showGenerator ? 0.12 : 0.06), in: .circle)
                    }
                    .buttonStyle(.hover)
                    .help(Text("Generator options: length, characters and more"))
                    .accessibilityLabel(Text("Generator options"))
                    .popover(isPresented: $showGenerator, arrowEdge: .trailing) {
                        GeneratorView(modes: Self.kinds, compact: true) { generated in
                            withAnimation(.snappy) { value = generated }
                            showGenerator = false
                        }
                    }
                }
                // Its own row: three kinds side by side need the card's full width (and longer words in other languages).
                AppSegmented(options: Self.kinds.map { ($0, $0.title) },
                             selection: Binding(get: { kind }, set: { storedMode = $0.rawValue }))
                    .accessibilityLabel(Text("Generator"))
                    .controlSize(.small)
                ColoredSecret(value: value, separator: kind == .passphrase ? phrase.separator : nil)
                    .font(.system(size: 13, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Name first: VoiceOver on macOS reads a value before the name.
                    .accessibilityLabel(generatedName + Text(verbatim: ", \(value)"))
                    .accessibilityAddTraits(.isStaticText)
                HStack(spacing: 6) {
                    if kind == .pin {
                        Text("\(value.count) digits").font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        StrengthMeter(bits: kind == .passphrase ? phrase.entropyBits : password.entropyBits)
                    }
                    Spacer(minLength: 8)
                    CopyIcon(symbol: "arrow.clockwise", help: regenerateHelp) { regenerate() }
                    CopyIcon(symbol: "doc.on.doc", help: copyHelp) {
                        model.copy(value, label: GeneratorView.copyLabel(kind: kind.rawValue))
                    }
                }
            }
        }
        .onAppear(perform: regenerate)
        .onChange(of: storedMode) { regenerate() }
        // Options changed in the popover (or the Generator page): follow them.
        .onChange(of: storedPassword) { if kind == .password { regenerate() } }
        .onChange(of: storedPassphrase) { if kind == .passphrase { regenerate() } }
        .onChange(of: storedPIN) { if kind == .pin { regenerate() } }
    }

    private var generatedName: Text {
        switch kind {
        case .passphrase: Text("Generated passphrase")
        case .pin: Text("Generated PIN")
        default: Text("Generated password")
        }
    }
    private var regenerateHelp: LocalizedStringKey {
        switch kind {
        case .passphrase: "Regenerate passphrase"
        case .pin: "Regenerate PIN"
        default: "Regenerate password"
        }
    }
    private var copyHelp: LocalizedStringKey {
        switch kind {
        case .passphrase: "Copy generated passphrase"
        case .pin: "Copy generated PIN"
        default: "Copy generated password"
        }
    }

    private func regenerate() {
        withAnimation(.snappy) {
            switch kind {
            case .passphrase: value = phrase.generate()
            case .pin: value = pin.generate()
            default: value = password.generate()
            }
        }
    }
}

/// SSH agent status: on or off, how many keys, the last request.
private struct SSHRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let agent = model.sshAgent!
        let keys = model.items.filter { $0.kind == .sshKey && !$0.isDeleted && !$0.isArchived }.count
        if agent.isRunning || keys > 0 {
            PanelCard(padding: 12) {
                HStack(spacing: 10) {
                        // Plain glyph, no tile: the panel's other rows don't decorate their icons either.
                        Image(systemName: "terminal").font(.system(size: 14, weight: .medium))
                            .accessibilityHidden(true)
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("SSH agent").font(.system(size: 13, weight: .semibold))
                            Group {
                                if !agent.isRunning {
                                    Text("Off · ^[\(keys) key](inflect: true) in the vault")
                                } else if let last = agent.recent.first {
                                    Text("^[\(keys) key](inflect: true) · \(last.program) used \(last.key) \(last.date.formatted(.relative(presentation: .named)))")
                                } else {
                                    Text("^[\(keys) key](inflect: true) ready")
                                }
                            }
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        // Compact outlined badge, monochrome; only the dot carries state colour (as in the footer).
                        HStack(spacing: 4) {
                            Circle().fill(agent.isRunning ? Color.green : Color.secondary.opacity(0.5)).frame(width: 5, height: 5)
                            Text(agent.isRunning ? "On" : "Off").font(.system(size: 10, weight: .medium))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7).frame(height: 18)
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
                }
            }
        }
    }
}

/// Vault locked: show whose vault this is, and unlock here (master password, PIN or Touch ID).
/// Stays in the menu bar on success — the main window is only a secondary path (footer Open Triwarden).
private struct LockedCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var password = ""
    /// With a PIN set, the field asks for it; this switches to the master password instead.
    @State private var usePassword = false
    /// The identity badge shows the server while hovered, the email otherwise.
    @State private var hoveringIdentity = false
    /// Asks the password field to take the keyboard. A plain flag, because a FocusState that no view is
    /// attached to with `.focused(_:)` ignores every write, so the request never reached the field.
    @State private var focused = false

    /// Account unlock should hit: a focused locked account, else AppModel.unlockTarget (covers single-account
    /// and All accounts, where focusedAccountID is nil).
    private var account: SavedAccount? {
        if let id = model.focusedAccountID,
           let focused = model.accounts.first(where: { $0.id == id }),
           !model.isUnlocked(id) {
            return focused
        }
        return model.unlockTarget
    }

    private var hasPIN: Bool { account.map { model.isPINEnabled($0.id) } ?? false }
    private var pinMode: Bool { hasPIN && !usePassword }

    var body: some View {
        PanelCard(padding: 12) {
            if let account {
                VStack(spacing: 10) {
                    // Whose vault, centred: no avatar (the panel is one account's). The lock and email sit in one
                    // badge; hovering it swaps the email for the server, so the panel stays one line tall.
                    VStack(spacing: 6) {
                        Text("Vault locked").font(.system(size: 13, weight: .semibold))
                        identityBadge(account)
                    }
                    .frame(maxWidth: .infinity)

                    UnlockCapsuleField(pinMode: pinMode, password: $password, focused: $focused, submit: submit)

                    // Under the field: what's happening, centred. The PIN switch keeps the trailing edge.
                    ZStack {
                        Group {
                            if let message = model.errorMessage {
                                Text(verbatim: message)
                                    .foregroundStyle(scheme == .dark
                                        ? Color(red: 1, green: 0.55, blue: 0.55)
                                        : Color(red: 0.8, green: 0.2, blue: 0.2))
                            } else if model.isBusy {
                                Text("Unlocking…").foregroundStyle(.secondary)
                            } else if password.isEmpty, model.touchIDEnabled {
                                // Nothing typed: just the quiet fingerprint, centred under the field.
                                touchIDButton
                            } else {
                                // The return hint and the fingerprint as one centred group.
                                HStack(spacing: 8) {
                                    UnlockReturnHint(hasInput: !password.isEmpty)
                                    if model.touchIDEnabled { touchIDButton }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)
                        if hasPIN {
                            HStack {
                                Spacer(minLength: 0)
                                pinSwitch
                            }
                        }
                    }
                    .frame(minHeight: 24)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .animation(.easeOut(duration: 0.2), value: model.errorMessage)
                    .animation(.easeOut(duration: 0.2), value: model.isBusy)
                }
                .onAppear {
                    // Keep AppModel's unlock target on the account this card shows (password / PIN / Touch ID share it).
                    if model.unlockTargetID != account.id { model.unlockTargetID = account.id }
                    focused = true
                }
                .onChange(of: account.id) { _, id in
                    model.unlockTargetID = id
                    password = ""
                    usePassword = false
                    model.errorMessage = nil
                    focused = true
                }
                .onChange(of: model.errorMessage) { _, message in
                    guard message != nil else { return }
                    password = ""
                    Task { @MainActor in focused = true }
                }
                .onChange(of: password) { _, typed in
                    if !typed.isEmpty, model.errorMessage != nil { model.errorMessage = nil }
                }
            } else {
                // Signed-in state without a resolvable account shouldn't happen; keep a quiet fallback.
                VStack(spacing: 10) {
                    Image(systemName: "lock.fill").font(.system(size: 20)).foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 12, style: .continuous))
                    Text("Vault locked").font(.system(size: 14, weight: .semibold))
                    Button("Open Triwarden") { model.bringToFront() }
                        .buttonStyle(.appPrimarySmall)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
        }
    }

    /// The lock and the account, one quiet badge: email at rest, server on hover. The badge is as wide as the text
    /// it shows — no held-open space — and the swap cross-fades.
    private func identityBadge(_ account: SavedAccount) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "lock.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            Text(verbatim: hoveringIdentity ? account.serverSummary : account.email)
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
                .contentTransition(.opacity)
        }
        .padding(.horizontal, 8).frame(height: 20)
        .background(Color.primary.opacity(0.07), in: .capsule)
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
        .contentShape(.capsule)
        .onHover { hoveringIdentity = $0 }
        .animation(.easeOut(duration: 0.16), value: hoveringIdentity)
        .help(Text(verbatim: "\(account.email) · \(account.serverSummary)"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(account.email), \(account.serverSummary)"))
    }

    /// The quiet fingerprint under the field: names itself on hover, and stays out of the way of an error or a
    /// running unlock (the status line has that spot then).
    private var touchIDButton: some View {
        Button { Task { await model.unlockWithTouchID() } } label: {
            Image(systemName: model.quickUnlock.symbol).font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(0.07), in: .circle)
        }
        .buttonStyle(.hover)
        .disabled(model.isBusy)
        .help(Text("Unlock with \(model.quickUnlock.name)"))
        .accessibilityLabel(Text("Unlock with \(model.quickUnlock.name)"))
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }

    private var pinSwitch: some View {
        Button(pinMode ? "Use master password" : "Use PIN") {
            usePassword.toggle()
            password = ""
            model.errorMessage = nil
            focused = true
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .pointerStyle(.link)
    }

    private func submit() {
        guard let account, !password.isEmpty, !model.isBusy else { return }
        let typed = password
        let id = account.id
        Task {
            if pinMode { await model.unlockWithPIN(typed, accountId: id) }
            else { await model.unlock(password: typed, accountId: id) }
        }
    }
}

/// No account on this Mac: there's nothing to unlock, so the panel asks for a sign-in instead.
private struct SignedOutCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        PanelCard {
            VStack(spacing: 10) {
                Image(systemName: "person.crop.circle").font(.system(size: 20)).foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 12, style: .continuous))
                Text("Not signed in").font(.system(size: 14, weight: .semibold))
                Text("Sign in to Triwarden to search your vault")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Log in…") { model.bringToFront() }
                    .buttonStyle(.appPrimarySmall)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }
}

/// Which account the panel shows: its avatar (or the accounts together) as a round button; the menu switches, like
/// the vault window's account switcher (the two stay in step).
private struct AccountMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let focused = model.focusedAccountID.flatMap { id in model.accounts.first { $0.id == id } }
        Menu {
            Button {
                model.accountFocus = nil
            } label: {
                if focused == nil { Label("All accounts", systemImage: "checkmark") } else { Text("All accounts") }
            }
            Divider()
            ForEach(model.accounts) { account in
                let title = model.isUnlocked(account.id) ? account.email : String(localized: "\(account.email) — Locked")
                Button {
                    model.accountFocus = account.id
                } label: {
                    if focused?.id == account.id { Label(title, systemImage: "checkmark") } else { Text(verbatim: title) }
                }
            }
            Divider()
            Button("Add Account…") {
                NSApp.keyWindow?.orderOut(nil)
                model.beginAddAccount()
                model.bringToFront()
            }
        } label: {
            Group {
                if let focused {
                    // No lock badge: the locked card below already says it, in words.
                    AccountAvatar(account: focused, size: 26)
                } else {
                    AccountAvatarStack(accounts: model.accounts, size: 20)
                }
            }
            .frame(minWidth: 36, minHeight: 36)
            .padding(.horizontal, focused == nil ? 6 : 0)
            .background(Color.menuCard, in: .capsule)
            .overlay(Capsule().strokeBorder(Color.menuEdge))
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Text(focused?.email ?? String(localized: "All accounts")))
        .accessibilityLabel(Text("Accounts"))
        .accessibilityValue(Text(verbatim: focused?.email ?? String(localized: "All accounts")))
    }
}

/// Menu bar glyph: a compact vault dial. A fine bezel and three rings share their opening at six o'clock, below the
/// keyhole. It remains legible at menu-bar size without the visual noise of the full application icon. A template image.
/// `pending` adds a filled mark at the top trailing while an SSH signature is waiting.
enum MenuBarGlyph {
    static func image(pending: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let c = NSPoint(x: rect.midX, y: rect.midY)
            NSColor.black.set()
            let rim = NSBezierPath(ovalIn: NSRect(x: c.x - 7.75, y: c.y - 7.75, width: 15.5, height: 15.5))
            rim.lineWidth = 1.1
            rim.stroke()
            // AppKit measures angles from the right, counter-clockwise: -90° is six o'clock. The rings and keyhole
            // therefore all resolve on one vertical axis, like the application icon's dial just before it opens.
            let width: CGFloat = 1.1, gap: CGFloat = 1.65, notch: CGFloat = -90
            for r: CGFloat in [5.6, 4.0, 2.45] {
                let half = asin((gap + width) / 2 / r) * 180 / .pi
                let ring = NSBezierPath()
                ring.appendArc(withCenter: c, radius: r, startAngle: notch + half, endAngle: notch + 360 - half)
                ring.lineWidth = width
                ring.lineCapStyle = .round
                ring.stroke()
            }
            // The keyhole: a round head and a slot widening downwards.
            NSBezierPath(ovalIn: NSRect(x: c.x - 1.05, y: c.y + 0.45 - 1.05, width: 2.1, height: 2.1)).fill()
            let slot = NSBezierPath()
            slot.move(to: NSPoint(x: c.x - 0.425, y: c.y + 0.45))
            slot.line(to: NSPoint(x: c.x + 0.425, y: c.y + 0.45))
            slot.line(to: NSPoint(x: c.x + 0.675, y: c.y - 1.7))
            slot.line(to: NSPoint(x: c.x - 0.675, y: c.y - 1.7))
            slot.close()
            slot.fill()
            if pending {
                NSBezierPath(ovalIn: NSRect(x: rect.maxX - 5, y: rect.maxY - 5, width: 4.5, height: 4.5)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = pending ? String(localized: "Triwarden, SSH signature waiting") : "Triwarden"
        return image
    }
}

extension Color {
    /// The menu bar panel's cards. Its glass is near-white in light mode (the window's cards sit on a coloured
    /// backdrop instead), so here they're nearly opaque white with a hairline and a soft shadow to stand out.
    static let menuCard = adaptive(light: .white.opacity(0.92), dark: .white.opacity(0.09))
    static let menuEdge = adaptive(light: .black.opacity(0.07), dark: .white.opacity(0.08))
    static let menuShadow = adaptive(light: .black.opacity(0.05), dark: .clear)
    static let menuWash = adaptive(light: Color(red: 0.925, green: 0.928, blue: 0.95).opacity(0.7), dark: .clear)
}

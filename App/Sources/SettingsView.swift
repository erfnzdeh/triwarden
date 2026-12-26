import AppKit
import AuthenticationServices
import ServiceManagement
import SwiftUI
import SSHAgent
import UniformTypeIdentifiers

/// Settings with a sidebar, like System Settings: sections on the left, the chosen page on the right.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        // Everyday first, then who and how it's protected, then the keys, the connection, the tools, and about.
        case general, accounts, security, shortcuts, server, browser, developer, secrets, license, about
        var id: Self { self }
        var title: String {
            switch self {
            case .accounts: String(localized: "Accounts")
            case .general: String(localized: "General")
            case .shortcuts: String(localized: "Shortcuts")
            case .security: String(localized: "Security")
            case .browser: String(localized: "Browser")
            case .developer: String(localized: "Developer")
            case .secrets: String(localized: "Secrets")
            case .server: String(localized: "Server")
            case .license: String(localized: "License")
            case .about: String(localized: "About")
            }
        }
        var symbol: String {
            switch self {
            case .accounts: "person.2"
            case .general: "gearshape"
            case .shortcuts: "keyboard"
            case .security: "lock.shield"
            case .browser: "safari"
            case .developer: "terminal"
            case .secrets: "key.horizontal"
            case .server: "server.rack"
            case .license: "checkmark.seal"
            case .about: "info.circle"
            }
        }
    }

    @Environment(AppModel.self) private var model
    /// The chosen pane's name (an older "account:<id>" means Accounts).
    static let paneKey = "settingsPane"
    @AppStorage(paneKey) private var paneRaw = Pane.general.rawValue

    private var selectedPane: Pane {
        if paneRaw.hasPrefix("account:") { return .accounts }
        let pane = Pane(rawValue: paneRaw) ?? .general
        return pane == .secrets && !model.showsAPIKeyTools ? .developer : pane
    }
    private var selection: Binding<Pane?> {
        Binding(get: { selectedPane },
                set: { paneRaw = ($0 ?? .general).rawValue })
    }

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases.filter { $0 != .secrets || model.showsAPIKeyTools }, selection: selection) { pane in
                Label(pane.title, systemImage: pane.symbol).tag(pane)
            }
            .listStyle(.sidebar)
            .background(SidebarCalmSelection())
            .scrollContentBackground(.hidden)
            .thinScroller()
            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 280)
            // Settings always shows its sidebar, like System Settings: no button to fold it away.
            .toolbar(removing: .sidebarToggle)
        } detail: {
            let pane = selection.wrappedValue ?? .general
            Group {
                switch pane {
                case .accounts: AccountsSettings()
                case .general: GeneralSettings()
                case .shortcuts: ShortcutsSettings()
                case .security: SecuritySettings()
                case .browser: BrowserSettings()
                case .developer: DeveloperSettings()
                case .secrets: SecretsSettings()
                case .server: ServerSettings()
                case .license: LicenseSettings()
                case .about: AboutSettings()
                }
            }
            .scrollContentBackground(.hidden)
            .background { WindowBackdrop() }
            .background { SettingsWindowTitle(title: pane.title) }
            .settingsControlStyles()
        }
        // The active pane's title sits at the leading edge of the detail column.
        .toolbar(removing: .title)
        // Opens roomy and resizes freely; forms scroll when the window is shorter than their content.
        .frame(minWidth: 680, idealWidth: 820, maxWidth: .infinity, minHeight: 460, idealHeight: 640, maxHeight: .infinity)
    }
}

/// Align the active pane's title with its content, including when the sidebar is resized.
private struct SettingsWindowTitle: NSViewRepresentable {
    let title: String
    func makeNSView(context: Context) -> NSView { TitleHost() }
    func updateNSView(_ view: NSView, context: Context) {
        guard let host = view as? TitleHost else { return }
        host.label.stringValue = title
        host.place()
    }
    static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? TitleHost)?.label.removeFromSuperview() }

    final class TitleHost: NSView {
        let label: NSTextField = {
            let label = NSTextField(labelWithString: String(localized: "Settings"))
            label.font = .systemFont(ofSize: 13, weight: .bold)
            label.textColor = .labelColor
            label.alignment = .left
            label.setAccessibilityElement(false)
            return label
        }()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            place()
        }

        override func layout() {
            super.layout()
            place()
        }

        func place() {
            guard let window else { return }
            window.title = label.stringValue
            window.titleVisibility = .hidden
            guard let titlebar = Self.titlebar(of: window) else { return }
            titlebar.addSubview(label)
            label.sizeToFit()
            let size = label.fittingSize
            label.frame = NSRect(x: convert(NSPoint(x: 24, y: 0), to: titlebar).x,
                                 y: (titlebar.bounds.height - size.height) / 2,
                                 width: size.width, height: size.height)
        }

        /// The traffic-light container is only as wide as the buttons. Walk up to the bar that spans the window.
        private static func titlebar(of window: NSWindow) -> NSView? {
            guard let close = window.standardWindowButton(.closeButton) else { return nil }
            var view: NSView? = close.superview
            while let current = view, current.bounds.width < window.frame.width - 1 {
                view = current.superview
            }
            return view
        }
    }
}

extension View {
    /// Settings' controls: buttons in the app's capsule style (explicit styles, like links, still win), switches in the
    /// brand colour when on, and every row's label centred on its control.
    func settingsControlStyles() -> some View {
        buttonStyle(.appSecondarySmall)
            .toggleStyle(.brandSwitch)
            .labeledContentStyle(.centeredRow)
    }
}

// MARK: Accounts

/// Every account on this Mac; one opens its details in a sheet. Then adding another.
private struct AccountsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var shown: SavedAccount?
    /// "account:<id>" (the palette's "Unlock with PIN"): open that account's details, then settle on Accounts.
    @AppStorage(SettingsView.paneKey) private var paneRaw = SettingsView.Pane.accounts.rawValue

    var body: some View {
        Form {
            Section {
                ForEach(model.accounts) { account in
                    Button { shown = account } label: { AccountListRow(account: account) }
                        .buttonStyle(.plain)
                }
            } footer: {
                Text("Each account keeps its own vault, Touch ID, PIN and timeout. Choose one for its details.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Spacer()
                    Button {
                        model.beginAddAccount()
                        model.bringToFront()
                    } label: {
                        Label("Add Account…", systemImage: "plus.circle")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .thinScroller()
        .sheet(item: $shown) { account in AccountDetailsSheet(accountId: account.id) }
        .onChange(of: paneRaw, initial: true) { _, raw in
            guard raw.hasPrefix("account:") else { return }
            let id = String(raw.dropFirst("account:".count))
            if let account = model.accounts.first(where: { $0.id == id }) { shown = account }
            paneRaw = SettingsView.Pane.accounts.rawValue
        }
    }
}

/// An account in the list: avatar, email, where it lives, and whether it's open (with its item count).
private struct AccountListRow: View {
    @Environment(AppModel.self) private var model
    let account: SavedAccount
    @State private var hovering = false

    var body: some View {
        let open = model.isUnlocked(account.id)
        let count = model.items.filter { $0.accountId == account.id && !$0.isDeleted }.count
        HStack(spacing: 12) {
            AccountAvatar(account: account, size: 34, showsLock: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: account.email).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 4) {
                    Text(verbatim: account.serverSummary)
                    Text(verbatim: "·")
                    if open {
                        Text("^[\(count) item](inflect: true)")
                    } else {
                        Text("Locked")
                    }
                }
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
        .contentShape(.rect)
        .background(Color.primary.opacity(hovering ? 0.04 : 0).padding(.horizontal, -8).padding(.vertical, -4))
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// One account's details, in a sheet over the list: everything that was its own page. Closes by itself if the
/// account is logged out from inside.
struct AccountDetailsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let accountId: String

    var body: some View {
        VStack(spacing: 0) {
            if let account = model.accounts.first(where: { $0.id == accountId }) {
                AccountSettingsPage(account: account)
                    .settingsControlStyles()
            } else {
                Color.clear.onAppear { dismiss() }
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.appPrimary)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(minWidth: 560, idealWidth: 620, minHeight: 480, idealHeight: 620)
    }
}

// MARK: General

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Pref.appearance) private var appearance = AppearanceSetting.system
    @State private var selectedAppearance = AppearanceSetting.current
    @AppStorage(Pref.reduceMotion) private var reduceMotion = false
    @AppStorage(Pref.reduceTransparency) private var reduceTransparency = false
    @AppStorage(Pref.fullDoorAnimation) private var fullDoorAnimation = false
    @AppStorage(Pref.lockScreen) private var lockScreen = LockScreenStyle.whenUnset.rawValue
    @State private var autoFillOn: Bool?
    @State private var autoFillFollowsApp = AccountStore.autoFillFollowsApp
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @AppStorage(Pref.showMenuBar) private var showMenuBar = true
    @AppStorage(Pref.closeToMenuBar) private var closeToMenuBar = false
    @AppStorage(Pref.matchFrontTab) private var matchFrontTab = false
    @AppStorage(Pref.rememberPalettePosition) private var rememberPalettePosition = false
    @AppStorage(Pref.newItemSiteOnly) private var newItemSiteOnly = false

    var body: some View {
        Form {
            Section {
                LanguagePicker()
            } footer: {
                Text("Triwarden is available in English, Deutsch, 繁體中文, 粵語, 简体中文, 日本語, 한국어, Français, Español, Polski, Українська and ไทย. The AutoFill panel follows the system's language.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Appearance") {
                    AppSegmented(options: [
                        (AppearanceSetting.system, "System"),
                        (.light, "Light"),
                        (.dark, "Dark"),
                    ], selection: $selectedAppearance, compact: true)
                    .accessibilityLabel(Text("Appearance"))
                    .frame(width: 210)
                    .onChange(of: selectedAppearance) { _, selected in
                        // Commit the picker movement before invalidating all themed windows.
                        DispatchQueue.main.async {
                            guard selectedAppearance == selected else { return }
                            appearance = selected
                        }
                    }
                    .onChange(of: appearance) { _, value in
                        if selectedAppearance != value { selectedAppearance = value }
                    }
                }
                LabeledContent {
                    AppSegmented(options: LockScreenStyle.allCases.map { ($0.rawValue, $0.title) },
                                 selection: $lockScreen, compact: true)
                        .accessibilityLabel(Text("Lock screen"))
                        .frame(width: 210)
                } label: {
                    Text("Lock screen")
                    Text("Classic: a frosted layer with the vault door, opening like a gate. Transparent: the desktop shows through, blurred.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if LockScreenStyle.showsDoor(style: lockScreen) {
                    Toggle(isOn: $fullDoorAnimation) {
                        Text("Full vault-door animation")
                        Text("The door drifts while it waits, turns its rings into line and comes apart before the gate opens, and builds itself again when you lock. Enabling this increases CPU usage and power consumption.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .disabled(reduceMotion)
                }
                Toggle(isOn: $reduceMotion) {
                    Text("Reduce motion")
                    Text("Turns off animations across Triwarden, including sync spinning and transitions, to lower CPU and battery usage.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle(isOn: $reduceTransparency) {
                    Text("Reduce transparency")
                    Text("Replaces window blur, translucent panels and gradient glows with solid backgrounds to lower GPU and CPU usage.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch {
                            loginError = error.localizedDescription
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                if let loginError {
                    Text(verbatim: loginError).font(.caption).foregroundStyle(.red)
                }
            } footer: {
                if LockScreenStyle.showsDoor(style: lockScreen) {
                    Text("With Reduce Motion on, the lock screen fades in and out instead of sliding.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section {
                Toggle("Show Triwarden in the menu bar", isOn: $showMenuBar)
                    .onChange(of: showMenuBar) { _, on in if !on { closeToMenuBar = false } }
                Toggle("Keep running in the menu bar when the window is closed", isOn: $closeToMenuBar)
                    .disabled(!showMenuBar)
            } header: {
                Text("Menu Bar")
            } footer: {
                Text(showMenuBar
                     ? "With the window closed, Triwarden leaves the Dock and waits in the menu bar. Shortcuts, AutoFill and the command palette keep working."
                     : "Without the menu bar icon, open Triwarden from the Dock, Spotlight or its shortcuts.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle(isOn: $rememberPalettePosition) {
                    Text("Remember where the palette was moved")
                    Text("Off: the palette opens in the middle of the screen under the pointer. On: it opens where you last dragged it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .onChange(of: rememberPalettePosition) { _, on in
                    if !on { UserDefaults.standard.removeObject(forKey: Pref.palettePosition) }
                }
            } header: {
                Text("Command Palette")
            }

            Section {
                Toggle("Match logins to the open website", isOn: Binding(
                    get: { matchFrontTab },
                    set: { on in
                        matchFrontTab = on
                        model.setMatchFrontTab(on)
                    }))
            } header: {
                Text("Open website")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Off until you turn it on. The menu bar and the command palette can then read the address of the front browser tab and put that site's logins first. Only an http or https address is kept. The page is not read, and nothing in the browser is clicked or changed.")
                    Text("Works with Safari and supported Chromium browsers (Chrome, Brave, Edge, Arc, Dia, Vivaldi, Opera, Helium, and Chromium). Firefox and Zen cannot share their front tab address with other apps, so use the browser extension there.")
                    Text("Turning this on does not grant access by itself. The next time the menu bar or command palette opens over a browser, macOS asks to let Triwarden control that browser. The system says this Automation permission can reach documents and data and perform actions there. That describes the permission, which is broader than this request. Triwarden asks one question: the address of the front tab. Each browser asks once. Don't Allow leaves the rest of Triwarden working; that browser's tab is not matched. Turning this off stops the question. To remove a permission already given, use System Settings › Privacy & Security › Automation.")
                }
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Save new logins with the site address only", isOn: $newItemSiteOnly)
            } header: {
                Text("New logins")
            } footer: {
                // The examples are interpolated so they show as plain text, not links.
                Text("Off by default. When on, saving a new login keeps just the site, for example \("https://example.com" as String) instead of \("https://example.com/login?next=…" as String). The page path and anything after ? or # are dropped; http or https stays as entered. Some sign-ins need the full address, so editing a saved login never changes it. While editing, the scissors button next to a website does this for one address.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("AutoFill") {
                    HStack(spacing: 10) {
                        if let autoFillOn {
                            Label(autoFillOn ? "On" : "Off", systemImage: autoFillOn ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(autoFillOn ? .green : .secondary)
                        }
                        Button(autoFillOn == true ? "Settings…" : "Turn On…") {
                            ASSettingsHelper.openCredentialProviderAppSettings { _ in }
                        }
                    }
                }
                Toggle(isOn: $autoFillFollowsApp) {
                    Text("Don't ask again while Triwarden is unlocked")
                    Text("Passwords, codes and passkeys fill straight away while the account is open here. Once it locks — after inactivity, on sleep or when you quit — AutoFill asks again.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .onChange(of: autoFillFollowsApp) { _, on in
                    AccountStore.autoFillFollowsApp = on
                    model.syncAutoFillSessions()
                }
            } footer: {
                Text("Fill passwords, verification codes and passkeys in Safari, Chrome and apps. Turn on Triwarden in System Settings › General › AutoFill & Passwords.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .task {
                autoFillOn = await ASCredentialIdentityStore.shared.state().isEnabled
                if autoFillOn == true { AutoFillIdentities.publish(model.items, equivalents: model.equivalentDomains) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { autoFillOn = await ASCredentialIdentityStore.shared.state().isEnabled }
            }

            Section {
                Toggle("Show website icons", isOn: Binding(
                    get: { IconStore.enabled },
                    set: { on in
                        UserDefaults.standard.set(on, forKey: Pref.showIcons)
                        if !on { IconStore.shared.clear() }
                    }))
            } footer: {
                Text("Icons come from your own server (or Bitwarden for bitwarden.com accounts), so no one else learns which sites you use. Cached icons are encrypted.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Use standard macOS lists", isOn: Binding(
                    get: { AssistiveTech.shared.systemListsOn },
                    set: { AssistiveTech.shared.systemListsOn = $0 }))
            } footer: {
                Text("Shows the item list and sidebar the way Mail and Finder do. They turn on by themselves while VoiceOver or Switch Control is running. Groups open with the standard arrow and some animations are simpler.")
                    .font(.caption).foregroundStyle(.secondary)
            }

        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .thinScroller()
    }
}

// MARK: Security

private struct SecuritySettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Pref.autoLockMinutes) private var autoLockMinutes = 15
    @AppStorage(Pref.timeoutAction) private var timeoutAction = "lock"
    @AppStorage(Pref.lockOnSleep) private var lockOnSleep = true
    @AppStorage(Pref.clipboardSeconds) private var clipboardSeconds = 30
    @AppStorage(Pref.hideFromCapture) private var hideFromCapture = false

    private var unlockSummary: String {
        let touchID = model.accounts.contains { model.isTouchIDEnabled($0.id) }
        let pin = model.accounts.contains { model.isPINEnabled($0.id) }
        switch (touchID, pin) {
        case (true, true): return String(localized: "Touch ID and PIN are on. Change them on each account's page.")
        case (true, false): return String(localized: "Touch ID is on. Add a PIN on each account's page.")
        case (false, true): return String(localized: "PIN unlock is on. Change it on each account's page.")
        case (false, false): return String(localized: "Set up Touch ID or a PIN on each account's page.")
        }
    }

    var body: some View {
        Form {
            if !model.accounts.isEmpty {
                Section {
                    LabeledContent {
                        Button("Manage in Accounts…") {
                            UserDefaults.standard.set(SettingsView.Pane.accounts.rawValue, forKey: SettingsView.paneKey)
                        }
                    } label: {
                        Text("Touch ID and PIN")
                        Text(unlockSummary)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Unlock")
                }
            }

            Section {
                Picker("Lock after inactivity", selection: $autoLockMinutes) {
                    Text("1 minute").tag(1)
                    Text("5 minutes").tag(5)
                    Text("15 minutes").tag(15)
                    Text("30 minutes").tag(30)
                    Text("1 hour").tag(60)
                    Divider()
                    Text("Never").tag(0)
                }
                Picker("When it times out", selection: $timeoutAction) {
                    Text("Lock").tag("lock")
                    Text("Log out").tag("logOut")
                }
                .disabled(autoLockMinutes == 0)
                Toggle("Lock when the Mac sleeps or the screen locks", isOn: $lockOnSleep)
            } header: {
                Text("Vault")
            } footer: {
                Text("Log out removes the account and its saved vault from this Mac; getting back in needs the master password (and two-step login). Each account can set its own timeout on its page.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Picker("Clear copied items after", selection: $clipboardSeconds) {
                    Text("10 seconds").tag(10)
                    Text("30 seconds").tag(30)
                    Text("1 minute").tag(60)
                    Text("2 minutes").tag(120)
                    Divider()
                    Text("Never").tag(0)
                }
            } header: {
                Text("Clipboard")
            } footer: {
                Text("Copied secrets are marked as concealed, so clipboard managers skip them.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Hide Triwarden from screen sharing and screenshots", isOn: $hideFromCapture)
                    .onChange(of: hideFromCapture) { CaptureShield.applyAll() }
            } header: {
                Text("Privacy")
            } footer: {
                Text("Meeting apps, recordings and screenshots show an empty space where Triwarden's windows are, so a password on screen doesn't go out with the call.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .thinScroller()
    }
}

// MARK: Browser

private struct BrowserSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Pref.browser) private var browserEnabled = false
    @AppStorage(Pref.browserAutoShow) private var autoShow = true
    @AppStorage(Pref.browserUnlock) private var unlockIn = "window"
    @AppStorage(Pref.browserCopyTotpAfterFill) private var copyTotpAfterFill = false
    @AppStorage(Pref.browserApprovalSeconds) private var approvalSeconds = 600
    /// The browsers on this Mac and whether each is connected. Read from the manifests on disk; refreshed after a connect.
    @State private var states: [String: NativeHost.State] = [:]
    /// What this app wrote, per browser: the path of `tw` and, for Chromium, the extension id. The app is sandboxed and
    /// cannot read the browsers' folders, so it keeps its own note.
    @AppStorage("browserHosts") private var recordedHosts = Data()
    /// Browsers whose store page was opened from here, so the row moves on to Connect (the app cannot see what is installed in a browser).
    @AppStorage("browserInstallOpened") private var installOpened = Data()
    /// Browsers on this Mac that `NativeHost.browsers` doesn't list, Chromium-based (Vivaldi, Helium, Opera…) and
    /// Firefox-based (LibreWolf, Waterfox, Floorp…), found from the apps that open web pages.
    @State private var discovered: [NativeHost.Browser] = []
    /// Profile folders the person picked with "Choose Folder…" for a browser Triwarden didn't find by itself.
    @AppStorage("browserCustomFolders") private var customFoldersData = Data()
    @State private var problem: String?
    /// Offer Open at login once when Browser is turned on and it is not already registered.
    @State private var askOpenAtLogin = false
    @State private var showUninstalled = false

    /// Installed browsers, listed or found, in alphabetical order.
    private var installedBrowsers: [NativeHost.Browser] {
        (NativeHost.browsers.filter { states[$0.id].map { $0 != .notInstalled } ?? false } + discovered + customBrowsers)
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Listed browsers that aren't on this Mac.
    private var uninstalledBrowsers: [NativeHost.Browser] {
        NativeHost.browsers.filter { (states[$0.id] ?? .notInstalled) == .notInstalled }
    }

    private var tool: String { CLIBridge.toolPath }

    var body: some View {
        Form {
            Section {
                Toggle("Allow the browser extension", isOn: $browserEnabled)
                    .onChange(of: browserEnabled) { _, on in
                        model.cli.refreshRunning()
                        if on { enableOpenAtLoginForBrowser() }
                    }
                Toggle("Show suggestions when a field is focused", isOn: $autoShow)
                    .disabled(!browserEnabled)
                Toggle("Copy one-time code after filling a login", isOn: $copyTotpAfterFill)
                    .disabled(!browserEnabled)
                Picker("Ask before filling", selection: $approvalSeconds) {
                    Text("Every time").tag(0)
                    Text("Once per minute").tag(60)
                    Text("Once per 10 minutes").tag(600)
                    Text("Until Triwarden locks").tag(-1)
                }
                .disabled(!browserEnabled)
                LabeledContent("When locked, unlock in") {
                    AppSegmented(options: [
                        ("window", "Window"),
                        ("palette", "Palette"),
                        ("menuBar", "Menu bar"),
                    ], selection: $unlockIn, compact: true)
                    .accessibilityLabel(Text("When locked, unlock in"))
                    .frame(width: 248)
                }
                .disabled(!browserEnabled)
            } header: {
                Text("Browser extension")
            } footer: {
                Text("Suggestions show names only; filling asks for Touch ID, saving asks you first. When the vault is locked, filling opens the window, the command palette, or the menu bar panel so you can unlock and try again. “Copy one-time code after filling” puts the code on the clipboard when the page has no code field — same approval, clears on the usual timer. The extension only works while Triwarden is running — turning this on also turns on Open at login (change that anytime in General).")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Safari") {
                    Button("Open Safari Extensions") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Safari-Extensions-Settings")!)
                    }
                }
                // The browsers on this Mac first, by name, whether Triwarden lists them or found them.
                ForEach(installedBrowsers) { browser in
                    if customBrowsers.contains(browser) {
                        row(browser)
                            .contextMenu {
                                Button("Remove from List") { removeCustom(browser) }
                            }
                    } else {
                        row(browser)
                    }
                }
                LabeledContent {
                    Button("Choose Folder…") { connectByProfileFolder(nil) }
                        .disabled(!browserEnabled)
                } label: {
                    Text("Browser not listed?")
                    Text("For a Chromium-based browser, pick its folder in Application Support.")
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                }
            } header: {
                Text("Connect a browser")
            } footer: {
                Text("Install the extension from the browser’s store, then press Connect: Triwarden asks you to confirm the browser’s folder and adds one small file there. Safari needs no setup beyond turning Triwarden on in Safari. Other browsers, like Vivaldi, Helium or LibreWolf, show up here when they're installed. A browser shows Connected once its extension has reached Triwarden. Press Connect again if you move Triwarden.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            // Supported browsers that aren't on this Mac, folded away so they don't push the real ones down.
            if !uninstalledBrowsers.isEmpty {
                Section(isExpanded: $showUninstalled) {
                    ForEach(uninstalledBrowsers) { browser in
                        row(browser)
                    }
                } header: {
                    Text("Not installed (\(uninstalledBrowsers.count))")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .thinScroller()
        .onAppear(perform: refresh)
        .confirmationDialog("Open Triwarden at login?", isPresented: $askOpenAtLogin, titleVisibility: .visible) {
            Button("Open at login") {
                do {
                    try SMAppService.mainApp.register()
                    problem = nil
                } catch {
                    problem = error.localizedDescription
                }
            }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Triwarden could not turn on Open at login automatically. The browser extension only works while the app is running — turn this on so it stays available after a restart.")
        }
    }

    @ViewBuilder private func row(_ browser: NativeHost.Browser) -> some View {
        let state = states[browser.id] ?? .notInstalled
        let seen = model.cli.seenBrowsers[browser.bundleID]
        let store = NativeHost.storeURL(for: browser)
        // Not connected yet: first Install, then (once the store page was opened) Connect.
        let needsInstall = state == .notConnected && !openedStore(browser)
        LabeledContent {
            HStack(spacing: 10) {
                status(state, seen: seen, openedStore: openedStore(browser))
                if state != .notInstalled {
                    if needsInstall {
                        Button("Install") { installFromStore(browser, store) }
                            .disabled(!browserEnabled)
                    } else {
                        Button(state == .connected ? "Reconnect" : "Connect") { connect(browser) }
                            .disabled(!browserEnabled)
                    }
                }
            }
        } label: {
            Text(verbatim: browser.title)
        }
    }

    /// Browser integration dies when the app is quit; register Open at login so a reboot/update does not leave Safari silent.
    /// Falls back to a confirmation if `SMAppService` refuses (user can still choose Not now).
    private func enableOpenAtLoginForBrowser() {
        guard SMAppService.mainApp.status != .enabled else { return }
        do {
            try SMAppService.mainApp.register()
            problem = nil
        } catch {
            problem = error.localizedDescription
            askOpenAtLogin = true
        }
    }

    private func openedStore(_ browser: NativeHost.Browser) -> Bool {
        ((try? JSONDecoder().decode(Set<String>.self, from: installOpened)) ?? []).contains(browser.id)
    }

    private func installFromStore(_ browser: NativeHost.Browser, _ url: URL) {
        var opened = (try? JSONDecoder().decode(Set<String>.self, from: installOpened)) ?? []
        opened.insert(browser.id)
        installOpened = (try? JSONEncoder().encode(opened)) ?? Data()
        // Open the store page in that browser, not the default one.
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// What the row says about the connection: a green check and "Connected" once the browser's extension has reached
    /// Triwarden (with when), a note when it was connected but the app has moved, otherwise nothing.
    @ViewBuilder private func status(_ state: NativeHost.State, seen: CLIBridge.Seen?, openedStore: Bool) -> some View {
        // Not installed: nothing here, the "Not installed" section header already says so.
        if state == .notInstalled {
            EmptyView()
        } else if let seen, state != .notConnected, !{ if case .movedApp = state { true } else { false } }() {
            Label {
                Text("Connected · last used \(seen.date.formatted(.relative(presentation: .named)))")
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            .font(.caption).foregroundStyle(.secondary)
        } else if state == .connected {
            Label {
                Text("Ready · open the browser to finish")
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            .font(.caption).foregroundStyle(.secondary)
        } else if state == .notConnected, openedStore {
            Text("Add it in the browser, then connect").font(.caption).foregroundStyle(.secondary)
        } else if case .movedApp = state {
            Label {
                Text("Triwarden moved · connect again")
            } icon: {
                Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.orange)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// `folder`: for a browser connected through its profile folder, that folder under Application Support.
    private struct Record: Codable { var tool: String; var extensionID: String?; var folder: String? }
    private var records: [String: Record] {
        get { (try? JSONDecoder().decode([String: Record].self, from: recordedHosts)) ?? [:] }
        nonmutating set { recordedHosts = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    private func installed(_ browser: NativeHost.Browser) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) != nil
    }

    private func refresh() {
        let notes = records
        let heard = model.cli.seenBrowsers
        discovered = NativeHost.discoverBrowsers(
            apps: NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!))
        let all = NativeHost.browsers + discovered + customBrowsers
        states = Dictionary(all.map { browser in
            guard browser.bundleID.isEmpty || installed(browser) else { return (browser.id, .notInstalled) }
            // Heard from it: connected, whoever wrote the file. Otherwise go by what this app wrote.
            if heard[browser.bundleID] != nil, notes[browser.id] == nil { return (browser.id, .connected) }
            return (browser.id, NativeHost.state(recordedTool: notes[browser.id]?.tool, tool: tool))
        }, uniquingKeysWith: { first, _ in first })
    }

    private var customFolders: [String] {
        get { (try? JSONDecoder().decode([String].self, from: customFoldersData)) ?? [] }
        nonmutating set { customFoldersData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    private var customBrowsers: [NativeHost.Browser] {
        customFolders.map { NativeHost.chromiumBrowser(id: "folder:\($0)", title: NativeHost.title(forDataFolder: $0), dataFolder: $0) }
    }

    /// Forget a browser added with "Choose Folder…". The file it wrote stays; the sandbox can't remove it unasked.
    private func removeCustom(_ browser: NativeHost.Browser) {
        customFolders.removeAll { "folder:\($0)" == browser.id }
        var notes = records
        notes[browser.id] = nil
        records = notes
        refresh()
    }

    /// Connect a Chromium browser that isn't in `NativeHost.browsers`: the person picks its profile folder (the folder
    /// with "Local State"), which is checked before the file goes into its NativeMessagingHosts folder. `browser` is
    /// nil for "Choose Folder…", which adds the folder to the list.
    private func connectByProfileFolder(_ browser: NativeHost.Browser?) {
        problem = nil
        let support = NativeHost.applicationSupport
        let start = browser.flatMap { records[$0.id]?.folder } ?? browser?.dataFolder ?? ""
        let panel = NSOpenPanel()
        panel.message = browser.map {
            String(localized: "Choose \($0.title)’s profile folder — the one that contains a file named “Local State”. Triwarden adds one small file inside it.")
        } ?? String(localized: "Choose the browser’s profile folder in Application Support — the one that contains a file named “Local State”, such as “Vivaldi”.")
        panel.prompt = String(localized: "Allow")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.directoryURL = start.isEmpty ? support : support.appending(path: start, directoryHint: .isDirectory)
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        let scoped = chosen.startAccessingSecurityScopedResource()
        defer { if scoped { chosen.stopAccessingSecurityScopedResource() } }
        guard let folder = NativeHost.relativeSupportPath(chosen, support: support), NativeHost.isChromiumDataFolder(chosen) else {
            problem = String(localized: "That isn’t a browser profile folder. Pick the folder that contains “Local State”, usually in ~/Library/Application Support (for example “Vivaldi”).")
            return
        }
        if browser == nil, let listed = NativeHost.browsers.first(where: { $0.dataFolder == folder }) {
            problem = String(localized: "That’s \(listed.title)’s folder. Use Connect next to \(listed.title) above.")
            return
        }
        // Picked through "Choose Folder…" for a browser that was found already: connect that row.
        let base = browser ?? discovered.first { $0.dataFolder == folder }
        let target = base.map { NativeHost.chromiumBrowser(id: $0.id, title: $0.title, bundleID: $0.bundleID, dataFolder: folder) }
            ?? NativeHost.chromiumBrowser(id: "folder:\(folder)", title: NativeHost.title(forDataFolder: folder), dataFolder: folder)
        let chromeID = records[target.id]?.extensionID ?? NativeHost.chromeExtensionID
        do {
            let data = try NativeHost.manifest(for: target, tool: tool, chromeExtensionID: chromeID)
            let hosts = chosen.appending(path: "NativeMessagingHosts", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: hosts, withIntermediateDirectories: true)
            try data.write(to: hosts.appending(path: "\(NativeHost.name).json"), options: .atomic)
        } catch {
            problem = String(localized: "Couldn't write the file: \(error.localizedDescription)"); return
        }
        var notes = records
        notes[target.id] = Record(tool: tool, extensionID: chromeID, folder: folder)
        records = notes
        if base == nil, !customFolders.contains(folder) { customFolders.append(folder) }
        refresh()
    }

    /// The app is sandboxed and cannot write into another app's folder by itself: the person confirms the folder in an
    /// open panel, which grants access to exactly that folder for this write.
    private func connect(_ browser: NativeHost.Browser) {
        let listed = NativeHost.browsers.contains(browser)
        if browser.family == .chromium, !listed { return connectByProfileFolder(browser) }
        problem = nil
        let known = records[browser.id]?.extensionID
        let chromeID = browser.family == .chromium ? (known ?? NativeHost.chromeExtensionID) : nil
        let data: Data
        do { data = try NativeHost.manifest(for: browser, tool: tool, chromeExtensionID: chromeID) } catch {
            problem = String(localized: "Couldn't prepare the file for \(browser.title)."); return
        }
        // Firefox-based browsers mostly share Mozilla's folder: once one of them is connected to this copy of
        // Triwarden, the file there already serves the others, so don't ask for that folder again.
        let sharedReady = browser.family == .firefox && browser.hostFolder == NativeHost.mozillaHostFolder
            && (NativeHost.browsers + discovered).contains { other in
                other.family == .firefox && other.hostFolder == NativeHost.mozillaHostFolder && records[other.id]?.tool == tool
            }
        if !sharedReady {
            // Brave on Mac reads Chrome's native-messaging folder, so Connect asks for that path.
            let message = browser.id == "brave"
                ? String(localized: "Brave on Mac looks for Triwarden in Chrome’s native-messaging folder. Allow Triwarden to add its file there.")
                : browser.hostFolder == NativeHost.mozillaHostFolder
                    ? String(localized: "\(browser.title) looks for Triwarden in Firefox’s shared native-messaging folder. Allow Triwarden to add its file there.")
                    : String(localized: "Allow Triwarden to add its file to \(browser.title)'s native-messaging folder.")
            guard write(data, into: browser.hostFolder, message: message) else { return }
        }
        // Some Firefox-based browsers (Zen, for one) read their own folder instead: offer a copy there. Cancel skips it.
        if let own = NativeHost.ownHostFolder(browser) {
            _ = write(data, into: own, message: String(localized: "Some Firefox-based browsers look in their own folder instead. Allow Triwarden to add a copy in \(browser.title)’s folder too, or press Cancel to skip this."), optional: true)
        }
        var notes = records
        notes[browser.id] = Record(tool: tool, extensionID: chromeID)
        records = notes
        refresh()
    }

    /// Ask for `relative` (a NativeMessagingHosts folder under Application Support) in an open panel, which grants the
    /// sandboxed app access to exactly that folder, and write the manifest there. Picking its parent works too: the
    /// folder is created inside it. False when the person cancels or the file can't be written.
    @discardableResult
    private func write(_ data: Data, into relative: String, message: String, optional: Bool = false) -> Bool {
        let folder = NativeHost.applicationSupport.appending(path: relative, directoryHint: .isDirectory)
        let panel = NSOpenPanel()
        panel.message = message
        panel.prompt = String(localized: "Allow")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.fileExists(atPath: folder.path) ? folder : folder.deletingLastPathComponent()
        guard panel.runModal() == .OK, let chosen = panel.url else { return false }
        let picked = chosen.standardizedFileURL.path
        let target: URL
        if picked == folder.standardizedFileURL.path {
            target = chosen
        } else if picked == folder.deletingLastPathComponent().standardizedFileURL.path {
            target = chosen.appending(path: folder.lastPathComponent, directoryHint: .isDirectory)
        } else {
            if !optional { problem = String(localized: "Pick the folder the panel opens in: \(folder.path)") }
            return false
        }
        let scoped = chosen.startAccessingSecurityScopedResource()
        defer { if scoped { chosen.stopAccessingSecurityScopedResource() } }
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try data.write(to: target.appending(path: "\(NativeHost.name).json"), options: .atomic)
        } catch {
            problem = String(localized: "Couldn't write the file: \(error.localizedDescription)")
            return false
        }
        return true
    }
}

// MARK: SSH

private struct DeveloperSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Pref.sshAgent) private var enabled = false
    @AppStorage(Pref.cli) private var cliEnabled = false
    @AppStorage(Pref.cliApprovalSeconds) private var cliApprovalSeconds = 0
    @AppStorage(Pref.accessStatus) private var accessStatus = NotchStatusController.macHasNotch
    @AppStorage(Pref.approvalStyle) private var approvalStyle = NotchStatusController.defaultApprovalStyle
    @AppStorage(Pref.accessStatusPosition) private var accessStatusPosition = NotchPosition.notch.rawValue

    @State private var helperSetup = false

    private var configLine: String { "Host *\n  IdentityAgent \"\(model.sshAgent.socketPath)\"" }

    var body: some View {
        @Bindable var model = model
        let agent = model.sshAgent!
        Form {
            Section {
                Toggle("Show Secrets", isOn: $model.showsAPIKeyTools)
                    .accessibilityIdentifier("showAPIKeyTools")
                if model.showsAPIKeyTools {
                    Button("Start Setup Guide…") { model.showToolGuide() }.disabled(!model.isUnlocked)
                    Text("Unlock your vault, then open Secrets to start the guide.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("Local API keys") } footer: {
                Text("Show API Keys, Secrets, and API-key actions. Hiding them keeps saved keys and configured launches.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Show active access at the top of the screen", isOn: $accessStatus)
                    .accessibilityIdentifier("showAccessStatus")
                if accessStatus {
                    Picker("Position", selection: $accessStatusPosition) {
                        ForEach(NotchPosition.allCases, id: \.rawValue) { Text(verbatim: $0.title).tag($0.rawValue) }
                    }.accessibilityIdentifier("accessStatusPosition")
                    Text("Drag the status to put it anywhere. Choose another position to move it back.")
                        .font(.caption).foregroundStyle(.secondary)
                    if accessStatusPosition == NotchPosition.notch.rawValue, let owner = NotchOccupancy.shared.owner {
                        Label("\(owner) is using the notch, so the status shows at the top right instead.", systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Picker("Show approval requests", selection: $approvalStyle) {
                    Text("In a window").tag("window")
                    Text("In the notch").tag("notch")
                }.accessibilityIdentifier("approvalStyle")
                if approvalStyle == "notch" {
                    Text("SSH signing, and tools that use one key, ask in the notch. Tools with several keys, unverified launchers and full-screen apps still use the window. Touch ID or your password is still required.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("Access status") } footer: {
                Text("While a tool or app has temporary access, a small status sits at the top of the screen. Point at it to see what has access and end it. Without a notch, it floats below the menu bar.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Use Triwarden as SSH agent", isOn: $enabled)
                    .onChange(of: enabled) { _, on in
                        if on {
                            agent.start()
                        } else {
                            agent.stop()
                        }
                    }
                if let error = agent.lastError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                }
            } header: {
                Text("SSH agent")
            } footer: {
                Text("SSH key items from unlocked accounts are offered to ssh and git. New approvals require Touch ID or your Mac login password. Review temporary and Always Allowed permissions in Access. Private keys stay in Triwarden.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Add to ~/.ssh/config") {
                    Button("Copy") { model.copyPlain(configLine) }
                }
                Text(verbatim: configLine)
                    .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    .foregroundStyle(.secondary)
                LabeledContent("Or for one shell") {
                    Button("Copy") { model.copyPlain("export SSH_AUTH_SOCK=\"\(agent.socketPath)\"") }
                }
            } header: {
                Text("SSH setup")
            }

            Section {
                Toggle("Answer the tw command", isOn: $cliEnabled)
                    .onChange(of: cliEnabled) { model.cli.refreshRunning() }
                Picker("Ask before revealing", selection: $cliApprovalSeconds) {
                    Text("Every time").tag(0)
                    Text("Once per minute, per app").tag(60)
                    Text("Once per 10 minutes, per app").tag(600)
                }
                LabeledContent("Install tw") {
                    Button("Terminal Helper Setup…") { helperSetup = true }
                }
                if let error = model.cli.lastError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                }
            } header: {
                Text("Command line")
            } footer: {
                Text("tw get github · tw code github · tw list · tw generate. Reading anything from the vault needs it unlocked and Touch ID or your Mac password.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Button("Manage App Access…") { model.requestedSection = .access; model.bringToFront() }
                Text("Review SSH permissions, temporary access and request history in Access.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Access") }
        }
        .sheet(isPresented: $helperSetup) { TerminalHelperSetup().environment(model) }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .thinScroller()
    }

}



// MARK: Accounts

/// How the account shows itself when several are open: the letters in its avatar and their tint. Empty letters and
/// "Automatic" keep what Triwarden picks (unique letters from the email, a tint by the account's place in the list).
private struct AccountBadgeSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let accountId: String
    @State private var letters = ""
    @FocusState private var lettersFocused: Bool

    private var account: SavedAccount? { model.accounts.first { $0.id == accountId } }

    private static var isComposingIME: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    var body: some View {
        if let account {
            Section {
                LabeledContent {
                    TextField("Letters", text: $letters,
                              prompt: Text(verbatim: AccountIdentity.automaticInitials(account, among: model.accounts)))
                        .labelsHidden()
                        .multilineTextAlignment(.center)
                        .frame(width: 64)
                        .focused($lettersFocused)
                        .onChange(of: letters) { _, new in
                            // Don't clip while an IME is composing (e.g. Pinyin/Romaji > 3 letters for 1–3 CJK characters).
                            guard !Self.isComposingIME else { return }
                            let trimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)
                            let clipped = String(trimmed.prefix(AccountIdentity.maxLabelLength))
                            if new.count > AccountIdentity.maxLabelLength {
                                letters = clipped
                                return
                            }
                            if clipped != (account.badgeLabel ?? "") {
                                model.setBadge(label: clipped, color: account.badgeColor, for: accountId)
                            }
                        }
                        .onChange(of: lettersFocused) { _, focused in
                            if !focused { letters = account.badgeLabel ?? "" }
                        }
                        .onSubmit {
                            letters = account.badgeLabel ?? ""
                        }
                } label: {
                    Text("Badge letters")
                    Text("Up to three characters, shown when several accounts are open. Leave empty for automatic.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("Badge color") {
                    HStack(spacing: 4) {
                        swatch(nil, color: AccountIdentity.automaticTint(account, among: model.accounts),
                               name: String(localized: "Automatic"), selected: account.badgeColor == nil, account: account)
                        ForEach(AccountIdentity.colors, id: \.key) { choice in
                            swatch(choice.key, color: choice.color, name: String(localized: choice.name),
                                   selected: account.badgeColor == choice.key, account: account)
                        }
                    }
                }
            }
            .task(id: accountId) { letters = account.badgeLabel ?? "" }
        }
    }

    private func swatch(_ key: String?, color: Color, name: String, selected: Bool, account: SavedAccount) -> some View {
        Button {
            model.setBadge(label: account.badgeLabel, color: key, for: accountId)
        } label: {
            Circle()
                .fill(color.opacity(scheme == .dark ? 0.5 : 0.4))
                .overlay(Circle().strokeBorder(color, lineWidth: 1))
                .overlay {
                    if key == nil {
                        Image(systemName: "wand.and.stars").font(.system(size: 9, weight: .semibold)).foregroundStyle(.primary.opacity(0.8))
                    }
                }
                .frame(width: 18, height: 18)
                .padding(2)
                .overlay(Circle().strokeBorder(selected ? Color.primary.opacity(0.7) : .clear, lineWidth: 1.5))
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: name))
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Everything about one account on one page: who and where; Touch ID and sync on this Mac; and, while it's
/// unlocked, its security (two-step login, master password, fingerprint, devices), emergency access and sites that
/// share sign-ins; then
/// export, lock and log out.
private struct AccountSettingsPage: View {
    @Environment(AppModel.self) private var model
    let account: SavedAccount
    @State private var confirmLogOut = false
    @State private var settingPIN = false

    private var session: AccountSession? { model.session(for: account.id) }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    AccountAvatar(account: account, size: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: account.email).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                        Text(verbatim: "\(account.serverSummary) · \(kdf)").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 6) {
                        Circle().fill(session != nil ? Color.green : Color.secondary.opacity(0.6)).frame(width: 7, height: 7)
                        Text(session != nil ? "Unlocked" : "Locked")
                    }
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            }

            AccountBadgeSection(accountId: account.id)

            Section {
                Toggle(isOn: Binding(get: { model.isTouchIDEnabled(account.id) }, set: { model.setTouchID($0, for: account.id) })) {
                    let method = AccountStore.quickUnlockMethod(account.id) ?? AccountStore.quickUnlockMethod
                        ?? (AccountStore.hasSecureEnclave ? .touchID : .macPassword)
                    Text("Unlock with \(method.name)")
                    Text(!AccountStore.hasSecureEnclave && !model.isTouchIDEnabled(account.id)
                         ? "This Mac has no Secure Enclave, which unlocking with the Mac password needs. Use “Unlock with PIN” below instead."
                         : !AccountStore.isTouchIDAvailable && !model.isTouchIDEnabled(account.id) ? "Not available on this Mac."
                         : session == nil && !model.isTouchIDEnabled(account.id) ? "Unlock this account once to turn it on."
                         : method == .touchID ? "One touch opens every account that has it."
                         : "Your Mac login password or a paired Apple Watch opens it instead of the master password. Anyone who knows this Mac's password can open this vault.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .disabled(!AccountStore.isTouchIDAvailable || (session == nil && !model.isTouchIDEnabled(account.id)))
                Toggle(isOn: Binding(get: { model.isPINEnabled(account.id) }, set: { on in
                    if on { settingPIN = true } else { model.disablePIN(for: account.id) }
                })) {
                    Text("Unlock with PIN")
                    Text(session != nil || model.isPINEnabled(account.id)
                         ? "A short PIN instead of the master password. Five wrong tries turn it off."
                         : "Unlock this account once to set a PIN.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .disabled(session == nil && !model.isPINEnabled(account.id))
                if model.isPINEnabled(account.id) {
                    Toggle(isOn: Binding(get: { !model.isPINPersistent(account.id) },
                                         set: { model.setPINPersistent(!$0, for: account.id) })) {
                        Text("Ask for the master password after a restart")
                        Text("The PIN then works only until Triwarden quits, and is never written to disk.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let session {
                    LabeledContent {
                        HStack(spacing: 8) {
                            if session.isSyncing {
                                ProgressView().controlSize(.small)
                            } else if let synced = session.lastSynced {
                                Text(synced, format: .relative(presentation: .named)).foregroundStyle(.secondary)
                            } else {
                                Text("Offline").foregroundStyle(.secondary)
                            }
                            Button("Sync Now") { Task { try? await session.refresh() } }
                                .disabled(session.isSyncing)
                        }
                    } label: {
                        Text("Last synced")
                    }
                }
            } header: {
                Text("This Mac")
            }

            Section {
                Picker("Lock after inactivity", selection: Binding(
                    get: { model.ownAutoLockMinutes(account.id) ?? -1 },
                    set: { model.setOwnAutoLockMinutes($0 == -1 ? nil : $0, account.id) })) {
                    Text("Default (\(TimeoutLabels.minutes(UserDefaults.standard.integer(forKey: Pref.autoLockMinutes))))").tag(-1)
                    Divider()
                    ForEach([1, 5, 15, 30, 60], id: \.self) { Text(TimeoutLabels.minutes($0)).tag($0) }
                    Divider()
                    Text("Never").tag(0)
                }
                Picker("When it times out", selection: Binding(
                    get: { model.ownTimeoutAction(account.id)?.rawValue ?? "default" },
                    set: { model.setOwnTimeoutAction(AppModel.TimeoutAction(rawValue: $0), account.id) })) {
                    Text("Default (\(TimeoutLabels.action(UserDefaults.standard.string(forKey: Pref.timeoutAction) ?? "lock")))").tag("default")
                    Divider()
                    Text("Lock").tag("lock")
                    Text("Log out").tag("logOut")
                }
                .disabled(model.autoLockMinutes(for: account.id) == 0)
            } header: {
                Text("Timeout")
            } footer: {
                Text("For this account only; Default follows Settings › Security. Log out removes the account and its saved vault from this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if let session {
                AccountSecuritySections(session: session).id("security-" + session.id)
                EmergencyAccessSections(session: session).id("emergency-" + session.id)
                EquivalentDomainsSection(session: session).id("domains-" + session.id)
            } else {
                Section {
                    LabeledContent {
                        Button("Unlock…") { unlockInVault() }
                    } label: {
                        Text("Unlock this account to manage its two-step login, master password, devices, emergency access and sites that share sign-ins.")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Security")
                }
            }

            Section {
                if session != nil {
                    LabeledContent("Export this account's vault") {
                        Button("Export…") { model.beginExport(accountId: account.id) }
                    }
                    LabeledContent("Lock this account") {
                        Button("Lock") { model.lock(account.id) }
                    }
                }
                LabeledContent {
                    Button("Log Out…", role: .destructive) { confirmLogOut = true }
                } label: {
                    Text("Log out")
                    Text("Removes the account and its saved vault from this Mac. Your data stays on the server.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Account")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .thinScroller()
        .sheet(isPresented: $settingPIN) { SetPINSheet(account: account) }
        .confirmationDialog("Log out of \(account.email)?", isPresented: $confirmLogOut) {
            Button("Log Out", role: .destructive) { model.logOut(account.id) }
        } message: {
            Text("This removes the account and its saved vault from this Mac. Your data stays on the server.")
        }
    }

    /// The vault window, on this account (its list asks for the master password or Touch ID).
    private func unlockInVault() {
        model.accountFocus = account.id
        model.bringToFront()
    }

    private var kdf: String {
        switch account.kdf {
        case .pbkdf2: "PBKDF2"
        case .argon2id: "Argon2id"
        }
    }
}


// MARK: Server

private struct ServerSettings: View {
    @Environment(AppModel.self) private var model
    @State private var headers: [CustomHeader] = HeaderStore.load()
    @State private var cas: [Data] = Connection.trustedCAs
    @State private var importing = false
    @State private var importError: String?
    /// A certificate or header about to be removed, waiting for "Are you sure?".
    @State private var removingCA: Int?
    @State private var removingHeader: CustomHeader.ID?
    /// One signed-in server and the version it reported.
    @State private var versions: [ServerVersionRow] = []
    @State private var versionsLoaded = false

    var body: some View {
        Form {
            Section {
                if model.accounts.isEmpty {
                    Text("Sign in to see the server version.").foregroundStyle(.secondary)
                } else if !versionsLoaded {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Checking server…").foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(versions) { row in
                        LabeledContent {
                            Text(verbatim: row.detail).foregroundStyle(.secondary)
                        } label: {
                            Text(verbatim: row.title)
                        }
                    }
                }
            } header: {
                Text("Version")
            }

            Section {
                if cas.isEmpty {
                    Text("Using the system's trusted certificates.").foregroundStyle(.secondary)
                }
                ForEach(Array(cas.enumerated()), id: \.offset) { index, data in
                    HStack {
                        Image(systemName: "checkmark.seal").foregroundStyle(.green)
                        Text(verbatim: certificateName(data))
                        Spacer()
                        Button(role: .destructive) { removingCA = index } label: { Image(systemName: "minus.circle").accessibilityLabel(Text("Remove")) }
                            .buttonStyle(.borderless)
                            .help(Text("Remove"))
                    }
                }
                HStack {
                    Spacer()
                    Button("Add Certificate…") { importing = true }
                }
                if let importError { Text(verbatim: importError).font(.caption).foregroundStyle(.red) }
            } header: {
                Text("Trusted certificates")
            } footer: {
                Text("Add your own CA if your server uses a private or self-signed certificate (PEM or DER).")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                ForEach($headers) { $header in
                    HStack {
                        TextField("Name", text: $header.name, prompt: Text(verbatim: "CF-Access-Client-Id"))
                        PasswordField(title: "Value", text: $header.value, look: .plain, prompt: "Value")
                        Button(role: .destructive) {
                            // A blank row just goes; one with something in it asks first.
                            if header.name.isEmpty && header.value.isEmpty { headers.removeAll { $0.id == header.id } } else { removingHeader = header.id }
                        } label: { Image(systemName: "minus.circle").accessibilityLabel(Text("Remove")) }
                            .buttonStyle(.borderless)
                            .help(Text("Remove"))
                    }
                    .labelsHidden()
                }
                HStack {
                    Spacer()
                    Button("Add Header") { headers.append(CustomHeader(name: "", value: "")) }
                }
            } header: {
                Text("Extra request headers")
            } footer: {
                Text("Sent with every request, e.g. Cloudflare Access service tokens. Stored in your Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .thinScroller()
        .task(id: model.accounts.map(\.id).joined(separator: ",")) {
            versionsLoaded = false
            await loadVersions()
        }
        .onChange(of: headers) { _, new in HeaderStore.save(new); model.resetClient() }
        .confirmationDialog("Remove this certificate?", isPresented: Binding(
            get: { removingCA != nil }, set: { if !$0 { removingCA = nil } }), presenting: removingCA) { index in
            Button("Remove", role: .destructive) { if cas.indices.contains(index) { cas.remove(at: index); saveCAs() } }
            Button("Cancel", role: .cancel) {}
        } message: { index in
            Text("“\(cas.indices.contains(index) ? certificateName(cas[index]) : "")” is no longer trusted; a server that relies on it stops connecting.")
        }
        .confirmationDialog("Remove this header?", isPresented: Binding(
            get: { removingHeader != nil }, set: { if !$0 { removingHeader = nil } }), presenting: removingHeader) { id in
            Button("Remove", role: .destructive) { headers.removeAll { $0.id == id } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It's no longer sent, and its value is deleted from your Keychain.")
        }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [.x509Certificate, UTType(filenameExtension: "pem") ?? .data, .data]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                guard certificate(from: data) != nil else {
                    importError = String(localized: "That file isn't a certificate.")
                    return
                }
                cas.append(data)
                saveCAs()
                importError = nil
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    private func saveCAs() {
        Connection.trustedCAs = cas
        model.resetClient()
    }

    /// Asks each signed-in server for its version. `/api/config` needs no password.
    private func loadVersions() async {
        var seen = Set<String>()
        var rows: [ServerVersionRow] = []
        for account in model.accounts {
            guard let environment = account.environment else { continue }
            let key = "\(account.serverKind)|\(account.serverSummary)"
            guard seen.insert(key).inserted else { continue }
            let detail: String
            do {
                let config = try await Connection.makeClient(environment).config()
                let name = [config.productName, config.version].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                detail = name.isEmpty ? String(localized: "Reachable") : name
            } catch {
                detail = String(localized: "Can't reach this server")
            }
            guard !Task.isCancelled else { return }
            rows.append(ServerVersionRow(id: key, title: account.serverSummary, detail: detail))
        }
        versions = rows
        versionsLoaded = true
    }

    private func certificate(from data: Data) -> SecCertificate? {
        if let c = SecCertificateCreateWithData(nil, data as CFData) { return c }
        let body = String(decoding: data, as: UTF8.self).components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") }.joined()
        return Data(base64Encoded: body).flatMap { SecCertificateCreateWithData(nil, $0 as CFData) }
    }

    private func certificateName(_ data: Data) -> String {
        certificate(from: data).flatMap { SecCertificateCopySubjectSummary($0) as String? } ?? "Certificate"
    }
}

/// A server address and the version string from its public config.
private struct ServerVersionRow: Identifiable {
    let id: String
    let title: String
    let detail: String
}

// MARK: About

private struct AboutSettings: View {
    @Environment(AppModel.self) private var model
    @State private var showingNotices = false
    @State private var copiedVersion = false

    private static let repo = URL(string: "https://github.com/sinhong2011/triwarden")!
    private static let support = URL(string: "mailto:support@triwarden.cc")!
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    var body: some View {
        @Bindable var updates = model.updates
        Form {
            // Who we are.
            Section {
                VStack(spacing: 8) {
                    Image(nsImage: BrandIcon.image)
                        .resizable().frame(width: 84, height: 84)
                        .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
                    Text(verbatim: "Triwarden").font(.system(size: 24, weight: .bold)).tracking(-0.3)
                    Text("A native Mac client for Vaultwarden and Bitwarden.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                    Button {
                        model.copyPlain("Triwarden \(version) (\(build))\(updates.sourceDescription.map { ", source \($0)" } ?? ""), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
                        withAnimation(.snappy) { copiedVersion = true }
                        Task { try? await Task.sleep(for: .seconds(1.5)); withAnimation(.snappy) { copiedVersion = false } }
                    } label: {
                        HStack(spacing: 6) {
                            Text(verbatim: "\(version) (\(build))").monospacedDigit()
                            Image(systemName: copiedVersion ? "checkmark" : "doc.on.doc").font(.system(size: 10, weight: .semibold))
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Color.primary.opacity(0.06), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .help(Text("Copy the version, for a bug report"))
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }

            Section {
                LabeledContent {
                    Button("Check Now") { updates.checkForUpdates() }
                        .disabled(!updates.canCheck)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Version \(updates.current)")
                            if !updates.isConfigured {
                                Text("Built from source, so updates don't come through the app. To update, pull the latest code and build again.")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let source = updates.sourceDescription {
                                    Text(verbatim: source).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            } else if let checked = updates.lastChecked {
                                Text("Last checked \(checked, format: .relative(presentation: .named))").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("Not checked yet").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "arrow.triangle.2.circlepath.circle").foregroundStyle(.secondary)
                    }
                }
                Toggle("Check for updates automatically", isOn: $updates.automaticallyChecks)
                    .disabled(!updates.isConfigured)
                Toggle("Download and install updates automatically", isOn: $updates.automaticallyDownloads)
                    .disabled(!updates.isConfigured || !updates.automaticallyChecks)
            } header: {
                Text("Updates")
            } footer: {
                Text("Updates come from this project's GitHub releases. Each one is signed; Triwarden checks the signature and Apple's notarization before installing, then relaunches.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                link("What's New in \(version)", "sparkles", Self.repo.appending(path: "releases/tag/v\(version)"))
                link("Source Code", "chevron.left.forwardslash.chevron.right", Self.repo)
                link("Report a Problem", "exclamationmark.bubble", Self.repo.appending(path: "issues/new/choose"))
                Link(destination: Self.support) {
                    HStack {
                        Label("Contact", systemImage: "envelope").labelStyle(SecondaryIconLabelStyle())
                        Spacer()
                        Text(verbatim: "support@triwarden.cc")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                    }
                    .foregroundStyle(.primary)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                link("License", "doc.text", URL(string: "https://www.gnu.org/licenses/gpl-3.0.html")!)
                Button { showingNotices = true } label: {
                    row("Acknowledgements", "heart.text.square", trailing: "chevron.right")
                }
                .buttonStyle(.plain)
            } footer: {
                Text("Free software under the GNU General Public License v3.0. Not affiliated with Bitwarden, Inc. or the Vaultwarden project.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .thinScroller()
        .sheet(isPresented: $showingNotices) { NoticesSheet() }
    }

    private func link(_ title: LocalizedStringKey, _ symbol: String, _ url: URL) -> some View {
        Link(destination: url) { row(title, symbol, trailing: "arrow.up.right") }
            .buttonStyle(.plain)
    }

    private func row(_ title: LocalizedStringKey, _ symbol: String, trailing: String) -> some View {
        HStack {
            Label(title, systemImage: symbol).labelStyle(SecondaryIconLabelStyle())
            Spacer()
            Image(systemName: trailing).font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
        }
        .foregroundStyle(.primary)
        .contentShape(.rect)
    }
}

/// A label whose icon is quiet (secondary) beside primary text.
private struct SecondaryIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.foregroundStyle(.secondary).frame(width: 20)
            configuration.title
        }
    }
}

/// The third-party notices bundled with the app (Sparkle, Argon2, EFF wordlist).
private struct NoticesSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let text: String = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Acknowledgements").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.appPrimarySmall).keyboardShortcut(.defaultAction)
            }
            .padding(16)
            Divider()
            ScrollView {
                Text(verbatim: text)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
        }
        .thinScroller()
        .frame(width: 620, height: 520)
    }
}

/// Click, then press the new key combination (needs ⌘, ⌥ or ⌃). Esc cancels.
/// Records a system-wide shortcut for one action; ✕ turns it off, ↺ goes back to the default.
private struct ShortcutRecorder: View {
    let action: GlobalAction
    @State private var shortcut: Shortcut?
    @State private var recording = false
    @State private var monitor: Any?
    @State private var problem: String?

    init(action: GlobalAction) {
        self.action = action
        _shortcut = State(initialValue: Shortcut.current(for: action))
    }

    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    /// A field like System Settings' shortcut fields: the keys as keycaps; empty, a dashed "Record Shortcut"; while
    /// recording, a firmer outline. Clear shows on hover; reset and clear are also in its context menu.
    var body: some View {
        let dark = scheme == .dark
        VStack(alignment: .trailing, spacing: 4) {
            Button { recording ? stop() : start() } label: {
                HStack(spacing: 4) {
                    if recording {
                        Text("Type shortcut…").foregroundStyle(.secondary)
                    } else if let shortcut {
                        ForEach(Array(shortcut.parts.enumerated()), id: \.offset) { _, key in
                            Text(verbatim: key)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 20)
                                .background(Color.primary.opacity(dark ? 0.12 : 0.07), in: .rect(cornerRadius: 5, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(dark ? 0.08 : 0.06)))
                        }
                    } else {
                        Text("Record Shortcut").foregroundStyle(.tertiary)
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .frame(width: 148, height: 30)
                .background(Color.primary.opacity(recording ? 0.06 : shortcut == nil ? 0 : 0.03),
                            in: .rect(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(recording ? Color.primary.opacity(0.45) : problem != nil ? Color.orange.opacity(0.7)
                                      : Color.primary.opacity(shortcut == nil ? 0.18 : 0.1),
                                      style: StrokeStyle(lineWidth: recording ? 1.5 : 1, dash: shortcut == nil && !recording ? [3, 3] : []))
                }
                .overlay(alignment: .trailing) {
                    if shortcut != nil, hovering, !recording {
                        Button { apply(nil) } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 7)
                        .help(Text("Turn off"))
                        .accessibilityLabel(Text("Turn off"))
                        .transition(.opacity)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering = inside } }
            .animation(.easeOut(duration: 0.15), value: recording)
            .appContextMenu(shortcutContextActions)
            .accessibilityLabel(Text(action.title))
            .accessibilityValue(Text(verbatim: shortcut?.display ?? ""))
            if let problem {
                Text(verbatim: problem).font(.caption).foregroundStyle(.orange).lineLimit(2)
            }
        }
        .onDisappear(perform: stop)
    }

    private var shortcutContextActions: [ActionMenuEntry] {
        var rows: [ActionMenuEntry] = []
        if let initial = action.defaultShortcut, shortcut != initial {
            rows.append(ActionMenuEntry(title: String(localized: "Reset to \(initial.display)"), symbol: "arrow.counterclockwise") { apply(initial) })
        }
        if shortcut != nil { rows.append(ActionMenuEntry(title: String(localized: "Turn off"), symbol: "xmark.circle") { apply(nil) }) }
        return rows
    }

    private func start() {
        problem = nil
        recording = true
        HotKeys.shared.pause() // or pressing a current shortcut would run it
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil } // Esc
            if let new = Shortcut(event: event) { stop(); apply(new) } else { problem = String(localized: "Include ⌘, ⌥ or ⌃") }
            return nil
        }
    }

    private func stop() {
        if recording { HotKeys.shared.resume() }
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func apply(_ new: Shortcut?) {
        if let new, let other = HotKeys.shared.owner(of: new), other != action {
            problem = String(localized: "\(new.display) is already used here")
            return
        }
        guard HotKeys.shared.bind(new, to: action) else {
            problem = new.map { String(localized: "Another app uses \($0.display)") }
            return
        }
        problem = nil
        shortcut = new
        Shortcut.set(new, for: action)
    }
}

// MARK: Shortcuts

/// System-wide shortcuts (set here), and the ones inside the app (changed in System Settings, like any app's).
private struct ShortcutsSettings: View {
    /// The menu commands and their keys, as the app's menus define them.
    private static let inApp: [(LocalizedStringKey, String)] = [
        ("Triwarden Help", "⌘?"), ("Keyboard Shortcuts", "⌃⇧/"),
        ("New Login", "⌘N"), ("New Secure Note", "⇧⌘N"), ("New Card", "⌥⌘B"), ("New Identity", "⌥⌘I"),
        ("New SSH Key", "⌥⌘K"), ("New Send", "⌥⌘S"), ("New Folder", "⌥⌘N"),
        ("Edit", "⌘E"), ("Copy Username", "⇧⌘C"), ("Copy Password", "⌥⌘C"), ("Copy One-Time Code", "⌃⌘C"),
        ("Copy Notes", "⌃⌘N"),
        ("Toggle Favorite", "⌘D"), ("Archive", "⌥⌘A"), ("Move to Trash", "⌘⌫"), ("Generator", "⌘G"),
        ("Import", "⇧⌘I"), ("Export Vault", "⇧⌘E"), ("Lock Vault", "⇧⌘L"), ("Settings", "⌘,"),
    ]

    var body: some View {
        Form {
            Section {
                ForEach(GlobalAction.allCases) { action in
                    LabeledContent {
                        ShortcutRecorder(action: action)
                    } label: {
                        Text(action.title)
                        Text(action.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Type into other apps") { AutoTypePermission() }
            } header: {
                Text("Anywhere")
            } footer: {
                Text("Works in every app. Called over a browser or an app, the palette puts its logins first, and ↵ types the username and password in (⌃↵ username, ⌥↵ password, ⇧ & submit). Typing needs Accessibility for “Triwarden Auto-Type”, a small helper inside the app, so Triwarden itself stays sandboxed. The palette's shortcut works inside the vault window too.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            WindowTitleSettings()

            Section {
                ForEach(Array(Self.inApp.enumerated()), id: \.offset) { _, entry in
                    LabeledContent(entry.0) { Keycap(keys: entry.1) }
                }
            } header: {
                Text("In Triwarden")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("To change one, add Triwarden in System Settings › Keyboard › Keyboard Shortcuts › App Shortcuts and type the menu item's name exactly.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Open Keyboard Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .thinScroller()
    }
}

/// The app's own language, chosen here: written to the app's `AppleLanguages` (read at launch), then a relaunch.
private struct LanguagePicker: View {
    /// "" follows the system.
    static let choices: [(code: String, name: String)] = [
        ("", String(localized: "System Default")), ("en", "English"), ("de", "Deutsch"), ("zh-Hant", "繁體中文"),
        ("zh-HK", "粵語"), ("zh-Hans", "简体中文"), ("ja", "日本語"),
        ("ko", "한국어"), ("fr", "Français"), ("es", "Español"), ("pl", "Polski"), ("uk", "Українська"), ("th", "ไทย"),
    ]

    /// What the app was launched with ("" = the system's choice).
    private static let atLaunch: String = (UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"]
        as? [String])?.first ?? ""

    @State private var chosen = Self.atLaunch

    var body: some View {
        LabeledContent("Language") {
            HStack(spacing: 8) {
                if chosen != Self.atLaunch {
                    Button("Relaunch to Apply") { Self.relaunch() }
                        .buttonStyle(.appPrimarySmall)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
                Picker("Language", selection: $chosen) {
                    ForEach(Self.choices.indices, id: \.self) { index in
                        let choice = Self.choices[index]
                        Text(verbatim: choice.name).tag(choice.code)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .accessibilityLabel("Language")
                .fixedSize()
            }
            .animation(.snappy(duration: 0.2), value: chosen)
        }
        .onChange(of: chosen) { _, code in
            if code.isEmpty {
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            } else {
                UserDefaults.standard.set([code], forKey: "AppleLanguages")
            }
        }
    }

    /// Opens a fresh copy once this one has quit, so the new language loads.
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; open \"$0\"", path]
        try? task.run()
        NSApp.terminate(nil)
    }
}

/// Whether the auto-type helper may type (Accessibility), with a button to ask macOS for it.
private struct AutoTypePermission: View {
    @State private var allowed: Bool?
    @State private var checked = false

    var body: some View {
        HStack(spacing: 8) {
            switch checked ? allowed : nil {
            case .some(true):
                Label("Allowed", systemImage: "checkmark.circle.fill").labelStyle(.titleAndIcon)
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            case .some(false):
                Button("Allow…") { Task { await AutoType.askPermission() } }
                    .buttonStyle(.appSecondarySmall)
            case nil:
                if checked {
                    Text("Unavailable").font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .task { await check() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await check() }
        }
    }

    private func check() async {
        allowed = await AutoType.isAllowed()
        checked = true
    }
}

/// Choose a PIN (twice), and whether it should outlive a restart.
private struct SetPINSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let account: SavedAccount
    @State private var pin = ""
    @State private var again = ""
    @State private var afterRestart = true
    @State private var busy = false
    @State private var error: String?

    private var valid: Bool { pin.count >= 4 && pin == again }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Set a PIN").font(.system(size: 17, weight: .semibold))
                Text(verbatim: account.email).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 10) {
                SecureField("PIN", text: $pin, prompt: Text("At least 4 characters"))
                    .textFieldStyle(SoftFieldStyle())
                SecureField("Again", text: $again, prompt: Text("The same PIN again"))
                    .textFieldStyle(SoftFieldStyle())
                    .onSubmit(submit)
                Toggle("Ask for the master password after a restart", isOn: $afterRestart)
                    .toggleStyle(.trailingSwitch)
                    .font(.system(size: 12))
                    .padding(.top, 4)
            }
            Group {
                if let error {
                    Text(verbatim: error).foregroundStyle(.red)
                } else if !again.isEmpty && pin != again {
                    Text("The two PINs don't match.").foregroundStyle(.orange)
                } else {
                    Text("Five wrong tries turn the PIN off; then the master password unlocks. Anyone who knows the PIN can open this account on this Mac.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 11))
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.appSecondary)
                    .keyboardShortcut(.cancelAction)
                Button {
                    submit()
                } label: {
                    HStack(spacing: 6) {
                        if busy { ProgressView().controlSize(.small).tint(.white) }
                        Text("Turn On")
                    }
                }
                .buttonStyle(.appPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(!valid || busy)
            }
        }
        .padding(22)
        .frame(width: 380)
    }

    private func submit() {
        guard valid, !busy else { return }
        busy = true
        Task {
            let ok = await model.setPIN(pin, persistent: !afterRestart, for: account.id)
            busy = false
            if ok { dismiss() } else { error = String(localized: "Couldn't set the PIN. Unlock the account and try again.") }
        }
    }
}

/// Words for inactivity timeouts, shared by Security and each account's page.
enum TimeoutLabels {
    static func minutes(_ n: Int) -> String {
        switch n {
        case 0: String(localized: "Never")
        case 60: String(localized: "1 hour")
        case 1: String(localized: "1 minute")
        default: String(localized: "\(n) minutes")
        }
    }
    static func action(_ raw: String) -> String {
        raw == "logOut" ? String(localized: "Log out") : String(localized: "Lock")
    }
}

import AuthenticationServices
import SwiftUI
import QuartzCore
import TipKit
import UserNotifications
import VaultwardenAPI

@main
struct TriwardenApp: App {
    @State private var model: AppModel
    @AppStorage(Pref.showMenuBar) private var showMenuBar = true
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    init() {
        Pref.register()
        #if DEBUG
        // Select diagnostic storage before any AppModel stored-property initializer reads accounts.
        SecretsSelfTest.prepareModelIfRequested()
        #endif
        // Tips (the vault search's, once): not in renders, self-tests or benchmarks, which must look the same every run.
        if !CommandLine.arguments.contains(where: { $0 == "--snapshot" || $0.hasPrefix("--selftest") || $0.hasPrefix("--bench") }),
           !Bench.on {
            try? Tips.configure()
        }
        // One window with its own toolbar: no system tab bar (and no View › Show Tab Bar to turn it on).
        NSWindow.allowsAutomaticWindowTabbing = false
        #if DEBUG
        ToolsBrowserSelfTest.runIfRequested()
        Snapshot.runToolsWorkspaceIfRequested()
        Snapshot.runAPIKeyJourneyIfRequested()
        Snapshot.runSSHIfRequested()
        SSHApprovalSelfTest.runIfRequested()
        SSHLockedSelfTest.runIfRequested()
        Snapshot.runSecretsIfRequested()
        Bench.runUnlockIfRequested()
        Bench.runWatchtowerIfRequested()
        CompatibilitySelfTest.runIfRequested()
        CredentialExchangeSelfTest.runIfRequested()
        SecretsSelfTest.runIfRequested()
        SecretsOnlineSelfTest.runIfRequested()
        Snapshot.runIfRequested()
        AttachmentSelfTest.runIfRequested()
        SelfTest.runIfRequested()
        CloudSelfTest.runIfRequested()
        #endif
        // Construct explicitly after diagnostic setup; do not rely on SwiftUI State's lazy default.
        let initialModel = AppModel()
        _model = State(initialValue: initialModel)
        #if DEBUG
        // `--demo`: open straight into the vault with demo items, for UI review. `--demo-full`: a lived-in vault of
        // 200+ items in folders, for screenshots.
        let full = CommandLine.arguments.contains("--demo-full")
        if full || CommandLine.arguments.contains("--demo") {
            let demo = AppModel()
            demo.items = (full ? DemoVault.items : Snapshot.demoItems) + [APIKeyTemplate.fixture]
            if full {
                demo.folders = DemoVault.folders
                demo.organizations = DemoVault.organizations
                IconStore.shared.fallbackEnvironment = .bitwardenUS // real site icons, from Bitwarden's public service
            }
            // An in-memory account only: demo/UI-test runs never show or touch the real saved accounts.
            demo.setPreviewAccounts([SavedAccount(id: "demo", email: "alex@example.com", serverKind: "selfHosted",
                                                  serverURL: "https://vault.home.arpa", kdf: .pbkdf2(iterations: 600_000),
                                                  protectedUserKey: "")])
            demo.previewUnlocked = true
            // API-key pages start hidden for new users; UI tests of those pages ask for them explicitly.
            if CommandLine.arguments.contains("--show-api-key-tools") { demo.showsAPIKeyTools = true }
            demo.phase = .vault
            _model = State(initialValue: demo)
            DemoShots.runIfRequested(demo)
        }
        #endif
    }

    private let services = ServicesProvider()

    var body: some Scene {
        // One vault window: reopening (menu bar, palette, Dock, opening the app again) brings this one back.
        Window("Triwarden", id: AppModel.mainWindowID) {
            // No window-wide tint: a tint colours menu icons, and a highlighted row would then hide its own icon.
            // System controls take the neutral global accent (ControlAccent); the app's switches set their own.
            RootView()
                .environment(model)
                .modifier(ReducedMotionPolicy())
                .modifier(LiveAppearance())
                .tracksWindowVisibility()
                .onAppear {
                    appDelegate.model = model
                    appDelegate.deliverPendingCredentialExchange()
                    Bench.markAfterCommit("first-frame")
                }
                .onContinueUserActivity(ASCredentialExchangeActivity) { activity in
                    guard let token = activity.userInfo?[ASCredentialImportToken] as? UUID else { return }
                    model.handleCredentialExchange(token: token)
                }
                .alert("Credential Exchange", isPresented: Binding(
                    get: { model.credentialExchangeError != nil },
                    set: { if !$0 { model.credentialExchangeError = nil } }
                )) {
                    Button("OK", role: .cancel) { model.credentialExchangeError = nil }
                } message: {
                    Text(model.credentialExchangeError ?? "")
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.appDidBecomeActive()
                }
                .onAppear {
                    NSApp.servicesProvider = services
                    NSUpdateDynamicServices()
                    model.startAutoLock()
                    CaptureShield.start()
                }
                // Soft pastel wash from the Liquid design under every screen.
                .containerBackground(for: .window) { WindowBackdrop() }
                // No text field takes focus just because the window was restored (macOS would offer AutoFill there).
                .noAutomaticFirstResponder()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 720)

        MenuBarExtra(isInserted: $showMenuBar) {
            MenuBarContent()
                .environment(model)
                .modifier(ReducedMotionPolicy())
                .modifier(LiveAppearance())
                .tracksWindowVisibility() // the panel stays built while it's closed
        } label: {
            Image(nsImage: MenuBarGlyph.image(pending: model.sshAgent.pendingCount > 0 || model.sshAgent.unlockRequest != nil))
                .opacity(model.isUnlocked ? 1 : 0.55)
        }
        .menuBarExtraStyle(.window)

        Window("Triwarden", id: LicenseReminderView.windowID) {
            LicenseReminderView()
                .environment(model)
                .modifier(ReducedMotionPolicy())
                .modifier(LiveAppearance())
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)

        Settings {
            SettingsView()
                .environment(model)
                .modifier(ReducedMotionPolicy())
                .modifier(LiveAppearance())
        }
        .defaultSize(width: 820, height: 640)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Login") { model.beginEditing(EditRequest(mode: .create(.login))) }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(!model.isUnlocked)
                Button("New Secure Note") { model.beginEditing(EditRequest(mode: .create(.secureNote))) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(!model.isUnlocked)
                if model.showsAPIKeyTools {
                    Button("New API Key") { model.beginAPIKey() }.disabled(!model.isUnlocked)
                }
                Menu("New Other Item") {
                    Button("Card") { model.beginEditing(EditRequest(mode: .create(.card))) }
                        .keyboardShortcut("b", modifiers: [.command, .option])
                    Button("Identity") { model.beginEditing(EditRequest(mode: .create(.identity))) }
                        .keyboardShortcut("i", modifiers: [.command, .option])
                    Button("SSH Key") { model.beginEditing(EditRequest(mode: .create(.sshKey))) }
                        .keyboardShortcut("k", modifiers: [.command, .option])
                    Divider()
                    Button("Bank Account") { model.beginEditing(EditRequest(mode: .create(.bankAccount))) }
                    Button("Driver's Licence") { model.beginEditing(EditRequest(mode: .create(.driversLicense))) }
                    Button("Passport") { model.beginEditing(EditRequest(mode: .create(.passport))) }
                }
                .disabled(!model.isUnlocked)
                Button("New Send") { model.composeNewSend() }
                    .keyboardShortcut("s", modifiers: [.command, .option])
                    .disabled(!model.isUnlocked)
                Button("New Folder…") { model.promptNewFolder() }
                    .keyboardShortcut("n", modifiers: [.command, .option])
                    .disabled(!model.isUnlocked)
                Divider()
                Button("Add Account…") { model.beginAddAccount() }
                    .disabled(!model.isUnlocked)
            }
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { model.updates.checkForUpdates() }
                    .disabled(!model.updates.canCheck)
                if model.license.isConfigured && !model.license.isRegistered {
                    Button("Buy License…") { model.showSettings(.license) }
                }
            }
            CommandGroup(replacing: .importExport) {
                Button("Import…") { model.beginImport() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                    .disabled(model.sessions.isEmpty)
                Button("Export Vault…") { model.beginExport() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(model.sessions.isEmpty)
            }
            // Its own view: read here, the selection made every ↑/↓ in the item list re-run the app's whole body (the
            // menus, the window and the vault in it), which VoiceOver felt as lag.
            CommandMenu("Item") { ItemMenuContent(model: model) }
            CommandGroup(replacing: .help) {
                Button("Triwarden Help") { model.showHelp() }
                    .keyboardShortcut("?", modifiers: .command)
                Divider()
                // No menu key: the global shortcut (⇧⌘Space by default) opens it here too, and a matching menu key
                // would toggle it twice.
                Button("Command Palette") { model.openPalette() }
                Button("Keyboard Shortcuts") { model.showShortcuts() }
                    .keyboardShortcut("/", modifiers: [.control, .shift])
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.showSettings() }
                    .keyboardShortcut(",", modifiers: .command)
                if model.showsAPIKeyTools {
                    Button("Install Terminal Helper…") { model.showHelperSetup() }
                }
                #if DEBUG
                Button { model.showNotchDemo() } label: { Text(verbatim: "Show Notch Status Demo") }
                    .keyboardShortcut("n", modifiers: [.control, .option, .command])
                #endif
            }
            CommandGroup(after: .appSettings) {
                Button("Lock Vault") { model.lock(animated: true) }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                    .disabled(!model.isUnlocked)
            }
        }
    }
}

/// The Item menu. It reads the selected item in a view of its own, so choosing another item updates this menu rather
/// than the whole app.
private struct ItemMenuContent: View {
    let model: AppModel

    var body: some View {
        let item = model.selectedItem
        // Several items picked in the list (⌘-click, ⇧-click, ⇧↓, ⌘A): Archive and Move to Trash act on all
        // of them, as the selection bar's buttons do. The multi-selection only holds items that are listed.
        let picked = model.multiSelection.count > 1 ? model.items.filter { model.multiSelection.contains($0.id) } : []
        let pickedIDs = picked.map(\.id)
        let clearPicked = { model.multiSelection = [] }
        Button("Edit") { if let item { model.guarded(item) { model.beginEditing(EditRequest(mode: .edit(item))) } } }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(item?.isSupported != true || item?.isDeleted == true)
        Divider()
        Button("Copy Username") { if let u = item?.username { model.copy(u, label: String(localized: "Username")) } }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(item?.kind != .login || item?.username == nil)
        Button("Copy Password") { if let item { model.copyPassword(item) } }
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(item?.password == nil)
        Button("Copy One-Time Code") { if let item, let t = item.totp { model.guarded(item) { model.copy(t.code(), label: String(localized: "Code")) } } }
            .keyboardShortcut("c", modifiers: [.command, .control])
            .disabled(item?.totp == nil)
        Button("Copy Notes") { if let item, let notes = item.notes, !notes.isEmpty { model.guarded(item) { model.copy(notes, label: String(localized: "Notes")) } } }
            .keyboardShortcut("n", modifiers: [.command, .control])
            .disabled(item?.notes?.isEmpty != false)
        Button("Show Password in Large Type") { if let item { model.showLargeType(item) } }
            .keyboardShortcut("t", modifiers: [.command, .option])
            .disabled(item?.password == nil)
        Divider()
        Button("Toggle Favorite") { if let item { Task { await model.toggleFavorite(item) } } }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(item?.isSupported != true || item?.isDeleted == true)
        if picked.count > 1 {
            Button("Archive \(picked.count) Items") { model.confirmBulk(.archive, pickedIDs, then: clearPicked) }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(picked.contains { $0.isDeleted || $0.isArchived || !$0.isSupported })
            Button("Move \(picked.count) Items to Trash…") { model.confirmBulk(.trash, pickedIDs, then: clearPicked) }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(picked.contains { $0.isDeleted || !$0.isSupported })
        } else {
            Button(item?.isArchived == true ? "Unarchive" : "Archive") {
                if let item { Task { await model.setArchived(item, !item.isArchived) } }
            }
            .keyboardShortcut("a", modifiers: [.command, .option])
            .disabled(item?.isSupported != true || item?.isDeleted == true)
            Button("Move to Trash…") { if let item { model.confirmTrash(item) } }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(item?.isSupported != true || item?.isDeleted == true)
        }
    }
}

/// Help › Triwarden Help (⌘?), Command Palette (the global shortcut) and Keyboard Shortcuts (⌃⇧/).
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The login and lock screens leave like a vault's inner gate: split along the middle, halves retracting up and down.
    private var gate: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .opacity,
                                              removal: .modifier(active: GateSplit(progress: 1), identity: GateSplit(progress: 0)))
    }

    /// Into the vault: the gate's heavy ease. Locking: the gate closing. Elsewhere: smooth, nothing wobbles into place.
    private var phaseAnimation: Animation {
        if model.phase.id == AppModel.Phase.vault.id { return .easeInOut(duration: 0.75) }
        return .smooth(duration: 0.45)
    }

    var body: some View {
        @Bindable var model = model
        ZStack {
            switch model.phase {
            case .login, .twoFactor, .deviceVerification, .ssoPassword:
                LoginView()
                    .frame(minWidth: 380, idealWidth: 920, maxWidth: .infinity, minHeight: 560, idealHeight: 640, maxHeight: .infinity)
                    .transition(gate)
                    .zIndex(1) // the gate opens over the vault
            case .locked, .vault:
                // Signed in: the vault is always the window; while locked, the lock lies over it as one layer.
                VaultView(initialSelection: DemoLaunch.item, initialSection: DemoLaunch.section)
                    .frame(minWidth: 380, idealWidth: 1120, minHeight: 520, idealHeight: 720)
                    // Under the lock it only shows: Tab can't move past the lock's controls to its own, and Space or a
                    // shortcut can't press them (sorting, import…).
                    .disabled(model.phase.id == AppModel.Phase.locked.id || model.accountDoor != nil)
                    .accessibilityHidden(model.phase.id == AppModel.Phase.locked.id || model.accountDoor != nil)
                    // No blur or scaling of its own behind the lock (the lock's frosted layer blurs it): a blur would lay
                    // it out under the title bar, and it would jump into place on unlock.
                    // From login it's simply already there under the gate: no fade (a gap would show) and no blur or scale.
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    .zIndex(0)
            }
        }
        // The lock lies over the window as an overlay (not a sibling): it reaches under the title bar without
        // stretching the vault's layout there, so nothing moves when it lifts.
        .overlay {
            // The whole vault locked, or one locked account picked while the others are open.
            if model.phase.id == AppModel.Phase.locked.id || model.accountDoor != nil {
                UnlockView()
                    // Appears and leaves at once: when animated, the gate's plates cover it while it does. An account's
                    // door fades in and out (switching to it, or leaving it for all accounts).
                    .transition(reduceMotion || model.accountDoor != nil ? .opacity : .identity)
            }
        }
        // The gate: plates over everything, only while they move (locking and unlocking).
        .overlay {
            if model.gate != nil { GatePlates() }
        }
        .overlay {
            if model.helpScrim {
                HelpScrim { model.dismissHelpPanels() }
            }
        }
        .background { MainWindowAnchor() }
        .onChange(of: model.showingShortcuts) { _, show in
            guard show else { return }
            model.showingShortcuts = false
            model.showShortcuts()
        }
        .animation(phaseAnimation, value: model.phase.id)
        .onAppear {
            model.openSettingsAction = { openSettings() }
            model.openMainWindowAction = { openWindow(id: AppModel.mainWindowID) }
            model.windowDidOpen()
            // Fork-style: an unregistered official build asks now and then at launch, in a window of its own.
            if model.license.takeReminder() {
                Task { try? await Task.sleep(for: .seconds(1)); openWindow(id: LicenseReminderView.windowID) }
            }
        }
        .alert("Some actions could not finish", isPresented: Binding(
            get: { model.sidebarActionError != nil }, set: { if !$0 { model.sidebarActionError = nil } })) {
                Button("OK") { model.sidebarActionError = nil }
            } message: { Text(model.sidebarActionError ?? "") }
        // Every destructive action asks here first.
        .confirmationDialog(model.confirming?.title ?? "", isPresented: Binding(
            get: { model.confirming != nil }, set: { if !$0 { model.confirming = nil } }), presenting: model.confirming) { request in
            Button(request.action, role: request.destructive ? .destructive : nil) { Task { await request.run() } }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(request.message)
        }
    }
}

extension Color {
    /// Brand blue, shared with the app icon (Assets: AccentColor, adapts to dark mode).
    static let brand = Color("AccentColor")
    /// What system controls are tinted with — menu highlights and icons, pickers, switches, sliders, the Settings
    /// sidebar: a neutral graphite (Assets: ControlAccent), so no icon or label turns blue. The brand blue is only ever
    /// a fill the app draws on purpose: primary buttons, the vault's selection, header tiles.
    static let controlTint = Color("ControlAccent")
}

extension EnvironmentValues {
    /// True inside the gate's moving halves: animated content holds still there.
    @Entry var gatePassing = false
}

/// The gate: while opening, the screen is drawn as two halves, the top one sliding up and the bottom one down, each
/// casting a shadow from its edge. Closed, it's just the screen. Animatable, so the halves move every frame.
struct GateSplit: ViewModifier, Animatable {
    var progress: CGFloat
    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        if progress <= 0.001 {
            content
        } else {
            GeometryReader { geo in
                let travel = geo.size.height / 2 + 60
                ZStack {
                    half(content, top: true, height: geo.size.height)
                        .offset(y: -progress * travel)
                    half(content, top: false, height: geo.size.height)
                        .offset(y: progress * travel)
                }
            }
            .allowsHitTesting(false)
        }
    }

    private func half(_ content: Content, top: Bool, height: CGFloat) -> some View {
        content
            // While the gate moves the door holds still in each half (it's at rest then anyway): its drawing doesn't
            // change, so SwiftUI keeps the rendered layers and only moves them. (No drawingGroup: it can't draw the
            // password field and other AppKit-backed views.)
            .environment(\.gatePassing, true)
            .mask(alignment: top ? .top : .bottom) { Rectangle().frame(height: height / 2) }
            .overlay(alignment: .top) {
                // The gate's edge: a dark seam with a thin highlight inside, so the halves read as heavy plates.
                VStack(spacing: 0) {
                    if !top { Rectangle().fill(.black.opacity(0.22)).frame(height: 2) }
                    Rectangle().fill(.white.opacity(0.4)).frame(height: 1)
                    if top { Rectangle().fill(.black.opacity(0.22)).frame(height: 2) }
                }
                .offset(y: top ? height / 2 - 3 : height / 2)
            }
            .shadow(color: .black.opacity(0.35 * Double(min(progress * 3, 1))), radius: 22, y: top ? 14 : -14)
    }
}


/// Observe preferences inside each hosted view. Scene builders can retain a captured theme value
/// while a Settings window is open; the view itself must invalidate when the preference changes.
struct LiveAppearance: ViewModifier {
    @AppStorage(Pref.appearance) private var appearance = AppearanceSetting.system
    @State private var scheme = AppearanceSetting.current.resolvedScheme(systemDark: AppearanceSetting.systemIsDark)

    func body(content: Content) -> some View {
        content
            .preferredColorScheme(scheme)
            .onAppear { refresh(animated: false) }
            .onChange(of: appearance) { _, _ in refresh(animated: true) }
            .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("AppleInterfaceThemeChangedNotification"))) { _ in
                refresh(animated: true)
            }
    }

    private func refresh(animated: Bool) {
        let next = appearance.resolvedScheme(systemDark: AppearanceSetting.systemIsDark)
        ThemeTransition.perform(to: next, animated: animated) {
            scheme = next
            appearance.apply()
        }
    }
}

/// Let Core Animation composite the appearance change without synchronously rasterizing
/// every window on the input thread. Repeated scene observers share one transition.
@MainActor
private enum ThemeTransition {
    private static var current: ColorScheme?

    static func perform(to scheme: ColorScheme, animated: Bool, changes: () -> Void) {
        guard current != scheme else { changes(); return }
        let hadAppearance = current != nil
        current = scheme
        if animated, hadAppearance, Motion.plays,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            for window in NSApp.windows where window.isVisible && !window.isMiniaturized {
                guard let content = window.contentView else { continue }
                content.wantsLayer = true
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.24
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                content.layer?.add(fade, forKey: "themeAppearance")
            }
        }
        changes()
    }
}

/// Shared typed values for the theme picker and every window.
enum AppearanceSetting: String {
    case system, light, dark

    static var current: AppearanceSetting {
        AppearanceSetting(rawValue: UserDefaults.standard.string(forKey: Pref.appearance) ?? "") ?? .system
    }

    /// The menu bar's interface style. Independent of `NSApp.appearance`, which may be forced.
    static var systemIsDark: Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }

    /// Always a concrete scheme. Passing nil leaves the last Light or Dark override in place.
    func resolvedScheme(systemDark: Bool) -> ColorScheme {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: systemDark ? .dark : .light
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: nil
        }
    }

    @MainActor
    func apply() {
        let appearance = nsAppearance
        if NSApp.appearance?.name != appearance?.name { NSApp.appearance = appearance }
        for window in NSApp.windows where window.appearance?.name != appearance?.name {
            window.appearance = appearance
        }
    }
}

/// `--demo` extras for screenshots: `--demo-section codes|generator|watchtower|sends` opens that page,
/// `--demo-item <id>` selects a demo item. Nil in release builds and normal runs.
enum DemoLaunch {
    static var section: SidebarSelection? {
        #if DEBUG
        switch value(after: "--demo-section") {
        case "codes": return .codes
        case "generator": return .generator
        case "watchtower": return .watchtower
        case "sends": return .sends
        default: return nil
        }
        #else
        return nil
        #endif
    }

    static var item: VaultItem.ID? {
        #if DEBUG
        return value(after: "--demo-item")
        #else
        return nil
        #endif
    }

    private static func value(after flag: String) -> String? {
        let args = CommandLine.arguments
        guard let at = args.firstIndex(of: flag), at + 1 < args.count else { return nil }
        return args[at + 1]
    }
}

/// Opening Triwarden again (Finder, Spotlight, the Dock) while it waits in the menu bar brings the vault window back.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    private var pendingCredentialExchangeToken: UUID?
    private let sshNotifications = SSHNotificationBridge()

    func deliverPendingCredentialExchange() {
        guard let token = pendingCredentialExchangeToken, let model else { return }
        pendingCredentialExchangeToken = nil
        model.handleCredentialExchange(token: token)
    }

    func application(_ application: NSApplication, continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        guard userActivity.activityType == ASCredentialExchangeActivity,
              let token = userActivity.userInfo?[ASCredentialImportToken] as? UUID else { return false }
        if let model {
            model.handleCredentialExchange(token: token)
        } else {
            pendingCredentialExchangeToken = token
        }
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, let model else { return true }
        model.bringToFront()
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = sshNotifications
        NotificationCenter.default.addObserver(self, selector: #selector(revealSSHApproval),
                                               name: .sshApprovalReveal, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(revealInbox),
                                               name: .inboxReveal, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(answerLoginSave(_:)),
                                               name: .loginSaveAnswer, object: nil)
        LoginSaveNotifier.registerCategories()
        // The last window closing: with "Keep running in the menu bar" on, Triwarden leaves the Dock.
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
    }

    /// Unlink cli.sock on a normal quit so clients see ENOENT instead of a stale ECONNREFUSED socket.
    /// Leaves the App Group "wanted" flag alone so the extension can still say "open Triwarden".
    func applicationWillTerminate(_ notification: Notification) {
        model?.cli.stop()
        model?.endAutoFillSessions()
        SessionPINBridge.stop()
    }

    @objc private func revealSSHApproval() {
        model?.sshAgent.reveal()
    }

    @objc private func revealInbox() {
        model?.revealInbox()
    }

    /// Save or Not Now straight from the banner: answered in place, without bringing the window forward.
    @objc private func answerLoginSave(_ note: Notification) {
        guard let model, let id = note.userInfo?["id"] as? String, let save = note.userInfo?["save"] as? Bool else { return }
        Task { await model.cli.answerSave(id, save: save) }
    }

    @objc private func windowWillClose(_ note: Notification) {
        model?.windowWillClose(note.object as? NSWindow)
    }
}

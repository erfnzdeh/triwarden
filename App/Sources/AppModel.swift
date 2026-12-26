import AppKit
import AuthenticationServices
import TriCrypto
import LocalAuthentication
import Foundation
import Observation
import SSHAgent
import SwiftUI
import UserNotifications
import VaultwardenAPI
import SecretsAgent

/// Drives the item form in the detail panel.
struct EditRequest: Identifiable {
    let id = UUID()
    let mode: EditItemSheet.Mode
    /// For a new item: what to start the form with (the command palette's "New Login “acme.com”").
    var prefill: EditItemSheet.Prefill?
}

@MainActor @Observable
final class AppModel {
    enum Phase {
        case login
        case twoFactor(providers: [String])
        /// Official cloud emailed a one-time code for this new device.
        case deviceVerification
        /// Single sign-on succeeded; the master password still has to decrypt the vault.
        case ssoPassword
        /// Signed in on this Mac, vault locked: unlock offline with the master password or Touch ID.
        case locked
        case vault
        var id: Int {
            switch self { case .login: 0; case .twoFactor: 1; case .deviceVerification: 3; case .ssoPassword: 5; case .locked: 4; case .vault: 2 }
        }
    }

    enum ServerKind: String, CaseIterable, Identifiable {
        // Self-hosted first: Triwarden is made for Vaultwarden.
        case selfHosted, bitwardenUS, bitwardenEU
        var id: Self { self }
        var label: LocalizedStringResource {
            switch self {
            case .bitwardenUS: "bitwarden.com"
            case .bitwardenEU: "bitwarden.eu"
            case .selfHosted: "Self-hosted"
            }
        }
    }

    var phase: Phase = .login {
        didSet {
            // A single sign-on in progress belongs to its own step. Leaving that step any other way (Add Account,
            // logging out the last account, locking) drops it, so a later password login's code can't be sent to it.
            if case .twoFactor = phase {} else { pendingSSOExchange = nil }
            if case .ssoPassword = phase {} else { pendingSSO = nil }
        }
    }
    /// Every account saved on this Mac, oldest first.
    private(set) var accounts: [SavedAccount] = AccountStore.accounts()
    /// Unlocked accounts. Items from all of them are merged into `items`.
    private(set) var sessions: [AccountSession] = []
    /// The account the unlock screen is asking for.
    var unlockTargetID: String?
    var unlockTarget: SavedAccount? { accounts.first { $0.id == unlockTargetID } ?? accounts.first }
    /// Sidebar filter: show one account only.
    var accountFilter: String?

    /// Which vaults the lists show, like Bitwarden's vault switcher: everything, your own items, one shared vault, or
    /// several together (your own and one shared vault, say). Vaults are named by key: "personal", or an organization id.
    enum VaultFilter: Hashable {
        case all, personal, organization(String)
        /// Two or more vaults (keys as above).
        case several(Set<String>)

        static let personalKey = "personal"

        /// "personal", "org:<id>", "set:<key>,<key>", or nil for all: how it's saved, and how the Focus filter names it.
        init(raw: String?) {
            switch raw {
            case "personal": self = .personal
            case let id? where id.hasPrefix("org:"): self = .organization(String(id.dropFirst(4)))
            case let list? where list.hasPrefix("set:"):
                self = VaultFilter(keys: Set(list.dropFirst(4).split(separator: ",").map(String.init)))
            default: self = .all
            }
        }
        var raw: String? {
            switch self {
            case .all: nil
            case .personal: "personal"
            case .organization(let id): "org:" + id
            case .several(let keys): "set:" + keys.sorted().joined(separator: ",")
            }
        }

        /// The simplest filter for a set of vaults: none (or every one in `all`) is every vault.
        init(keys: Set<String>, all: Set<String>? = nil) {
            if keys.isEmpty || all.map(keys.isSuperset) == true { self = .all }
            else if keys.count == 1, let key = keys.first {
                self = key == Self.personalKey ? .personal : .organization(key)
            } else { self = .several(keys) }
        }

        /// The vaults it lets through; nil for every vault.
        var keys: Set<String>? {
            switch self {
            case .all: nil
            case .personal: [Self.personalKey]
            case .organization(let id): [id]
            case .several(let keys): keys
            }
        }
    }

    /// Every vault there is to show: your own, and each shared vault of the account in focus.
    var allVaultKeys: Set<String> { Set([VaultFilter.personalKey] + visibleOrganizations.map(\.id)) }

    /// Whether a vault is shown (every one is, while the filter shows all vaults).
    func vaultShown(_ key: String) -> Bool { vaultFilter.keys?.contains(key) ?? true }

    /// A vault's checkbox: shows it alongside the others, or hides it. The last one shown stays (an empty list would
    /// just look broken); checking them all is All vaults again.
    func toggleVault(_ key: String) {
        var keys = vaultFilter.keys ?? allVaultKeys
        if keys.contains(key) {
            guard keys.count > 1 else { return }
            keys.remove(key)
        } else {
            keys.insert(key)
        }
        vaultFilter = VaultFilter(keys: keys, all: allVaultKeys)
    }

    /// Just this vault.
    func showOnlyVault(_ key: String) { vaultFilter = VaultFilter(keys: [key], all: allVaultKeys) }

    /// How many items a vault holds (of the account in focus), for the switcher.
    func vaultCount(_ key: String?) -> Int {
        focusedItems.filter { !$0.isDeleted && !$0.isArchived && (key == nil || ($0.organizationId ?? VaultFilter.personalKey) == key) }.count
    }

    /// Drops shared vaults that are gone (left, or their account locked) from the filter.
    private func pruneVaultFilter() {
        guard let keys = vaultFilter.keys, !organizations.isEmpty else { return }
        let known = Set([VaultFilter.personalKey] + organizations.map(\.id))
        let kept = keys.intersection(known)
        if kept != keys { vaultFilter = VaultFilter(keys: kept) }
    }

    /// The vault filter in words: "All vaults", "My vault", "Northwind", "My vault + Northwind", "3 vaults".
    var vaultFilterTitle: String {
        guard let keys = vaultFilter.keys else { return String(localized: "All vaults") }
        let names = keys.sorted { a, b in a == VaultFilter.personalKey || (b != VaultFilter.personalKey && a < b) }.map { key in
            key == VaultFilter.personalKey ? String(localized: "My vault")
                : organizations.first { $0.id == key }?.name ?? String(localized: "Shared vault")
        }
        return names.count <= 2 ? names.joined(separator: " + ") : String(localized: "\(names.count) vaults")
    }
    var vaultFilter = AppModel.keepsSearchFilters ? VaultFilter(raw: UserDefaults.standard.string(forKey: "vaultFilter")) : .all {
        didSet { sidebarSearchScope = nil; if Self.keepsSearchFilters { UserDefaults.standard.set(vaultFilter.raw, forKey: "vaultFilter") } }
    }

    /// The vault list's search filters (type, folder, favorites, codes, passkeys, Watchtower issues), kept between
    /// launches. Renders and demo runs start clear and leave the saved ones alone.
    var searchFilters = AppModel.keepsSearchFilters ? SearchFilters.load() : SearchFilters() {
        didSet { if Self.keepsSearchFilters { searchFilters.save() } }
    }
    /// Renders and demo runs start clear and leave the saved vault and filters alone.
    private static let keepsSearchFilters = !CommandLine.arguments.contains { $0 == "--snapshot" || $0.hasPrefix("--demo") }
    /// Set by ⌘F: the vault list's search field takes focus (and clears it).
    var wantsSearchFocus = false
    /// Focus the OTP page's own search field after navigation.
    var wantsCodesSearchFocus = false
    var wantsToolsSearchFocus = false
    var wantsAccessSearchFocus = false
    var requestedToolSelection: String?
    struct VaultItemDestination: Equatable {
        let accountID: String
        let itemID: String
    }
    var requestedVaultItem: VaultItemDestination?

    /// Whether an item passes the search filters (the vault itself is `vaultFilter`'s).
    func passesSearchFilters(_ item: VaultItem) -> Bool {
        let f = searchFilters
        if let type = f.type, item.kind != VaultItem.Kind(type) { return false }
        if let folder = f.folder, !(item.folderName == folder || item.folderName?.hasPrefix(folder + "/") == true) { return false }
        if f.favorites, !item.favorite { return false }
        if f.hasCode, !item.hasTOTP { return false }
        if f.hasPasskey, !item.hasPasskey { return false }
        if f.hasIssue, item.passwordIssue(breaches: breachCounts) == nil { return false }
        return true
    }

    /// Clears every search filter and shows every vault again.
    func clearSearchFilters() {
        searchFilters = SearchFilters()
        if vaultFilter != .all { vaultFilter = .all }
    }

    /// The vault a Focus asked for (Focus filter), and the one chosen before it, to go back to when the Focus ends.
    private var focusVault: String?
    private var vaultBeforeFocus: VaultFilter?

    func applyFocusVault(_ raw: String?) {
        if let raw {
            if focusVault == nil { vaultBeforeFocus = vaultFilter }
            focusVault = raw
            vaultFilter = VaultFilter(raw: raw)
        } else if focusVault != nil {
            vaultFilter = vaultBeforeFocus ?? .all
            focusVault = nil
            vaultBeforeFocus = nil
        }
    }

    /// One account in focus (picked in the sidebar's account switcher), or nil for every open account together.
    var accountFocus: String? = UserDefaults.standard.string(forKey: "accountFocus") {
        didSet {
            sidebarSearchScope = nil
            UserDefaults.standard.set(accountFocus, forKey: "accountFocus")
            if let id = focusedAccountID, isUnlocked(id), let folder = searchFilters.folder,
               !FolderScope.containsPath(folder, in: visibleFolders) {
                searchFilters.folder = nil
            }
            updateAccountDoor()
        }
    }
    /// A locked account picked while the vault is open: its vault door lies over the window until it's unlocked (the
    /// door opens onto its vault) or left (Show all accounts, Esc).
    var accountDoor: String?

    /// Shows the door for the focused account when it's locked; lifts it when the focus moves to an open one.
    func updateAccountDoor() {
        guard !unlockOpening else { return } // mid-opening: enterVault lifts it
        guard phase.id == Phase.vault.id, let id = focusedAccountID, !isUnlocked(id) else {
            if accountDoor != nil { withAnimation(.easeOut(duration: 0.25)) { accountDoor = nil } }
            return
        }
        if accountDoor != id { errorMessage = nil }
        unlockTargetID = id
        if accountDoor == nil {
            withAnimation(.easeOut(duration: 0.25)) { accountDoor = id }
        } else {
            accountDoor = id
        }
    }
    /// The focused account, while it still exists and there's more than one to choose from.
    var focusedAccountID: String? {
        guard accounts.count > 1, let id = accountFocus, accounts.contains(where: { $0.id == id }) else { return nil }
        return id
    }
    /// The items of the account in focus (every open account's when none is).
    var focusedItems: [VaultItem] {
        guard let id = focusedAccountID else { return items }
        return items.filter { $0.accountId == id }
    }
    /// The folders of the account in focus (every open account's when none is), for the sidebar's folder tree.
    var visibleFolders: [Grouping] {
        guard let id = focusedAccountID else { return folders }
        return session(for: id)?.folders ?? []
    }
    /// Sorted, unique folder names of the account in focus (every open account's when none is).
    var visibleFolderNames: [String] { FolderScope.uniqueSortedNames(visibleFolders) }
    /// The organizations of the account in focus (all of them when none is).
    var visibleOrganizations: [Grouping] {
        guard let id = focusedAccountID else { return organizations }
        return session(for: id)?.organizations ?? []
    }

    /// Whether an item is in the vault the filter (and the account in focus) shows.
    func inVault(_ item: VaultItem) -> Bool {
        if let focus = focusedAccountID, item.accountId != focus { return false }
        return switch vaultFilter {
        case .all: true
        case .personal: item.organizationId == nil
        case .organization(let id): item.organizationId == id
        case .several(let keys): keys.contains(item.organizationId ?? VaultFilter.personalKey)
        }
    }

    /// Every open account's equivalent domains.
    var equivalentDomains: EquivalentDomains { EquivalentDomains(groups: sessions.flatMap(\.equivalents.groups)) }

    /// The items in the chosen vault.
    var vaultItems: [VaultItem] { vaultFilter == .all && focusedAccountID == nil ? items : items.filter(inVault) }
    /// True while adding another account from an unlocked vault (login screen can be cancelled).
    var addingAccount = false
    var items: [VaultItem] = [] {
        didSet { frontTabMatches = nil; titleMatchCache = nil }
    }
    /// Only offsets into the current vault. Never keep a second copy of credentials after lock.
    @ObservationIgnored var frontTabMatches: (host: String, page: URL?, groups: [Set<String>], indices: [Int])?
    /// The same for the window's title (see WindowTitleRules).
    @ObservationIgnored var titleMatchCache: (title: String, general: AutoTypeRule?, matches: [WindowTitleMatch])?
    /// Items picked together in the list (⌘-click, ⇧-click, ⌘A) for one action on all of them.
    var multiSelection: Set<String> = []

    /// Moving items into an organization, or changing an organization item's collections.
    enum OrganizationSheet: Identifiable {
        case share([String]), collections(String)
        var id: String {
            switch self { case .share(let ids): "share:" + ids.joined(separator: ","); case .collections(let id): "collections:" + id }
        }
    }
    var organizationSheet: OrganizationSheet?
    /// The organization whose event log is open.
    var eventLogFor: String?

    /// Selected item, shared by the list, detail and the Item menu commands.
    var selectedID: VaultItem.ID?
    var selectedItem: VaultItem? { items.first { $0.id == selectedID } }
    /// True while the New Folder prompt is showing.
    var promptingNewFolder = false
    /// Set to open the Keyboard Shortcuts window (from the palette); the root view opens it and clears this.
    var showingShortcuts = false
    /// The folder (path) whose Rename sheet is open.
    var renamingFolder: String?
    /// The last rename (old path, new path), so the sidebar's selection can follow it.
    var renamedFolder: (old: String, new: String)?
    /// The folder a new one goes inside (its path), when it was asked for from that folder's menu.
    var newFolderParent: String?

    /// The New Folder prompt, for a folder inside `parent` (a path like "Work/Servers"), or at the top.
    func promptNewFolder(in parent: String? = nil, accountIDs: [String]? = nil) {
        folderContextAccountIDs = accountIDs
        newFolderParent = parent
        promptingNewFolder = true
    }
    /// Non-nil while an item form is open in the detail panel (new, clone, or edit).
    var editing: EditRequest?
    /// A credential reference for guided local tool setup; never a copied key value.
    var toolLaunchReference: ToolLaunchReference?
    /// The form in the detail panel, if one is open.
    var newItemForm: EditRequest? { editing }
    /// The form has input in it (it reports this), so leaving it asks first.
    var newItemFormDirty = false
    /// What to do once "Discard this new item?" is answered with Discard.
    var pendingLeave: (() -> Void)?
    /// The item selected before the new-item form opened, shown again if it's cancelled.
    private var selectionBeforeForm: VaultItem.ID?

    /// Opens an item form in the detail panel. A new item or clone steps the list's selection aside; an edit keeps
    /// that item selected. Leaving a form with input in it asks first.
    func beginEditing(_ originalRequest: EditRequest) {
        var request = originalRequest
        if case .create(.login) = request.mode, let browserPrefill = foreground.flatMap(PaletteCreate.prefill) {
            if var prefill = request.prefill {
                // A typed domain or another guided flow wins; fill only the pieces it did not supply.
                if prefill.name.isEmpty { prefill.name = browserPrefill.name }
                if prefill.uri.isEmpty { prefill.uri = browserPrefill.uri }
                request.prefill = prefill
            } else {
                request.prefill = browserPrefill
            }
        }
        switch request.mode {
        case .edit(let item), .clone(let item): guard item.isSupported, allowMutation([item.id]) else { return }
        case .create: break
        }
        leaveNewItemForm { [self] in
            switch request.mode {
            case .edit(let item), .clone(let item): guard allowMutation([item.id]) else { return }
            case .create: break
            }
            if case .edit(let item) = request.mode {
                selectionBeforeForm = nil
                selectedID = item.id
            } else {
                selectionBeforeForm = selectedID
                selectedID = nil
            }
            editing = request
        }
    }

    /// Runs `action` once the new-item form (if open) is out of the way: at once when it's empty, after
    /// "Discard this new item?" when it has input.
    func leaveNewItemForm(then action: @escaping () -> Void) {
        guard newItemForm != nil else { action(); return }
        if newItemFormDirty { pendingLeave = action } else { closeNewItemForm(restoringSelection: false); action() }
    }

    /// The answer to "Discard this new item?".
    func discardNewItemAndLeave() {
        let action = pendingLeave
        pendingLeave = nil
        closeNewItemForm(restoringSelection: false)
        action?()
    }

    /// Closes the form. Cancelling a new item or clone shows the item selected before it; cancelling an edit
    /// shows that same item.
    func closeNewItemForm(restoringSelection: Bool = true) {
        guard let editing else { return }
        let restore = restoringSelection && !editing.mode.isEdit
        self.editing = nil
        newItemFormDirty = false
        if restore, selectedID == nil { selectedID = selectionBeforeForm }
        selectionBeforeForm = nil
    }
    /// The import or export sheet; an import may start with a file (dropped on the window) or Credential Exchange.
    var transfer: Transfer?
    var importAccountIDs: [String]? = nil

    /// A Credential Exchange import waiting for the user to unlock (or sign in).
    struct CredentialExchangePayload: Sendable {
        let id = UUID()
        let sourceName: String
        let preview: ImportPreview
    }
    var pendingCredentialExchange: CredentialExchangePayload?
    var credentialExchangeError: String?
    private var handledCredentialExchangeTokens: Set<UUID> = []

    enum Transfer: Identifiable {
        case export(accountId: String?)
        case importFile(URL?)
        case importPreview(id: UUID, sourceName: String, preview: ImportPreview)
        var id: String {
            switch self {
            case .export(let account): "export-" + (account ?? "")
            case .importFile(let url): "import-" + (url?.path ?? "")
            case .importPreview(let id, _, _): "import-cx-" + id.uuidString
            }
        }
    }

    func beginExport(accountId: String? = nil) { bringToFront(); transfer = .export(accountId: accountId) }
    func beginImport(_ url: URL? = nil, accountIDs: [String]? = nil) { importAccountIDs = accountIDs; bringToFront(); transfer = .importFile(url) }

    /// Receives a macOS Credential Exchange (CXP/CXF) import token from another password manager (e.g. Apple Passwords).
    func handleCredentialExchange(token: UUID) {
        guard handledCredentialExchangeTokens.insert(token).inserted else { return }
        bringToFront()
        credentialExchangeError = nil
        Task {
            do {
                let manager = ASCredentialImportManager()
                let exported = try await manager.importCredentials(token: token)
                let preview = try VaultImport.credentialExchange(exported)
                let source = exported.exporterDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
                let sourceName = source.isEmpty ? String(localized: "Another Password Manager") : source
                let payload = CredentialExchangePayload(sourceName: sourceName, preview: preview)
                if phase.id == Phase.vault.id, !sessions.isEmpty {
                    importAccountIDs = nil
                    transfer = .importPreview(id: payload.id, sourceName: payload.sourceName, preview: payload.preview)
                } else {
                    pendingCredentialExchange = payload
                }
            } catch ImportError.empty {
                credentialExchangeError = String(localized: "There were no credentials to import.")
            } catch ImportError.unsupported {
                credentialExchangeError = String(localized: "None of the shared credentials could be imported into Triwarden.")
            } catch {
                credentialExchangeError = String(localized: "Couldn't read the shared credentials: \(error.localizedDescription)")
            }
        }
    }

    func presentPendingCredentialExchangeIfReady() {
        guard phase.id == Phase.vault.id, !sessions.isEmpty, let payload = pendingCredentialExchange else { return }
        pendingCredentialExchange = nil
        importAccountIDs = nil
        transfer = .importPreview(id: payload.id, sourceName: payload.sourceName, preview: payload.preview)
    }

    func cancelPendingCredentialExchange() {
        pendingCredentialExchange = nil
        credentialExchangeError = nil
    }

    /// Checks a master password offline (re-entry before an export).
    /// An item that asks for the master password, waiting for it before `action` runs.
    struct RepromptRequest: Identifiable {
        let id = UUID()
        let item: VaultItem
        let action: () -> Void
    }
    var repromptRequest: RepromptRequest?
    /// Items confirmed a moment ago: reveal then copy shouldn't ask twice.
    private var repromptPassed: [String: Date] = [:]

    /// Runs `action` at once, unless the item asks for the master password first (Bitwarden's "master password
    /// re-prompt"): then after it's entered (or Touch ID), and for the next minute without asking again.
    func guarded(_ item: VaultItem, _ action: @escaping () -> Void) {
        guard item.reprompt, repromptPassed[item.id].map({ Date.now.timeIntervalSince($0) > 60 }) ?? true else {
            action(); return
        }
        bringToFront()
        repromptRequest = RepromptRequest(item: item, action: action)
    }

    func passReprompt(_ request: RepromptRequest) {
        repromptPassed[request.item.id] = .now
        repromptRequest = nil
        request.action()
    }

    func isRepromptPassed(_ item: VaultItem) -> Bool {
        !item.reprompt || (repromptPassed[item.id].map { Date.now.timeIntervalSince($0) <= 60 } ?? false)
    }

    func verifyMasterPassword(_ password: String, accountId: String) -> Bool {
        AccountStore.unlock(accountId, password: password) != nil
    }
    /// True while ⌥ is held: reveals masked fields.
    var optionHeld = false
    var hasSyncError: Bool { sessions.contains { $0.lastSyncError != nil } }
    var isOnline: Bool {
        !sessions.isEmpty && sessions.allSatisfy {
            $0.lastSyncError == nil && ($0.lastSynced.map { Date.now.timeIntervalSince($0) < 330 } ?? false)
        }
    }
    var folders: [Grouping] = []
    var sends: [SendItem] = []
    var selectedSendID: SendItem.ID?
    var composingSend = false
    /// The Send being edited in the composer.
    var editingSend: SendItem?
    /// Organizations, each with its collections as children.
    var organizations: [Grouping] = []
    var skippedOrgItems = 0
    var isBusy = false
    var errorMessage: String?

    var serverKind = ServerKind(rawValue: UserDefaults.standard.string(forKey: "serverKind") ?? "") ?? .selfHosted
    var serverURL = UserDefaults.standard.string(forKey: "serverURL") ?? "https://"
    var email = UserDefaults.standard.string(forKey: "email") ?? ""
    /// Optional "Custom environment" fields for self-hosted servers (empty = derive from the server URL).
    var customWebVault = ""
    var customAPI = ""
    var customIdentity = ""
    var customIcons = ""
    var customNotifications = ""
    var hasCustomURLs: Bool {
        ![customWebVault, customAPI, customIdentity, customIcons, customNotifications]
            .allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    var isUnlocked: Bool { phase.id == Phase.vault.id && (!sessions.isEmpty || previewUnlocked) }
    /// A decrypted vault the menu bar can search and copy from: the open one, or one left open while another account
    /// is being added (that puts the window on the login screen, but the other vault stays open behind it).
    var hasOpenVault: Bool { !sessions.isEmpty || previewUnlocked }
    /// Nothing signed in on this Mac: the main window is on the login screen (or part-way through signing in, on
    /// two-step, device verification or SSO's master password), and no vault is open. There is nothing to unlock, so
    /// the menu bar offers signing in rather than a lock.
    var isSignedOut: Bool {
        guard !hasOpenVault else { return false }
        return switch phase {
        case .login, .twoFactor, .deviceVerification, .ssoPassword: true
        case .locked, .vault: false
        }
    }
    /// Snapshots and `--demo`: treat demo items as an unlocked vault.
    var previewUnlocked = false

    /// Most recent successful sync across accounts; nil while showing cached data only.
    var lastSynced: Date? { sessions.compactMap(\.lastSynced).max() }
    var isSyncing: Bool { sessions.contains(where: \.isSyncing) }
    /// Whether any locked account can be opened with Touch ID (unlock screen).
    var touchIDEnabled = false
    /// What that quick unlock asks for: Touch ID, or the Mac password / Apple Watch on a Mac without Touch ID.
    var quickUnlock: AccountStore.QuickUnlockMethod = .touchID

    /// Serves SSH key items to ssh/git while unlocked (setup in Developer settings; permissions in Access).
    @ObservationIgnored private(set) var sshAgent: SSHAgentService!
    @ObservationIgnored private(set) var cli: CLIBridge!
    @ObservationIgnored private(set) var secrets: SecretsController!
    @ObservationIgnored private var notchStatus: NotchStatusController?
    /// The notch, when it is set to take approval requests and can be seen now.
    var notchForApprovals: NotchStatusController? { notchStatus?.canPresentRequest() == true ? notchStatus : nil }
    var notch: NotchStatusController? { notchStatus }
    /// The menu bar's way into the notch list, for anyone not using a pointer.
    func revealAccessStatus() {
        if let notchStatus { notchStatus.reveal() } else { requestedSection = .access; bringToFront() }
    }
    #if DEBUG
    func showNotchDemo() { notchStatus?.showDemo() }
    #endif
    @ObservationIgnored private let developerPreferences: UserDefaults?
    static let apiKeyToolsPreference = "showLocalAPIKeyTools"
    /// A visibility preference, not a permission or a switch for configured launch services.
    var showsAPIKeyTools = false {
        didSet { developerPreferences?.set(showsAPIKeyTools, forKey: Self.apiKeyToolsPreference) }
    }
    var showingToolGuide = false
    var showingHelperSetup = false
    let updates: Updater
    /// Fork-style licensing: everything works unregistered; official builds remind now and then.
    let license = License()

    /// The app's live model, for App Intents and the CLI bridge.
    nonisolated(unsafe) static weak var current: AppModel?

    /// Self-tests only: requests the server refused as malformed (400/422). In the app these are a toast; in a
    /// self-test a newer server rejecting a shape we still send must fail the run, even when no later check
    /// happens to look at the item that was never written. See docs/COMPATIBILITY.md.
    static let recordsServerRejections = CommandLine.arguments.contains { $0.hasPrefix("--selftest") }
    static var serverRejections: [String] = []

    init(secretsFactory: ((AppModel) -> SecretsController)? = nil) {
        // No updater while testing, rendering snapshots, previewing or showing the demo vault.
        let quiet = CommandLine.arguments.contains { ["--selftest", "--snapshot"].contains($0) || $0.hasPrefix("--selftest") || $0.hasPrefix("--demo") }
            || ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
        developerPreferences = quiet ? nil : .standard
        updates = Updater(start: !quiet)
        AttachmentFiles.wipe() // leftovers from a crash
        Self.current = self
        sshAgent = SSHAgentService(model: self)
        let tooling = CommandLine.arguments.contains { $0.hasPrefix("--selftest") || $0 == "--snapshot" }
            || ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" // Xcode canvas
        if !tooling, UserDefaults.standard.bool(forKey: Pref.sshAgent) { sshAgent.start() }
        cli = CLIBridge(model: self)
        secrets = secretsFactory?(self) ?? SecretsController(model: self, start: !tooling && !CommandLine.arguments.contains(where: { $0.hasPrefix("--demo") }))
        let saved = developerPreferences?.object(forKey: Self.apiKeyToolsPreference) as? Bool
        showsAPIKeyTools = ToolGuide.showsTools(saved: saved, hasTools: !secrets.profiles.isEmpty || secrets.lastError != nil)
        if saved == nil { developerPreferences?.set(showsAPIKeyTools, forKey: Self.apiKeyToolsPreference) }
        if !tooling { cli.refreshRunning() }
        if !tooling { notchStatus = NotchStatusController(model: self) }
        if !tooling {
            trackForegroundApps()
            // The palette and its global shortcut from launch, not from when a window first appears (the app may
            // start in the menu bar only).
            DispatchQueue.main.async { [weak self] in self?.installPalette() }
        }
        IconStore.shared.makeSession = { [weak self] in self?.makeSession() ?? .shared }
        AccountStore.onSessionPINChange = { [weak self] in
            Task { @MainActor [weak self] in self?.pinRevision += 1 }
        }
        refreshAccounts()
        if !accounts.isEmpty { phase = .locked }
    }

    private func refreshAccounts() {
        accounts = AccountStore.accounts()
        if unlockTargetID == nil || !accounts.contains(where: { $0.id == unlockTargetID }) {
            unlockTargetID = accounts.first { a in a.id == accountFocus && !sessions.contains { $0.id == a.id } }?.id
                ?? accounts.first { a in !sessions.contains { $0.id == a.id } }?.id ?? accounts.first?.id
        }
        let quick = accounts.filter { a in AccountStore.isTouchIDEnabled(a.id) && !sessions.contains { $0.id == a.id } }
        touchIDEnabled = !quick.isEmpty
        quickUnlock = quick.contains { AccountStore.quickUnlockMethod($0.id) == .macPassword } ? .macPassword : .touchID
    }

    func session(for accountId: String) -> AccountSession? { sessions.first { $0.id == accountId } }

    // MARK: Watchtower

    /// Item id → times seen in breaches; nil until the user runs a check.
    var breachCounts: [String: Int]?
    var breachesCheckedAt: Date?
    var isCheckingBreaches = false

    func checkBreaches() async {
        isCheckingBreaches = true
        defer { isCheckingBreaches = false }
        let logins = items.filter { !$0.isDeleted && $0.password != nil }
        do {
            let counts = try await PwnedPasswords.check(Set(logins.compactMap(\.password)), session: makeSession())
            breachCounts = Dictionary(logins.map { ($0.id, counts[$0.password!] ?? 0) }, uniquingKeysWith: { a, _ in a })
            breachesCheckedAt = .now
        } catch {
            flash(String(localized: "Couldn't reach Have I Been Pwned. Try again later."))
        }
    }

    /// Logins with any locally-detectable issue (sidebar badge).
    var watchtowerIssueCount: Int { WatchtowerReport.countProblems(in: items, breaches: breachCounts) }

    #if DEBUG
    /// Snapshot/demo only: pretend these accounts are saved.
    /// Previews, snapshots and `--demo`: in-memory accounts, no Touch ID (it would prompt for real).
    func setPreviewAccounts(_ accounts: [SavedAccount]) {
        self.accounts = accounts
        unlockTargetID = accounts.first?.id
        touchIDEnabled = false
    }
    #endif
    func isUnlocked(_ accountId: String) -> Bool { session(for: accountId) != nil }
    func isTouchIDEnabled(_ accountId: String) -> Bool { AccountStore.isTouchIDEnabled(accountId) }

    // MARK: Sign-in requests

    /// Another device asking this one to approve its sign-in.
    struct SignInPrompt: Identifiable {
        var id: String { request.id }
        let accountId: String
        let email: String
        let request: SignInRequest
        let fingerprint: [String]
    }
    var signInPrompt: SignInPrompt?
    private var signInWatch: Task<Void, Never>?
    private var answeredSignIns: Set<String> = []

    /// While a vault is open, looks for sign-in requests every 30 seconds.
    private func watchSignIns() {
        guard signInWatch == nil, !sessions.isEmpty, !previewUnlocked else { return }
        signInWatch = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkSignIns()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func checkSignIns() async {
        guard signInPrompt == nil else { return }
        for session in sessions {
            guard let pending = try? await session.pendingSignIns() else { continue }
            // Requests expire after 15 minutes.
            let fresh = pending.filter { request in
                !answeredSignIns.contains(request.id)
                    && (request.created.flatMap(VaultDecoder.date).map { Date.now.timeIntervalSince($0) < 15 * 60 } ?? true)
            }
            if let request = fresh.first {
                signInPrompt = SignInPrompt(accountId: session.id, email: session.account.email, request: request,
                                            fingerprint: session.fingerprint(of: request))
                bringToFront()
                NSApp.requestUserAttention(.criticalRequest)
                return
            }
        }
    }

    func answerSignIn(_ prompt: SignInPrompt, approve: Bool) async {
        answeredSignIns.insert(prompt.request.id)
        signInPrompt = nil
        guard let session = session(for: prompt.accountId) else { return }
        do {
            try await session.answer(prompt.request, approve: approve)
            flash(approve ? String(localized: "Sign-in approved") : String(localized: "Sign-in denied"))
        } catch { _ = failed(error) }
    }

    /// Merges every unlocked account into one list.
    private func rebuild() {
        let multi = sessions.count > 1
        items = sessions.flatMap(\.items).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        folders = sessions.flatMap(\.folders)
        organizations = sessions.flatMap(\.organizations)
        sends = sessions.flatMap(\.sends)
        if let id = selectedSendID, !sends.contains(where: { $0.id == id }) { selectedSendID = nil }
        skippedOrgItems = sessions.reduce(0) { $0 + $1.hiddenCount }
        if !multi { accountFilter = nil }
        pruneVaultFilter()
        if let id = selectedID, !items.contains(where: { $0.id == id }) { selectedID = nil }
        AutoFillIdentities.publish(items, equivalents: equivalentDomains)
        if sessions.isEmpty { signInWatch?.cancel(); signInWatch = nil } else { watchSignIns() }
    }

    enum ServerStatus: Equatable {
        case unknown, checking
        case reachable(product: String, version: String?)
        case unreachable(String)
    }
    var serverStatus: ServerStatus = .unknown
    private var statusTask: Task<Void, Never>?

    /// Bumped each time Quick Search opens, so the panel resets and focuses.
    var quickSearchNonce = 0
    /// Identifies the opening that closed, so an old dismissal cannot clear a new opening’s focus.
    var quickSearchDismissNonce = 0
    /// Where the palette or the menu bar panel was called from (see ForegroundContext).
    var foreground: ForegroundContext? {
        didSet { if foreground?.host != oldValue?.host { frontTabMatches = nil } }
    }
    @ObservationIgnored var frontTabRead: Task<Void, Never>?
    @ObservationIgnored var windowTitleRead: Task<Void, Never>?
    /// The last app the user was in other than Triwarden.
    @ObservationIgnored var lastOtherApp: NSRunningApplication?
    /// Snapshots: keep the context they set instead of reading the real front app.
    @ObservationIgnored var foregroundPinned = false
    @ObservationIgnored private var palette: QuickSearchController?

    /// The floating palette, and every system-wide shortcut (Settings › Shortcuts).
    func installPalette() {
        guard palette == nil else { return }
        let controller = QuickSearchController(model: self)
        palette = controller
        controller.prepare()
        openPalette = { controller.show() }
        let keys = HotKeys.shared
        keys.install(.palette) { controller.toggle() }
        keys.install(.fill) { [weak self] in self?.fillForeground() }
        keys.install(.showWindow) { [weak self] in self?.bringToFront() }
        keys.install(.generate) { [weak self] in
            self?.copy(PasswordGenerator.saved.generate(), label: String(localized: "New password"))
        }
        keys.install(.lock) { [weak self] in
            guard let self, self.isUnlocked else { return }
            self.lock(animated: true)
        }
    }

    /// Opens the command palette (set by the app; the search box, the Help menu and the global shortcut all use it).
    @ObservationIgnored var openPalette: () -> Void = {}
    /// The vault window, so Help and Keyboard Shortcuts can sit in its center and dim it.
    @ObservationIgnored weak var mainWindow: NSWindow?
    /// True while Help or Keyboard Shortcuts is open. The vault window draws a scrim from this.
    var helpScrim = false
    @ObservationIgnored private var shortcutsWindow: GlassWindow?
    @ObservationIgnored private var helpWindow: GlassWindow?

    func showShortcuts() {
        if shortcutsWindow == nil {
            shortcutsWindow = GlassWindow(model: self, title: String(localized: "Keyboard Shortcuts"),
                                          size: NSSize(width: 960, height: 680), minSize: NSSize(width: 860, height: 560)) {
                AnyView(KeyboardShortcutsView())
            }
        }
        shortcutsWindow?.show()
    }

    func showHelp() {
        if helpWindow == nil {
            helpWindow = GlassWindow(model: self, title: String(localized: "Triwarden Help"),
                                     size: NSSize(width: 820, height: 560), minSize: NSSize(width: 720, height: 480)) {
                AnyView(HelpGuideView())
            }
        }
        helpWindow?.show()
    }

    func dismissHelpPanels() {
        shortcutsWindow?.close()
        helpWindow?.close()
    }

    func refreshHelpScrim() {
        let on = (shortcutsWindow?.isShown == true) || (helpWindow?.isShown == true)
        guard helpScrim != on else { return }
        if Motion.isReduced {
            helpScrim = on
        } else {
            withAnimation(.easeOut(duration: 0.22)) { helpScrim = on }
        }
    }
    /// SwiftUI's `openSettings`, captured by the main window (it only exists inside a scene).
    @ObservationIgnored var openSettingsAction: () -> Void = {}

    /// Brings the app forward and opens Settings (from the menu bar, the palette, the account menu). With an account,
    /// Settings › Accounts opens on that account's details.
    func showSettings(_ pane: SettingsView.Pane? = nil, account: String? = nil) {
        UserDefaults.standard.set(account.map { "account:\($0)" } ?? (pane ?? .general).rawValue, forKey: SettingsView.paneKey)
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate()
        openSettingsAction()
    }
    /// Sidebar destination asked for from outside the vault view (palette commands).
    var sidebarActionError: String?
    var sidebarSearchRequest = UUID()
    var sidebarSearchScope: SidebarScope?
    var folderContextAccountIDs: [String]?
    var sendContextAccountIDs: [String]?
    /// Asks the Sends page to focus its search field (sidebar's "Search Sends").
    var sendSearchRequest = UUID()
    var newSendKind = SendComposer.Kind.text
    var newSendNonce = UUID()
    /// "Share by Link…": the composer opens already filled in from an item; cleared when it dismisses.
    var newSendPrefill: SendPrefill?
    var expiredSendsOnly = false
    var generatorRequest = UUID()
    var watchtowerIssueFilter: WatchtowerReport.Issue?
    var requestedSection: SidebarSelection?
    /// An item to point out on the Watchtower page (from its detail): the page scrolls to it and highlights it.
    var watchtowerFocus: String?

    /// Opens Watchtower at an item's issue.
    func showInWatchtower(_ item: VaultItem) {
        watchtowerFocus = item.id
        requestedSection = .watchtower
    }

    /// Reused-password cleanup on Watchtower, for this unlock: the logins picked to keep their password (one per
    /// group), and the ones given a new password from there, still to be changed on their site. Item IDs only;
    /// cleared on lock.
    var reuseKeepers: Set<String> = []
    var reuseFollowUps: [String] = []

    /// Keeps this login's password and hands the rest of its group the change.
    func keepReused(_ item: VaultItem, group: [VaultItem]) {
        reuseKeepers.subtract(group.map(\.id))
        reuseKeepers.insert(item.id)
    }

    /// Opens the login's editor with the password generator showing; once saved, it waits under "Finish on each
    /// site" until the site has the new password too.
    func newPasswordForReused(_ item: VaultItem) {
        guarded(item) { [weak self] in
            guard let self else { return }
            if !reuseFollowUps.contains(item.id) { reuseFollowUps.append(item.id) }
            beginEditing(EditRequest(mode: .edit(item), prefill: EditItemSheet.Prefill(openGenerator: true)))
        }
    }
    /// Asks the vault window to show its list filtered by this text (the palette's "Show all results").
    var requestedFilter: String?
    var showingGenerator = false

    /// A destructive action waiting for “Are you sure?” (one dialog for the whole app).
    struct ConfirmRequest: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let action: String
        var destructive = true
        let run: @MainActor () async -> Void
    }
    var confirming: ConfirmRequest?

    func confirm(_ title: String, message: String, action: String, destructive: Bool = true, run: @escaping @MainActor () async -> Void) {
        confirming = ConfirmRequest(title: title, message: message, action: action, destructive: destructive, run: run)
    }

    /// Asks, then moves the item to Trash (the toast and ⌘Z can still take it back). Every delete asks first.
    func confirmTrash(_ item: VaultItem) {
        guard allowMutation([item.id]) else { return }
        let message = isCloud(item.accountId) ? String(localized: "You can restore it from Trash for \(Self.cloudTrashDays) days.")
                                    : String(localized: "You can restore it from Trash later.")
        confirm(String(localized: "Move “\(item.name)” to Trash?"), message: message,
                action: String(localized: "Move to Trash")) { [weak self] in await self?.trash(item) }
    }

    /// Asks, then deletes a trashed item for good.
    func confirmDeleteForever(_ item: VaultItem) {
        guard allowMutation([item.id]) else { return }
        confirm(String(localized: "Delete “\(item.name)” forever?"), message: String(localized: "This can't be undone."),
                action: String(localized: "Delete Forever")) { [weak self] in await self?.deleteForever(item) }
    }

    /// Asks, then deletes a Send (its link stops working).
    func confirmDeleteSend(_ send: SendItem) {
        confirm(String(localized: "Delete “\(send.name)”?"), message: String(localized: "Its link stops working right away."),
                action: String(localized: "Delete")) { [weak self] in await self?.deleteSend(send) }
    }

    /// Asks, then deletes a folder; its items stay, with no folder.
    func confirmDeleteFolder(name: String, ids: [String]) {
        confirm(String(localized: "Delete the folder “\(name)”?"), message: String(localized: "Its items aren't deleted; they move out of the folder."),
                action: String(localized: "Delete Folder")) { [weak self] in
            for id in ids { await self?.deleteFolder(id) }
        }
    }

    /// Asks, then logs the account out (removing it from this Mac).
    func confirmLogOut(_ accountId: String?) {
        let email = accountId.flatMap { id in accounts.first { $0.id == id }?.email } ?? ""
        confirm(String(localized: "Log out of \(email)?"),
                message: String(localized: "The account and its saved vault are removed from this Mac. Your vault stays on the server."),
                action: String(localized: "Log Out")) { [weak self] in self?.logOut(accountId) }
    }

    /// Generated values the user copied or used, newest first. Memory only; cleared on lock.
    typealias GeneratedEntry = GeneratorHistoryEntry
    var generatorHistory: [GeneratedEntry] = []

    /// `site`: the page the browser extension generated it for, if any.
    func rememberGenerated(_ value: String, kind: String, site: String? = nil) {
        generatorHistory = GeneratorHistory.remembering(value, kind: kind, site: site, in: generatorHistory)
    }

    static let mainWindowID = "main"
    /// Opens (or brings back) the vault window; set by the window's scene.
    @ObservationIgnored var openMainWindowAction: () -> Void = {}

    /// Shows the main window, e.g. after a palette command run from another app — reopening it if it was closed, and
    /// back in the Dock if it was waiting in the menu bar.
    func bringToFront() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate()
        openMainWindowAction()
    }

    /// The browser asked to fill while locked. Open unlock where Settings › Browser says: the vault window,
    /// the command palette, or the menu bar panel (falls back to the window if the menu bar icon is off).
    func offerUnlockFromBrowser() {
        switch UserDefaults.standard.string(forKey: Pref.browserUnlock) {
        case "palette":
            if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
            openPalette()
        case "menuBar" where UserDefaults.standard.bool(forKey: Pref.showMenuBar):
            if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
            if !MenuBarOpener.open() { reopenForUnlock() }
        default:
            reopenForUnlock()
        }
    }

    #if DEBUG
    /// Self-tests run the agent with isolated history and permissions.
    func useSSHAgentForSelfTest(_ agent: SSHAgentService) { sshAgent = agent }
    #endif

    /// An SSH signature is waiting for this account. The vault window comes forward on that account's lock screen,
    /// where a line names the app and key that are waiting.
    func offerUnlockForSSH(accountID: String) {
        if accounts.contains(where: { $0.id == accountID }) {
            if phase.id == Phase.locked.id {
                unlockTargetID = accountID
            } else if phase.id == Phase.vault.id, !isUnlocked(accountID) {
                // Another account is open: show this account's own door, where the waiting line appears.
                accountFocus = accountID
            }
        }
        reopenForUnlock()
    }

    /// Dock-click equivalent: reopen the vault over the browser, even when we have no user gesture in-app.
    private func reopenForUnlock() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.unhide(nil)
        openMainWindowAction()
        for window in NSApp.windows where window.canBecomeMain {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.orderFrontRegardless()
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
    }

    /// The vault window is showing: Triwarden belongs in the Dock again.
    func windowDidOpen() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }

    /// A window is closing. If it was the last ordinary one and "Keep running in the menu bar" is on, leave the Dock
    /// (the menu bar icon, shortcuts, AutoFill and the palette keep working).
    func windowWillClose(_ window: NSWindow?) {
        guard UserDefaults.standard.bool(forKey: Pref.closeToMenuBar), UserDefaults.standard.bool(forKey: Pref.showMenuBar),
              let window, window.canBecomeMain else { return }
        let others = NSApp.windows.contains { $0 !== window && $0.isVisible && $0.canBecomeMain }
        guard !others else { return }
        // After the window has gone, so the switch doesn't fight its closing.
        DispatchQueue.main.async {
            guard !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    /// Selects an item in the vault list.
    func showItem(_ id: String) {
        bringToFront()
        requestedSection = .section(.all)
        selectedID = id
    }

    /// Transient confirmation shown after copying.
    var toast: String?
    /// A button on the toast: Undo, or Copy Code after a password.
    struct ToastAction {
        let title: String
        let run: @MainActor () -> Void
    }
    var toastAction: ToastAction?
    /// Goes up with every copy, so the control that asked for it can tick (see CopyTick).
    var copyCount = 0
    /// When the clipboard empties itself (Settings › Security), while a copied secret is still waiting there.
    var clipboardClearsAt: Date?
    /// How long it was set to wait, for the countdown's ring.
    var clipboardHoldSeconds: Double?
    /// The pasteboard's change count right after our copy: anything newer was copied by someone else, so it stays.
    @ObservationIgnored private var copiedChange = 0
    /// The item just created, for its row to pop as it lands in the list.
    var arrivedID: String?
    private var toastTask: Task<Void, Never>?
    private var clearTask: Task<Void, Never>?

    /// Login-in-progress client (kept between the password and 2FA steps).
    private var client: VaultClient?

    private func makeClient(_ environment: ServerEnvironment) -> VaultClient { Connection.makeClient(environment) }
    private func makeSession() -> URLSession { Connection.makeSession() }

    func scheduleSync() {
        guard isUnlocked else { return }
        sessions.forEach { $0.scheduleSync() }
    }

    /// Re-sync when the app comes to the front if the last sync is stale.
    func appDidBecomeActive() {
        // AutoFill may have just been switched on in System Settings.
        if isUnlocked { AutoFillIdentities.publish(items, equivalents: equivalentDomains) }
        for session in sessions where session.lastSynced.map({ Date.now.timeIntervalSince($0) > 60 }) ?? true {
            session.scheduleSync()
        }
        announceInbox()
        revealRecentSaves()
    }

    /// Bringing Triwarden forward soon after a browser login opens the bell on it, so Save is one click away.
    /// Only once per save, and only while it's fresh: an unrelated visit later just sees the badge.
    private func revealRecentSaves() {
        guard isUnlocked, cli.revealSavesOnActivate else { return }
        cli.revealSavesOnActivate = false
        guard let newest = cli.pendingSaves.last, Date.now.timeIntervalSince(newest.date) < 10 * 60 else { return }
        presentInbox = true
    }

    /// The bell should open. A system notification tap sets this; the header button consumes it.
    var presentInbox = false

    /// Bell rows swiped away this session. Only the bell hides them: the SSH access log keeps every record, and a
    /// Watchtower card or a Send still shows wherever it lives. Cleared on lock, so a dismissal lasts one unlock.
    var hiddenInbox: Set<String> = []

    func hideInbox(_ id: String) {
        // Swiping a waiting login away is Not Now: it shouldn't linger unseen with its password in memory.
        if id.hasPrefix(Self.loginSaveNotePrefix) {
            let saveID = String(id.dropFirst(Self.loginSaveNotePrefix.count))
            Task { await cli.answerSave(saveID, save: false) }
            return
        }
        hiddenInbox.insert(id)
    }

    /// Bell row ids for logins waiting to be saved.
    static let loginSaveNotePrefix = "login-save-"

    /// Brings the vault forward and opens the bell.
    func revealInbox() {
        bringToFront()
        presentInbox = true
    }

    private var inboxAnnounce: Task<Void, Never>?

    /// Posts a system banner for each new thing waiting in the bell. SSH signatures keep their own banner.
    func announceInbox() {
        inboxAnnounce?.cancel()
        inboxAnnounce = Task { await announceInboxNow() }
    }

    private func announceInboxNow() async {
        guard isUnlocked else { return }
        var banners: [InboxBanner] = []
        if sessions.contains(where: { $0.lastSyncError != nil }) {
            banners.append(InboxBanner(id: "sync", title: String(localized: "Couldn't sync"),
                                       body: String(localized: "The vault on this Mac is unchanged."), sound: true))
        }
        if let version = updates.availableVersion {
            banners.append(InboxBanner(id: "update-\(version)", title: String(localized: "Update \(version) is ready"),
                                       body: String(localized: "Install when you're ready.")))
        }
        let report = WatchtowerReport(items: items, breaches: breachCounts)
        let breached = report.issues[.breached]?.count ?? 0
        if breached > 0 {
            let body = breached == 1
                ? String(localized: "A password was found in a data breach.")
                : String(localized: "\(breached) passwords were found in data breaches.")
            banners.append(InboxBanner(id: "breached-\(breached)", title: String(localized: "Watchtower"), body: body))
        }
        let cards = report.issues[.cardExpiring]?.count ?? 0
        if cards > 0 {
            let body = cards == 1
                ? String(localized: "A card expires soon.")
                : String(localized: "\(cards) cards expire soon.")
            banners.append(InboxBanner(id: "cards-\(cards)", title: String(localized: "Watchtower"), body: body))
        }
        let soon = Date.now.addingTimeInterval(48 * 60 * 60)
        for send in sends.prefix(3) where !send.disabled && !send.isExpired {
            guard let date = send.expirationDate ?? send.deletionDate, date > .now, date < soon else { continue }
            banners.append(InboxBanner(id: "send-\(send.id)", title: send.name, body: String(localized: "Send expires soon")))
        }
        if !Task.isCancelled {
            for session in sessions {
                guard let trusted = try? await session.emergencyContacts(granted: false),
                      let granted = try? await session.emergencyContacts(granted: true) else { continue }
                for contact in trusted where contact.status == .recoveryInitiated {
                    let person = contact.name ?? contact.email
                    banners.append(InboxBanner(id: "emergency-\(contact.id)", title: person,
                                               body: String(localized: "Asked for emergency access"), sound: true))
                }
                for contact in trusted where contact.status == .accepted {
                    let person = contact.name ?? contact.email
                    banners.append(InboxBanner(id: "emergency-confirm-\(contact.id)", title: person,
                                               body: String(localized: "Needs confirming")))
                }
                for contact in granted where contact.status == .recoveryApproved {
                    let person = contact.name ?? contact.email
                    banners.append(InboxBanner(id: "emergency-granted-\(contact.id)", title: person,
                                               body: String(localized: "Emergency access granted"), sound: true))
                }
            }
        }
        guard !Task.isCancelled else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined, !banners.isEmpty {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        guard !Task.isCancelled else { return }
        InboxAnnouncer.deliver(banners)
    }

    /// Drop the cached client so new headers / certificates take effect on the next request.
    func resetClient() {
        client = nil
        checkServer()
    }

    var serverSummary: String {
        switch serverKind {
        case .bitwardenUS: "bitwarden.com"
        case .bitwardenEU: "bitwarden.eu"
        case .selfHosted: serverURL
        }
    }

    /// Sign one account out on this Mac: forget its session, cached vault, token and Touch ID.
    /// With no id: the account the unlock screen shows.
    func logOut(_ accountId: String? = nil) {
        secrets?.reset()
        guard let id = accountId ?? unlockTarget?.id else { return }
        sshAgent?.forgetPublicKeys(accountID: id)
        if let session = session(for: id) { session.close() }
        sessions.removeAll { $0.id == id }
        syncAutoFillSessions()
        ItemSort.forgetLetters()
        AccountStore.erase(id)
        if accountFilter == id { accountFilter = nil }
        unlockTargetID = nil
        refreshAccounts()
        rebuild()
        updateAccountDoor()
        if accounts.isEmpty {
            AutoFillIdentities.clear()
            email = ""
            UserDefaults.standard.removeObject(forKey: "email")
            phase = .login
        } else if sessions.isEmpty {
            phase = .locked
        }
    }

    /// Opens the login screen to add another account (cancellable back to the vault, or the unlock screen).
    /// With `sameServerAs`, the server fields start out as that account's, so only the email is new.
    func beginAddAccount(sameServerAs account: SavedAccount? = nil) {
        addingAccount = true
        client = nil
        errorMessage = nil
        email = ""
        serverURL = "https://"
        (customWebVault, customAPI, customIdentity, customIcons, customNotifications) = ("", "", "", "", "")
        if let account, let kind = ServerKind(rawValue: account.serverKind) {
            serverKind = kind
            if kind == .selfHosted {
                serverURL = account.serverURL
                if let c = account.customURLs {
                    if let base = c.base { serverURL = base.absoluteString }
                    let text = { (url: URL?) in url?.absoluteString ?? "" }
                    (customWebVault, customAPI, customIdentity, customIcons, customNotifications) =
                        (text(c.webVault), text(c.api), text(c.identity), text(c.icons), text(c.notifications))
                }
            }
        }
        phase = .login
    }

    func cancelAddAccount() {
        addingAccount = false
        errorMessage = nil
        phase = sessions.isEmpty ? (accounts.isEmpty ? .login : .locked) : .vault
    }

    /// Why the self-hosted URLs can't be used, or nil when they're fine.
    var serverURLProblem: String? {
        guard serverKind == .selfHosted else { return nil }
        let fields = [serverURL, customWebVault, customAPI, customIdentity, customIcons, customNotifications]
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "https://" && $0 != "http://" }
        for text in fields {
            guard let url = Self.parseURL(text) else { return String(localized: "“\(text)” isn't a valid URL.") }
            if url.scheme == "http", WatchtowerReport.isInsecure(url.absoluteString) {
                return String(localized: "Use https:// for servers on the internet. http:// is only allowed on your local network.")
            }
        }
        return nil
    }

    /// Accepts "vault.example.com" (adds https://) and trims trailing slashes, like the official clients.
    static func parseURL(_ text: String) -> URL? {
        var t = text.trimmingCharacters(in: .whitespaces)
        while t.hasSuffix("/") { t.removeLast() }
        guard !t.isEmpty else { return nil }
        if !t.contains("://") {
            // A half-typed scheme ("https:/") isn't a host called "https".
            let lower = t.lowercased()
            if lower.hasPrefix("http:") || lower.hasPrefix("https:") { return nil }
            t = "https://" + t
        }
        guard let url = URL(string: t), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host() != nil else { return nil }
        return url
    }

    private var customURLs: CustomURLs? {
        guard hasCustomURLs else { return nil }
        let urls = CustomURLs(base: Self.parseURL(serverURL), webVault: Self.parseURL(customWebVault), api: Self.parseURL(customAPI),
                              identity: Self.parseURL(customIdentity), icons: Self.parseURL(customIcons),
                              notifications: Self.parseURL(customNotifications))
        return urls.isUsable ? urls : nil
    }

    private func environment() -> ServerEnvironment? {
        switch serverKind {
        case .bitwardenUS: return .bitwardenUS
        case .bitwardenEU: return .bitwardenEU
        case .selfHosted:
            guard serverURLProblem == nil else { return nil }
            if hasCustomURLs { return customURLs.map(ServerEnvironment.custom) }
            return Self.parseURL(serverURL).map(ServerEnvironment.selfHosted)
        }
    }

    /// The server address changed: what was said about the old one no longer applies. Checked again on leaving the field.
    func serverURLEdited() {
        statusTask?.cancel()
        serverStatus = .unknown
    }

    /// Pings the selected server's public `/api/config`.
    func checkServer() {
        statusTask?.cancel()
        guard let environment = environment() else { serverStatus = .unknown; return }
        serverStatus = .checking
        statusTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            let probe = makeClient(environment)
            do {
                let config = try await probe.config()
                guard !Task.isCancelled else { return }
                serverStatus = .reachable(product: config.productName, version: config.version)
            } catch {
                guard !Task.isCancelled else { return }
                serverStatus = .unreachable(String(localized: "Can't reach this server"))
            }
        }
    }

    enum HintResult { case success(String?), failure(String) }

    func requestPasswordHint(email: String) async -> HintResult {
        guard let environment = environment() else { return .failure(String(localized: "Enter a valid server URL.")) }
        do {
            let hint = try await makeClient(environment).requestPasswordHint(email: email)
            return .success(hint)
        } catch {
            if case .http(_, let message?) = error as? APIError { return .failure(message) }
            return .failure(String(localized: "Couldn't send the hint. Check the server and try again."))
        }
    }

    /// Copies a secret, hides it from clipboard managers, and clears it after the configured delay if unchanged.
    /// Copies non-secret text (config snippets, public keys) without the clipboard timer.
    func copyPlain(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        flash(String(localized: "Copied"))
    }

    /// Copies a secret, hides it from clipboard managers, and clears it after the configured delay if unchanged.
    func copy(_ value: String, label: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        pb.setString(value, forType: .string)
        pb.setString("", forType: concealed)
        let change = pb.changeCount
        copiedChange = change
        let seconds = UserDefaults.standard.integer(forKey: Pref.clipboardSeconds)
        clearTask?.cancel()
        copyCount += 1
        if seconds > 0 {
            clipboardClearsAt = .now.addingTimeInterval(TimeInterval(seconds))
            clipboardHoldSeconds = Double(seconds)
            clearTask = Task {
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled else { return }
                if pb.changeCount == change { pb.clearContents() }
                clipboardClearsAt = nil
            }
            toast = String(localized: "\(label) copied · clears in \(seconds) s")
        } else {
            clipboardClearsAt = nil
            toast = String(localized: "\(label) copied")
        }
        toastAction = nil
        noteActivity()
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.8))
            if !Task.isCancelled { toast = nil; toastAction = nil }
        }
    }

    /// Empties the clipboard before its time (the countdown's button), if what we copied is still there.
    func clearClipboardNow() {
        clearTask?.cancel()
        clearTask = nil
        if clipboardClearsAt != nil, NSPasteboard.general.changeCount == copiedChange { NSPasteboard.general.clearContents() }
        clipboardClearsAt = nil
        flash(String(localized: "Clipboard cleared"))
    }

    /// Shows an item's password in big letters, to type it on another device.
    func showLargeType(_ item: VaultItem) {
        guard let password = item.password, !password.isEmpty else { return }
        guarded(item) {
            LargeType.show(password)
            self.noteActivity()
        }
    }

    /// Copies an item's password (asking for the master password first if the item wants it). A login with a one-time
    /// code also offers an explicit Copy Code action; reading or pasting the password never changes the clipboard.
    func copyPassword(_ item: VaultItem) {
        guard let password = item.password else { return }
        guarded(item) { [weak self] in
            guard let self else { return }
            copy(password, label: String(localized: "Password"))
            guard let totp = item.totp else { return }
            let copyCode: @MainActor () -> Void = { [weak self] in self?.copy(totp.code(), label: String(localized: "Code")) }
            toastAction = ToastAction(title: String(localized: "Copy Code"), run: copyCode)
            toastTask?.cancel()
            toastTask = Task {
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { toast = nil; toastAction = nil }
            }
        }
    }

    /// - Parameters:
    ///   - code: the authenticator code in `.twoFactor`, or the emailed code in `.deviceVerification`.
    func login(password: String, code: String? = nil) async {
        guard let environment = environment() else {
            errorMessage = serverURLProblem ?? String(localized: "Enter a valid server URL.")
            return
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }

        let isDeviceCode: Bool = if case .deviceVerification = phase { true } else { false }
        // Two-step after single sign-on: repeat the SSO code exchange with the code. A password login here would be
        // refused by servers that allow SSO only ("SSO sign-in is required").
        if let exchange = pendingSSOExchange, !isDeviceCode, let code {
            await finishSSOExchange(exchange, twoFactor: ("0", code))
            return
        }
        let client = self.client?.environment == environment ? self.client! : makeClient(environment)
        self.client = client
        do {
            // Provider "0" is the authenticator app (TOTP).
            let result = try await client.loginDetailed(email: email, password: password,
                                                        twoFactor: isDeviceCode ? nil : code.map { ("0", $0) },
                                                        newDeviceOTP: isDeviceCode ? code : nil)
            try await finishLogin(environment: environment, client: client, kdf: result.kdf, salt: result.salt,
                                  protectedUserKey: result.protectedUserKey, userKey: result.userKey, refreshToken: result.refreshToken)
        } catch APIError.http(_, let message?) where message.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare("invalid_username_or_password") == .orderedSame {
            errorMessage = environment.isOfficialCloud
                ? String(localized: "Check your email, master password, and server. For Bitwarden, choose the same region as your web vault (bitwarden.com or bitwarden.eu).")
                : String(localized: "Wrong email or master password.")
        } catch {
            handle(error)
        }
    }

    // MARK: Log in with another device

    /// Waiting for another device to approve this sign-in: the phrase to compare on it.
    struct DeviceLogin: Equatable {
        var fingerprint: [String]
        var requestId: String
    }
    var deviceLogin: DeviceLogin?
    private var deviceLoginTask: Task<Void, Never>?

    /// Asks the account's other devices (signed in and unlocked) to approve this sign-in, then waits up to five
    /// minutes. The approval carries the user key, wrapped for a key made here just for this request.
    func loginWithDevice() async {
        guard let environment = environment() else {
            errorMessage = serverURLProblem ?? String(localized: "Enter a valid server URL.")
            return
        }
        let email = self.email.trimmingCharacters(in: .whitespaces)
        guard email.contains("@") else { errorMessage = String(localized: "Enter your email first."); return }
        errorMessage = nil
        let client = self.client?.environment == environment ? self.client! : makeClient(environment)
        self.client = client
        do {
            let key = try RSAPrivateKey.generate()
            let spki = try key.publicKeySPKI()
            let accessCode = Self.accessCode()
            let id = try await client.requestSignIn(email: email, publicKeySPKI: spki, accessCode: accessCode)
            deviceLogin = DeviceLogin(fingerprint: Fingerprint.phrase(publicKeySPKI: spki, material: KDF.normalizedEmail(email)),
                                      requestId: id)
            deviceLoginTask?.cancel()
            deviceLoginTask = Task { [weak self] in
                let deadline = Date.now.addingTimeInterval(5 * 60)
                while !Task.isCancelled, Date.now < deadline {
                    try? await Task.sleep(for: .seconds(3))
                    guard let self, self.deviceLogin?.requestId == id else { return }
                    do {
                        let answer = try await client.signInResponse(id: id, accessCode: accessCode)
                        guard answer.approved == true, let wrapped = answer.key else { continue }
                        let userKey = try SymmetricKeyPair(combined: key.decrypt(wrapped))
                        let login = try await client.loginWithApprovedRequest(email: email, requestId: id, accessCode: accessCode)
                        self.deviceLogin = nil
                        self.isBusy = true
                        defer { self.isBusy = false }
                        try await self.finishLogin(environment: environment, client: client, kdf: login.kdf, salt: login.salt,
                                                   protectedUserKey: login.protectedUserKey, userKey: userKey,
                                                   refreshToken: login.refreshToken)
                        return
                    } catch {
                        // Denied requests are deleted: the answer stops existing.
                        if case APIError.http(let status, _)? = error as? APIError, status == 404 || status == 400 {
                            self.deviceLogin = nil
                            self.errorMessage = String(localized: "The sign-in wasn't approved.")
                            return
                        }
                    }
                }
                if self?.deviceLogin?.requestId == id {
                    self?.deviceLogin = nil
                    self?.errorMessage = String(localized: "No device approved the sign-in in time.")
                }
            }
        } catch {
            // Vaultwarden only takes requests from devices it already knows for the account.
            if case APIError.http(_, let message?)? = error as? APIError, message.lowercased().contains("doesn't exist") {
                errorMessage = String(localized: "This Mac isn't known to the server for this account yet. Log in with your master password once.")
            } else {
                handle(error)
            }
        }
    }

    func cancelDeviceLogin() {
        deviceLoginTask?.cancel()
        deviceLoginTask = nil
        deviceLogin = nil
    }

    /// 25 random letters and digits: the request's one-time secret.
    private static func accessCode() -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        return String((0..<25).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
    }

    /// Saves the account, opens its session and syncs — shared by password and SSO login.
    private func finishLogin(environment: ServerEnvironment, client: VaultClient, kdf: KDFConfig, salt: String?,
                             protectedUserKey: String,
                             userKey: SymmetricKeyPair, refreshToken: String?) async throws {
        UserDefaults.standard.set(serverKind.rawValue, forKey: "serverKind")
        UserDefaults.standard.set(serverURL, forKey: "serverURL")
        UserDefaults.standard.set(email, forKey: "email")
        let custom: CustomURLs? = if case .custom(let urls) = environment { urls } else { nil }
        let id = SavedAccount.makeID(serverKind: serverKind.rawValue, serverURL: serverURL, email: email, customURLs: custom)
        let account = SavedAccount(id: id, email: email, serverKind: serverKind.rawValue, serverURL: serverURL,
                                   kdf: kdf, passwordSalt: salt, protectedUserKey: protectedUserKey, customURLs: custom)
        // Verify the first V2 sync before saving any credentials or sharing the session with AutoFill.
        let session = makeAccountSession(account, key: userKey, client: client)
        do {
            if userKey.isV2 { try await session.refresh() }
            try AccountStore.saveForLogin(account)
        } catch {
            session.close()
            self.client = nil
            throw error
        }
        AccountStore.setRefreshToken(refreshToken, id)
        publish(session)
        self.client = nil
        if !userKey.isV2 { try await session.refresh() }
        addingAccount = false
        enterVault()
    }

    // MARK: Single sign-on

    /// SSO handshake waiting for the master password.
    @ObservationIgnored private var pendingSSO: (client: VaultClient, session: VaultClient.SSOSession, environment: ServerEnvironment)?
    /// SSO callback waiting for a two-step code: the same exchange is sent again with it.
    private typealias SSOExchange = (client: VaultClient, callback: URL, start: VaultClient.SSOStart,
                                     environment: ServerEnvironment, identifier: String)
    @ObservationIgnored private var pendingSSOExchange: SSOExchange?
    /// Shows the identity provider and returns the `bitwarden://sso-callback…` URL. Swapped in the self-test.
    @ObservationIgnored var ssoAuthenticator: @MainActor (URL) async throws -> URL = WebAuthentication.run

    func loginWithSSO(identifier: String) async {
        guard let environment = environment() else {
            errorMessage = serverURLProblem ?? String(localized: "Enter a valid server URL.")
            return
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        let client = makeClient(environment)
        pendingSSOExchange = nil
        do {
            let start = try await client.beginSSO(identifier: identifier)
            let callback = try await ssoAuthenticator(start.authorizeURL)
            await finishSSOExchange((client, callback, start, environment, identifier), twoFactor: nil)
        } catch WebAuthentication.Cancelled.byUser {
            // Closed the sign-in window: stay on the login form.
        } catch {
            handle(error)
        }
    }

    /// Exchanges the SSO callback for tokens; on `.twoFactorRequired` keeps it so the code can be sent with it.
    private func finishSSOExchange(_ exchange: SSOExchange, twoFactor: (provider: String, token: String)?) async {
        do {
            let session = try await exchange.client.finishSSO(callback: exchange.callback, start: exchange.start,
                                                               twoFactor: twoFactor)
            pendingSSOExchange = nil
            UserDefaults.standard.set(exchange.identifier, forKey: "ssoIdentifier")
            email = session.email
            pendingSSO = (exchange.client, session, exchange.environment)
            phase = .ssoPassword
        } catch {
            // Keep it for another try while a code is being asked for (a mistyped code is refused, not the sign-in).
            let wantsCode: Bool = if case .twoFactorRequired? = error as? APIError { true } else { false }
            pendingSSOExchange = wantsCode || twoFactor != nil ? exchange : nil
            handle(error)
        }
    }

    func completeSSO(password: String) async {
        guard let pending = pendingSSO else { phase = .login; return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let key = try await Task.detached { try pending.client.unlockSSO(pending.session, password: password) }.value
            try await finishLogin(environment: pending.environment, client: pending.client, kdf: pending.session.kdf, salt: pending.session.salt,
                                  protectedUserKey: pending.session.protectedUserKey, userKey: key,
                                  refreshToken: pending.session.refreshToken)
            pendingSSO = nil
        } catch {
            handle(error)
        }
    }

    /// Syncs every unlocked account now.
    func refresh() async throws {
        try await SyncBatch.run(sessions) { try await $0.refresh() }
    }

    // MARK: Unlock

    @discardableResult
    private func open(_ account: SavedAccount, key: SymmetricKeyPair, client: VaultClient? = nil) -> AccountSession {
        let session = makeAccountSession(account, key: key, client: client)
        publish(session)
        return session
    }

    private func makeAccountSession(_ account: SavedAccount, key: SymmetricKeyPair, client: VaultClient?) -> AccountSession {
        AccountSession(account: account, userKey: key, client: client,
                       makeClient: { [weak self] env in self?.makeClient(env) ?? VaultClient(environment: env, deviceIdentifier: "") },
                       makeSession: { [weak self] in self?.makeSession() ?? .shared })
    }

    private func publish(_ session: AccountSession) {
        if let existing = self.session(for: session.id) { existing.close() }
        sessions.removeAll { $0.id == session.id }
        session.onChange = { [weak self] in self?.rebuild() }
        sessions.append(session)
        sessions.sort { a, b in
            (accounts.firstIndex { $0.id == a.id } ?? 0) < (accounts.firstIndex { $0.id == b.id } ?? 0)
        }
        refreshAccounts()
        rebuild()
        syncAutoFillSessions()
    }

    /// Offline unlock of one account (the unlock screen's target, or `accountId`).
    func unlock(password: String, accountId: String? = nil) async {
        guard let target = accountId.flatMap({ id in accounts.first { $0.id == id } }) ?? unlockTarget else { phase = .login; return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        let id = target.id
        Bench.begin("unlock-password-key")
        Bench.begin("unlock-password-open")
        let derived = await Task.detached(priority: .userInitiated) { AccountStore.unlock(id, password: password) }.value
        Bench.end("unlock-password-key")
        guard let derived else {
            errorMessage = String(localized: "Wrong master password.")
            return
        }
        finishUnlock([target.id: derived], preferredAccountID: target.id)
    }

    /// One Touch ID prompt unlocks every locked account that has it turned on.
    /// - Parameter context: pass the context shown by an embedded Touch ID view to prompt inline.
    @discardableResult
    func unlockWithTouchID(context: LAContext = LAContext()) async -> TouchIDUnlockResult {
        errorMessage = nil
        let locked = accounts.map(\.id).filter { !isUnlocked($0) }
        Bench.begin("unlock-touchid-prompt") // includes the person's finger: not the app's own time
        let attempt = await AccountStore.attemptUnlockAllWithTouchID(
            locked, reason: String(localized: "unlock your vault"), context: context
        )
        Bench.end("unlock-touchid-prompt")
        if !attempt.keys.isEmpty {
            Bench.begin("unlock-touchid-open")
            finishUnlock(attempt.keys)
            return .unlocked
        }
        return attempt.shouldRetryWhenInteractive ? .retryWhenInteractive : .stopped
    }

    enum TouchIDUnlockResult { case unlocked, retryWhenInteractive, stopped }

    private func finishUnlock(_ keys: [String: SymmetricKeyPair], preferredAccountID: String? = nil) {
        for (id, key) in keys {
            guard let account = accounts.first(where: { $0.id == id }) else { continue }
            let session = open(account, key: key)
            Task { await session.resume() }
        }
        // A successful explicit unlock opens that account, regardless of a persisted focus on a locked account.
        // Touch ID can open several accounts: retain an already-open focus or prefer the displayed target.
        if let id = preferredAccountID ?? [accountFocus, unlockTargetID].compactMap({ $0 }).first(where: { isUnlocked($0) })
            ?? accounts.first(where: { isUnlocked($0.id) })?.id {
            unlockTargetID = id
            accountFocus = id
        }
        noteActivity()
        enterVault()
    }

    /// From the lock or login screen: the gate's plates part over the vault (with the full door animation, the vault
    /// door opens first). Instant for tooling and when already in the vault; a fade with Reduce Motion.
    @ObservationIgnored private var gateGeneration = UUID()

    /// Supersede pending animations so an old lock cannot relock a newly opened vault.
    private func beginGateTransition() -> UUID {
        gateGeneration = UUID()
        unlockOpening = false
        unlockOpenedAt = nil
        lockClosing = false
        lockClosedAt = nil
        gate = nil
        return gateGeneration
    }

    private func enterVault() {
        let transition = beginGateTransition()
        let tooling = CommandLine.arguments.contains { $0.hasPrefix("--selftest") || $0 == "--snapshot" }
        // An account's own door, over the open vault: it opens the same way, then lifts instead of changing phase.
        let fromAccountDoor = phase.id == Phase.vault.id && accountDoor != nil
        let fromDoor = phase.id == Phase.locked.id || phase.id == Phase.login.id || fromAccountDoor
        guard fromDoor, !tooling, Self.gateAnimates else {
            phase = .vault
            accountDoor = nil
            updateAccountDoor()
            Bench.endAfterCommit(["unlock-password-open", "unlock-touchid-open"])
            return
        }
        guard Self.doorAnimates else { return openGate(fromAccountDoor: fromAccountDoor, transition: transition) }
        unlockOpenedAt = .now
        withAnimation(.spring(duration: DoorMotion.release, bounce: 0.3)) { unlockOpening = true }
        let fromLock = phase.id == Phase.locked.id || fromAccountDoor
        Task {
            // The door transforms open (~1.2 s, DoorMotion): pins light in turn and energy runs the seams, the rings
            // ratchet to their stops, the bolts snap back, then the pieces cascade out inside-out into the light.
            // The gate starts while the outer rings are still flying out (they finish at 1.05 / openSpeed s): no pause between.
            try? await Task.sleep(for: .seconds(DoorMotion.gateDelay))
            guard gateGeneration == transition else { return }
            if fromLock {
                // Then the gate: plates that look exactly like the lock screen go on top, the lock screen leaves
                // under them, and the plates part over the vault (GatePlates).
                gateApart = false
                gate = .opening
                try? await Task.sleep(for: .milliseconds(30))
                guard gateGeneration == transition else { return }
                if fromAccountDoor { accountDoor = nil } else { phase = .vault }
                await Task.yield()
                guard gateGeneration == transition else { return }
                // Leaves with the door's momentum (already moving, then a long glide), not from a standstill.
                withAnimation(.timingCurve(0.22, 0.5, 0.12, 1, duration: DoorMotion.gateParting)) { gateApart = true }
                try? await Task.sleep(for: .seconds(DoorMotion.gateParting))
                guard gateGeneration == transition else { return }
                gate = nil
            } else {
                // Login: its screen parts like a gate (RootView's transition).
                phase = .vault
                try? await Task.sleep(for: .seconds(0.85))
                guard gateGeneration == transition else { return }
            }
            unlockOpening = false
            unlockOpenedAt = nil
            updateAccountDoor() // still focused on a locked account (another was unlocked): its door
            Bench.endAfterCommit(["unlock-password-open", "unlock-touchid-open"])
        }
    }

    /// The calm unlock (the default): the door stays put; the hub's field and Touch ID fade, then the gate's plates part
    /// top and bottom over the vault. From login, its screen parts the same way (RootView's transition).
    private func openGate(fromAccountDoor: Bool, transition: UUID) {
        let fromLock = phase.id == Phase.locked.id || fromAccountDoor
        guard fromLock else {
            phase = .vault
            Bench.endAfterCommit(["unlock-password-open", "unlock-touchid-open"])
            return
        }
        if LockScreenStyle.current == .transparent {
            // The Transparent lock screen goes at once: no plates, no door.
            if fromAccountDoor { accountDoor = nil } else { phase = .vault }
            updateAccountDoor()
            Bench.endAfterCommit(["unlock-password-open", "unlock-touchid-open"])
            return
        }
        withAnimation(.easeOut(duration: Self.gateFade)) { unlockOpening = true }
        Task {
            // The plates carry the door but not the hub's controls: those leave first, so nothing pops off.
            try? await Task.sleep(for: .seconds(Self.gateFade))
            guard gateGeneration == transition else { return }
            gateApart = false
            gate = .opening
            try? await Task.sleep(for: .milliseconds(30)) // the plates draw over the lock screen before it goes
            guard gateGeneration == transition else { return }
            if fromAccountDoor { accountDoor = nil } else { phase = .vault }
            await Task.yield()
            guard gateGeneration == transition else { return }
            withAnimation(.timingCurve(0.45, 0, 0.15, 1, duration: Self.gateOpen)) { gateApart = true }
            try? await Task.sleep(for: .seconds(Self.gateOpen))
            guard gateGeneration == transition else { return }
            gate = nil
            unlockOpening = false
            updateAccountDoor()
            Bench.endAfterCommit(["unlock-password-open", "unlock-touchid-open"])
        }
    }
    /// The lock screen's door as typed (pins lit, tumbler notches turned), so the calm gate's plates carry the same door.
    var doorDial = (typed: 0, turns: 0)
    /// The calm unlock's tempo: the hub's controls fade, then the plates part.
    static let gateFade = 0.2
    static let gateOpen = 0.6

    /// True for the moment between a successful unlock and the vault appearing (the lock-opening animation).
    var unlockOpening = false
    /// When the door started opening. Shared, so every copy of the door (the gate's two halves) runs the same moment.
    var unlockOpenedAt: Date?

    /// The letters and tint of an account's avatar (Settings › Accounts); nil or empty goes back to automatic.
    func setBadge(label: String?, color: String?, for accountId: String) {
        let trimmed = label.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(AccountIdentity.maxLabelLength)) }
        AccountStore.setBadge(label: trimmed?.isEmpty == false ? trimmed : nil, color: color, accountId)
        refreshAccounts()
    }

    func setTouchID(_ enabled: Bool, for accountId: String) {
        guard let session = session(for: accountId) else { return }
        do { try session.setTouchID(enabled) } catch { flash(String(localized: "Couldn't turn on \(AccountStore.quickUnlockMethod?.name ?? String(localized: "Touch ID"))")) }
        refreshAccounts()
    }

    // MARK: PIN

    func isPINEnabled(_ accountId: String) -> Bool {
        _ = pinRevision // observed, so views follow a change
        return AccountStore.isPINEnabled(accountId)
    }
    func isPINPersistent(_ accountId: String) -> Bool {
        _ = pinRevision
        return AccountStore.isPINPersistent(accountId)
    }
    /// Bumped when a PIN is set, moved or erased (AccountStore isn't observable).
    var pinRevision = 0

    /// Sets the PIN for an unlocked account; off with nil. It stretches the PIN with the account's KDF, so it's slow.
    func setPIN(_ pin: String?, persistent: Bool, for accountId: String) async -> Bool {
        guard let session = session(for: accountId) else { return false }
        let ok = await session.setPIN(pin, persistent: persistent)
        pinRevision += 1
        return ok
    }

    /// Turns the PIN off (works locked too: it only removes the sealed key).
    func disablePIN(for accountId: String) {
        AccountStore.disablePIN(accountId)
        pinRevision += 1
    }

    func setPINPersistent(_ persistent: Bool, for accountId: String) {
        AccountStore.setPINPersistent(persistent, accountId)
        pinRevision += 1
    }

    /// Unlocks one account with its PIN; a wrong one says how many tries are left, the fifth turns the PIN off.
    func unlockWithPIN(_ pin: String, accountId: String? = nil) async {
        guard let id = accountId ?? unlockTarget?.id else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        let result = await Task.detached(priority: .userInitiated) { AccountStore.unlockWithPIN(id, pin: pin) }.value
        switch result {
        case .unlocked(let key)?: finishUnlock([id: key], preferredAccountID: id)
        case .wrong(let left)?:
            errorMessage = String(localized: "Wrong PIN. ^[\(left) try](inflect: true) left.")
        case .erased?:
            pinRevision += 1
            errorMessage = String(localized: "Too many wrong PINs, so the PIN is off. Use your master password.")
        case nil:
            pinRevision += 1
            errorMessage = String(localized: "PIN unlock isn't set up any more. Use your master password.")
        }
    }

    // MARK: Trash

    /// Bitwarden's cloud empties the Trash after 30 days; Vaultwarden keeps items unless its admin set
    /// TRASH_AUTO_DELETE_DAYS (which the client can't see).
    static let cloudTrashDays = 30

    func isCloud(_ accountId: String) -> Bool {
        guard let kind = accounts.first(where: { $0.id == accountId })?.serverKind else { return false }
        return kind == "bitwardenUS" || kind == "bitwardenEU"
    }

    /// When the server will delete a trashed item for good, if we know: cloud accounts only.
    func purgeDate(_ item: VaultItem) -> Date? {
        guard item.isDeleted, isCloud(item.accountId), let deleted = item.deleted else { return nil }
        return Calendar.current.date(byAdding: .day, value: Self.cloudTrashDays, to: deleted)
    }

    /// Locks one account; the others stay open.
    func lock(_ accountId: String) {
        secrets?.reset()
        IconStore.shared.clearMemory()
        ItemSort.forgetLetters()
        session(for: accountId)?.close()
        sessions.removeAll { $0.id == accountId }
        syncAutoFillSessions()
        if accountFilter == accountId { accountFilter = nil }
        refreshAccounts()
        rebuild()
        if sessions.isEmpty { lock() }
    }

    /// Recheck the current items at execution, including keyboard shortcuts and delayed callbacks.
    @discardableResult
    func allowMutation(_ ids: [String]) -> Bool {
        let chosen = items.filter { ids.contains($0.id) }
        guard chosen.allSatisfy(\.isSupported) else {
            flash(String(localized: "This item type is not supported yet. Use an updated Bitwarden client to make changes."))
            return false
        }
        do {
            for session in sessions {
                try session.requireWritableItems(chosen.filter { $0.accountId == session.id }.map(\.id))
            }
        } catch { return failed(error) }
        return true
    }

    // MARK: Editing

    enum NewItemKind: CaseIterable {
        case login, secureNote, card, identity, sshKey, bankAccount, driversLicense, passport
        init?(_ kind: VaultItem.Kind) {
            switch kind { case .unsupported: return nil; case .login: self = .login; case .note: self = .secureNote; case .card: self = .card
                          case .identity: self = .identity; case .sshKey: self = .sshKey; case .bankAccount: self = .bankAccount
                          case .driversLicense: self = .driversLicense; case .passport: self = .passport }
        }
        var itemKind: VaultItem.Kind {
            switch self { case .login: .login; case .secureNote: .note; case .card: .card; case .identity: .identity; case .sshKey: .sshKey
                          case .bankAccount: .bankAccount; case .driversLicense: .driversLicense; case .passport: .passport }
        }
        var editorKind: CipherEditor.Kind {
            switch self { case .login: .login; case .secureNote: .secureNote; case .card: .card; case .identity: .identity; case .sshKey: .sshKey
                          case .bankAccount: .bankAccount; case .driversLicense: .driversLicense; case .passport: .passport }
        }
    }

    /// Where new items go: the filtered account, else the first unlocked one.
    var defaultAccountId: String? { focusedAccountID ?? accountFilter ?? sessions.first?.id }

    @discardableResult
    func createItem(_ kind: NewItemKind, edit: CipherEdit, accountId: String? = nil, organizationId: String? = nil, collectionIds: [String] = []) async -> Bool {
        await createItemID(kind, edit: edit, accountId: accountId, organizationId: organizationId, collectionIds: collectionIds) != nil
    }

    /// Creates an item and returns the server ID. Forms that stage follow-up work, such as attachments, need the
    /// ID while the ordinary callers only care whether creation succeeded.
    func createItemID(_ kind: NewItemKind, edit: CipherEdit, accountId: String? = nil, organizationId: String? = nil, collectionIds: [String] = []) async -> String? {
        guard let session = (accountId ?? defaultAccountId).flatMap(session(for:)) else { _ = offline(); return nil }
        do {
            let id = try await session.create(kind.editorKind, edit: edit, organizationId: organizationId, collectionIds: collectionIds)
            selectedID = id
            arrivedID = id
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                if arrivedID == id { arrivedID = nil }
            }
            flash(String(localized: "Item created"))
            return id
        } catch { _ = failed(error); return nil }
    }

    private func session(for item: VaultItem) -> AccountSession? {
        session(for: item.accountId) ?? sessions.first { s in s.items.contains { $0.id == item.id } }
    }

    @discardableResult
    func updateItem(_ id: String, edit: CipherEdit) async -> Bool {
        guard allowMutation([id]) else { return false }
        guard let item = items.first(where: { $0.id == id }), let session = session(for: item) else { return offline() }
        do {
            try await session.update(id, edit: edit)
            return true
        } catch { return failed(error) }
    }

    /// Creates a folder ("Parent/Child" nests) in the filtered or first account.
    @discardableResult
    func createFolder(name: String, accountId: String? = nil) async -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let session = (accountId ?? defaultAccountId).flatMap(session(for:)) else { return nil }
        do {
            let id = try await session.createFolder(name: trimmed)
            flash(String(localized: "Folder created"))
            return id
        } catch { _ = failed(error); return nil }
    }

    /// Renames the folder at `path` (the last part of it) in every open account, and its subfolders with it: they
    /// nest by name ("Work/Servers"), so each one under it gets the new name too. Filters on it follow.
    @discardableResult
    func renameFolder(_ path: String, to newName: String) async -> Bool {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return false }
        let parent = path.split(separator: "/").dropLast().joined(separator: "/")
        let newPath = parent.isEmpty ? name : parent + "/" + name
        guard newPath != path else { return true }
        do {
            for session in sessions where folderContextAccountIDs?.contains(session.id) ?? true {
                var names: [String: String] = [:]
                for folder in session.folders where folder.name == path || folder.name.hasPrefix(path + "/") {
                    names[folder.id] = newPath + folder.name.dropFirst(path.count)
                }
                if !names.isEmpty { try await session.renameFolders(names) }
            }
        } catch { _ = failed(error); return false }
        if let f = searchFilters.folder, f == path || f.hasPrefix(path + "/") {
            searchFilters.folder = newPath + f.dropFirst(path.count)
        }
        renamedFolder = (path, newPath)
        flash(String(localized: "Folder renamed"))
        return true
    }

    func deleteFolder(_ id: String) async {
        guard let session = sessions.first(where: { $0.folders.contains { $0.id == id } }) else { return }
        do { try await session.deleteFolder(id) } catch { _ = failed(error) }
    }

    /// Moves items into a folder using one bulk request per account. A folder belongs to one account, so only that
    /// account's personal items move.
    func move(itemIDs: [String], toFolderIn folderIds: [String]) async {
        var seen = Set<String>()
        let uniqueIDs = itemIDs.filter { seen.insert($0).inserted }
        guard !uniqueIDs.isEmpty, allowMutation(uniqueIDs) else { return }
        // `--demo` / previews have no server: move the items here, as Trash and Archive do.
        if sessions.isEmpty, previewUnlocked {
            guard let folder = folders.first(where: { folderIds.contains($0.id) }) else { return }
            let movable = items.filter { uniqueIDs.contains($0.id) && $0.organizationId == nil && $0.folderId != folder.id }
            guard !movable.isEmpty else { return }
            for item in movable { optimistic(item.id) { $0.folderId = folder.id; $0.folderName = folder.name } }
            clearMovedSelection(movable.map(\.id))
            flash(String(localized: "Moved \(movable.count) item(s)"))
            return
        }
        var batches: [(session: AccountSession, folderId: String, folderName: String, items: [VaultItem])] = []
        for session in sessions {
            guard let folder = session.folders.first(where: { folderIds.contains($0.id) }) else { continue }
            let movable = items.filter {
                uniqueIDs.contains($0.id) && $0.accountId == session.id && $0.organizationId == nil && $0.folderId != folder.id
            }
            if !movable.isEmpty { batches.append((session, folder.id, folder.name, movable)) }
        }
        let moved = batches.flatMap(\.items)
        guard !moved.isEmpty else { return }
        for batch in batches {
            for item in batch.items {
                optimistic(item.id) { $0.folderId = batch.folderId; $0.folderName = batch.folderName }
            }
        }
        do {
            for batch in batches {
                try await batch.session.bulk(.move(folderId: batch.folderId), ids: batch.items.map(\.id))
            }
            clearMovedSelection(moved.map(\.id))
            offerUndo(String(localized: "Moved \(moved.count) item(s)"), actionName: String(localized: "Move")) { [weak self] in
                await self?.moveBack(moved)
            }
        } catch {
            revert(); _ = failed(error)
        }
    }

    private func clearMovedSelection(_ movedIDs: [String]) {
        guard !multiSelection.isEmpty else { return }
        withAnimation(.snappy(duration: 0.2)) {
            multiSelection.subtract(movedIDs)
            if multiSelection.count <= 1 { multiSelection = [] }
        }
    }

    // MARK: Organizations and bulk edits

    /// Moves personal items into an organization's collections (one request each; the server needs every item
    /// re-encrypted with the organization key).
    func share(_ itemIDs: [String], organizationId: String, collectionIds: [String]) async -> Bool {
        guard allowMutation(itemIDs) else { return false }
        var moved = 0
        for id in itemIDs {
            guard let item = items.first(where: { $0.id == id }), let session = session(for: item) else { continue }
            do {
                try await session.share(id, organizationId: organizationId, collectionIds: collectionIds)
                moved += 1
            } catch CipherEditor.ShareError.hasAttachments {
                flash(String(localized: "“\(item.name)” has an old-style attachment; move it from the web vault."))
                return false
            } catch {
                _ = failed(error); return false
            }
        }
        if moved > 0 {
            let org = organizations.first { $0.id == organizationId }?.name ?? ""
            flash(String(localized: "Moved \(moved) item(s) to \(org)"))
        }
        return true
    }

    func setCollections(_ item: VaultItem, collectionIds: [String]) async -> Bool {
        guard allowMutation([item.id]) else { return false }
        guard let session = session(for: item) else { return offline() }
        do {
            try await session.setCollections(item.id, collectionIds: collectionIds)
            flash(String(localized: "Shared folders updated"))
            return true
        } catch { return failed(error) }
    }

    /// The same action on many items, one request per account; shown at once and rolled back if it fails.
    func bulk(_ action: AccountSession.Bulk, _ itemIDs: [String], undoable: Bool = true) async {
        guard allowMutation(itemIDs) else { return }
        let chosen = items.filter { itemIDs.contains($0.id) }
        withAnimation(.snappy(duration: 0.3)) {
            switch action {
            case .trash: for i in items.indices where itemIDs.contains(items[i].id) { items[i].isDeleted = true }
            case .restore: for i in items.indices where itemIDs.contains(items[i].id) { items[i].isDeleted = false }
            case .archive: for i in items.indices where itemIDs.contains(items[i].id) { items[i].archived = .now }
            case .delete: items.removeAll { itemIDs.contains($0.id) }
            case .move: break
            }
            // Items that leave the current list take the selection with them (a move keeps them listed).
            var stays = false
            if case .move = action { stays = true }
            if !stays, let id = selectedID, itemIDs.contains(id) { selectedID = nil }
        }
        if sessions.isEmpty, previewUnlocked { return }
        do {
            for session in sessions {
                let ids = chosen.filter { $0.accountId == session.id }.map(\.id)
                if case .move(let folderId) = action {
                    // A folder belongs to one account; only that account's personal items move.
                    guard folderId == nil || session.folders.contains(where: { $0.id == folderId }) else { continue }
                    try await session.bulk(action, ids: chosen.filter { $0.accountId == session.id && $0.organizationId == nil }.map(\.id))
                } else {
                    try await session.bulk(action, ids: ids)
                }
            }
            let n = chosen.count
            let ids = chosen.map(\.id)
            switch action {
            case .trash where undoable:
                offerUndo(String(localized: "Moved \(n) item(s) to Trash"), actionName: String(localized: "Move to Trash")) { [weak self] in
                    await self?.bulk(.restore, ids, undoable: false)
                }
            case .trash: flash(String(localized: "Moved \(n) item(s) to Trash"))
            case .restore: flash(String(localized: "Restored \(n) item(s)"))
            case .delete: flash(String(localized: "Deleted \(n) item(s) permanently"))
            case .archive where undoable:
                offerUndo(String(localized: "Archived \(n) item(s)"), actionName: String(localized: "Archive")) { [weak self] in
                    await self?.unarchive(chosen)
                }
            case .archive: flash(String(localized: "Archived \(n) item(s)"))
            case .move where undoable:
                offerUndo(String(localized: "Moved \(n) item(s)"), actionName: String(localized: "Move")) { [weak self] in
                    await self?.moveBack(chosen)
                }
            case .move: flash(String(localized: "Moved \(n) item(s)"))
            }
        } catch {
            revert(); _ = failed(error)
        }
    }

    /// Takes items out of the archive (undoing a bulk archive; the server has no bulk unarchive).
    private func unarchive(_ chosen: [VaultItem]) async {
        guard allowMutation(chosen.map(\.id)) else { return }
        for item in chosen { optimistic(item.id) { $0.archived = nil } }
        do {
            for item in chosen { try await session(for: item)?.unarchive(item.id) }
            flash(String(localized: "Moved \(chosen.count) item(s) out of the archive"))
        } catch { revert(); _ = failed(error) }
    }

    /// Puts moved items back in the folders they came from.
    private func moveBack(_ chosen: [VaultItem]) async {
        for (folderId, group) in Dictionary(grouping: chosen, by: \.folderId) {
            await bulk(.move(folderId: folderId), group.map(\.id), undoable: false)
        }
    }

    func confirmBulk(_ action: AccountSession.Bulk, _ itemIDs: [String], then done: @escaping () -> Void = {}) {
        guard allowMutation(itemIDs) else { return }
        let n = itemIDs.count
        switch action {
        case .trash:
            confirm(String(localized: "Move \(n) item(s) to Trash?"), message: String(localized: "You can restore them from Trash later."),
                    action: String(localized: "Move to Trash")) { [weak self] in await self?.bulk(.trash, itemIDs); done() }
        case .delete:
            confirm(String(localized: "Delete \(n) item(s) forever?"), message: String(localized: "This can't be undone."),
                    action: String(localized: "Delete Forever")) { [weak self] in await self?.bulk(.delete, itemIDs); done() }
        default:
            Task { await bulk(action, itemIDs); done() }
        }
    }

    func leaveOrganization(_ id: String) {
        guard let org = organizations.first(where: { $0.id == id }),
              let session = sessions.first(where: { $0.organizations.contains { $0.id == id } }) else { return }
        confirm(String(localized: "Leave “\(org.name)”?"),
                message: String(localized: "Its items leave this Mac. An admin has to invite you again to get them back."),
                action: String(localized: "Leave Shared Vault")) { [weak self] in
            do {
                try await session.leaveOrganization(id)
                if let self, let keys = self.vaultFilter.keys, keys.contains(id) {
                    self.vaultFilter = VaultFilter(keys: keys.subtracting([id]))
                }
                self?.flash(String(localized: "Left “\(org.name)”"))
            } catch { _ = self?.failed(error) }
        }
    }

    // MARK: Send

    /// Opens the composer for a new Send. Every "New Send" goes through here, and only "Share by Link…" passes a
    /// `prefill`, so the previous item's fields and passphrase can never leak into the next blank Send.
    func composeNewSend(kind: SendComposer.Kind = .text, accountIDs: [String]? = nil, prefill: SendPrefill? = nil) {
        newSendPrefill = prefill
        sendContextAccountIDs = accountIDs
        newSendKind = kind
        newSendNonce = UUID()
        editingSend = nil
        composingSend = true
        expiredSendsOnly = false
        requestedSection = .sends
    }

    /// Closes the composer and drops a "Share by Link…" prefill, so the item's secrets stop living in the model.
    func closeSendComposer() {
        composingSend = false
        editingSend = nil
        newSendPrefill = nil
    }

    /// Opens an existing Send in the composer (the same link). Drops any prefill, which belongs to a new Send.
    func editSend(_ send: SendItem) {
        newSendPrefill = nil
        editingSend = send
    }

    func updateSend(_ send: SendItem, draft: SendDraft, removePassword: Bool) async -> Bool {
        guard let session = session(for: send.accountId) else { return offline() }
        do {
            try await session.updateSend(send, draft: draft, removePassword: removePassword)
            flash(String(localized: "Send updated — the link is the same"))
            return true
        } catch { return failed(error) }
    }

    func sendLink(_ send: SendItem) -> URL? {
        session(for: send.accountId)?.environment?.sendLink(accessId: send.accessId, keyMaterial: send.keyMaterial)
    }

    /// Creates a Send, copies its link and selects it.
    @discardableResult
    func createSend(_ draft: SendDraft, accountId: String?) async -> Bool {
        guard let session = accountId.flatMap({ session(for: $0) }) ?? sessions.first else { return offline() }
        do {
            let link = try await session.createSend(draft)
            selectedSendID = sends.first { $0.name == draft.name && link?.absoluteString.contains($0.accessId) == true }?.id
            // Nothing is copied here: a password-protected Send's passphrase can never be shown again (the server
            // keeps a one-way hash), so both it and the link are shown once, in a sheet, for the sender to copy
            // deliberately. Copying the link alone would leave a link nobody can open.
            if let link {
                createdSend = CreatedSend(link: link.absoluteString,
                                          passphrase: draft.password?.isEmpty == false ? draft.password : nil,
                                          name: draft.name)
            }
            return true
        } catch { return failed(error) }
    }

    /// What to show once after a Send is made: its link, and the passphrase if it has one. Held only until the
    /// sender closes the sheet — never kept, so the passphrase dies with that window.
    struct CreatedSend: Identifiable {
        let id = UUID()
        let link: String
        let passphrase: String?
        let name: String
    }
    var createdSend: CreatedSend?

    func deleteSend(_ send: SendItem) async {
        guard let session = session(for: send.accountId) else { _ = offline(); return }
        withAnimation(.snappy(duration: 0.3)) {
            sends.removeAll { $0.id == send.id }
            if selectedSendID == send.id { selectedSendID = nil }
        }
        do {
            try await session.deleteSend(send.id)
            flash(String(localized: "Deleted “\(send.name)”"))
        } catch { revert(); _ = failed(error) }
    }

    /// The file Send waiting for its password, or for a yes to spending one of its limited views.
    var downloadingSend: SendItem?
    var sendFileBusy: Set<String> = []

    /// Saves a file Send's contents, asking first only when there's something to ask.
    func downloadSendFile(_ send: SendItem) {
        if send.hasPassword || send.maxAccessCount != nil {
            downloadingSend = send
        } else {
            Task { await saveSendFile(send, password: nil) }
        }
    }

    func saveSendFile(_ send: SendItem, password: String?) async {
        guard !sendFileBusy.contains(send.id) else { return }
        guard let session = session(for: send.accountId) else { _ = offline(); return }
        let fileName = send.fileName ?? send.name
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName
        // Chosen before downloading, so cancelling here doesn't use up a view.
        guard panel.runModal() == .OK, let url = panel.url else { return }
        sendFileBusy.insert(send.id)
        defer { sendFileBusy.remove(send.id) }
        noteActivity()
        do {
            try await session.sendFileContents(send, password: password).write(to: url, options: .atomic)
            flash(String(localized: "Saved “\(fileName)”"))
        } catch { _ = failed(error); return }
        // The view count just changed. The file is already saved, so a failed sync isn't worth an error.
        try? await session.refresh()
    }

    // MARK: Attachments

    /// Decrypted copy being previewed with Quick Look; deleted when the preview closes or on lock.
    var previewURL: URL?
    var attachmentBusy: Set<String> = []
    /// Bitwarden's per-file limit; also keeps the whole file comfortably in memory.
    static let attachmentLimit = 500 * 1_024 * 1_024

    func previewAttachment(_ attachment: VaultItem.Attachment, of item: VaultItem) async {
        guard let data = await attachmentContents(attachment, of: item) else { return }
        do { previewURL = try AttachmentFiles.write(data, named: attachment.fileName) } catch { _ = failed(error) }
    }

    func saveAttachment(_ attachment: VaultItem.Attachment, of item: VaultItem) async {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = attachment.fileName
        guard panel.runModal() == .OK, let url = panel.url,
              let data = await attachmentContents(attachment, of: item) else { return }
        do {
            try data.write(to: url, options: .atomic)
            flash(String(localized: "Saved “\(attachment.fileName)”"))
        } catch { _ = failed(error) }
    }

    private func attachmentContents(_ attachment: VaultItem.Attachment, of item: VaultItem) async -> Data? {
        guard let session = session(for: item) else { _ = offline(); return nil }
        attachmentBusy.insert(attachment.id)
        defer { attachmentBusy.remove(attachment.id) }
        noteActivity()
        do { return try await session.attachmentContents(item.id, attachment) } catch { _ = failed(error); return nil }
    }

    @discardableResult
    func addAttachments(_ urls: [URL], to item: VaultItem) async -> Bool {
        guard allowMutation([item.id]) else { return false }
        guard let session = session(for: item) else { return offline() }
        attachmentBusy.insert(item.id)
        defer { attachmentBusy.remove(item.id) }
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= Self.attachmentLimit else {
                    flash(String(localized: "“\(url.lastPathComponent)” is larger than 500 MB."))
                    continue
                }
                try await session.addAttachment(item.id, name: url.lastPathComponent, contents: Data(contentsOf: url))
                flash(String(localized: "Attached “\(url.lastPathComponent)”"))
            } catch { return failed(error) }
        }
        return true
    }

    /// Adds one chosen file using the name from the editor, which may differ from the file on disk.
    @discardableResult
    func addAttachment(_ url: URL, named name: String, to item: VaultItem) async -> Bool {
        guard allowMutation([item.id]) else { return false }
        guard let session = session(for: item) else { return offline() }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        attachmentBusy.insert(item.id)
        defer { attachmentBusy.remove(item.id) }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= Self.attachmentLimit else {
                flash(String(localized: "“\(url.lastPathComponent)” is larger than 500 MB."))
                return false
            }
            let contents = try Data(contentsOf: url)
            guard contents.count <= Self.attachmentLimit else {
                flash(String(localized: "“\(url.lastPathComponent)” is larger than 500 MB."))
                return false
            }
            try await session.addAttachment(item.id, name: name, contents: contents)
            flash(String(localized: "Attached “\(name)”"))
            return true
        } catch { return failed(error) }
    }

    /// Replaces an attachment without exposing plaintext on disk. The new encrypted file is uploaded before the
    /// old one is removed, so a failed upload never destroys the user's existing copy.
    @discardableResult
    func replaceAttachment(_ attachment: VaultItem.Attachment, of item: VaultItem, with url: URL, named name: String) async -> Bool {
        guard allowMutation([item.id]) else { return false }
        guard let session = session(for: item) else { return offline() }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        attachmentBusy.formUnion([item.id, attachment.id])
        defer { attachmentBusy.subtract([item.id, attachment.id]) }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= Self.attachmentLimit else {
                flash(String(localized: "“\(url.lastPathComponent)” is larger than 500 MB."))
                return false
            }
            let contents = try Data(contentsOf: url)
            guard contents.count <= Self.attachmentLimit else {
                flash(String(localized: "“\(url.lastPathComponent)” is larger than 500 MB."))
                return false
            }
            try await session.addAttachment(item.id, name: name, contents: contents)
            try await session.deleteAttachment(item.id, attachment.id)
            flash(String(localized: "Replaced “\(attachment.fileName)”"))
            return true
        } catch { return failed(error) }
    }

    /// Bitwarden has no rename endpoint, so renaming safely re-wraps the decrypted bytes in memory under a new
    /// attachment key, uploads that copy, and only then removes the old encrypted attachment.
    @discardableResult
    func renameAttachment(_ attachment: VaultItem.Attachment, of item: VaultItem, to name: String) async -> Bool {
        guard allowMutation([item.id]) else { return false }
        guard let session = session(for: item) else { return offline() }
        attachmentBusy.formUnion([item.id, attachment.id])
        defer { attachmentBusy.subtract([item.id, attachment.id]) }
        do {
            let contents = try await session.attachmentContents(item.id, attachment)
            try await session.addAttachment(item.id, name: name, contents: contents)
            try await session.deleteAttachment(item.id, attachment.id)
            flash(String(localized: "Renamed attachment to “\(name)”"))
            return true
        } catch { return failed(error) }
    }

    @discardableResult
    func deleteAttachment(_ attachment: VaultItem.Attachment, of item: VaultItem) async -> Bool {
        guard allowMutation([item.id]) else { return false }
        guard let session = session(for: item) else { return offline() }
        do {
            try await session.deleteAttachment(item.id, attachment.id)
            flash(String(localized: "Deleted “\(attachment.fileName)”"))
            return true
        } catch { return failed(error) }
    }

    /// Shows a change at once, with animation, while the server catches up; the next rebuild (after the server's
    /// answer) replaces it with the real state, or puts it back if the write failed.
    private func optimistic(_ id: String, _ change: (inout VaultItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(.snappy(duration: 0.3)) { change(&items[i]) }
    }

    private func optimisticRemove(_ id: String) {
        withAnimation(.snappy(duration: 0.3)) {
            items.removeAll { $0.id == id }
            if selectedID == id { selectedID = nil }
        }
    }

    func toggleFavorite(_ item: VaultItem) async {
        guard allowMutation([item.id]) else { return }
        optimistic(item.id) { $0.favorite.toggle() }
        // `--demo` / previews have no server: the change above is all there is.
        if sessions.isEmpty, previewUnlocked { return }
        if !(await updateItem(item.id, edit: CipherEdit(favorite: !item.favorite))) { revert() }
    }

    func trash(_ item: VaultItem) async {
        guard allowMutation([item.id]) else { return }
        if sessions.isEmpty, previewUnlocked { // demo vault: no server
            optimistic(item.id) { $0.isDeleted = true }
            offerUndo(String(localized: "Moved “\(item.name)” to Trash"), actionName: String(localized: "Move to Trash")) { [weak self] in
                self?.optimistic(item.id) { $0.isDeleted = false }
            }
            return
        }
        guard let session = session(for: item) else { _ = offline(); return }
        optimistic(item.id) { $0.isDeleted = true }
        do {
            try await session.trash(item.id)
            offerUndo(String(localized: "Moved “\(item.name)” to Trash"), actionName: String(localized: "Move to Trash")) { [weak self] in
                await self?.restore(item)
            }
        } catch { revert(); _ = failed(error) }
    }

    func restore(_ item: VaultItem) async {
        guard allowMutation([item.id]) else { return }
        guard let session = session(for: item) else { _ = offline(); return }
        optimistic(item.id) { $0.isDeleted = false }
        do {
            try await session.restore(item.id)
            flash(String(localized: "Restored"))
        } catch { revert(); _ = failed(error) }
    }

    /// Back to what the accounts hold, after a write that didn't go through.
    private func revert() { withAnimation(.snappy(duration: 0.3)) { rebuild() } }

    /// Archive: keep the item, but out of the lists, search and AutoFill. Unarchive brings it back.
    func setArchived(_ item: VaultItem, _ archived: Bool) async {
        guard allowMutation([item.id]) else { return }
        if sessions.isEmpty, previewUnlocked, let i = items.firstIndex(where: { $0.id == item.id }) {
            withAnimation(.snappy(duration: 0.3)) { items[i].archived = archived ? .now : nil } // demo vault: no server
            return
        }
        guard let session = session(for: item) else { _ = offline(); return }
        optimistic(item.id) { $0.archived = archived ? .now : nil }
        do {
            if archived { try await session.archive(item.id) } else { try await session.unarchive(item.id) }
            if archived {
                offerUndo(String(localized: "Archived “\(item.name)”"), actionName: String(localized: "Archive")) { [weak self] in
                    await self?.setArchived(item, false)
                }
            } else {
                flash(String(localized: "Moved out of the archive"))
            }
        } catch {
            // Older servers (Vaultwarden before 1.36) don't know the endpoint; Bitwarden's cloud needs a paid plan.
            revert()
            if case APIError.http(let status, _)? = error as? APIError, status == 404 || status == 405 {
                flash(String(localized: "This server doesn't support archiving yet."))
            } else {
                _ = failed(error)
            }
        }
    }

    func deleteForever(_ item: VaultItem) async {
        guard allowMutation([item.id]) else { return }
        guard let session = session(for: item) else { _ = offline(); return }
        optimisticRemove(item.id)
        do {
            try await session.deleteForever(item.id)
            flash(String(localized: "Deleted permanently"))
        } catch { revert(); _ = failed(error) }
    }

    private func offline() -> Bool {
        flash(String(localized: "You're offline — changes need a connection to your server."))
        return false
    }

    private func failed(_ error: Error) -> Bool {
        if error is CipherEditor.CompatibilityError {
            flash(String(localized: "This item type is not supported yet. Use an updated Bitwarden client to make changes."))
            return false
        }
        if error is AccountSession.WriteError { return offline() }
        if case .http(let status, let message)? = error as? APIError {
            if Self.recordsServerRejections, status == 400 || status == 422 {
                let line = "SERVER REJECTED REQUEST (\(status)): \(message ?? "no message")"
                Self.serverRejections.append(line)
                FileHandle.standardError.write(Data((line + "\n").utf8))
            }
            flash(message ?? String(localized: "Server error (\(status))."))
        } else {
            flash(error.localizedDescription)
        }
        return false
    }

    func flash(_ message: String, action: ToastAction? = nil) {
        toast = message
        toastAction = action
        toastTask?.cancel()
        toastTask = Task {
            // Long enough to reach the button.
            try? await Task.sleep(for: .seconds(action == nil ? 2.2 : 5))
            if !Task.isCancelled { toast = nil; toastAction = nil }
        }
    }

    // MARK: Undo

    /// The last change that can be taken back. One at a time, like the toast that offers it.
    @ObservationIgnored private var pendingUndo: (@MainActor () async -> Void)?
    private var undoManager: UndoManager? { NSApp.windows.first { $0.canBecomeMain }?.undoManager }

    /// Offers to take a change back: a button on the toast, and Edit › Undo (⌘Z).
    private func offerUndo(_ message: String, actionName: String, undo: @escaping @MainActor () async -> Void) {
        pendingUndo = undo
        if let manager = undoManager {
            manager.registerUndo(withTarget: self) { model in MainActor.assumeIsolated { model.performUndo() } }
            manager.setActionName(actionName)
        }
        flash(message, action: ToastAction(title: String(localized: "Undo")) { [weak self] in
            guard let self else { return }
            if let manager = undoManager, manager.canUndo, manager.undoActionName == actionName { manager.undo() } else { performUndo() }
        })
    }

    private func performUndo() {
        guard let undo = pendingUndo else { return }
        pendingUndo = nil
        toast = nil
        toastAction = nil
        Task { await undo() }
    }

    private func forgetUndo() {
        pendingUndo = nil
        undoManager?.removeAllActions(withTarget: self)
    }

    // MARK: Auto-lock

    /// Written on every key press, click, scroll and mouse move; only the auto-lock timer reads it, so it stays out of
    /// observation (and the event monitors and the timer with it).
    @ObservationIgnored private var lastActivity = Date()
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var autoLockTimer: Timer?

    func noteActivity() { lastActivity = .now }

    // MARK: Timeout, per account

    /// What inactivity does to an account: lock it, or log it out (erase it from this Mac).
    enum TimeoutAction: String, CaseIterable { case lock, logOut }

    /// An account's own inactivity minutes, or nil to follow Settings › Security (0 = never).
    func ownAutoLockMinutes(_ accountId: String) -> Int? {
        _ = timeoutRevision
        return UserDefaults.standard.object(forKey: "autoLock." + accountId) as? Int
    }
    func setOwnAutoLockMinutes(_ minutes: Int?, _ accountId: String) {
        UserDefaults.standard.set(minutes, forKey: "autoLock." + accountId)
        timeoutRevision += 1
    }
    func ownTimeoutAction(_ accountId: String) -> TimeoutAction? {
        _ = timeoutRevision
        return UserDefaults.standard.string(forKey: "timeoutAction." + accountId).flatMap(TimeoutAction.init)
    }
    func setOwnTimeoutAction(_ action: TimeoutAction?, _ accountId: String) {
        UserDefaults.standard.set(action?.rawValue, forKey: "timeoutAction." + accountId)
        timeoutRevision += 1
    }
    /// Bumped when an account's timeout changes (UserDefaults isn't observable).
    var timeoutRevision = 0

    func autoLockMinutes(for accountId: String) -> Int {
        ownAutoLockMinutes(accountId) ?? UserDefaults.standard.integer(forKey: Pref.autoLockMinutes)
    }
    func timeoutAction(for accountId: String) -> TimeoutAction {
        ownTimeoutAction(accountId) ?? TimeoutAction(rawValue: UserDefaults.standard.string(forKey: Pref.timeoutAction) ?? "") ?? .lock
    }

    /// Each open account whose inactivity time has run out is locked or logged out, by its own setting.
    /// `idle` overrides the time since the last activity (self-test).
    func applyTimeouts(idle: TimeInterval? = nil) {
        let idle = idle ?? Date.now.timeIntervalSince(lastActivity)
        for session in sessions {
            let id = session.id
            let minutes = autoLockMinutes(for: id)
            guard minutes > 0, idle > Double(minutes) * 60 else { continue }
            switch timeoutAction(for: id) {
            case .lock: lock(id)
            case .logOut: logOut(id)
            }
        }
    }

    /// Locks after inactivity and on sleep / screen lock, per Settings.
    func startAutoLock() {
        guard monitors.isEmpty else { return }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .scrollWheel, .mouseMoved], handler: { [weak self] e in
            self?.noteActivity(); return e
        }) { monitors.append(m) }
        // Hold ⌥ to reveal masked fields (only ⌥, so ⌥-shortcuts don't flash secrets).
        if let m = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] e in
            let flags = e.modifierFlags.intersection([.shift, .control, .option, .command])
            // Only a change: every Shift while typing comes through here, and the item's detail follows this.
            let held = flags == .option
            if self?.optionHeld != held { self?.optionHeld = held }
            return e
        }) { monitors.append(m) }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            monitors.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lockIfConfiguredOnSleep() }
            })
        }
        monitors.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lockIfConfiguredOnSleep() }
        })
        syncAutoFillSessions() // drops anything a previous run left behind
        autoLockTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isUnlocked else { return }
                self.applyTimeouts()
                self.syncAutoFillSessions()
            }
        }
    }

    // MARK: AutoFill follows the app

    /// When each open account's AutoFill hand-off runs out if the app stops renewing it (a crash, a hang).
    @ObservationIgnored private var autoFillSharedUntil: [String: Date] = [:]
    @ObservationIgnored private var autoFillCleaned = false

    /// While an account is open here, AutoFill uses it without asking again; once it locks, AutoFill asks as before.
    /// Called whenever sessions open or close, and on the auto-lock tick to keep the backstop expiry moving.
    func syncAutoFillSessions() {
        let open = Set(sessions.map(\.id))
        let closed = autoFillCleaned ? Array(autoFillSharedUntil.keys) : accounts.map(\.id)
        autoFillCleaned = true
        for id in closed where !open.contains(id) {
            AccountStore.endAppSession(id)
            autoFillSharedUntil[id] = nil
        }
        guard AccountStore.autoFillFollowsApp else { autoFillSharedUntil = [:]; return }
        for session in sessions {
            // The app's own lock removes it sooner; this only bounds a run that ended without cleaning up.
            let minutes = autoLockMinutes(for: session.id)
            let until = Date.now.addingTimeInterval(Double(minutes > 0 ? minutes : 60) * 60)
            if let shared = autoFillSharedUntil[session.id], until.timeIntervalSince(shared) < 60 { continue }
            session.shareWithAutoFill(until: until)
            autoFillSharedUntil[session.id] = until
        }
    }

    /// Quitting: AutoFill asks again from the next request.
    func endAutoFillSessions() {
        accounts.forEach { AccountStore.endAppSession($0.id) }
        autoFillSharedUntil = [:]
    }

    private func lockIfConfiguredOnSleep() {
        if isUnlocked, UserDefaults.standard.bool(forKey: Pref.lockOnSleep) { lock() }
    }

    /// Locks every account. `animated` (a lock the user asked for): the keys go at once, but the vault's contents stay
    /// on screen a moment longer, so the door can close over them before they're cleared.
    func lock(animated: Bool = false) {
        IconStore.shared.clearMemory()
        let transition = beginGateTransition()
        accountDoor = nil
        previewURL = nil
        forgetUndo()
        LargeType.close()
        generatorHistory = []
        AttachmentFiles.wipe()
        sshAgent?.reset()
        cli?.reset()
        secrets?.reset()
        hiddenInbox = []
        reuseKeepers = []
        reuseFollowUps = []
        breachCounts = nil
        breachesCheckedAt = nil
        sessions.forEach { $0.close() }
        sessions = []
        syncAutoFillSessions()
        refreshAccounts()
        addingAccount = false
        let tooling = CommandLine.arguments.contains { $0.hasPrefix("--selftest") || $0 == "--snapshot" }
        let closing = animated && phase.id == Phase.vault.id && !accounts.isEmpty && !tooling && Self.gateAnimates
            && LockScreenStyle.current == .classic // Transparent: the lock screen comes at once
        guard closing else {
            phase = accounts.isEmpty ? .login : .locked
            clearVaultContents()
            return
        }
        // The gate's plates slide in over the vault (GatePlates, ~0.6 s). Once they meet, the lock screen is put in
        // place underneath and the plates go; with the full door animation, the door then assembles (~1.2 s, from
        // lockClosedAt), otherwise the hub's controls just fade in (UnlockView).
        let assembles = Self.doorAnimates
        doorDial = (0, 0) // the lock screen comes back with an empty field
        lockClosedAt = assembles ? .now.addingTimeInterval(Self.gateClose) : nil
        lockClosing = true
        gateApart = true
        gate = .closing
        Task {
            await Task.yield() // the plates are drawn apart first, then close
            guard gateGeneration == transition else { return }
            withAnimation(.easeInOut(duration: Self.gateClose)) { gateApart = false }
            try? await Task.sleep(for: .seconds(Self.gateClose))
            guard gateGeneration == transition else { return }
            phase = .locked
            try? await Task.sleep(for: .milliseconds(60)) // the lock screen draws under the plates before they go
            guard gateGeneration == transition else { return }
            gate = nil
            if sessions.isEmpty { clearVaultContents() } // covered now; unless Touch ID already opened it again
            try? await Task.sleep(for: .seconds(assembles ? 1.3 : 0.3))
            guard gateGeneration == transition else { return }
            lockClosing = false
            lockClosedAt = nil
        }
    }

    /// The gate's plates sliding apart and together on unlock and lock: off with Reduce Motion (the lock screen fades).
    static var gateAnimates: Bool { !Motion.isReduced }

    /// The vault door's open/close sequences before and after the gate: opt-in, Settings › Security › Full vault-door
    /// animation (and never with Reduce Motion).
    static var doorAnimates: Bool {
        gateAnimates && LockScreenStyle.showsDoor && UserDefaults.standard.bool(forKey: Pref.fullDoorAnimation)
    }

    /// True while the lock layer closes over the vault (an animated lock).
    var lockClosing = false

    /// The gate between the vault and the lock screen: two plates over everything while they move.
    enum GateMotion { case closing, opening }
    var gate: GateMotion?
    /// The plates' position: apart (off the window) or meeting in the middle. Animated.
    var gateApart = false
    /// When the door starts assembling (just after the gate has closed). Shared by every copy of the door.
    var lockClosedAt: Date?
    /// How long the gate takes to close over the vault when locking.
    static let gateClose = 0.6

    private func clearVaultContents() {
        IconStore.shared.clearMemory()
        ItemSort.forgetLetters()
        selectedID = nil
        repromptPassed = [:]
        repromptRequest = nil
        accountFilter = nil
        items = []
        sends = []
        selectedSendID = nil
        folders = []
        organizations = []
        // The Send composer holds decrypted fields (a "Share by Link…" prefill) and the one-time passphrase of a
        // Send just made; both must not outlive the lock.
        closeSendComposer()
        createdSend = nil
        downloadingSend = nil
    }

    func cancelChallenge() {
        errorMessage = nil
        phase = .login // drops the pending single sign-on (see `phase`)
    }

    var serverDisplayName: String {
        sessions.count > 1 ? String(localized: "\(sessions.count) accounts") : (sessions.first?.account.serverSummary ?? "")
    }

    private func handle(_ error: Error) {
        switch error as? APIError {
        case .twoFactorRequired(let providers)?:
            phase = .twoFactor(providers: providers)
        case .newDeviceVerificationRequired?:
            phase = .deviceVerification
        case .captchaRequired?:
            errorMessage = String(localized: "Bitwarden asked for a captcha. Log in once at vault.bitwarden.com from this network, then try again.")
        case .crypto(.unsupported)?:
            errorMessage = String(localized: "This account uses Argon2id, which isn't supported yet.")
        case .crypto(.kdfOutOfBounds)?:
            errorMessage = String(localized: "The server sent unsafe key-derivation settings. Login was stopped.")
        case .crypto?:
            errorMessage = String(localized: "Wrong email or master password.")
        case .http(let status, let message)?:
            errorMessage = message ?? String(localized: "Server error (\(status)).")
        default:
            errorMessage = error.localizedDescription
        }
    }
}

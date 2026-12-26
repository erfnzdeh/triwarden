import AppKit
import SecretsAgent
import SSHAgent
import TriCrypto
import QuickLook
import SwiftUI
import TipKit
import UniformTypeIdentifiers
import VaultwardenAPI

// Implements the "Vault window (static spec)" artboard: floating glass sidebar, rounded item list,
// dark hero card with password/code tiles, grouped detail rows.

extension Color {
    /// A color that resolves per appearance.
    static func adaptive(light: Color, dark: Color) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(dark) : NSColor(light)
        })
    }

    /// Sidebar selection: the tail sky deepened so white text reads on it (light: like the primary buttons).
    static let sidebarSelection = adaptive(light: Color(red: 0x2E / 255, green: 0x8F / 255, blue: 0xD3 / 255),
                                           dark: Color(red: 0x2C / 255, green: 0x6E / 255, blue: 0x9E / 255))

    /// Window base under all panels.
    static let windowBase = adaptive(light: Color(red: 0.945, green: 0.947, blue: 0.965), dark: Color(red: 0.105, green: 0.108, blue: 0.125))

    /// Panels floating on the window base.
    static let panel = adaptive(light: .white.opacity(0.62), dark: .white.opacity(0.05))
    static let panelStrong = adaptive(light: .white.opacity(0.78), dark: .white.opacity(0.09))
    static let panelEdge = adaptive(light: .white.opacity(0.9), dark: .white.opacity(0.08))
    static let rowSelected = adaptive(light: .white, dark: .white.opacity(0.12))
    static let hero = adaptive(light: Color(red: 0.08, green: 0.09, blue: 0.11), dark: Color(red: 0.15, green: 0.16, blue: 0.19))
}

struct VaultView: View {
    /// A full-page section's left inset inside the pane: the same as the item list panel's, so its left edge sits under
    /// the header's search field. On the right, content runs to the pane's edge, as far from the window's edge as the
    /// sidebar is on the left.
    static let pageInset: CGFloat = 6
    var initialSelection: VaultItem.ID?
    /// The section to open on (snapshots).
    var initialSection: SidebarSelection?
    /// Narrow windows: the strip's starting pane (snapshots and previews).
    var initialDepth = 1
    /// Search text to start with (snapshots).
    var initialQuery = ""
    @Environment(AppModel.self) private var model
    @Environment(\.reduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var section: SidebarSelection = .section(.all)
    @AppStorage("itemSort") private var sortRaw = ItemSort.title.rawValue
    @AppStorage("itemSortAscending") private var ascending = true
    /// The window's live geometry. It changes on every frame of a resize, so `body` must not read it: only the few
    /// views that draw from it do, and they alone are rebuilt while the window is dragged. The layout decisions that
    /// the whole vault makes are kept as the breakpoints below instead, which change once when they're crossed.
    @State private var metrics = WindowMetrics()
    /// Below this the sidebar, list and detail become one sliding strip (Reeder-style).
    @State private var compact = false
    /// Below this the palette's trigger narrows to leave the header's other controls their room.
    @State private var narrowHeader = false
    /// Below this the detail is a phone-width column and the header belongs to the item's actions.
    @State private var phoneDetail = false
    @State private var columns = NavigationSplitViewVisibility.all
    /// Narrow windows: which pane of the strip is in view (0 sidebar, 1 list or page, 2 detail).
    @State private var depth = 1


    /// The item list's width beside the details (wide windows).
    static let listWidth: CGFloat = 330
    /// Where the compact strip starts: the panes slide one at a time below this, and it grows with the list so the
    /// details keep their room.
    private static let compactWidth: CGFloat = 900 + (listWidth - 300)

    /// The command palette's trigger: centred over the window when it's wide, beside the back button when narrow.
    /// The header's leading slot starts this far into the detail column.
    static let headerSlotInset: CGFloat = 8
    /// From the header's leading slot to the list's edge below it, so the + and the list line up.
    static let plusInset: CGFloat = 6
    /// The window's controls (Sync, Lock) floating over `content`'s bottom-right corner, under the header's right end
    /// (an item's actions, or a page's edge). No row of their own: the panels run to the window's bottom, and scrolling
    /// content keeps room at its end so its last line can scroll clear of them.
    /// `toBottomEdge`: a full-page tool (Codes, Watchtower…) scrolls right to the window's bottom edge, through the
    /// column's 8 pt margin; the list and detail panels keep it.
    private func withFooter(_ content: some View, toBottomEdge: Bool = false) -> some View {
        ZStack(alignment: .bottomTrailing) {
            content
                .frame(maxHeight: .infinity)
                .contentMargins(.bottom, vaultOpen ? 44 : 0, for: .scrollContent)
                .padding(.bottom, toBottomEdge ? -8 : 0)
            if vaultOpen {
                AppFooter()
                    // Its bottom edge level with the sidebar's account card (11 pt above the window's bottom, with the
                    // column's own 8 pt inset).
                    .padding(.trailing, 10).padding(.bottom, 1.5)
                    .transition(.opacity)
            }
        }
    }

    /// An item's detail is showing, with its actions in the header.
    private var detailHasActions: Bool { isItemSection && model.selectedItem != nil && (!compact || depth == 2) }
    private var isItemSection: Bool { ![.codes, .generator, .sends, .watchtower, .toolLaunches, .access].contains(section) }
    private var maxDepth: Int { isItemSection ? (model.selectedItem == nil && model.newItemForm == nil ? 1 : 2) : 1 }

    /// The sidebar's choice; leaving a new item with input in it asks first.
    private var sidebarSection: Binding<SidebarSelection> {
        Binding(get: { section }, set: { new in model.leaveNewItemForm { section = new } })
    }

    private var sort: ItemSort { ItemSort(rawValue: sortRaw) ?? .title }

    private var filtered: [VaultItem] {
        let matching = (model.sidebarSearchScope.map { scope in model.items.filter(scope.contains) } ?? model.vaultItems)
            .filter(section.includes)
            .filter(model.passesSearchFilters)
            .filter { AppModel.searchMatches($0, query) }
        return ItemSort.sorted(matching, by: sort, ascending: ascending)
    }

    var body: some View {
        // Measure the window here, but keep the reading out of `body`'s own dependencies: `metrics` is observed by
        // the few views that draw from it (the header's centring, the empty states' mid-line), so a drag rebuilds
        // those and not the whole vault.
        newItemFormHandling(content)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: WindowGeometry.self) { geo in
                WindowGeometry(width: geo.size.width, midY: geo.frame(in: .global).midY)
            } action: { geometry in
                let old = initialMeasure ? 1120 : metrics.width
                metrics.width = geometry.width
                metrics.midY = geometry.midY
                resized(from: old, to: geometry.width)
            }
            .background { WindowModeObserver(metrics: metrics) }
            // The header stays in the toolbar while locked so the layout does not move on unlock, but AppKit still
            // draws the overflow chevron when that header does not fit. Hide it for as long as the lock is up.
            .background { LockToolbarOverflowGuard(locked: !vaultOpen) }
            .environment(metrics)
    }

    private struct WindowGeometry: Equatable {
        let width: CGFloat
        let midY: CGFloat
    }

    /// An item form opens in the detail panel: from a tool page, go to the items; on a narrow window, slide to
    /// it. Leaving it with input in it asks first.
    private func newItemFormHandling(_ content: some View) -> some View {
        content
            .animation(.snappy(duration: 0.25), value: model.newItemForm?.id)
            .onChange(of: model.newItemForm?.id) { _, id in
                guard id != nil else { return }
                if !isItemSection { section = .section(.all) }
                if compact { depth = 2 }
            }
            .confirmationDialog(discardFormTitle, isPresented: Binding(get: { model.pendingLeave != nil },
                                                                        set: { if !$0 { model.pendingLeave = nil } })) {
                Button("Discard", role: .destructive) { withAnimation(.snappy(duration: 0.25)) { model.discardNewItemAndLeave() } }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                if model.editing?.mode.isEdit == true {
                    Text("What you've typed here isn't saved yet.")
                } else {
                    Text("What you've typed for it isn't saved yet.")
                }
            }
    }

    private var discardFormTitle: LocalizedStringKey {
        model.editing?.mode.isEdit == true ? "Discard your changes?" : "Discard this new item?"
    }

    @State private var initialMeasure = true
    @State private var appliedInitialDepth = false

    private func resized(from old: CGFloat, to new: CGFloat) {
        initialMeasure = false
        if !appliedInitialDepth { appliedInitialDepth = true; depth = initialDepth }
        // Only the breakpoints are written: these change once when the window crosses them, not on every drag frame,
        // so the vault is rebuilt when its layout actually changes and not while the window is being dragged.
        if compact != (new < Self.compactWidth) { compact = new < Self.compactWidth }
        if narrowHeader != (new < 560) { narrowHeader = new < 560 }
        if phoneDetail != (new < PaneStrip.pairWidth) { phoneDetail = new < PaneStrip.pairWidth }
        // The system sidebar and the compact pane strip hand off at the same breakpoint. Using a lower threshold
        // here lets the compact-mode `onChange` fold the sidebar away again between 900 and `compactWidth`, with no
        // later crossing left to restore it when the window becomes wide.
        if new < Self.compactWidth, old >= Self.compactWidth { columns = .detailOnly }
        if new >= Self.compactWidth, old < Self.compactWidth { columns = .all }
    }

    // MARK: Panes

    private func compactPanes(_ items: [VaultItem]) -> [AnyView] {
        let sidebar = AnyView(sidebarPane)
        guard isItemSection else { return [sidebar, AnyView(sectionPane)] }
        return [sidebar, AnyView(listPane(items)), AnyView(detailPane.environment(\.showsDetailToolbar, depth == 2))]
    }

    /// The sidebar as a pane on the narrow-window strip: the same list, on the app's panel.
    private var sidebarPane: some View {
        Sidebar(section: sidebarSection)
            .scrollContentBackground(.hidden)
            .background(Color.panel, in: .rect(cornerRadius: 22, style: .continuous))
            .clipShape(.rect(cornerRadius: 22, style: .continuous))
    }

    @ViewBuilder private var sectionPane: some View {
        switch section {
        case .codes: CodesPane()
        case .generator: GeneratorPane()
        case .sends: SendsPane()
        case .toolLaunches: ToolLaunchesPane()
        case .access: AccessPane()
        default:
            WatchtowerView { item in
                section = .section(item.isDeleted ? .trash : .all)
                model.selectedID = item.id
                if compact { depth = 2 }
            }
        }
    }

    /// The locked account the list column asks to unlock, if any.
    private var lockedFocus: SavedAccount? {
        // The focused account's door covers the window (RootView); this pane is for the sidebar's account section.
        guard case .account(let id) = section, model.accountDoor == nil, !model.isUnlocked(id) else { return nil }
        return model.accounts.first { $0.id == id }
    }

    /// `items`: the list as filtered and sorted, worked out once per update by `content`.
    private func listPane(_ items: [VaultItem]) -> some View {
        let locked = lockedFocus
        return ZStack {
            if let account = locked {
                AccountUnlockPane(account: account) // the account in focus is locked: unlock it right here
                    .id(account.id)
                    .transition(.opacity)
            } else if section == .section(.apiKeys), filtered.isEmpty, query.isEmpty {
                ContentUnavailableView {
                    Label("API Keys", systemImage: "key.horizontal")
                } description: {
                    Text("Save a provider key here, then choose which tool may use it.")
                } actions: {
                    Button("Add API Key") { model.beginAPIKey() }.buttonStyle(.appPrimary)
                }
            } else {
                ItemColumn(items: items, isTrash: section == .section(.trash), selection: Binding(get: { model.selectedID }, set: { id in
                    // Picking an item leaves a new item's form (asking first when it has input).
                    model.leaveNewItemForm {
                        model.selectedID = id
                        if compact, id != nil { depth = 2 } // tapping an item slides to it
                    }
                }), query: $query, sort: $sortRaw, ascending: $ascending, listID: section)
                    .transition(.opacity)
            }
        }
        .animation(pageAnimation, value: locked?.id)
    }

    /// Sidebar page changes: a plain crossfade.
    private var pageTransition: AnyTransition { .opacity }
    private var pageAnimation: Animation { .easeInOut(duration: reduceMotion ? 0.15 : 0.22) }

    /// Its own view, so picking another item redraws the detail, not the whole vault (see `VaultDetailPane`).
    private var detailPane: some View { VaultDetailPane() }

    // MARK: Content

    /// False while the lock layer lies over the vault: the header's controls are kept in place but out of sight.
    private var vaultOpen: Bool { model.phase.id == AppModel.Phase.vault.id && model.accountDoor == nil }

    private var content: some View {
        @Bindable var model = model
        // Filtered and sorted once per update: the list and the selection's follow-up below both use it.
        let list = filtered
        return NavigationSplitView(columnVisibility: $columns) {
            Sidebar(section: sidebarSection)
                .modifier(SidebarWidth())
                // Narrow windows navigate with the strip's own back button; one sidebar control is enough. None under
                // the lock layer (the toolbar itself stays, so the window keeps its controls and the layout doesn't move).
                .toolbar(removing: compact || !vaultOpen ? .sidebarToggle : nil)
        } detail: {
            ZStack {
                if compact {
                    withFooter(PaneStrip(panes: compactPanes(list), depth: $depth, maxDepth: maxDepth))
                } else if isItemSection {
                    HStack(spacing: 8) {
                        listPane(list).frame(width: Self.listWidth) // full height: the footer stays under the right column
                        withFooter(detailPane.frame(maxWidth: .infinity, maxHeight: .infinity))
                    }
                    .transition(pageTransition)
                } else {
                    // A tool (Send, Generator, Codes, Watchtower): each one its own page.
                    withFooter(sectionPane.id(section), toBottomEdge: true)
                        .transition(pageTransition)
                }
            }
            .animation(compact ? nil : pageAnimation, value: compact ? nil : section)
            .padding(8)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { metrics.detailX = $0 }
            .background(WindowBackdrop())
            .toolbar(removing: .title)
            // The header stays clear over the backdrop (a wide item in it would otherwise bring up a tinted bar).
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .toolbar {
                // Back (narrow windows) and search at the header's start.
                ToolbarItem(placement: .navigation) {
                    VaultHeader(compact: compact, narrow: narrowHeader, phoneDetail: phoneDetail,
                                depth: depth, open: vaultOpen) { depth = max(depth - 1, 0) }
                }
                .sharedBackgroundVisibility(.hidden)
            }
            .background {
                // Keyboard: ⌘F the list's search, ⌘G the generator (the palette is the global shortcut).
                    Group {
                    Button("") { focusSearch() }.keyboardShortcut("f", modifiers: .command)
                    Button("") { section = .generator }.keyboardShortcut("g", modifiers: .command)
                }
                .hidden()
            }
        }
        // This and the narrow window's back-out read the selection in modifiers of their own (the detail column too):
        // read in this body, every ↑/↓ in the list re-ran it, filtering and sorting every item and redrawing the
        // sidebar and the list, which VoiceOver felt as lag.
        .modifier(SelectionAnimation())
        .sheet(item: $model.toolLaunchReference) { reference in
            ToolLaunchSetup(reference: reference).environment(model)
                .modifier(LiveAppearance()).modifier(ReducedMotionPolicy())
        }
        .onChange(of: section) {
            query = "" // a filter belongs to the list it was typed in
            // A tool page has no detail panel for a new item's form.
            if !isItemSection { model.closeNewItemForm(restoringSelection: false) }
            if compact { depth = model.newItemForm == nil ? 1 : 2 } // picked a section: slide to it (or stay on the form)
            if isItemSection, let destination = model.requestedVaultItem, model.selectedID == destination.itemID {
                if compact { depth = 2 }
                model.requestedVaultItem = nil
            }
        }
        .modifier(BackOutWhenNothingSelected(depth: $depth))
        // The system sidebar toggle on a narrow window: show the strip's sidebar pane instead.
        .onChange(of: columns) { _, new in
            if compact, new != .detailOnly { columns = .detailOnly; depth = 0 }
        }
        // When the selected item leaves the list (trashed, restored, deleted, filtered out), select its neighbour
        // so the list and the detail never disagree.
        .onChange(of: list.map(\.id)) { old, new in
            guard let selected = model.selectedID, !new.contains(selected) else { return }
            let at = old.firstIndex(of: selected) ?? 0
            model.selectedID = new.isEmpty ? nil : new[min(at, new.count - 1)]
        }
        .onChange(of: model.sidebarSearchRequest) { query = "" }
        .onChange(of: model.requestedSection) { _, requested in
            if let requested {
                section = model.showsNavigation(requested) ? requested : .section(.all)
                model.requestedSection = nil
            }
        }
        // Its own function: inline, this chain is past the compiler's type-check budget on CI (Xcode 26).
        .modifier(APIKeyNavigation(section: $section, query: $query, depth: $depth, compact: compact, hideIfIdle: hideToolPagesIfIdle))
        .onChange(of: model.requestedFilter) { _, requested in
            guard let requested else { return }
            model.requestedFilter = nil
            section = .section(.all)
            // After the section change has cleared the old filter.
            Task { @MainActor in query = requested }
        }
        .onChange(of: model.showingGenerator) { _, show in
            if show { section = .generator; model.showingGenerator = false }
        }
        .sheet(item: $model.repromptRequest) { request in RepromptSheet(request: request) }
        .sheet(item: $model.signInPrompt) { prompt in SignInApprovalSheet(prompt: prompt) }
        .sheet(isPresented: Binding(get: { model.eventLogFor != nil }, set: { if !$0 { model.eventLogFor = nil } })) {
            if let id = model.eventLogFor { EventLogSheet(organizationId: id) }
        }
        .sheet(item: $model.organizationSheet) { sheet in
            switch sheet {
            case .share(let ids): MoveToOrganizationSheet(itemIDs: ids)
            case .collections(let id): CollectionsSheet(itemID: id)
            }
        }
        // Its own modifier: inline, this chain is past the compiler's type-check budget on CI (Xcode 26).
        .modifier(TransferSheets())
        // Drop an export file (from any supported app) on the window to import it.
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, ["csv", "json", "xml", "1pux"].contains(url.pathExtension.lowercased()), !model.sessions.isEmpty else { return false }
            model.beginImport(url)
            return true
        }
        .quickLookPreview($model.previewURL)
        .onChange(of: model.previewURL) { old, _ in
            if let old { AttachmentFiles.remove(old) } // decrypted copy only lives while previewed
        }
        .sheet(isPresented: Binding(get: { model.renamingFolder != nil }, set: { if !$0 { model.renamingFolder = nil } })) {
            if let path = model.renamingFolder { RenameFolderSheet(path: path) }
        }
        // Its own modifier: inline, this chain is past the compiler's type-check budget on CI (Xcode 26).
        .modifier(FolderFocusReset(section: $section))
        // A renamed folder that's open in the sidebar stays open under its new name.
        .onChange(of: model.renamedFolder?.new) {
            guard let rename = model.renamedFolder, case .folder(let open) = section,
                  open == rename.old || open.hasPrefix(rename.old + "/") else { return }
            section = .folder(rename.new + open.dropFirst(rename.old.count))
        }
        .sheet(isPresented: $model.promptingNewFolder, onDismiss: { model.newFolderParent = nil }) {
            NewFolderSheet(parent: model.newFolderParent)
        }
        // Full-frame overlay so the toast never participates in layout (no jump when it appears).
        .overlay {
            ToastView()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(model.toast != nil)
        }
        .onAppear {
            if let initialSection { section = initialSection }
            if !initialQuery.isEmpty { query = initialQuery }
            selectFirst()
        }
        // Under the lock layer the vault starts empty; pick an item once unlocking fills it.
        .onChange(of: model.items.isEmpty) { _, empty in if !empty { selectFirst() } }
    }

    /// ⌘F searches the current management workspace without leaving it.
    private func hideToolPagesIfIdle() {
        // A visibility change must not discard an import, a key draft, or a nested guide sheet.
        guard !model.showsAPIKeyTools, !model.showsNavigation(section), !model.showingToolGuide, !model.showingHelperSetup,
              model.newItemForm == nil, model.toolLaunchReference == nil,
              model.mainWindow?.attachedSheet == nil else { return }
        section = .section(.all)
    }

    private func focusSearch() {
        if section == .toolLaunches { model.wantsToolsSearchFocus = true; return }
        if section == .access { model.wantsAccessSearchFocus = true; return }
        if !isItemSection { section = .section(.all) }
        if compact { depth = 1 }
        model.wantsSearchFocus = true
    }

    private func selectFirst() {
        if model.selectedID == nil, model.newItemForm == nil { model.selectedID = initialSelection ?? model.items.first(where: \.favorite)?.id ?? model.items.first?.id }
    }
}

/// The detail column: a new item's form, the selected item, or nothing.
private struct VaultDetailPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let request = model.newItemForm {
            // New, clone, and edit all happen right here, where the item shows.
            EditItemSheet(mode: request.mode, prefill: request.prefill, inPanel: true)
                .id(request.id)
                .transition(.opacity.combined(with: .offset(y: 8)))
        } else if let item = model.selectedItem {
            ItemDetail(item: item)
                .id(item.id)
                .transition(.opacity.combined(with: .offset(y: 8)))
        } else {
            ContentUnavailableView {
                Label("No Item Selected", systemImage: "key.viewfinder")
            }
            .modifier(WindowCentered())
        }
    }
}

/// Picking another item eases the change in.
private struct SelectionAnimation: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.animation(.snappy(duration: 0.25), value: model.selectedID)
    }
}

/// Narrow window: when the item showing goes away, slide back to the list.
private struct BackOutWhenNothingSelected: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var depth: Int

    func body(content: Content) -> some View {
        content.onChange(of: model.selectedItem == nil) { _, none in if none, depth == 2, model.newItemForm == nil { depth = 1 } }
    }
}

// MARK: Sidebar

/// What the sidebar has selected: a built-in category, a folder, an organization or a collection.
enum SidebarSelection: Hashable {
    case section(VaultSection)
    case folder(String)
    case folders
    /// Your own items (not in any shared vault).
    case myVault
    case organization(String)
    case collection(String)
    case account(String)
    case watchtower
    case sends
    case generator
    case codes
    case toolLaunches
    case access

    /// The vault a row stands for ("personal" or an organization id), for the vault filter.
    var vaultKey: String? {
        switch self {
        case .myVault: AppModel.VaultFilter.personalKey
        case .organization(let id): id
        default: nil
        }
    }

    func includes(_ item: VaultItem) -> Bool {
        switch self {
        case .folders: !item.isDeleted && !item.isArchived && item.folderName != nil
        case .codes: !item.isDeleted && !item.isArchived && item.hasTOTP
        case .watchtower, .sends, .generator, .toolLaunches, .access: false
        case .account(let id): !item.isDeleted && !item.isArchived && item.accountId == id
        case .section(let s): s.includes(item)
        case .folder(let path): !item.isDeleted && !item.isArchived && (item.folderName == path || item.folderName?.hasPrefix(path + "/") == true)
        case .myVault: !item.isDeleted && !item.isArchived && item.organizationId == nil
        case .organization(let id): !item.isDeleted && !item.isArchived && item.organizationId == id
        case .collection(let id): !item.isDeleted && !item.isArchived && item.collectionIds.contains(id)
        }
    }
}

enum VaultSection: Hashable, CaseIterable {
    case all, favorites, logins, passkeys, cards, identities, documents, notes, apiKeys, sshKeys
    case archive, trash

    /// Shown nested under All Items: narrower views of the same items. Documents (bank accounts, driver's licences,
    /// passports) shows once the vault holds one (`showsNavigation`); new ones are made from the + menu.
    static let underAll: [VaultSection] = [.favorites, .logins, .passkeys, .cards, .identities, .documents, .notes, .apiKeys, .sshKeys]

    var title: LocalizedStringKey {
        switch self {
        case .all: "All Items"; case .favorites: "Favorites"; case .logins: "Logins"; case .passkeys: "Passkeys"
        case .sshKeys: "SSH Keys"; case .cards: "Cards"; case .identities: "Identities"; case .notes: "Secure Notes"
        case .documents: "sidebar.documents"
        case .apiKeys: "API Keys"
        case .archive: "Archive"; case .trash: "Trash"
        }
    }

    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"; case .favorites: "star"; case .logins: "key"; case .passkeys: "person.badge.key"
        case .sshKeys: "terminal"; case .cards: "creditcard"; case .identities: "person.crop.rectangle"; case .notes: "note.text"
        case .documents: "person.text.rectangle"
        case .apiKeys: "key.horizontal"
        case .archive: "archivebox"; case .trash: "trash"
        }
    }

    func includes(_ item: VaultItem) -> Bool {
        if self == .trash { return item.isDeleted }
        if item.isDeleted { return false }
        // Archived items live only in Archive (as in Bitwarden): out of every other list.
        if self == .archive { return item.isArchived }
        if item.isArchived { return false }
        switch self {
        case .trash, .archive: return true
        case .all: return true
        case .favorites: return item.favorite
        case .logins: return item.kind == .login
        case .passkeys: return item.hasPasskey
        case .sshKeys: return item.kind == .sshKey
        case .cards: return item.kind == .card
        case .identities: return item.kind == .identity
        case .documents: return item.kind.isDocument
        case .notes: return item.kind == .note
        case .apiKeys: return item.isAPIKey
        }
    }
}

/// The vault sidebar, drawn by the app (SidebarAccordion.swift): groups fold open and closed like an accordion, and
/// a click anywhere on a group's row opens or closes it. From the keyboard, ↑ and ↓ move between rows, → opens a
/// group and ← closes it (or, on a row inside one, goes up to it); Space or Return opens or closes the row's group.
private struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Binding var section: SidebarSelection

    @AppStorage("sidebarTypesExpanded") private var typesExpanded = false
    @AppStorage("sidebarFoldersExpanded") private var foldersExpanded = true
    /// Folders, shared vaults and shared folders that are closed (each starts open), by `SidebarEntry.key`.
    @State private var closed: Set<String> = []
    @FocusState private var focused: Bool
    /// The row the standard list has just selected, until `section` catches up (see `listSelection`).
    @State private var shownRow: SidebarSelection??

    /// How many of `items` (the vault shown) a row stands for: counted in place, not copied out.
    private static func count(_ selection: SidebarSelection, in items: [VaultItem]) -> Int {
        items.count(where: selection.includes)
    }

    /// Whether a nested group is open.
    private func open(_ key: String) -> Binding<Bool> {
        Binding(get: { !closed.contains(key) }, set: { if $0 { closed.remove(key) } else { closed.insert(key) } })
    }

    private func row(_ s: VaultSection, in items: [VaultItem], depth: Int = 0, expanded: Binding<Bool>? = nil) -> some View {
        SidebarRow(depth: depth, expanded: expanded, selected: section == .section(s), action: { pick(.section(s)) }) {
            SidebarLabel(s.title, symbol: s.symbol, tag: .section(s), count: Self.count(.section(s), in: items))
        }
        .sidebarContextMenu(model.sidebarActions(for: .section(s)), selection: .section(s))
        .id(SidebarSelection.section(s))
    }

    private func tool(_ title: LocalizedStringKey, symbol: String, _ destination: SidebarSelection, count: Int? = nil) -> some View {
        SidebarRow(selected: section == destination, action: { pick(destination) }) {
            SidebarLabel(title, symbol: symbol, tag: destination, count: count)
        }
        .sidebarContextMenu(model.sidebarActions(for: destination), selection: destination)
        .id(destination)
    }

    /// A row picked. A vault with ⌘ held joins (or leaves) the vaults shown everywhere instead of opening; opening a
    /// vault the filter hides shows it again.
    private func pick(_ new: SidebarSelection) {
        pick(new, command: NSEvent.modifierFlags.contains(.command))
    }

    private func pick(_ new: SidebarSelection, command: Bool) {
        focused = true // the arrow keys carry on from the row clicked
        if let key = new.vaultKey {
            if command {
                withAnimation(.snappy(duration: 0.25)) { model.toggleVault(key) }
                return
            }
            if !model.vaultShown(key) { withAnimation(.snappy(duration: 0.25)) { model.toggleVault(key) } }
        }
        model.sidebarSearchScope = nil
        model.watchtowerIssueFilter = nil
        model.expiredSendsOnly = false
        section = new
    }

    // MARK: Keyboard

    /// Every row on screen, top to bottom (the rows of a closed group left out), for the arrow keys.
    private var entries: [SidebarEntry] {
        var list: [SidebarEntry] = []
        list.append(SidebarEntry(destination: .section(.all), expanded: $typesExpanded))
        if typesExpanded { list += VaultSection.underAll.filter { model.showsNavigation(.section($0)) }.map { SidebarEntry(destination: .section($0), parent: .section(.all)) } }
        if !model.visibleOrganizations.isEmpty {
            list.append(SidebarEntry(destination: .myVault))
            for org in model.visibleOrganizations {
                let tree = FolderNode.tree(org.children)
                let key = "org:" + org.id
                list.append(SidebarEntry(destination: .organization(org.id), expanded: tree.isEmpty ? nil : open(key)))
                if !tree.isEmpty, !closed.contains(key) { shared(tree, org: org, parent: .organization(org.id), into: &list) }
            }
        }
        list += [SidebarSelection.sends, .codes, .generator, .toolLaunches, .access, .watchtower].filter { model.showsNavigation($0) }.map { SidebarEntry(destination: $0) }
        let folders = FolderNode.tree(model.visibleFolders)
        list.append(SidebarEntry(destination: .folders, expanded: folders.isEmpty ? nil : $foldersExpanded))
        if !folders.isEmpty, foldersExpanded { own(folders, parent: .folders, into: &list) }
        list += [SidebarEntry(destination: .section(.archive)), SidebarEntry(destination: .section(.trash))]
        return list
    }

    private func own(_ nodes: [FolderNode], parent: SidebarSelection, into list: inout [SidebarEntry]) {
        for node in nodes {
            let key = "folder:" + node.path
            list.append(SidebarEntry(destination: .folder(node.path), parent: parent,
                                     expanded: node.children.isEmpty ? nil : open(key)))
            if !node.children.isEmpty, !closed.contains(key) { own(node.children, parent: .folder(node.path), into: &list) }
        }
    }

    private func shared(_ nodes: [FolderNode], org: Grouping, parent: SidebarSelection, into list: inout [SidebarEntry]) {
        for node in nodes {
            let key = "collection:\(org.id):\(node.path)"
            // A level that's only part of other names can't be picked; its folders still can, under the row above it.
            let destination = node.folderIds.first.map(SidebarSelection.collection)
            if let destination {
                list.append(SidebarEntry(destination: destination, parent: parent,
                                         expanded: node.children.isEmpty ? nil : open(key)))
            }
            if !node.children.isEmpty, !closed.contains(key) {
                shared(node.children, org: org, parent: destination ?? parent, into: &list)
            }
        }
    }

    private func move(_ step: Int, scroll: ScrollViewProxy) -> KeyPress.Result {
        let list = entries
        guard !list.isEmpty else { return .ignored }
        let index = list.firstIndex { $0.destination == section }
        let next = index.map { min(max($0 + step, 0), list.count - 1) } ?? 0
        guard next != index else { return .handled }
        go(to: list[next].destination, scroll: scroll)
        return .handled
    }

    private func go(to destination: SidebarSelection, scroll: ScrollViewProxy) {
        pick(destination)
        withAnimation(.easeOut(duration: 0.15)) { scroll.scrollTo(destination) }
    }

    /// → opens the row's group; ← closes it, or goes up to the group a row is in.
    private func disclose(_ open: Bool, scroll: ScrollViewProxy) -> KeyPress.Result {
        guard let entry = entries.first(where: { $0.destination == section }) else { return .ignored }
        if let expanded = entry.expanded, expanded.wrappedValue != open {
            withAnimation(SidebarMotion.animation) { expanded.wrappedValue = open }
        } else if !open, let parent = entry.parent {
            go(to: parent, scroll: scroll)
        }
        return .handled
    }

    private func toggle() -> KeyPress.Result {
        guard let expanded = entries.first(where: { $0.destination == section })?.expanded else { return .ignored }
        withAnimation(SidebarMotion.animation) { expanded.wrappedValue.toggle() }
        return .handled
    }

    // MARK: Rows

    var body: some View {
        let folders = FolderNode.tree(model.visibleFolders)
        // The vault shown, worked out once for every row's count (with a vault filter on, it's a filtered copy).
        let items = model.vaultItems
        let count = { (selection: SidebarSelection) in Self.count(selection, in: items) }
        Group {
            // VoiceOver or Switch Control running (or the user's choice): a standard source list. See AssistiveTech.
            if AssistiveTech.shared.prefersNativeLists {
                nativeList(folders: folders, items: items, count: count)
            } else {
                drawnList(folders: folders, items: items, count: count)
            }
        }
        .thinScroller() // the app's slim scroller, not the system's wide track
        .environment(\.sidebarCurrent, section)
        // Switching accounts or vaults: sections and counts move rather than jump.
        .animation(.snappy(duration: 0.3), value: model.focusedAccountID)
        .animation(.snappy(duration: 0.3), value: model.vaultFilter)
        .safeAreaInset(edge: .bottom) { SidebarAccountCard().padding(10) }
    }

    /// The app's own sidebar: groups fold like an accordion (SidebarAccordion.swift).
    private func drawnList(folders: [FolderNode], items: [VaultItem], count: @escaping (SidebarSelection) -> Int) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: SidebarRow<EmptyView>.gap) {
                    SidebarHeading(title: "Items")
                    // All Items, with its narrower views folded under it (closed at first: the sidebar stays short).
                    // A row and its fold sit together: the fold brings its own gap, so the stack's spacing would
                    // double it (and leave one under a closed group).
                    VStack(spacing: 0) {
                        row(.all, in: items, expanded: $typesExpanded)
                        SidebarFold(expanded: typesExpanded) {
                            ForEach(VaultSection.underAll.filter { model.showsNavigation(.section($0)) }, id: \.self) { row($0, in: items, depth: 1) }
                        }
                    }
                    // Where items live: your own vault, then each shared vault (opening onto its shared folders). A
                    // click opens one; ⌘-click shows it alongside the others everywhere. Vaults the filter hides are
                    // dimmed.
                    if !model.visibleOrganizations.isEmpty {
                        SidebarHeading(title: "Vaults")
                        tool("My vault", symbol: "person", .myVault, count: count(.myVault))
                            .opacity(model.vaultShown(AppModel.VaultFilter.personalKey) ? 1 : 0.45)
                        ForEach(model.visibleOrganizations) { org in
                            SharedVaultRow(org: org, section: section, pick: pick, count: count, open: open)
                                .opacity(model.vaultShown(org.id) ? 1 : 0.45)
                        }
                    }
                    // Things to do with the vault, rather than kinds of items in it.
                    SidebarHeading(title: "Utilities")
                    tool("Send", symbol: "paperplane", .sends, count: model.sends.count)
                    tool("One-Time Codes", symbol: "clock.badge.checkmark", .codes,
                         count: items.count(where: { !$0.isDeleted && !$0.isArchived && $0.totp != nil }))
                    tool("Generator", symbol: "dice", .generator)
                    if model.showsAPIKeyTools { tool("Secrets", symbol: "terminal", .toolLaunches) }
                    tool("Access", symbol: "checkmark.shield", .access)
                    tool("Watchtower", symbol: "checkmark.shield", .watchtower, count: model.watchtowerIssueCount)
                    // Your own ways of sorting items, and items set aside: kept (Archive) or on their way out (Trash).
                    SidebarHeading(title: "Manage")
                    VStack(spacing: 0) {
                        SidebarRow(expanded: folders.isEmpty ? nil : $foldersExpanded, selected: section == .folders,
                                   action: { pick(.folders) }) {
                            SidebarLabel("My Folders", symbol: "folder")
                        }
                        .sidebarContextMenu(model.sidebarActions(for: .folders), selection: .folders)
                        .id(SidebarSelection.folders)
                        if !folders.isEmpty {
                            SidebarFold(expanded: foldersExpanded) {
                                ForEach(folders) {
                                    FolderRow(node: $0, depth: 1, section: section, pick: pick, count: count, open: open)
                                }
                            }
                        }
                    }
                    row(.archive, in: items)
                    row(.trash, in: items)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .accessibilityIdentifier("sidebar")
            .onKeyPress(.downArrow) { move(1, scroll: scroll) }
            .onKeyPress(.upArrow) { move(-1, scroll: scroll) }
            .onKeyPress(.rightArrow) { disclose(true, scroll: scroll) }
            .onKeyPress(.leftArrow) { disclose(false, scroll: scroll) }
            .onKeyPress(.space) { toggle() }
            .onKeyPress(.return) { toggle() }
        }
    }

    // MARK: Standard list

    /// The standard list's selection; picking a row goes through `pick`. The table selects (or, on ⌘-click,
    /// deselects) a row before anything else hears of it, so when that doesn't open a page (⌘ added or removed a
    /// vault, or nothing is left selected) the row is set back to the page that's showing.
    private var listSelection: Binding<SidebarSelection?> {
        Binding(get: { shownRow ?? section }, set: { new in
            shownRow = new
            if let new { pick(new) }
            Task { @MainActor in shownRow = nil } // back to `section`, whichever it is now
        })
    }

    private func nativeRow(_ s: VaultSection, in items: [VaultItem]) -> some View {
        SidebarLabel(s.title, symbol: s.symbol, tag: .section(s), count: Self.count(.section(s), in: items))
            .accessibilityElement(children: .combine) // "Favorites, 14" as one, as in the drawn sidebar
            .sidebarContextMenu(model.sidebarActions(for: .section(s)), selection: .section(s))
            .sidebarCommandClick(SidebarSelection.section(s))
            .tag(SidebarSelection.section(s))
    }

    private func nativeTool(_ title: LocalizedStringKey, symbol: String, _ destination: SidebarSelection, count: Int? = nil) -> some View {
        SidebarLabel(title, symbol: symbol, tag: destination, count: count)
            .accessibilityElement(children: .combine) // "Favorites, 14" as one, as in the drawn sidebar
            .sidebarContextMenu(model.sidebarActions(for: destination), selection: destination)
            .sidebarCommandClick(destination)
            .tag(destination)
    }

    /// A standard source list, which VoiceOver reads like Finder's sidebar ("outline", each row with its place,
    /// "collapsed"/"expanded" groups); ↑/↓ move and →/← open and close a group, as there. `SidebarCalmSelection`
    /// gives it the quiet pill Settings has. The same rows, sections and groups as the drawn sidebar.
    private func nativeList(folders: [FolderNode], items: [VaultItem], count: @escaping (SidebarSelection) -> Int) -> some View {
        List(selection: listSelection) {
            Section("Items") {
                DisclosureGroup(isExpanded: $typesExpanded) {
                    ForEach(VaultSection.underAll.filter { model.showsNavigation(.section($0)) }, id: \.self) { nativeRow($0, in: items) }
                } label: {
                    nativeRow(.all, in: items)
                }
            }
            if !model.visibleOrganizations.isEmpty {
                Section("Vaults") {
                    nativeTool("My vault", symbol: "person", .myVault, count: count(.myVault))
                        .opacity(model.vaultShown(AppModel.VaultFilter.personalKey) ? 1 : 0.45)
                    ForEach(model.visibleOrganizations) { org in
                        NativeSharedVaultRow(org: org, count: count, open: open)
                    }
                }
            }
            Section("Utilities") {
                nativeTool("Send", symbol: "paperplane", .sends, count: model.sends.count)
                nativeTool("One-Time Codes", symbol: "clock.badge.checkmark", .codes,
                           count: items.count(where: { !$0.isDeleted && !$0.isArchived && $0.totp != nil }))
                nativeTool("Generator", symbol: "dice", .generator)
                if model.showsAPIKeyTools { nativeTool("Secrets", symbol: "terminal", .toolLaunches) }
                nativeTool("Access", symbol: "checkmark.shield", .access)
                nativeTool("Watchtower", symbol: "checkmark.shield", .watchtower, count: model.watchtowerIssueCount)
            }
            Section("Manage") {
                if folders.isEmpty {
                    nativeTool("My Folders", symbol: "folder", .folders)
                } else {
                    DisclosureGroup(isExpanded: $foldersExpanded) {
                        ForEach(folders) { NativeFolderRow(node: $0, count: count, open: open) }
                    } label: {
                        nativeTool("My Folders", symbol: "folder", .folders)
                    }
                }
                nativeRow(.archive, in: items)
                nativeRow(.trash, in: items)
            }
        }
        .listStyle(.sidebar)
        .modifier(NoListAnimation())
        .environment(\.sidebarCommandPick) { pick($0, command: true) }
        .background(SidebarCalmSelection())
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("sidebar")
    }
}

/// One row the arrow keys can land on: where it goes, the group it's in, and its own group's open state.
private struct SidebarEntry {
    let destination: SidebarSelection
    var parent: SidebarSelection?
    var expanded: Binding<Bool>?
}

/// Who's signed in, where, and how fresh the vault is — with sync and lock at hand. A click opens the account
/// switcher: every account (or all of them together), the locked ones a click from unlocking, and the rest.
private struct SidebarAccountCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    @State private var switching = false

    /// The account the card stands for: the one in focus, the only one, or none (several together).
    private var account: (index: Int, account: SavedAccount)? {
        let id = model.focusedAccountID ?? (model.accounts.count == 1 ? model.accounts.first?.id : nil)
        return model.accounts.enumerated().first { $0.element.id == id }.map { ($0.offset, $0.element) }
    }

    private var title: String {
        if let account { return account.account.email }
        let open = model.sessions.count
        return open == 0 ? String(localized: "Vault") : String(localized: "All accounts")
    }

    var body: some View {
        let dark = scheme == .dark
        HStack(spacing: 10) {
            Button { switching.toggle() } label: {
                HStack(spacing: 10) {
                    if let account {
                        AccountAvatar(account: account.account, size: 30)
                    } else {
                        AccountAvatarStack(accounts: model.accounts, size: 24)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: title).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                            .contentTransition(.opacity)
                        SyncStatusText().font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    // The switcher's pop-up mark, centred on the card's right end.
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Accounts"))
            .accessibilityValue(Text(verbatim: title))
            .popover(isPresented: $switching, arrowEdge: .top) {
                AccountSwitcher(close: { switching = false })
            }
        }
        .padding(.leading, 8).padding(.trailing, 8).padding(.vertical, 8)
        .background {
            // Frosted underneath: rows scrolling below the card blur away instead of showing through its text.
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(dark ? Color.white.opacity(hovering || switching ? 0.09 : 0.06) : Color.white.opacity(hovering || switching ? 0.75 : 0.55))
                .background(.thickMaterial, in: .rect(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(dark ? 0.08 : 0.05)))
                .shadow(color: .black.opacity(dark ? 0.25 : 0.06), radius: 8, y: 2)
        }
        .onHover { h in withAnimation(.snappy(duration: 0.15)) { hovering = h } }
        .animation(.snappy(duration: 0.25), value: model.focusedAccountID)
    }

}

/// The window's footer, under the panels: Sync Now and Lock at the right end, in the header's pill style.
private struct AppFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Countdown is its own floating pill to the left — Sync/Lock stay a fixed size so they don't jump.
        HStack(spacing: 6) {
            if model.clipboardClearsAt != nil {
                ClipboardCountdown()
                    .padding(.horizontal, 3)
                    .frame(height: 30)
                    .modifier(FloatingChrome())
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .trailing)))
            }
            HStack(spacing: 0) {
                SyncFooterButton { Task { try? await model.refresh() } }
                Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1, height: 14).padding(.horizontal, 2)
                Button { model.lock(animated: true) } label: {
                    Image(systemName: "lock")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(.rect)
                }
                .buttonStyle(HeaderIconStyle())
                .help(Text("Lock Vault (⇧⌘L)"))
                .accessibilityLabel(Text("Lock Vault"))
            }
            .padding(.horizontal, 3)
            .frame(height: 30)
            .modifier(FloatingChrome())
        }
        .animation(.spring(duration: 0.35, bounce: 0.2), value: model.clipboardClearsAt)
    }
}

/// Glass for controls floating over content (the window's Sync / Lock): a frosted material under a light fill, a
/// hairline edge and a soft shadow, in both appearances, so it reads over a list, a card or the backdrop alike.
struct FloatingChrome: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        content
            .background {
                Capsule().fill(dark ? Color.white.opacity(0.08) : Color.white.opacity(0.7))
                    .adaptiveMaterial(.regularMaterial, in: .capsule)
                    .shadow(color: .black.opacity(dark ? 0.35 : 0.12), radius: 10, y: 3)
            }
            .overlay {
                Capsule().strokeBorder(dark ? Color.white.opacity(0.12)
                                            : Color.black.opacity(0.08), lineWidth: 0.5)
            }
            .compositingGroup()
    }
}

/// The footer's Sync Now: spins while syncing, then shows a tick for a moment when a sync you asked for is done.
private struct SyncFooterButton: View {
    @Environment(AppModel.self) private var model
    let action: () -> Void
    @State private var asked = false
    @State private var done = false

    var body: some View {
        Button {
            asked = true
            done = false
            action()
        } label: {
            // Two images, not one that changes: only the arrows turn, even when you sync again while the tick shows.
            ZStack {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .medium))
                    .modifier(SteadySpin(active: model.isSyncing, onRest: showTick))
                    .opacity(done ? 0 : 1)
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .semibold))
                    .scaleEffect(done ? 1 : 0.6)
                    .opacity(done ? 1 : 0)
            }
            .animation(Motion.animation(.snappy(duration: 0.2)), value: done)
            .foregroundStyle(.secondary)
            .frame(width: 26, height: 26)
            .contentShape(.rect)
        }
        .buttonStyle(HeaderIconStyle())
        .disabled(model.isSyncing)
        .help(Text("Sync Now"))
        .accessibilityLabel(Text("Sync Now"))
        .onChange(of: model.isSyncing) { _, now in if now { done = false } }
        .task(id: done) {
            guard done else { return }
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { done = false }
        }
    }

    /// Once the arrows are still, so the tick never swaps in mid-turn.
    private func showTick() {
        guard asked else { return }
        asked = false
        guard model.lastSynced.map({ Date.now.timeIntervalSince($0) < 5 }) ?? false else { return } // it failed
        done = true
    }
}

/// The sidebar column: 200–280 pt, 220 to start. Snapshots pin it at 220 (an offscreen window has no width to start from).
private struct SidebarWidth: ViewModifier {
    func body(content: Content) -> some View {
        if Motion.plays {
            // Wide enough that names and counts never crowd (e.g. "Browser extensions" with its count).
            content.navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 320)
        } else {
            content.navigationSplitViewColumnWidth(240)
        }
    }
}

/// The account switcher: all accounts together or one at a time (a locked one unlocks in the list), then the
/// account actions.
struct AccountSwitcher: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void
    private static let stackSize: CGFloat = 22
    private static let rowAvatarSize: CGFloat = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if model.accounts.count > 1 {
                row(selected: model.focusedAccountID == nil, action: { focus(nil) }) {
                    AccountAvatarStack(accounts: model.accounts, size: Self.stackSize)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("All accounts").font(.system(size: 13, weight: .semibold))
                        Text("\(model.sessions.count) of \(model.accounts.count) unlocked")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                Divider().padding(.vertical, 4).padding(.horizontal, 8)
            }
            ForEach(model.accounts) { account in
                let open = model.isUnlocked(account.id)
                row(selected: model.focusedAccountID == account.id || model.accounts.count == 1, action: { focus(account.id) }) {
                    AccountAvatar(account: account, size: Self.rowAvatarSize, showsLock: true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: account.email).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        HStack(spacing: 4) {
                            if !open { Image(systemName: "lock.fill").font(.system(size: 9)) }
                            Text(verbatim: open ? account.serverSummary : String(localized: "Locked · \(account.serverSummary)"))
                        }
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        if open {
                            let count = model.items.filter { $0.accountId == account.id && !$0.isDeleted }.count
                            Text(count == 1 ? String(localized: "1 item") : String(localized: "\(count) items"))
                                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .appContextMenu((open ? [ActionMenuEntry(title: String(localized: "Lock"), symbol: "lock") { model.lock(account.id) }] : []) + [
                    ActionMenuEntry(title: String(localized: "Log Out…"), symbol: "rectangle.portrait.and.arrow.right", destructive: true) { close(); model.confirmLogOut(account.id) }
                ])
            }
            Divider().padding(.vertical, 4).padding(.horizontal, 8)
            action("Add Account…", "person.badge.plus") { model.beginAddAccount() }
            action("Sync Now", "arrow.triangle.2.circlepath") { Task { try? await model.refresh() } }
            action("Import…", "square.and.arrow.down", keys: "⇧⌘I") { model.beginImport() }
            action("Export Vault…", "square.and.arrow.up", keys: "⇧⌘E") { model.beginExport() }
            action("Settings…", "gearshape", keys: "⌘,") { model.showSettings() }
            Divider().padding(.vertical, 4).padding(.horizontal, 8)
            action("Lock Vault", "lock", keys: "⇧⌘L") { model.lock(animated: true) }
            action("Log Out…", "rectangle.portrait.and.arrow.right", destructive: true) {
                model.confirmLogOut(model.focusedAccountID ?? (model.sessions.count == 1 ? model.sessions[0].account.id : nil))
            }
        }
        .padding(6)
        .frame(width: 300)
    }

    private func focus(_ id: String?) {
        withAnimation(.snappy(duration: 0.3)) {
            model.accountFocus = id
            model.vaultFilter = .all // an organization of another account wouldn't be there
        }
        close()
    }

    private func row<Content: View>(selected: Bool, action: @escaping () -> Void, @ViewBuilder content: () -> Content) -> some View {
        SwitcherRow(selected: selected, action: action, content: content())
    }

    private func action(_ title: LocalizedStringKey, _ symbol: String, keys: String? = nil, destructive: Bool = false,
                        run: @escaping () -> Void) -> some View {
        SwitcherAction(title: title, symbol: symbol, keys: keys, destructive: destructive) { close(); run() }
    }
}

private struct SwitcherRow<Content: View>: View {
    let selected: Bool
    let action: () -> Void
    let content: Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                content
                Spacer(minLength: 6)
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                    .opacity(selected ? 1 : 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(Color.primary.opacity(hovering ? 0.07 : selected ? 0.04 : 0), in: .rect(cornerRadius: 9, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.snappy(duration: 0.12)) { hovering = h } }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SwitcherAction: View {
    let title: LocalizedStringKey
    let symbol: String
    /// The menu-bar shortcut, drawn on the right the way a menu shows it.
    var keys: String?
    var destructive = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Label(title, systemImage: symbol)
                    .foregroundStyle(destructive ? Color.red : .primary)
                Spacer(minLength: 8)
                if let keys {
                    Text(verbatim: keys).foregroundStyle(.tertiary)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8).frame(height: 28)
            .background(Color.primary.opacity(hovering ? 0.07 : 0), in: .rect(cornerRadius: 7, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.snappy(duration: 0.12)) { hovering = h } }
    }
}

private struct SyncStatusText: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.isSyncing {
            Text("Syncing…")
        } else if model.hasSyncError {
            Text("Couldn't sync")
        } else if model.previewUnlocked {
            Text("Synced just now") // the demo vault (screenshots, UI tests): there's no server to be offline from
        } else if let date = model.lastSynced {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                if context.date.timeIntervalSince(date) < 60 {
                    Text("Synced just now")
                } else {
                    Text("Synced \(date, format: .relative(presentation: .named))")
                }
            }
        } else {
            Text("Offline · saved vault")
        }
    }
}

// MARK: Folders

/// A shared vault in the sidebar: its name (all of its items), with its shared folders under it, and what you can do
/// with it on a right-click.
private struct SharedVaultRow: View {
    @Environment(AppModel.self) private var model
    let org: Grouping
    let section: SidebarSelection
    let pick: (SidebarSelection) -> Void
    let count: (SidebarSelection) -> Int
    let open: (String) -> Binding<Bool>

    var body: some View {
        let tree = FolderNode.tree(org.children)
        let destination = SidebarSelection.organization(org.id)
        let expanded = open("org:" + org.id)
        VStack(spacing: 0) {
            SidebarRow(expanded: tree.isEmpty ? nil : expanded, selected: section == destination, action: { pick(destination) }) {
                SidebarLabel(verbatim: org.name, symbol: "building.2", tag: destination, count: count(destination))
            }
            .sidebarContextMenu(model.sidebarActions(for: destination, name: org.name, organization: org), selection: destination)
            .id(destination)
            if !tree.isEmpty {
                SidebarFold(expanded: expanded.wrappedValue) {
                    ForEach(tree) {
                        SharedFolderRow(node: $0, org: org, depth: 1, section: section, pick: pick, count: count, open: open)
                    }
                }
            }
        }
    }
}

/// A shared folder (collection) in the sidebar, with the ones nested under it. A level that's only part of others'
/// names ("Engineering" for "Engineering/Backend") is a heading, not something to select.
private struct SharedFolderRow: View {
    @Environment(AppModel.self) private var model
    let node: FolderNode
    let org: Grouping
    let depth: Int
    let section: SidebarSelection
    let pick: (SidebarSelection) -> Void
    let count: (SidebarSelection) -> Int
    let open: (String) -> Binding<Bool>

    var body: some View {
        let id = node.folderIds.first
        let destination = id.map(SidebarSelection.collection)
        let expanded = open("collection:\(org.id):\(node.path)")
        VStack(spacing: 0) {
            Group {
                if let id, let destination {
                    SidebarRow(depth: depth, expanded: node.children.isEmpty ? nil : expanded,
                               selected: section == destination, action: { pick(destination) }) {
                        SidebarLabel(verbatim: node.name, symbol: "rectangle.stack", tag: destination, count: count(destination))
                    }
                    .sidebarContextMenu(model.sidebarActions(for: destination, name: node.name, organization: org,
                                                             collection: org.children.first { $0.id == id }), selection: destination)
                    .id(destination)
                } else {
                    SidebarRow(depth: depth, expanded: node.children.isEmpty ? nil : expanded) {
                        SidebarLabel(verbatim: node.name, symbol: "rectangle.stack")
                    }
                }
            }
            if !node.children.isEmpty {
                SidebarFold(expanded: expanded.wrappedValue) {
                    ForEach(node.children) {
                        SharedFolderRow(node: $0, org: org, depth: depth + 1, section: section, pick: pick, count: count, open: open)
                    }
                }
            }
        }
    }
}

/// One of your folders, with the ones nested under it; items dropped on a real folder move into it.
private struct FolderRow: View {
    @Environment(AppModel.self) private var model
    let node: FolderNode
    let depth: Int
    let section: SidebarSelection
    let pick: (SidebarSelection) -> Void
    let count: (SidebarSelection) -> Int
    let open: (String) -> Binding<Bool>
    @State private var targeted = false

    var body: some View {
        let destination = SidebarSelection.folder(node.path)
        let expanded = open("folder:" + node.path)
        VStack(spacing: 0) {
            SidebarRow(depth: depth, expanded: node.children.isEmpty ? nil : expanded, selected: section == destination,
                       dropTargeted: targeted, action: { pick(destination) }) {
                SidebarLabel(verbatim: node.name, symbol: node.folderIds.isEmpty ? "folder.badge.questionmark" : "folder",
                             tag: destination, count: count(destination))
            }
            .sidebarContextMenu(model.sidebarActions(for: destination), selection: destination)
            .dropDestination(for: VaultItemDrag.self) { payloads, _ in
                guard !node.folderIds.isEmpty else { return false }
                let ids = payloads.flatMap(\.itemIDs)
                guard !ids.isEmpty else { return false }
                Task { await model.move(itemIDs: ids, toFolderIn: node.folderIds) }
                return true
            } isTargeted: { targeted = $0 }
            .id(destination)
            if !node.children.isEmpty {
                SidebarFold(expanded: expanded.wrappedValue) {
                    ForEach(node.children) {
                        FolderRow(node: $0, depth: depth + 1, section: section, pick: pick, count: count, open: open)
                    }
                }
            }
        }
    }
}

/// A shared vault in the standard sidebar, with its shared folders under it.
private struct NativeSharedVaultRow: View {
    @Environment(AppModel.self) private var model
    let org: Grouping
    let count: (SidebarSelection) -> Int
    let open: (String) -> Binding<Bool>

    var body: some View {
        let tree = FolderNode.tree(org.children)
        let destination = SidebarSelection.organization(org.id)
        let label = SidebarLabel(verbatim: org.name, symbol: "building.2", tag: destination, count: count(destination))
            .accessibilityElement(children: .combine) // "Favorites, 14" as one, as in the drawn sidebar
            .sidebarContextMenu(model.sidebarActions(for: destination, name: org.name, organization: org), selection: destination)
            .opacity(model.vaultShown(org.id) ? 1 : 0.45)
            .sidebarCommandClick(destination)
            .tag(destination)
        if tree.isEmpty {
            label
        } else {
            DisclosureGroup(isExpanded: open("org:" + org.id)) {
                ForEach(tree) { NativeSharedFolderRow(node: $0, org: org, count: count, open: open) }
            } label: { label }
        }
    }
}

/// A shared folder in the standard sidebar. A level that's only part of others' names can't be selected.
private struct NativeSharedFolderRow: View {
    @Environment(AppModel.self) private var model
    let node: FolderNode
    let org: Grouping
    let count: (SidebarSelection) -> Int
    let open: (String) -> Binding<Bool>

    @ViewBuilder private var label: some View {
        if let id = node.folderIds.first {
            let destination = SidebarSelection.collection(id)
            SidebarLabel(verbatim: node.name, symbol: "rectangle.stack", tag: destination, count: count(destination))
                .accessibilityElement(children: .combine) // "Favorites, 14" as one, as in the drawn sidebar
                .sidebarContextMenu(model.sidebarActions(for: destination, name: node.name, organization: org,
                                                         collection: org.children.first { $0.id == id }), selection: destination)
                .sidebarCommandClick(destination)
                .tag(destination)
        } else {
            SidebarLabel(verbatim: node.name, symbol: "rectangle.stack")
                .accessibilityElement(children: .combine)
                .selectionDisabled()
        }
    }

    var body: some View {
        if node.children.isEmpty {
            label
        } else {
            DisclosureGroup(isExpanded: open("collection:\(org.id):\(node.path)")) {
                ForEach(node.children) { NativeSharedFolderRow(node: $0, org: org, count: count, open: open) }
            } label: { label }
        }
    }
}

/// One of your folders in the standard sidebar; items dropped on a real folder move into it.
private struct NativeFolderRow: View {
    @Environment(AppModel.self) private var model
    let node: FolderNode
    let count: (SidebarSelection) -> Int
    let open: (String) -> Binding<Bool>
    @State private var targeted = false

    private var label: some View {
        let destination = SidebarSelection.folder(node.path)
        return SidebarLabel(verbatim: node.name, symbol: node.folderIds.isEmpty ? "folder.badge.questionmark" : "folder",
                            tag: destination, count: count(destination))
            .accessibilityElement(children: .combine) // "Favorites, 14" as one, as in the drawn sidebar
            .sidebarContextMenu(model.sidebarActions(for: destination), selection: destination)
            .background(targeted ? Color.brand.opacity(0.18) : .clear, in: .rect(cornerRadius: 8, style: .continuous))
            .dropDestination(for: VaultItemDrag.self) { payloads, _ in
                guard !node.folderIds.isEmpty else { return false }
                let ids = payloads.flatMap(\.itemIDs)
                guard !ids.isEmpty else { return false }
                Task { await model.move(itemIDs: ids, toFolderIn: node.folderIds) }
                return true
            } isTargeted: { targeted = $0 }
            .sidebarCommandClick(destination)
            .tag(destination)
    }

    var body: some View {
        if node.children.isEmpty {
            label
        } else {
            DisclosureGroup(isExpanded: open("folder:" + node.path)) {
                ForEach(node.children) { NativeFolderRow(node: $0, count: count, open: open) }
            } label: { label }
        }
    }
}

// MARK: Search

/// Toolbar command palette (its global shortcut, ⇧⌘Space by default); ⌘F focuses the separate vault-list filter.
private struct PaletteTrigger: View {
    @Environment(AppModel.self) private var model
    /// Matches the + and the bell so the header controls share one height.
    static let height: CGFloat = 32
    /// A narrow header: just "Search".
    var compactLabel = false
    @State private var hovering = false

    /// The palette's global shortcut (Settings › Shortcuts), nil when turned off.
    private var shortcut: String? { Shortcut.current(for: .palette)?.display }

    /// A tappable view rather than a `Button`: a toolbar slot holding only a button is replaced by a native toolbar
    /// button, which loses this capsule.
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .medium))
            // The short label whenever the long one would be cut off (the shortcut hint can be wide: ⇧⌘Space).
            ViewThatFits(in: .horizontal) {
                if !compactLabel { Text("Find items or run commands") }
                Text("Commands")
            }
            .font(.system(size: 13)).lineLimit(1)
            Spacer(minLength: 0)
            if let shortcut {
                Text(verbatim: shortcut)
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 4))
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .modifier(HeaderChrome(shape: .capsule, hovering: hovering))
        .contentShape(.capsule)
        .onTapGesture { model.openPalette() }
        .onHover { hovering = $0 }
        .help(shortcut.map { Text("Search or run a command (\($0))") } ?? Text("Search or run a command"))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text("Search or run a command"))
        .accessibilityAction { model.openPalette() }
    }
}

/// The + for new items of every kind, in the window's header beside the sidebar's toggle: round, like the header's
/// other controls.
private struct NewItemButton: View {
    @Environment(AppModel.self) private var model
    static let size: CGFloat = PaletteTrigger.height
    @State private var hovering = false

    var body: some View {
        ActionMenu(entries: [
            ActionMenuEntry(title: String(localized: "New Login"), symbol: "key", shortcut: "⌘N") { model.beginEditing(EditRequest(mode: .create(.login))) },
            ActionMenuEntry(title: String(localized: "New Secure Note"), symbol: "note.text", shortcut: "⇧⌘N") { model.beginEditing(EditRequest(mode: .create(.secureNote))) },
        ] + (model.showsAPIKeyTools ? [
            ActionMenuEntry(title: String(localized: "New API Key"), symbol: "key.horizontal") { model.beginAPIKey() }
        ] : []) + [
            ActionMenuEntry(title: String(localized: "New Card"), symbol: "creditcard", shortcut: "⌥⌘B") { model.beginEditing(EditRequest(mode: .create(.card))) },
            ActionMenuEntry(title: String(localized: "New Identity"), symbol: "person.crop.rectangle", shortcut: "⌥⌘I") { model.beginEditing(EditRequest(mode: .create(.identity))) },
            ActionMenuEntry(title: String(localized: "New SSH Key"), symbol: "terminal", shortcut: "⌥⌘K") { model.beginEditing(EditRequest(mode: .create(.sshKey))) },
            ActionMenuEntry(title: String(localized: "New Bank Account"), symbol: "building.columns") { model.beginEditing(EditRequest(mode: .create(.bankAccount))) },
            ActionMenuEntry(title: String(localized: "New Driver's Licence"), symbol: "car") { model.beginEditing(EditRequest(mode: .create(.driversLicense))) },
            ActionMenuEntry(title: String(localized: "New Passport"), symbol: "globe.americas") { model.beginEditing(EditRequest(mode: .create(.passport))) },
            ActionMenuEntry(title: String(localized: "New Send"), symbol: "paperplane", shortcut: "⌥⌘S") { model.composeNewSend() },
            ActionMenuEntry(title: String(localized: "New Folder…"), symbol: "folder.badge.plus", shortcut: "⌥⌘N") { model.promptNewFolder() },
            ActionMenuEntry(title: String(localized: "Import…"), symbol: "square.and.arrow.down", shortcut: "⇧⌘I", enabled: !model.sessions.isEmpty) { model.beginImport() }
        ]) {
            Image(systemName: "plus").font(.system(size: 14, weight: .medium))
                .frame(width: Self.size, height: Self.size)
                .modifier(HeaderChrome(shape: .circle, hovering: hovering))
                .contentShape(.circle)
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
        .fixedSize()
        .onHover { hovering = $0 }
        .help(Text("New Item (⌘N)"))
        .accessibilityLabel(Text("New Item"))
    }
}

/// Shows `content` in an AppKit popover attached to the bottom edge of this view. SwiftUI's toolbar popover
/// does not appear when asked to open downward.
struct BelowPopover<Content: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isPresented = $isPresented
        if isPresented {
            let popover = context.coordinator.makePopover()
            context.coordinator.host?.rootView = AnyView(content())
            guard !popover.isShown, !context.coordinator.pendingShow, nsView.window != nil else { return }
            context.coordinator.pendingShow = true
            DispatchQueue.main.async {
                context.coordinator.pendingShow = false
                guard context.coordinator.isPresented.wrappedValue, nsView.window != nil, popover.isShown == false else { return }
                context.coordinator.host?.view.layoutSubtreeIfNeeded()
                popover.show(relativeTo: nsView.bounds, of: nsView, preferredEdge: .minY)
            }
        } else if let popover = context.coordinator.popover, popover.isShown {
            popover.performClose(nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, NSPopoverDelegate {
        var popover: NSPopover?
        var host: NSHostingController<AnyView>?
        var isPresented: Binding<Bool> = .constant(false)
        var pendingShow = false

        func makePopover() -> NSPopover {
            if let popover { return popover }
            let host = NSHostingController(rootView: AnyView(EmptyView()))
            host.sizingOptions = .preferredContentSize
            let popover = NSPopover()
            popover.behavior = .transient
            popover.animates = ActionMenuPresentation.animates
            popover.contentViewController = host
            popover.delegate = self
            self.host = host
            self.popover = popover
            return popover
        }

        func popoverDidClose(_ notification: Notification) {
            popover = nil
            host = nil
            if isPresented.wrappedValue { isPresented.wrappedValue = false }
        }
    }
}

/// Header bell, just right of search. Opens whatever is waiting: an SSH signature, and the other notices.
private struct SSHRequestsButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    @State private var open = false
    @State private var emergency: [EmergencyNotice] = []

    var body: some View {
        let count = Inbox.badgeCount(model: model, emergency: emergency,
                                     visible: Inbox.notes(model: model, emergency: emergency, dismiss: {}, reload: {}))
        Button { open.toggle() } label: {
            Image(systemName: "bell")
                .font(.system(size: 14, weight: .medium))
                .symbolRenderingMode(.monochrome)
                .frame(width: PaletteTrigger.height, height: PaletteTrigger.height)
                .modifier(HeaderChrome(shape: .circle, hovering: hovering))
                // Over the chrome, not under it: the circle's bright edge would otherwise cut across the badge.
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        Text(verbatim: count > 9 ? "9+" : "\(count)")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 3)
                            .frame(minWidth: 14, minHeight: 14)
                            .background(Color.red, in: .capsule)
                            .offset(x: 3, y: -1)
                    }
                }
                .contentShape(.circle)
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
        .help(Text("Notifications"))
        .accessibilityLabel(Text("Notifications"))
        .accessibilityIdentifier("notifications-bell")
        .accessibilityValue(Text("^[\(count) waiting](inflect: true)"))
        .onAppear { revealIfAsked() }
        .onChange(of: model.presentInbox) { _, _ in revealIfAsked() }
        .task(id: model.isUnlocked) {
            await loadEmergency()
            model.announceInbox()
        }
        .onChange(of: model.sessions.map { $0.lastSyncError ?? "" }) { _, _ in model.announceInbox() }
        .onChange(of: model.updates.availableVersion) { _, _ in model.announceInbox() }
        .background {
            // A toolbar popover with `arrowEdge: .bottom` never appears. Anchor an AppKit popover to this button instead.
            BelowPopover(isPresented: $open) {
                SSHRequestsPopover(emergency: emergency, close: { open = false }) { await loadEmergency() }
                    .environment(model)
                    .environment(\.colorScheme, scheme)
            }
        }
    }

    private func revealIfAsked() {
        guard model.presentInbox else { return }
        open = true
        model.presentInbox = false
    }

    private func loadEmergency() async {
        guard model.isUnlocked else { emergency = []; return }
        var notes: [EmergencyNotice] = []
        for session in model.sessions {
            guard let trusted = try? await session.emergencyContacts(granted: false),
                  let granted = try? await session.emergencyContacts(granted: true) else { continue }
            for contact in trusted where contact.status == .recoveryInitiated || contact.status == .accepted {
                notes.append(EmergencyNotice(sessionID: session.id, contact: contact, granted: false))
            }
            for contact in granted where contact.status == .recoveryApproved {
                notes.append(EmergencyNotice(sessionID: session.id, contact: contact, granted: true))
            }
        }
        emergency = notes
    }
}

/// The request list for the header bell: the waiting signature, other notices, trusts, and the recent log.
private struct SSHRequestsPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.reduceMotion) private var reduceMotion
    var emergency: [EmergencyNotice]
    var close: () -> Void
    var reloadEmergency: () async -> Void
    /// The list's content height, so the popover wraps the rows instead of taking a fixed slab.
    @State private var listHeight: CGFloat = 0

    /// Right-click on a notice: its own action (the word the row shows), then putting it away.
    private func noteActions(_ note: InboxNote) -> [ActionMenuEntry] {
        var rows: [ActionMenuEntry] = []
        if let title = note.primaryTitle {
            rows.append(ActionMenuEntry(title: title, symbol: note.symbol) { note.primary() })
        }
        if let title = note.secondaryTitle {
            rows.append(ActionMenuEntry(title: title, symbol: "xmark.circle") { note.secondary() })
        }
        rows.append(ActionMenuEntry(title: String(localized: "Dismiss"), symbol: "xmark",
                                    separatorBefore: !rows.isEmpty) { model.hideInbox(note.id) })
        return rows
    }

    var body: some View {
        let agent = model.sshAgent!
        let notes = Inbox.notes(model: model, emergency: emergency, dismiss: close, reload: reloadEmergency)
        // The recent log, minus the rows swiped away. Consecutive repeats read as one activity instead of noise.
        let recentEvents = agent.accessLog.events
            .filter { !model.hiddenInbox.contains("ssh-" + $0.id.uuidString) }
            .prefix(12)
        let eventGroups = SSHAccessGroup.consecutive(Array(recentEvents)).prefix(8)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Notifications")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                // Clear only dismisses bell rows (same as swipe). Access / Secrets history stays;
                // that audit trail is cleared only from Access → History → Clear History….
                let canClearBell = !notes.isEmpty || !eventGroups.isEmpty
                if canClearBell {
                    Button("Clear") {
                        for note in notes { model.hideInbox(note.id) }
                        for event in agent.accessLog.events {
                            model.hideInbox("ssh-" + event.id.uuidString)
                        }
                    }
                        .buttonStyle(.borderless)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .help(Text("Dismiss notifications. Does not clear Access history."))
                }
            }
            if let prompt = agent.pending {
                SSHApprovalCard(prompt: prompt, leadsWithUntilLock: agent.pendingLeadsWithUntilLock) { choice in
                    agent.choose(choice, promptID: prompt.id)
                }
            }
            if !agent.trustedUntilLock.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Trusted until lock")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    ForEach(agent.trustedUntilLock) { trust in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: trust.displayName).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                Text(verbatim: trust.keyName).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Button("Remove") { agent.revokeTrust(id: trust.id) }
                                .buttonStyle(.appSecondarySmall)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 12, style: .continuous))
                    }
                }
            }
            if notes.isEmpty, eventGroups.isEmpty, agent.pending == nil {
                Text("Nothing waiting.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else if !notes.isEmpty || !eventGroups.isEmpty {
                ScrollView {
                  VStack(spacing: 6) {
                    if !notes.isEmpty {
                        BellSectionHeader(title: String(localized: "Needs attention"), count: notes.count)
                        ForEach(notes) { note in
                            SwipeDismissRow { model.hideInbox(note.id) } content: {
                                InboxRow(note: note)
                            }
                                .appContextMenu(noteActions(note))
                        }
                    }
                    if !eventGroups.isEmpty {
                        BellSectionHeader(title: String(localized: "Recent activity"))
                        ForEach(eventGroups) { group in
                            SwipeDismissRow {
                                for event in group.events { model.hideInbox("ssh-" + event.id.uuidString) }
                            } content: {
                                SSHAccessRow(event: group.latest, count: group.events.count) {
                                    guard let item = model.items.first(where: {
                                        $0.kind == .sshKey && !$0.isDeleted && $0.name == group.latest.keyName
                                    }) else { return }
                                    close()
                                    model.showItem(item.id)
                                }
                            }
                            .appContextMenu([
                                ActionMenuEntry(title: String(localized: "Show Key"), symbol: "key") {
                                    guard let item = model.items.first(where: {
                                        $0.kind == .sshKey && !$0.isDeleted && $0.name == group.latest.keyName
                                    }) else { return }
                                    close()
                                    model.showItem(item.id)
                                },
                                ActionMenuEntry(title: String(localized: "Dismiss"), symbol: "xmark", separatorBefore: true) {
                                    for event in group.events { model.hideInbox("ssh-" + event.id.uuidString) }
                                },
                            ])
                        }
                    }
                  }
                  .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                }
                .contentMargins(.horizontal, 0, for: .scrollContent)
                .scrollIndicators(.never)
                .frame(height: listHeight > 0 ? min(listHeight, 340) : 240)
                .padding(.horizontal, -6)
            }
        }
        .padding(14)
        .frame(width: 380)
        .animation(reduceMotion ? .easeOut(duration: 0.1) : .smooth(duration: 0.24), value: model.hiddenInbox)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: listHeight)
        .task { await reloadEmergency() }
    }

}

/// Adjacent copies of the same SSH decision are one recent activity; the full audit trail remains in Settings.
private struct SSHAccessGroup: Identifiable {
    var events: [SSHAccessEvent]
    var id: UUID { latest.id }
    var latest: SSHAccessEvent { events[0] }

    static func consecutive(_ events: [SSHAccessEvent]) -> [SSHAccessGroup] {
        var groups: [SSHAccessGroup] = []
        for event in events {
            if let last = groups.indices.last, groups[last].matches(event) {
                groups[last].events.append(event)
            } else {
                groups.append(SSHAccessGroup(events: [event]))
            }
        }
        return groups
    }

    private func matches(_ event: SSHAccessEvent) -> Bool {
        latest.appName == event.appName && latest.via == event.via && latest.keyName == event.keyName
            && latest.outcome == event.outcome && latest.trustKey == event.trustKey && latest.operation == event.operation
    }
}

/// One SSH access record: app, what it signed with, and how the request ended.
private struct SSHAccessRow: View {
    let event: SSHAccessEvent
    let count: Int
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            row
        }
        .buttonStyle(PressableRowStyle())
    }

    private var row: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: event.appName)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Text(verbatim: event.operation?.label ?? String(localized: "SSH access"))
                        .lineLimit(1)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .layoutPriority(1)
                }
                Text("via \(event.via) · \(event.keyName)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(labelTint)
                Text(verbatim: detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
        .contentShape(.rect)
    }

    private var detail: String {
        let age = SSHAccessClock.label(since: event.date)
        return count > 1 ? String(localized: "\(count) accesses · \(age)") : age
    }

    private var symbol: String {
        switch event.outcome {
        case .allowedOnce, .allowedForTenMinutes, .allowedUntilLock, .reusedTrust: "checkmark"
        case .allowlisted: "checkmark.seal"
        case .denied: "xmark"
        case .timedOut: "clock"
        case .locked: "lock"
        }
    }

    private var tint: Color {
        switch event.outcome {
        case .allowedOnce, .allowedForTenMinutes, .allowedUntilLock, .allowlisted, .reusedTrust:
            Color(red: 0.35, green: 0.78, blue: 0.55)
        case .denied: Color(red: 0.95, green: 0.45, blue: 0.42)
        case .timedOut: Color(red: 0.95, green: 0.72, blue: 0.38)
        case .locked: .secondary
        }
    }

    private var labelTint: Color {
        switch event.outcome {
        case .denied, .timedOut: tint
        default: .secondary
        }
    }

    private var label: LocalizedStringKey {
        switch event.outcome {
        case .allowedOnce: "Allowed once"
        case .allowedForTenMinutes: "Allowed for 10 minutes"
        case .allowedUntilLock: "Trusted until lock"
        case .allowlisted: "Always allowed"
        case .denied: "Denied"
        case .timedOut: "Timed out"
        case .locked: "Vault locked"
        case .reusedTrust: "Existing grant"
        }
    }
}

/// One person involved in emergency access who needs a decision.
private struct EmergencyNotice: Identifiable {
    let sessionID: String
    let contact: EmergencyContact
    /// A vault that trusts this account, rather than someone trusted with this vault.
    let granted: Bool
    var id: String { sessionID + contact.id + (granted ? "-g" : "-t") }
    var person: String { contact.name.map { "\($0) · \(contact.email)" } ?? contact.email }
}

/// A row in the bell that is not an SSH signature.
private struct InboxNote: Identifiable {
    let id: String
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
    var primaryTitle: String?
    var primary: () -> Void = {}
    var secondaryTitle: String?
    var secondary: () -> Void = {}
    /// What the bell counts. Rows of one kind count once, and a kind whose rows were all swiped away stops counting.
    var kind: Kind = .watchtower

    enum Kind: Hashable { case loginSave, sync, update, emergency, watchtower, sends }
}

/// Press and hover for a row in the bell. The fill lives here so a click is visible.
private struct PressableRowStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Color.primary.opacity(configuration.isPressed ? 0.10 : (hovering ? 0.06 : 0)),
                in: .rect(cornerRadius: 6, style: .continuous)
            )
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct BellSectionHeader: View {
    let title: String
    var count: Int? = nil

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
                .textCase(.uppercase)
            if let count, count > 1 {
                Text(verbatim: String(count))
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.quaternary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 3)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One interaction for both pointer drags and trackpad scrolls inside the notification popover.
private struct SwipeDismissRow<Content: View>: View {
    @Environment(\.reduceMotion) private var reduceMotion
    var dismiss: () -> Void
    @ViewBuilder var content: () -> Content
    @State private var restingOffset: CGFloat = 0
    @State private var pointerDragging = false
    @State private var isDismissing = false
    @State private var exitOffset: CGFloat = 0

    private let actionWidth: CGFloat = 44
    private let actionGap: CGFloat = 6

    private var offset: CGFloat {
        guard !reduceMotion else { return max(-380, min(0, restingOffset)) }
        if restingOffset > 0 { return resistance(restingOffset) }
        let reveal = actionWidth + actionGap
        if restingOffset < -reveal { return -reveal - resistance(-restingOffset - reveal) }
        return restingOffset
    }

    private func resistance(_ distance: CGFloat) -> CGFloat {
        (distance * 0.55 * 120) / (120 + distance * 0.55)
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            Button(action: dismissRow) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: actionWidth)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel(Text("Dismiss"))
            .accessibilityIdentifier("notification-dismiss")
            .foregroundStyle(.white)
            .background(Color.red, in: .rect(cornerRadius: 8))
            .padding(.leading, actionGap)
            .mask(alignment: .trailing) {
                Rectangle().frame(width: max(0, -offset))
            }
            .allowsHitTesting(offset < -24)
            .accessibilityHidden(offset >= 0)
            .zIndex(1)

            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .offset(x: offset)
                .allowsHitTesting(!pointerDragging)
        }
        .background {
            SwipeScrollSurface(
                onDelta: { delta in
                    guard !isDismissing else { return }
                    restingOffset = max(-500, min(160, restingOffset + delta))
                },
                onEnded: { settle(restingOffset) },
                onPointerDragging: { pointerDragging = $0 }
            )
        }
        .clipped()
        .contentShape(.rect)
        .offset(x: exitOffset)
        .opacity(isDismissing ? 0 : 1)
        .allowsHitTesting(!isDismissing)
        .transition(.opacity)
        .accessibilityAction(named: Text("Dismiss"), dismissRow)
    }

    private func settle(_ projectedOffset: CGFloat) {
        guard !isDismissing else { return }
        if projectedOffset < -120 {
            dismissRow()
        } else {
            withAnimation(reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.28, dampingFraction: 0.9)) {
                restingOffset = projectedOffset < -32 ? -(actionWidth + actionGap) : 0
            }
        }
    }

    private func dismissRow() {
        guard !isDismissing else { return }
        withAnimation(.easeOut(duration: reduceMotion ? 0.1 : 0.18), completionCriteria: .removed) {
            isDismissing = true
            exitOffset = reduceMotion ? 0 : -380
        } completion: {
            withAnimation(reduceMotion ? .easeOut(duration: 0.1) : .smooth(duration: 0.24)) {
                dismiss()
            }
        }
    }
}

/// Feed trackpad and horizontal wheel events into the same interaction as pointer drags.
private struct SwipeScrollSurface: NSViewRepresentable {
    var onDelta: (CGFloat) -> Void
    var onEnded: () -> Void
    var onPointerDragging: (Bool) -> Void

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.onDelta = onDelta
        view.onEnded = onEnded
        view.onPointerDragging = onPointerDragging
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.stop() }

    final class Surface: NSView {
        var onDelta: (CGFloat) -> Void = { _ in }
        var onEnded: () -> Void = {}
        var onPointerDragging: (Bool) -> Void = { _ in }
        private var monitor: Any?
        private var tracking = false
        private var settleWorkItem: DispatchWorkItem?
        private var pointerStart: NSPoint?
        private var lastPointer: NSPoint?
        private var pointerDragging = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        func handle(_ event: NSEvent) -> NSEvent? {
            guard !self.isHiddenOrHasHiddenAncestor else { return event }
            // The last trackpad event can have no window, no delta, or a pointer outside the row.
            // Finish the gesture we already own before applying the hit-test for new gestures.
            if event.type == .scrollWheel, self.tracking,
               event.window == nil || event.window === self.window,
               event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                self.finishScroll()
                return nil
            }
            guard event.window === self.window else { return event }
            if event.type == .leftMouseDown {
                let point = self.convert(event.locationInWindow, from: nil)
                self.pointerStart = self.visibleRect.contains(point) ? event.locationInWindow : nil
                self.lastPointer = self.pointerStart
                return event
            }
            if event.type == .leftMouseDragged, let start = self.pointerStart {
                let point = event.locationInWindow
                let dx = point.x - start.x
                let dy = point.y - start.y
                guard self.pointerDragging || (abs(dx) > 8 && abs(dx) > abs(dy)) else { return event }
                if !self.pointerDragging {
                    self.pointerDragging = true
                    self.onPointerDragging(true)
                }
                self.onDelta(point.x - (self.lastPointer?.x ?? start.x))
                self.lastPointer = point
                return nil
            }
            if event.type == .leftMouseUp {
                self.pointerStart = nil
                self.lastPointer = nil
                guard self.pointerDragging else { return event }
                self.pointerDragging = false
                self.onEnded()
                self.onPointerDragging(false)
                return nil
            }
            guard event.type == .scrollWheel else { return event }
            let point = self.convert(event.locationInWindow, from: nil)
            guard self.tracking || self.visibleRect.contains(point),
                  abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return event }

            self.tracking = true
            self.settleWorkItem?.cancel()
            self.onDelta(event.scrollingDeltaX)
            // Some mice and popover event routes omit .ended. An idle stream must settle too.
            let workItem = DispatchWorkItem { [weak self] in self?.finishScroll() }
            self.settleWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: workItem)
            return nil
        }

        private func finishScroll() {
            guard tracking else { return }
            settleWorkItem?.cancel()
            settleWorkItem = nil
            tracking = false
            onEnded()
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            settleWorkItem?.cancel()
            settleWorkItem = nil
            tracking = false
            pointerStart = nil
            lastPointer = nil
            pointerDragging = false
        }
    }
}

private struct InboxRow: View {
    let note: InboxNote

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            leading
            actions
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .accessibilityIdentifier("inbox-note-" + note.id)
    }

    /// Icon + title/subtitle. Whole-row press for single-action notices (Retry, Install…).
    /// Login-save uses a trailing Save pill; swipe (hideInbox) declines — no Not Now button.
    @ViewBuilder private var leading: some View {
        let content = HStack(spacing: 8) {
            Image(systemName: note.symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(note.tint)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: note.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(verbatim: note.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if note.kind != .loginSave, note.secondaryTitle == nil, note.primaryTitle != nil {
            Button(action: note.primary) {
                content.contentShape(.rect)
            }
            .buttonStyle(PressableRowStyle())
        } else {
            content
        }
    }

    @ViewBuilder private var actions: some View {
        if let secondaryTitle = note.secondaryTitle, let primaryTitle = note.primaryTitle {
            // Dual actions that are not swipe-equivalent (e.g. Approve / Reject).
            HStack(spacing: 8) {
                Button(secondaryTitle, action: note.secondary)
                    .buttonStyle(.appSecondarySmall)
                Button(primaryTitle, action: note.primary)
                    .buttonStyle(.appPrimarySmall)
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        } else if note.kind == .loginSave, let primaryTitle = note.primaryTitle {
            Button(primaryTitle, action: note.primary)
                .buttonStyle(.appPrimarySmall)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
                .accessibilityHint(Text("Swipe to dismiss without saving"))
        } else if note.secondaryTitle == nil, let primaryTitle = note.primaryTitle {
            Text(verbatim: primaryTitle)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .layoutPriority(1)
        }
    }
}

/// What the bell counts and lists, besides the SSH card and its log.
@MainActor
private enum Inbox {
    /// What the bell counts: the waiting signature, then one per kind of notice that still has a row on show.
    /// A kind whose rows were all swiped away no longer counts, so the badge and the list agree.
    static func badgeCount(model: AppModel, emergency: [EmergencyNotice], visible notes: [InboxNote]) -> Int {
        let kinds = Set(notes.map(\.kind))
        var count = model.sshAgent?.pending == nil ? 0 : 1
        // Each waiting login is its own question, so each one counts.
        count += notes.filter { $0.kind == .loginSave }.count
        if kinds.contains(.sync) { count += 1 }
        if kinds.contains(.update) { count += 1 }
        if kinds.contains(.sends) { count += 1 }
        if kinds.contains(.watchtower) { count += 1 }
        if kinds.contains(.emergency) { count += 1 }
        return count
    }

    static func notes(model: AppModel, emergency: [EmergencyNotice], dismiss: @escaping () -> Void, reload: @escaping () async -> Void) -> [InboxNote] {
        var notes: [InboxNote] = []
        // Newest first: the login you just submitted is the one you're looking for.
        for save in model.cli.pendingSaves.reversed() {
            // Decline is swipe (or Clear / context Dismiss): hideInbox → answerSave(false). No Not Now button.
            notes.append(InboxNote(
                id: AppModel.loginSaveNotePrefix + save.id,
                symbol: save.isUpdate ? "key.horizontal" : "key.fill",
                tint: .secondary,
                title: save.title,
                subtitle: save.detail,
                primaryTitle: save.isUpdate ? String(localized: "Update") : String(localized: "Save"),
                primary: { Task { await model.cli.answerSave(save.id, save: true) } },
                kind: .loginSave
            ))
        }
        if model.sessions.contains(where: { $0.lastSyncError != nil }) {
            notes.append(InboxNote(
                id: "sync",
                symbol: "arrow.triangle.2.circlepath",
                tint: Color(red: 0.95, green: 0.72, blue: 0.38),
                title: String(localized: "Couldn't sync"),
                subtitle: model.sessions.filter { $0.lastSyncError != nil }.map { $0.account.email + ": " + ($0.lastSyncError ?? "") }.joined(separator: "\n"),
                primaryTitle: String(localized: "Retry"),
                primary: { model.scheduleSync() },
                kind: .sync
            ))
        }
        if let version = model.updates.availableVersion {
            notes.append(InboxNote(
                id: "update",
                symbol: "arrow.down.circle",
                tint: Color(red: 0.35, green: 0.78, blue: 0.55),
                title: String(localized: "Update \(version) is ready"),
                subtitle: String(localized: "Install when you're ready."),
                primaryTitle: String(localized: "Install"),
                primary: {
                    model.updates.checkForUpdates()
                    dismiss()
                },
                kind: .update
            ))
        }
        for notice in emergency {
            guard let session = model.session(for: notice.sessionID) else { continue }
            if notice.granted {
                notes.append(InboxNote(
                    id: "emergency-" + notice.id,
                    symbol: "person.badge.key",
                    tint: Color(red: 0.95, green: 0.45, blue: 0.42),
                    title: notice.person,
                    subtitle: String(localized: "Emergency access granted"),
                    primaryTitle: String(localized: "Review"),
                    primary: {
                        model.showSettings(.accounts)
                        dismiss()
                    },
                    kind: .emergency
                ))
            } else if notice.contact.status == .recoveryInitiated {
                notes.append(InboxNote(
                    id: "emergency-" + notice.id,
                    symbol: "person.badge.key",
                    tint: Color(red: 0.95, green: 0.72, blue: 0.38),
                    title: notice.person,
                    subtitle: String(localized: "Asked for emergency access"),
                    primaryTitle: String(localized: "Approve"),
                    primary: {
                        Task {
                            try? await session.emergencyAccess("approve", notice.contact)
                            await reload()
                        }
                    },
                    secondaryTitle: String(localized: "Reject"),
                    secondary: {
                        Task {
                            try? await session.emergencyAccess("reject", notice.contact)
                            await reload()
                        }
                    },
                    kind: .emergency
                ))
            } else {
                notes.append(InboxNote(
                    id: "emergency-" + notice.id,
                    symbol: "person.badge.key",
                    tint: .secondary,
                    title: notice.person,
                    subtitle: String(localized: "Needs confirming"),
                    primaryTitle: String(localized: "Review"),
                    primary: {
                        model.showSettings(.accounts)
                        dismiss()
                    },
                    kind: .emergency
                ))
            }
        }
        let report = WatchtowerReport(items: model.items, breaches: model.breachCounts)
        for item in (report.issues[.breached] ?? []).prefix(3) {
            notes.append(InboxNote(
                id: "watch-" + item.id,
                symbol: "exclamationmark.shield",
                tint: Color(red: 0.95, green: 0.45, blue: 0.42),
                title: item.name,
                subtitle: String(localized: "Password found in a data breach"),
                primaryTitle: String(localized: "Open"),
                primary: {
                    model.showInWatchtower(item)
                    dismiss()
                }
            ))
        }
        for item in (report.issues[.cardExpiring] ?? []).prefix(2) {
            notes.append(InboxNote(
                id: "card-" + item.id,
                symbol: "creditcard",
                tint: Color(red: 0.95, green: 0.72, blue: 0.38),
                title: item.name,
                subtitle: String(localized: "Card expiring soon"),
                primaryTitle: String(localized: "Open"),
                primary: {
                    model.showInWatchtower(item)
                    dismiss()
                }
            ))
        }
        for send in expiringOrOpened(model.sends).prefix(4) {
            let expiring = isExpiringSoon(send)
            notes.append(InboxNote(
                id: "send-" + send.id,
                symbol: "paperplane",
                tint: expiring ? Color(red: 0.95, green: 0.72, blue: 0.38) : .secondary,
                title: send.name,
                subtitle: expiring
                    ? String(localized: "Send expires soon")
                    : String(localized: "Opened \(send.accessCount) times"),
                primaryTitle: String(localized: "Open"),
                primary: {
                    model.requestedSection = .sends
                    dismiss()
                },
                kind: .sends
            ))
        }
        return notes.filter { !model.hiddenInbox.contains($0.id) }
    }

    private static func isExpiringSoon(_ send: SendItem) -> Bool {
        let soon = Date.now.addingTimeInterval(48 * 60 * 60)
        guard let date = send.expirationDate ?? send.deletionDate else { return false }
        return date > .now && date < soon
    }

    private static func expiringOrOpened(_ sends: [SendItem]) -> [SendItem] {
        var seen = Set<String>()
        var picked: [SendItem] = []
        for send in sends where !send.disabled && !send.isExpired {
            let opened = send.accessCount > 0 && !send.isUsedUp
            guard isExpiringSoon(send) || opened else { continue }
            guard seen.insert(send.id).inserted else { continue }
            picked.append(send)
        }
        return picked.sorted { isExpiringSoon($0) && !isExpiringSoon($1) }
    }
}

/// Sidebar › Generator: passwords, passphrases and usernames as a page.
private struct GeneratorPane: View {
    var body: some View {
        GeometryReader { geo in
            ScrollView {
                GeneratorView()
                    .padding(.leading, VaultView.pageInset)
                    .padding(.bottom, 24) // the header row at the top, like the vault page's search row
                    .frame(maxWidth: 1180)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .topLeading)
            }
            .modifier(SideOverflowClip())
            .thinScroller()
        }
    }
}

// MARK: Item column

/// How the item list is ordered, and the section headers that go with it.
enum ItemSort: String, CaseIterable, Identifiable {
    case title, edited, created
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self { case .title: "Title"; case .edited: "Date Edited"; case .created: "Date Created" }
    }
    var symbol: String {
        switch self { case .title: "textformat"; case .edited: "pencil"; case .created: "calendar" }
    }
    func orderTitle(ascending: Bool) -> LocalizedStringKey {
        switch self {
        case .title: ascending ? "A to Z" : "Z to A"
        case .edited, .created: ascending ? "Oldest First" : "Newest First"
        }
    }

    var menuTitle: String {
        switch self { case .title: String(localized: "Title"); case .edited: String(localized: "Date Edited"); case .created: String(localized: "Date Created") }
    }
    func menuOrderTitle(ascending: Bool) -> String {
        switch self {
        case .title: ascending ? String(localized: "A to Z") : String(localized: "Z to A")
        case .edited, .created: ascending ? String(localized: "Oldest First") : String(localized: "Newest First")
        }
    }

    /// The index letter for a title: A–Z, with Chinese and Japanese romanised (銀行 → Y) and everything else "#".
    /// The list asks for every item's letter each time it updates, so this has to be cheap.
    @MainActor static func letter(_ name: String) -> String {
        // A name that starts with plain ASCII comes back from romanising unchanged: decide it here, without ICU.
        for character in name {
            guard character.isASCII else { break }
            if character.isWhitespace { continue }
            return character.isLetter ? character.uppercased() : "#"
        }
        // ICU's transliterator is slow, so each other name is romanised once.
        if let known = romanised[name] { return known }
        let found = romanisedLetter(name)
        romanised[name] = found
        return found
    }

    private static func romanisedLetter(_ name: String) -> String {
        let latin = name.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? name
        guard let first = latin.trimmingCharacters(in: .whitespacesAndNewlines).first.map({ String($0).uppercased() }),
              first.count == 1, ("A"..."Z").contains(first) else { return "#" }
        return first
    }

    /// Letters already worked out for names that needed romanising. Names are vault contents: cleared on lock.
    @MainActor private static var romanised: [String: String] = [:]

    @MainActor static func forgetLetters() { romanised = [:] }

    private func date(_ item: VaultItem) -> Date? { self == .created ? item.created : item.revised }

    @MainActor static func sorted(_ items: [VaultItem], by sort: ItemSort, ascending: Bool) -> [VaultItem] {
        switch sort {
        case .title:
            // Letters A–Z, then # (numbers and symbols), then by name within a letter.
            let keyed = items.map { (item: $0, letter: letter($0.name)) }
            let ordered = keyed.sorted { a, b in
                if a.letter != b.letter {
                    if a.letter == "#" || b.letter == "#" { return b.letter == "#" }
                    return a.letter < b.letter
                }
                return a.item.name.localizedStandardCompare(b.item.name) == .orderedAscending
            }.map(\.item)
            return ascending ? ordered : ordered.reversed()
        case .edited, .created:
            // Items without a date go last either way.
            let dated = items.filter { sort.date($0) != nil }.sorted { sort.date($0)! < sort.date($1)! }
            return (ascending ? dated : dated.reversed()) + items.filter { sort.date($0) == nil }
        }
    }

    /// Consecutive runs of the (already sorted) items under one header each.
    @MainActor static func sections(_ items: [VaultItem], by sort: ItemSort) -> [(title: String, items: [VaultItem])] {
        let month = Date.FormatStyle().month(.wide).year()
        var out: [(title: String, items: [VaultItem])] = []
        for item in items {
            let title: String
            switch sort {
            case .title: title = letter(item.name)
            case .edited, .created: title = sort.date(item).map { $0.formatted(month) } ?? String(localized: "No Date")
            }
            if out.last?.title == title { out[out.count - 1].items.append(item) } else { out.append((title, [item])) }
        }
        return out
    }
}

/// A line of the item list: a section's header, or an item. Identified by the item's id alone, so an item keeps its
/// row wherever its section goes.
private enum ListLine: Identifiable {
    case header(String)
    case item(VaultItem)

    var id: String {
        switch self {
        case .header(let title): "header:" + title
        case .item(let item): item.id
        }
    }

    static func lines(_ sections: [(title: String, items: [VaultItem])]) -> [ListLine] {
        sections.flatMap { [.header($0.title)] + $0.items.map(ListLine.item) }
    }
}

/// A pinned list header ("A", "October 2026"): plain text on the list's surface, like Contacts and 1Password.
private struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(verbatim: title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .frame(height: 20)
            .accessibilityAddTraits(.isHeader)
    }
}

extension EnvironmentValues {
    /// The standard sidebar's ⌘-click: a vault joins or leaves the vaults shown; any other row just opens.
    @Entry var sidebarCommandPick: (SidebarSelection) -> Void = { _ in }
}

private extension View {
    /// Takes a ⌘-click on a standard sidebar row before the table does: the table would deselect the row (or pick
    /// it), leaving the sidebar and the page out of step.
    func sidebarCommandClick(_ destination: SidebarSelection) -> some View {
        modifier(SidebarCommandClick(destination: destination))
    }
}

private struct SidebarCommandClick: ViewModifier {
    let destination: SidebarSelection
    @Environment(\.sidebarCommandPick) private var commandPick

    func body(content: Content) -> some View {
        content.background(CommandClickCatcher { commandPick(destination) })
    }
}

/// Catches a ⌘-click inside its row before the table gets it. A gesture on the row never saw one: the table takes the
/// mouse first, and a one-selection table ignores ⌘ on a row that isn't selected (or deselects the one that is).
private struct CommandClickCatcher: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.action = action }
    static func dismantleNSView(_ view: Catcher, coordinator: ()) { view.stop() }

    final class Catcher: NSView {
        var action: () -> Void = {}
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil } // clicks go on to the row as before

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                guard let self, event.window === self.window, event.modifierFlags.contains(.command),
                      !event.modifierFlags.contains(.shift), !self.isHiddenOrHasHiddenAncestor,
                      self.visibleRect.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
                if event.type == .leftMouseDown { self.action() }
                return nil // the table never sees it, so its selection stays as it was
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        }
    }
}

/// The standard lists change without animation: rows, groups and selection switch at once, as in Finder with
/// reduced motion. (The app's motion belongs to the drawn lists.)
private struct NoListAnimation: ViewModifier {
    func body(content: Content) -> some View {
        content.transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }
}

/// Sits in each standard-table row's background and turns off the AppKit table's own selection fill and background,
/// so the row's card shows the selection (as in the drawn list) while VoiceOver still hears a native table.
private struct TableChrome: NSViewRepresentable {
    /// The item list's Letters/Months rotor, set on the table (nil for tables without one).
    var rotor: TableRotor.Marks? = nil

    final class Probe: NSView {
        var rotor: TableRotor.Marks?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let table else { return }
            if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
            if table.backgroundColor != .clear { table.backgroundColor = .clear }
            install()
        }

        private var table: NSTableView? {
            var view = superview
            while let current = view, !(current is NSTableView) { view = current.superview }
            return view as? NSTableView
        }

        func install() {
            guard let rotor, let table else { return }
            TableRotor.install(rotor, on: table)
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ nsView: Probe, context: Context) {
        nsView.rotor = rotor
        nsView.install()
    }
}

/// VoiceOver's Letters/Months rotor for the standard item list, made with AppKit's rotor rather than SwiftUI's.
/// SwiftUI's entries point at row views, and a table only builds the rows on screen, so VoiceOver found nothing to go
/// to (the rotor menu said "No items"). An AppKit rotor answers each step itself and can hand VoiceOver any row.
/// Going through the rotor moves VoiceOver only; the selection stays until the user picks a row.
@MainActor
final class TableRotor: NSObject, NSAccessibilityCustomRotorItemSearchDelegate {
    struct Marks: Equatable {
        var name: String
        /// Each section's title and the row its first item is on, in row order.
        var starts: [(title: String, row: Int)]

        static func == (a: Marks, b: Marks) -> Bool {
            a.name == b.name && a.starts.elementsEqual(b.starts) { $0.title == $1.title && $0.row == $1.row }
        }
    }

    private weak var table: NSTableView?
    private var marks: Marks
    private var rotor: NSAccessibilityCustomRotor?
    /// The row each element this rotor handed VoiceOver stands for, holding the element so its identity isn't reused.
    /// Kept until the list changes.
    private var handedOut: [ObjectIdentifier: (element: AnyObject, row: Int)] = [:]
    private static var installed: [ObjectIdentifier: TableRotor] = [:]

    private init(table: NSTableView, marks: Marks) {
        self.table = table
        self.marks = marks
    }

    static func install(_ marks: Marks, on table: NSTableView) {
        let key = ObjectIdentifier(table)
        if let existing = installed[key], existing.table === table {
            guard existing.marks != marks else { return }
            existing.marks = marks
            existing.handedOut = [:]
            existing.rotor?.label = marks.name
            return
        }
        installed = installed.filter { $0.value.table != nil }
        let delegate = TableRotor(table: table, marks: marks)
        let rotor = NSAccessibilityCustomRotor(label: marks.name, itemSearchDelegate: delegate)
        delegate.rotor = rotor
        installed[key] = delegate
        table.setAccessibilityCustomRotors([rotor])
    }

    nonisolated func rotor(_ rotor: NSAccessibilityCustomRotor,
                           resultFor search: NSAccessibilityCustomRotor.SearchParameters) -> NSAccessibilityCustomRotor.ItemResult? {
        // VoiceOver asks on the main thread; the parameters and the result are plain AppKit objects used right here.
        nonisolated(unsafe) let search = search
        nonisolated(unsafe) var found: NSAccessibilityCustomRotor.ItemResult?
        MainActor.assumeIsolated { found = result(for: search) }
        return found
    }

    /// An accessibility property of an element AppKit hands over as a plain object, nil when it doesn't have one
    /// (asking anyway would throw, and AppKit would drop the whole rotor answer).
    private static func accessibility(_ element: AnyObject, _ property: String) -> Any? {
        guard let object = element as? NSObject, object.responds(to: NSSelectorFromString(property)) else { return nil }
        return object.value(forKey: property)
    }

    /// The table row `element` is, if it's one.
    private func row(of element: AnyObject, in rows: NSArray) -> Int? {
        if let row = handedOut[ObjectIdentifier(element)]?.row { return row } // one this rotor gave VoiceOver
        let index = rows.indexOfObjectIdentical(to: element)
        if index != NSNotFound { return index }
        // The table hands out fresh row elements, so the one VoiceOver is on may not be in `rows`.
        if (Self.accessibility(element, "accessibilityRole") as? String) == NSAccessibility.Role.row.rawValue,
           let row = Self.accessibility(element, "accessibilityIndex") as? Int, row >= 0, row < rows.count { return row }
        if let view = element as? NSView, let table, view.isDescendant(of: table), view !== table, table.row(for: view) >= 0 {
            return table.row(for: view)
        }
        // After a VO-⌘-↑/↓ jump VoiceOver is on the row's cell, which AppKit stands in for with a placeholder (its
        // NSTableViewCellMockElement) that has no parent or frame but knows its table and row.
        if let table, (Self.accessibility(element, "tableView") as AnyObject?) === table,
           let row = Self.accessibility(element, "row") as? Int, row >= 0, row < rows.count { return row }
        return nil
    }

    private func result(for search: NSAccessibilityCustomRotor.SearchParameters) -> NSAccessibilityCustomRotor.ItemResult? {
        guard let table else { return nil }
        var starts = marks.starts
        let filter = search.filterString.trimmingCharacters(in: .whitespaces)
        if !filter.isEmpty { starts = starts.filter { $0.title.localizedCaseInsensitiveContains(filter) } }
        let forward = search.searchDirection == .next
        // The table's rows as VoiceOver sees them: one for every row, also those not built yet (off screen). They're
        // AppKit's own row elements (NSOutlineRow), which don't declare NSAccessibilityElementProtocol in Swift, so
        // keep them as plain objects: indexing a Swift [NSAccessibilityElementProtocol] of them traps.
        let rows = table.accessibilityRows() as NSArray? ?? []
        // Where VoiceOver is now: the row of the element it's on, else the selected row (arrowing through the table
        // selects), else before the first / after the last row.
        var current: Int?
        // Opening the VO-U menu and the first VO-⌘-↑/↓ name the table itself as where they start, not a row.
        let target = (search.currentItem?.targetElement as AnyObject?).flatMap { $0 === table ? nil : $0 }
        // VoiceOver may be on the row or on something inside it (its cell): walk up to the row.
        var element = target
        for _ in 0..<6 where current == nil {
            guard let candidate = element, candidate !== table else { break }
            current = row(of: candidate, in: rows)
            element = Self.accessibility(candidate, "accessibilityParent") as AnyObject?
        }
        if current == nil, table.selectedRow >= 0 { current = table.selectedRow }
        let from = current ?? (forward ? -1 : Int.max)
        guard let mark = forward ? starts.first(where: { $0.row > from }) : starts.last(where: { $0.row < from }),
              mark.row < rows.count else { return nil }
        // Objective-C only keeps the object; an @objc protocol existential is the bare object pointer.
        let row = unsafeBitCast(rows.object(at: mark.row) as AnyObject, to: NSAccessibilityElementProtocol.self)
        handedOut[ObjectIdentifier(row)] = (row, mark.row)
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: row)
        result.customLabel = mark.title
        return result
    }
}

private struct ItemColumn: View {
    let items: [VaultItem]
    /// The Trash: a note on when its items go for good.
    var isTrash = false
    @Binding var selection: VaultItem.ID?
    @Binding var query: String
    @Binding var sort: String
    @Binding var ascending: Bool
    /// What the list shows (the sidebar section): another one fades the rows, while the filter and sort stay put.
    var listID: SidebarSelection? = nil

    @Environment(AppModel.self) private var model
    @FocusState private var filterFocused: Bool
    @FocusState private var listFocused: Bool

    private func picked(_ item: VaultItem) -> Bool {
        model.multiSelection.isEmpty ? item.id == selection : model.multiSelection.contains(item.id)
    }

    /// Drops picked items that are no longer listed. One left is no longer a multi-selection: it becomes the item
    /// that's open, as it would after ⌘-clicking the others away.
    private func keepListedPicks(_ shown: [VaultItem.ID]) {
        guard !model.multiSelection.isEmpty else { return }
        let kept = model.multiSelection.intersection(shown)
        guard kept != model.multiSelection else { return }
        withAnimation(.snappy(duration: 0.2)) { model.multiSelection = kept.count > 1 ? kept : [] }
        if kept.count == 1, let only = kept.first { selection = only }
    }

    /// A click: plain selects one; ⌘ adds or removes; ⇧ extends from the selected item in list order.
    private func click(_ item: VaultItem, ordered: [VaultItem]) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            var picked = model.multiSelection.isEmpty ? Set(selection.map { [$0] } ?? []) : model.multiSelection
            if picked.contains(item.id) { picked.remove(item.id) } else { picked.insert(item.id) }
            withAnimation(.snappy(duration: 0.2)) { model.multiSelection = picked.count > 1 ? picked : [] }
            if picked.count <= 1 { selection = picked.first ?? item.id }
        } else if flags.contains(.shift), let anchor = selection, let a = ordered.firstIndex(where: { $0.id == anchor }),
                  let b = ordered.firstIndex(where: { $0.id == item.id }), a != b {
            withAnimation(.snappy(duration: 0.2)) { model.multiSelection = Set(ordered[min(a, b)...max(a, b)].map(\.id)) }
        } else {
            if !model.multiSelection.isEmpty { withAnimation(.snappy(duration: 0.2)) { model.multiSelection = [] } }
            selection = item.id
        }
    }

    private func step(_ delta: Int, _ proxy: ScrollViewProxy) {
        guard !items.isEmpty else { return }
        let current = items.firstIndex { $0.id == selection } ?? (delta > 0 ? -1 : items.count)
        let next = items[min(max(current + delta, 0), items.count - 1)].id
        selection = next
        proxy.scrollTo(next)
    }

    /// The app's own list: rows slip out when trashed, and another section crossfades in.
    private func drawnList(_ order: ItemSort) -> some View {
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(spacing: 6) {
                // A–Z (then #) by title, or by month by date. One flat run, headers in line with the rows: with a
                // ForEach per section, a row whose item moved to another section (renamed "Arm…" → "Oracle…")
                // kept drawing its old self.
                ForEach(ListLine.lines(ItemSort.sections(items, by: order))) { line in
                    switch line {
                    case .header(let title):
                        SectionHeader(title: title)
                    case .item(let item):
                        ItemRow(item: item, isSelected: picked(item), highlight: query)
                            .modifier(ArrivalPop(arrived: model.arrivedID == item.id))
                            .onTapGesture { click(item, ordered: items) } // the sections run in the list's own order
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(item.id == selection ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { selection = item.id }
                            .draggable(VaultItemDrag(dragging: item.id, multiSelection: model.multiSelection, ordered: items.map(\.id))) {
                                VaultItemDragPreview(item: item, count: VaultItemDrag.count(dragging: item.id, multiSelection: model.multiSelection))
                            }
                            .appContextMenu(model.itemContextActions(item))
                            // Trashed, archived or deleted: the row slips out; restored ones fade back in.
                            .transition(.asymmetric(insertion: .opacity,
                                                    removal: .opacity.combined(with: .scale(scale: 0.96)).combined(with: .move(edge: .leading))))
                    }
                }
            }
            .padding(6)
            .id(listID) // another section: only the rows crossfade; the panel, filter and sort stay
            .transition(.opacity)
        }
        // ↑/↓ move the selection; the filter field hands focus here with ↓ too.
        .focusable()
        .focused($listFocused)
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { step(1, proxy); return .handled }
        .onKeyPress(.upArrow) { step(-1, proxy); return .handled }
        .onKeyPress(.escape) {
            guard !model.multiSelection.isEmpty else { return .ignored }
            withAnimation(.snappy(duration: 0.2)) { model.multiSelection = [] }
            return .handled
        }
        .onKeyPress(characters: ["a"], phases: .down) { press in
            guard press.modifiers.contains(.command), items.count > 1 else { return .ignored }
            withAnimation(.snappy(duration: 0.2)) { model.multiSelection = Set(items.map(\.id)) }
            return .handled
        }
        }
    }

    /// The table's selection: one item is `selection` (the detail pane shows it); several are the multi-selection.
    /// Clicking, ⌘/⇧-clicking, the arrow keys, Home/End, Page Up/Down and ⌘A all come from the table.
    private var tableSelection: Binding<Set<VaultItem.ID>> {
        Binding {
            model.multiSelection.isEmpty ? Set(selection.map { [$0] } ?? []) : model.multiSelection
        } set: { picked in
            if picked.count > 1 {
                model.multiSelection = picked
            } else if let only = picked.first {
                if !model.multiSelection.isEmpty { model.multiSelection = [] }
                selection = only
            } // a click on empty space keeps the item that's open
        }
    }

    /// A standard table, which VoiceOver reads like Mail's message list: "table", then each item as the arrow keys
    /// select it. The rows still draw their own selected card (`TableChrome`).
    private func nativeList(_ order: ItemSort) -> some View {
        // Only items, no header rows: VoiceOver counts every row of the table, so with the A–Z (or month) headers in
        // it, Airbnb would be "row 2 of 257" for 231 items. The headers are a rotor instead (VO-U, or VO-⌘-↑/↓), see `TableRotor`.
        let rows = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1.id, $0) })
        let starts = ItemSort.sections(items, by: order).compactMap { section in
            section.items.first.flatMap { rows[$0.id] }.map { (title: section.title, row: $0) }
        }.sorted { $0.row < $1.row }
        let rotor = TableRotor.Marks(name: order == .title ? String(localized: "Letters") : String(localized: "Months"),
                                     starts: starts)
        // Rows take plain values only, so a selection change redraws just the two rows whose `isSelected` changed.
        // A row that captured this view (through `picked` or `query`) carried the whole item array with it, which
        // SwiftUI compared for every row on every ↑/↓; and a row reading the selection itself was redrawn, all 231 of
        // them, each time it changed. Either was enough to stall VoiceOver for a second when arrowing quickly.
        let highlight = query
        let picks = model.multiSelection.isEmpty ? Set(selection.map { [$0] } ?? []) : model.multiSelection
        return List(selection: tableSelection) {
            ForEach(items) { item in
                NativeItemLine(item: item, highlight: highlight, isSelected: picks.contains(item.id))
                    .listRowInsets(EdgeInsets(top: 3, leading: 6, bottom: 3, trailing: 6))
                    .listRowSeparator(.hidden)
                    .listRowBackground(TableChrome(rotor: rotor))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 1)
        .id(listID) // another section starts at the top
        .modifier(NoListAnimation())
        // ↑/↓ come from the table; the filter field hands focus here with ↓ too.
        .focused($listFocused)
        .onKeyPress(.escape) {
            guard !model.multiSelection.isEmpty else { return .ignored }
            withAnimation(.snappy(duration: 0.2)) { model.multiSelection = [] }
            return .handled
        }
    }

    var body: some View {
        let order = ItemSort(rawValue: sort) ?? .title
        VStack(spacing: 10) {
            // Narrow the list by typing, and choose its order.
            HStack(spacing: 6) {
                VaultSearchField(query: $query, focused: $filterFocused) {
                    listFocused = true
                    if selection == nil || !items.contains(where: { $0.id == selection }) { selection = items.first?.id }
                }
                SearchFilterMenu()
                ActionMenu(entries: [.heading(String(localized: "Sort By"))] + ItemSort.allCases.map { choice in
                    ActionMenuEntry(title: choice.menuTitle, symbol: choice.symbol, checked: sort == choice.rawValue) { sort = choice.rawValue }
                } + [
                    .heading(String(localized: "Order")),
                    ActionMenuEntry(title: order.menuOrderTitle(ascending: true), symbol: "arrow.up", checked: ascending) { ascending = true },
                    ActionMenuEntry(title: order.menuOrderTitle(ascending: false), symbol: "arrow.down", checked: !ascending) { ascending = false }
                ]) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .modifier(HeaderChrome(shape: .circle))
                        .contentShape(.circle)
                }
                .fixedSize()
                .help(Text("Sort"))
                .accessibilityLabel(Text("Sort"))
            }
            // Flush with the list's panel (and the header's + above it).
            .zIndex(1) // the search's suggestions hang over the list

            // Once, the first time the search is used: filters can be typed and they stay on.
            if Motion.plays { // never in renders, which must look the same every run
                TipView(SearchFiltersTip())
                    .tipImageStyle(.secondary)
            }

            // The filters that are on, under the field, until they're cleared.
            if model.hasSearchFilters {
                SearchFilterBar(resultCount: items.count)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            if isTrash, !items.isEmpty { TrashNotice(items: items) }

            Group {
                // VoiceOver or Switch Control running (or the user's choice): a standard table. See AssistiveTech.
                if AssistiveTech.shared.prefersNativeLists { nativeList(order) } else { drawnList(order) }
            }
            .onChange(of: AssistiveTech.shared.prefersNativeLists) {
                // The list was swapped: if the keyboard focus went with the old one (it fell back to the window),
                // hand it to the new one. Focus elsewhere, in a field say, stays put. (Not tracked as it changes:
                // an onChange on the focus redrew the column mid-keystroke and broke the command palette.)
                Task { @MainActor in
                    if let window = NSApp.keyWindow, window.firstResponder == nil || window.firstResponder === window {
                        listFocused = true
                    }
                }
            }
            .thinScroller() // the app's slim scroller: on hover and while scrolling
            .background(Color.panel, in: .rect(cornerRadius: 18, style: .continuous))
            .overlay {
                if items.isEmpty {
                    let searching = !query.isEmpty || model.hasSearchFilters
                    ContentUnavailableView {
                        Label(searching ? "No Results" : "No Items", systemImage: searching ? "magnifyingglass" : "tray")
                    } description: {
                        if model.hasSearchFilters { Text("Filters are on.") }
                    } actions: {
                        if model.hasSearchFilters {
                            Button("Clear Filters") { withAnimation(.snappy(duration: 0.25)) { model.clearSearchFilters() } }
                        } else if !searching, !isTrash, !model.accounts.isEmpty {
                            // Nothing here yet: bring items over from another app (or drop its export on the window).
                            Button("Import…", systemImage: "square.and.arrow.down") { model.beginImport() }
                                .buttonStyle(.appSecondary)
                        }
                    }
                    .modifier(WindowCentered())
                }
            }
            .overlay(alignment: .bottom) {
                let picked = items.filter { model.multiSelection.contains($0.id) }
                if picked.count > 1 {
                    SelectionBar(items: picked)
                        .padding(10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.25), value: model.multiSelection.count > 1)
        }
        .padding(.horizontal, 6)
        .animation(.snappy(duration: 0.25), value: model.hasSearchFilters)
        .onChange(of: model.hasSearchFilters) { _, on in if on { SearchFiltersTip().invalidate(reason: .actionPerformed) } }
        .onChange(of: items.isEmpty, initial: true) { _, empty in if !empty { Bench.markAfterCommit("vault-ready") } }
        // The multi-selection only ever holds items on screen, so an action on it (the selection bar, a shortcut)
        // can't reach items that are no longer listed. Another section or vault starts afresh, like Mail and Finder;
        // a search, filter or trashed item keeps the picked items that are still listed.
        .onChange(of: listID) { if !model.multiSelection.isEmpty { model.multiSelection = [] } }
        .onChange(of: items.map(\.id), initial: true) { _, shown in keepListedPicks(shown) } // also on coming back
        // Leaving the list for another page (Generator, Send…) drops it too: the Item menu's ⌘⌫ mustn't reach items
        // that aren't on screen.
        .onDisappear { if !model.multiSelection.isEmpty { model.multiSelection = [] } }
        // ⌘F, also when the list has only just appeared for it.
        .onChange(of: model.wantsSearchFocus, initial: true) { _, wants in
            guard wants else { return }
            model.wantsSearchFocus = false
            Task { @MainActor in filterFocused = true } // after the field is in the window
        }
    }
}

/// A row of the standard item table, made from plain values (see `ItemColumn.nativeList`). Its menu is worked out
/// here, so it's only rebuilt when the row is.
private struct NativeItemLine: View {
    @Environment(AppModel.self) private var model
    let item: VaultItem
    let highlight: String
    let isSelected: Bool

    var body: some View {
        ItemRow(item: item, isSelected: isSelected, highlight: highlight)
            .accessibilityElement(children: .combine)
            .draggable(VaultItemDrag(dragging: item.id, multiSelection: model.multiSelection)) {
                VaultItemDragPreview(item: item, count: VaultItemDrag.count(dragging: item.id, multiSelection: model.multiSelection))
            }
            .appContextMenu(model.itemContextActions(item))
    }
}

/// Carries one or more vault item IDs in a single drag gesture onto a sidebar folder.
struct VaultItemDrag: Codable, Transferable, Sendable, Equatable {
    let itemIDs: [String]

    init(itemIDs: [String]) {
        self.itemIDs = itemIDs
    }

    init(dragging itemID: String, multiSelection: Set<String>, ordered: [String] = []) {
        self.itemIDs = Self.itemIDs(dragging: itemID, multiSelection: multiSelection, ordered: ordered)
    }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }

    static func itemIDs(dragging itemID: String, multiSelection: Set<String>, ordered: [String] = []) -> [String] {
        guard multiSelection.count > 1, multiSelection.contains(itemID) else { return [itemID] }
        let inOrder = ordered.filter { multiSelection.contains($0) }
        return inOrder.count == multiSelection.count ? inOrder : Array(multiSelection)
    }

    static func count(dragging itemID: String, multiSelection: Set<String>) -> Int {
        multiSelection.count > 1 && multiSelection.contains(itemID) ? multiSelection.count : 1
    }
}

/// Drag preview for one or multiple vault items; shows a compact count badge when dragging a multi-selection.
private struct VaultItemDragPreview: View {
    let item: VaultItem
    let count: Int

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if count > 1 {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.panelStrong.opacity(0.75))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.panelEdge))
                    .frame(width: 260, height: 54)
                    .offset(x: 4, y: 4)
            }
            ItemRow(item: item, isSelected: true)
                .frame(width: 260)
            if count > 1 {
                Text("\(count)")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).frame(minWidth: 22, minHeight: 20)
                    .background(Color.brand, in: .capsule)
                    .offset(x: 6, y: -6)
            }
        }
        .padding(.top, count > 1 ? 6 : 0)
        .padding(.trailing, count > 1 ? 6 : 0)
        .padding(.bottom, count > 1 ? 4 : 0)
    }
}

struct ItemRow: View {
    @Environment(AppModel.self) private var model
    let item: VaultItem
    var isSelected = false
    /// Search text to highlight in the name and username.
    var highlight = ""
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 12) {
            ItemIcon(item: item, size: 38)
            VStack(alignment: .leading, spacing: 1) {
                // Whose it is, when several accounts are open: the account's letters at the end of the name.
                HStack(spacing: 6) {
                    Text(Highlight.marked(item.name, highlight)).font(.system(size: 14, weight: .bold)).lineLimit(1)
                    Spacer(minLength: 0)
                    AccountTag(accountId: item.accountId)
                }
                if let username = item.username {
                    Text(Highlight.marked(username, highlight)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                // Marks in one row under the name, so the name keeps the full width.
                let issue = item.passwordIssue(breaches: model.breachCounts)
                let purge = model.purgeDate(item)
                if issue != nil || item.favorite || item.hasTOTP || purge != nil {
                    HStack(spacing: 6) {
                        if let purge { PurgeChip(date: purge) }
                        if let issue {
                            HStack(spacing: 3) {
                                Image(systemName: issue.rowSymbol).font(.system(size: 9, weight: .bold))
                                Text(issue.shortLabel).font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(issue.tint)
                            .padding(.horizontal, 6).frame(height: 17)
                            .background(issue.tint.opacity(0.14), in: .capsule)
                            .help(Text(issue.rowLabel))
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(issue.rowLabel))
                        }
                        if item.favorite {
                            Image(systemName: "star.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.yellow)
                                .accessibilityLabel(Text("Favorite"))
                        }
                        if item.hasTOTP {
                            Image(systemName: "clock.badge.checkmark")
                                .font(.system(size: 11, weight: .medium))
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(.secondary)
                                .help(Text("Has a one-time code"))
                                .accessibilityLabel(Text("Has a one-time code"))
                        }
                    }
                    .padding(.top, 4)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(9)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.rowSelected)
                    .shadow(color: .black.opacity(0.12), radius: 9, y: 6)
            } else if hovered {
                RoundedRectangle(cornerRadius: 13, style: .continuous).fill(.primary.opacity(0.04))
            }
        }
        .contentShape(.rect)
        .onHover { hovered = $0 }
        .animation(.snappy(duration: 0.18), value: isSelected)
    }
}

// MARK: Detail

extension EnvironmentValues {
    /// False while the detail pane sits off-screen on the narrow-window strip.
    @Entry var showsDetailToolbar = true
}

/// The window's live geometry, in window points. It changes on every frame of a resize, so it is a separate
/// observable rather than `VaultView` state: a drag then rebuilds only the views that draw from it, not the vault.
@MainActor @Observable
final class WindowMetrics {
    /// The window's width.
    var width: CGFloat = 1120
    /// The window's vertical middle: empty states line up on it across columns.
    var midY: CGFloat?
    /// Where the detail column starts. The maximized/full-screen header uses it to center the palette on the window.
    var detailX: CGFloat = 0
    /// True only for the system's zoomed or full-screen window states, not merely for a manually wide window.
    var expanded = false
}

/// Tracks the two system window states that center the palette. Repeated resize notifications are harmless: the
/// observable value is written only when the state actually changes, so a live resize does not rebuild the header.
private struct WindowModeObserver: NSViewRepresentable {
    let metrics: WindowMetrics

    func makeCoordinator() -> Coordinator { Coordinator(metrics: metrics) }

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView()
        view.windowChanged = { [weak coordinator = context.coordinator] window in coordinator?.attach(to: window) }
        return view
    }

    func updateNSView(_ view: WindowView, context: Context) {
        context.coordinator.attach(to: view.window)
    }

    static func dismantleNSView(_ view: WindowView, coordinator: Coordinator) {
        view.windowChanged = nil
        coordinator.attach(to: nil)
    }

    @MainActor final class Coordinator {
        private let metrics: WindowMetrics
        private weak var window: NSWindow?
        private var notifications: [NSObjectProtocol] = []

        init(metrics: WindowMetrics) { self.metrics = metrics }

        func attach(to window: NSWindow?) {
            guard self.window !== window else { return }
            notifications.forEach(NotificationCenter.default.removeObserver)
            notifications.removeAll()
            self.window = window
            guard let window else { update(nil); return }
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification,
                NSWindow.didEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification,
            ]
            notifications = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    let changedWindow = note.object as? NSWindow
                    MainActor.assumeIsolated { self?.update(changedWindow) }
                }
            }
            update(window)
        }

        private func update(_ window: NSWindow?) {
            let expanded = window.map { $0.isZoomed || $0.styleMask.contains(.fullScreen) } ?? false
            if metrics.expanded != expanded { metrics.expanded = expanded }
        }
    }

    final class WindowView: NSView {
        var windowChanged: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowChanged?(window)
        }
    }
}

/// While the vault is locked, keep the native toolbar overflow chevron off the lock screen.
/// The header is only invisible (`opacity`), so AppKit still overflows it at some widths and draws ».
private struct LockToolbarOverflowGuard: NSViewRepresentable {
    var locked: Bool

    func makeNSView(context: Context) -> GuardView {
        let view = GuardView()
        view.locked = locked
        return view
    }

    func updateNSView(_ view: GuardView, context: Context) {
        view.locked = locked
        view.apply()
    }

    final class GuardView: NSView {
        var locked = false
        private var savedMenus: [ObjectIdentifier: NSMenuItem] = [:]
        private var hiddenOverflow: [NSView] = []
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            guard let window else { apply(); return }
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification,
                NSWindow.didEndLiveResizeNotification,
                NSWindow.didBecomeKeyNotification,
            ]
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.apply() }
                }
            }
            apply()
            // Toolbar items are often installed after this view first lands in the window.
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        func apply() {
            guard let window, let toolbar = window.toolbar else { return }
            if locked {
                for item in toolbar.items where item.menuFormRepresentation != nil {
                    savedMenus[ObjectIdentifier(item)] = item.menuFormRepresentation
                    item.menuFormRepresentation = nil
                }
                hideOverflow(in: window)
            } else {
                for item in toolbar.items {
                    if let menu = savedMenus.removeValue(forKey: ObjectIdentifier(item)) {
                        item.menuFormRepresentation = menu
                    }
                }
                savedMenus.removeAll()
                hiddenOverflow.forEach { $0.isHidden = false }
                hiddenOverflow.removeAll()
            }
        }

        /// AppKit draws the overflow chevron in the title-bar view tree, above the lock overlay.
        private func hideOverflow(in window: NSWindow) {
            hiddenOverflow.removeAll { view in
                if view.window !== window { view.isHidden = false; return true }
                return false
            }
            let roots = [window.contentView?.superview, window.contentView].compactMap { $0 }
            for root in roots { collectOverflow(in: root) }
        }

        private func collectOverflow(in view: NSView) {
            if isOverflowControl(view), !view.isHidden {
                view.isHidden = true
                hiddenOverflow.append(view)
            }
            for child in view.subviews { collectOverflow(in: child) }
        }

        private func isOverflowControl(_ view: NSView) -> Bool {
            let typeName = String(describing: type(of: view))
            if typeName.localizedCaseInsensitiveContains("Overflow")
                || typeName.localizedCaseInsensitiveContains("ClippedItems") {
                return true
            }
            guard let button = view as? NSButton else { return false }
            let label = [button.accessibilityLabel(), button.toolTip, button.identifier?.rawValue]
                .compactMap { $0 }.joined(separator: " ")
            return label.localizedCaseInsensitiveContains("overflow")
                || label.localizedCaseInsensitiveContains("more toolbar")
        }
    }
}

/// The window's header: back (narrow windows), new item, the palette's trigger, and the SSH requests.
private struct VaultHeader: View {
    @Environment(WindowMetrics.self) private var metrics
    let compact: Bool
    let narrow: Bool
    let phoneDetail: Bool
    let depth: Int
    let open: Bool
    let back: () -> Void

    /// The palette's trigger width. It changes only at the header's breakpoints (compact, and narrow within that) —
    /// never continuously with the window — so nothing in the header moves while the window is being dragged.
    private var searchWidth: CGFloat {
        compact ? (narrow ? 150 : 228) : 300
    }

    private var searchLeadingPadding: CGFloat {
        guard !compact else { return 0 }
        guard metrics.expanded else {
            return VaultView.listWidth + ItemDetail.detailInset - VaultView.plusInset - NewItemButton.size
        }
        return max(0, metrics.width / 2 - metrics.detailX - VaultView.headerSlotInset - searchWidth / 2
                   - VaultView.plusInset - NewItemButton.size - 8)
    }

    var body: some View {
        HStack(spacing: 8) {
            if compact && depth > 0 {
                Button(action: back) {
                    Image(systemName: depth == 1 ? "sidebar.left" : "chevron.left").font(.system(size: 14, weight: .medium))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 36, height: 36).contentShape(.circle)
                }
                .buttonStyle(.plain)
                .modifier(HeaderChrome(shape: .circle))
                .keyboardShortcut("[", modifiers: .command)
                .help(Text("Back (⌘[)"))
                .accessibilityLabel(Text("Back"))
            }
            // On a phone-width detail, the header belongs to the item's actions (search and + are the list's).
            if !(compact && phoneDetail && depth == 2) {
                // The + belongs over the list. In a wide item layout, the trigger starts exactly where the detail
                // cards start below it: after the list, the pane gap, and the detail's own leading inset.
                NewItemButton()
                    .padding(.leading, VaultView.plusInset) // its edge over the list's
                PaletteTrigger(compactLabel: searchWidth < 260)
                    .frame(width: searchWidth)
                    .padding(.leading, searchLeadingPadding)
                SSHRequestsButton()
                // A slot holding a single view lays it out at zero size; a zero-width sibling keeps it measured.
                Text(verbatim: " ").frame(width: 0).accessibilityHidden(true)
            }
        }
        // Under the lock layer: present (so the header keeps its height and nothing moves on unlock) but invisible
        // and inert.
        .opacity(open ? 1 : 0)
        .disabled(!open) // shortcuts too
        .accessibilityHidden(!open)
    }
}

/// An empty state centred on the window's middle rather than its own column's, so the list's and the detail's sit on
/// one line however their panels are inset (the filter bar above one, the footer below the other).
struct WindowCentered: ViewModifier {
    @Environment(WindowMetrics.self) private var metrics

    func body(content: Content) -> some View {
        GeometryReader { geo in
            let own = geo.frame(in: .global).midY
            content
                .frame(width: geo.size.width, height: geo.size.height)
                .offset(y: metrics.midY.map { $0 - own } ?? 0)
        }
    }
}

struct ItemDetail: View {
    /// The item's type for the details block: what the user saved it as, in plain words.
    private var itemType: (label: String, symbol: String) {
        if item.isAPIKey && model.showsAPIKeyTools { return (String(localized: "API Key"), "key.horizontal") }
        let base: (String, String) = switch item.kind {
        case .unsupported: (String(localized: "Unsupported item"), "questionmark.square")
        case .login: (String(localized: "Login"), "key")
        case .note: (String(localized: "Secure Note"), "note.text")
        case .card: (String(localized: "Card"), "creditcard")
        case .identity: (String(localized: "Identity"), "person.crop.rectangle")
        case .sshKey: (String(localized: "SSH Key"), "terminal")
        case .bankAccount: (String(localized: "Bank Account"), "building.columns")
        case .driversLicense: (String(localized: "Driver's Licence"), "car")
        case .passport: (String(localized: "Passport"), "globe.americas")
        }
        guard item.kind == .login, !item.passkeys.isEmpty else { return base }
        return (base.0 + " · " + String(localized: "Passkey"), base.1)
    }

    /// The cards' inset from the list (on the right they run to the pane's edge, like the header and footer).
    static let detailInset: CGFloat = 18
    @Environment(\.showsDetailToolbar) private var showsToolbar
    @Environment(AppModel.self) private var model
    let item: VaultItem
    @State private var revealToggle = false
    /// ⌥ peek, after a short hold. Releasing ⌥ waits a moment, then the secret rolls back into dots.
    @State private var optionPeek = false
    @State private var peekWait: Task<Void, Never>?
    @State private var starBurst = 0
    @State private var confirmDelete = false
    @State private var dropping = false
    #if DEBUG
    var previewSecretProfiles: [SecretsProfile]?
    #endif
    /// Revealed by the eye, or by holding ⌥.
    private var secretsVisible: Bool { revealToggle || optionPeek }
    private struct SecretUse: Identifiable {
        let profile: SecretsProfile
        let variables: [String]
        var id: String { profile.name }
    }
    private var secretUses: [SecretUse] {
        #if DEBUG
        let profiles = previewSecretProfiles ?? model.secrets.profiles
        #else
        let profiles = model.secrets.profiles
        #endif
        return profiles.compactMap { profile in
            let variables = profile.variables(using: item)
            return variables.isEmpty ? nil : SecretUse(profile: profile, variables: variables)
        }.sorted { $0.profile.title.localizedStandardCompare($1.profile.title) == .orderedAscending }
    }
    private var displayFields: [ItemField] {
        item.fields.forDetailDisplay().map { field in
            guard item.isAPIKey, model.showsAPIKeyTools else { return field }
            let label: String
            switch field.label {
            case APIKeyTemplate.keyField: label = String(localized: "API key")
            case APIKeyTemplate.serviceField: label = String(localized: "Service")
            case APIKeyTemplate.environmentField: label = String(localized: "Default environment variable")
            default: return field
            }
            return field.withLabel(label)
        }
    }

    private var toolAccessCard: some View {
        FormCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "terminal")
                        .font(.system(size: 14)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("Use with a tool").font(.system(size: 15, weight: .semibold))
                }
                Text("Start a tool with this key, without copying it.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 16) {
                    toolVariableBadge.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    provideToToolButton
                }
                VStack(alignment: .leading, spacing: 12) {
                    toolVariableBadge
                    provideToToolButton
                }
            }

            Label("You choose how long this tool can use the key.", systemImage: "lock.shield")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if item.reprompt {
                Text("Tool launches don't yet support this item's additional master-password prompt. Its protection will not be bypassed.")
                    .font(.system(size: 12)).foregroundStyle(.orange)
            }
        }
    }

    private var secretUsageCard: some View {
        FormCard(title: "Used by") {
            VStack(spacing: 0) {
                ForEach(Array(secretUses.enumerated()), id: \.element.id) { index, use in
                    if index > 0 { Divider().opacity(0.6).padding(.leading, 46) }
                    Button { model.showToolInSecrets(use.profile) } label: {
                        HStack(spacing: 12) {
                            ToolGlyph(profile: use.profile, size: 34)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 7) {
                                    Text(verbatim: use.profile.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                    if !use.profile.enabled {
                                        Text("Paused").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .overlay(Capsule().strokeBorder(.secondary.opacity(0.35)))
                                    }
                                }
                                Text(verbatim: secretUseSubtitle(use))
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.tail)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 9)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: "\(use.profile.title), \(String(localized: "Open Secrets"))"))
                    .accessibilityIdentifier("secretUsage-\(use.profile.name)")
                }
            }
        }
    }

    private func secretUseSubtitle(_ use: SecretUse) -> String {
        let folder = (use.profile.directory as NSString).lastPathComponent
        let place = folder.isEmpty ? use.profile.directory : folder
        return (use.variables + [place]).joined(separator: " · ")
    }

    private var toolVariableBadge: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Default variable").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            Text(verbatim: item.apiKeyVariable)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Color.formInputFill, in: .rect(cornerRadius: 8))
        }
    }

    private var provideToToolButton: some View {
        Button { model.provideKeyToTool(item) } label: {
            HStack(spacing: 8) {
                Text("Provide to Tool…")
                Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold))
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.appPrimary)
        .accessibilityLabel(Text("Provide to Tool…"))
        .accessibilityIdentifier("provideAPIKeyToTool")
    }

    /// Holding ⌥ alone peeks. A quick tap does nothing; letting go waits, then the mask rolls back.
    private func setOptionPeek(_ held: Bool) {
        peekWait?.cancel()
        peekWait = Task {
            if held {
                try? await Task.sleep(for: .milliseconds(260))
                guard !Task.isCancelled, model.isRepromptPassed(item) else { return }
                optionPeek = true
            } else {
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled else { return }
                optionPeek = false
            }
        }
    }

    var body: some View {
        ScrollView {
            StaggeredStack(spacing: 18) {
                if item.isDeleted && item.isSupported {
                    Group {
                        if let purge = model.purgeDate(item) {
                            Label("In Trash until \(purge.formatted(date: .abbreviated, time: .omitted)), when Bitwarden deletes it for good. Restore it to use it again.",
                                  systemImage: "trash")
                        } else {
                            Label("In Trash. Restore it to use it again, or delete it forever.", systemImage: "trash")
                        }
                    }
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                if !item.isSupported {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Unsupported item", systemImage: "lock")
                            .font(.headline)
                        Text("This item type is not supported yet. Use an updated Bitwarden client to make changes.")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                        if let type = item.unsupportedType {
                            Text("Item type: \(type)").font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(Color.panelStrong, in: .rect(cornerRadius: 18))
                }
                HeroCard(item: item, reveal: secretsVisible)

                if model.showsAPIKeyTools, item.isAPIKey, !item.isDeleted, !item.isArchived {
                    if !secretUses.isEmpty { secretUsageCard }
                    toolAccessCard
                }

                if !displayFields.isEmpty {
                    ItemFieldsCard(item: item, fields: displayFields, reveal: secretsVisible)
                }

                VStack(spacing: 0) {
                    ForEach(Array(item.websites.enumerated()), id: \.offset) { index, address in
                        WebsiteDetailRow(address: address, index: index, match: item.uriMatches[address])
                            .overlay(alignment: .top) {
                                if index > 0 { Divider().opacity(0.6).padding(.leading, 16) }
                            }
                    }
                    // What kind of item this is, in plain words (Login, Card, API Key…), plus Passkey when a login has one.
                    DetailRow(symbol: itemType.symbol, title: "Type") {
                        Text(verbatim: itemType.label).fontWeight(.medium).foregroundStyle(.primary.opacity(0.75))
                    }
                    // Which vault it's in: the same names as the sidebar's Vaults (My vault, or a shared vault › its folders).
                    if item.organizationId == nil {
                        DetailRow(symbol: "person", title: "Vault") {
                            // Drawn like the Folder row's path (the place in the medium, stronger tone), so the two
                            // rows read alike; the account, when several are open, after it in grey.
                            let email = model.accounts.count > 1 ? model.accounts.first { $0.id == item.accountId }?.email : nil
                            HStack(spacing: 6) {
                                PathCrumbs(parts: [String(localized: "My vault")])
                                if let email {
                                    Text(verbatim: "· " + email).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                            }
                        }
                    }
                    if let orgId = item.organizationId, let org = model.organizations.first(where: { $0.id == orgId }) {
                        DetailRow(symbol: "building.2", title: "Vault") {
                            let paths = org.children.filter { item.collectionIds.contains($0.id) }.map(\.name)
                                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                            Button { model.organizationSheet = .collections(item.id) } label: {
                                HStack(spacing: 8) {
                                    if paths.count == 1 {
                                        // One shared folder: the whole path, from the vault down.
                                        PathCrumbs(parts: [org.name] + PathCrumbs.split(paths[0]), lead: true)
                                    } else {
                                        // Several: the vault, then each folder as a pill (its full path on hover).
                                        Text(verbatim: org.name).fontWeight(.medium)
                                        ForEach(paths, id: \.self) { path in
                                            PathCrumbs(parts: PathCrumbs.split(path))
                                                .padding(.horizontal, 8).frame(height: 22)
                                                .background(Color.primary.opacity(0.06), in: .capsule)
                                                .help(Text(verbatim: PathCrumbs.split(path).joined(separator: " › ")))
                                        }
                                    }
                                    Image(systemName: "pencil").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                                }
                                .foregroundStyle(.secondary).contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .help(Text("Change shared folders"))
                            .disabled(!item.isSupported)
                        }
                    } else if let folderId = item.folderId, let folder = model.folders.first(where: { $0.id == folderId }) {
                        DetailRow(symbol: "folder", title: "Folder") {
                            PathCrumbs(parts: PathCrumbs.split(folder.name)).foregroundStyle(.secondary)
                        }
                    }
                    if item.kind == .sshKey, let publicKey = item.properties["publicKey"], !publicKey.isEmpty {
                        DetailRow(symbol: "signature", title: "Git signing") {
                            Button("Copy Setup") {
                                model.copyPlain("""
                                git config --global gpg.format ssh
                                git config --global user.signingkey "key::\(publicKey)"
                                git config --global commit.gpgsign true
                                """)
                            }
                            .buttonStyle(.borderless)
                            .help(Text("Commands that make git sign commits with this key through the Triwarden SSH agent"))
                        }
                    }
                    if item.hasPasskey {
                        DetailRow(symbol: "person.badge.key", title: "Passkey") {
                            if let pk = item.passkeys.first {
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(verbatim: [pk.userName, pk.rpId].compactMap { $0 }.joined(separator: " · "))
                                    if pk.creationDate > .distantPast {
                                        Text("Created \(pk.creationDate.formatted(date: .abbreviated, time: .omitted))")
                                            .font(.system(size: 11)).foregroundStyle(.tertiary)
                                    }
                                }
                                .foregroundStyle(.secondary)
                            } else {
                                Text("Stored with a key type Triwarden can't use").foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let expiry = item.cardExpiry, expiry < WatchtowerReport.expiryHorizon, let text = item.cardExpiryText {
                        DetailRow(symbol: "creditcard", title: "Card") {
                            HStack(spacing: 7) {
                                Circle().fill(item.isCardExpired ? Color.red : Color.orange).frame(width: 7, height: 7)
                                Text(verbatim: text)
                            }
                        }
                    }
                    if item.password != nil {
                        let issue = item.passwordIssue(breaches: model.breachCounts)
                        DetailRow(symbol: "checkmark.shield", title: "Watchtower") {
                            HStack(spacing: 10) {
                                HStack(spacing: 7) {
                                    Circle().fill(health.tint).frame(width: 7, height: 7)
                                    Text(health.text)
                                }
                                if let issue, issue != .insecure, let host = item.host, !host.isEmpty, !item.isDeleted {
                                    ChangeOnSiteButton(host: host)
                                }
                                if issue != nil, !item.isDeleted {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                                }
                            }
                        }
                        // With an issue, the row opens Watchtower at it (the item's other reuses, what to do).
                        .modifier(TappableRow(enabled: issue != nil && !item.isDeleted) { model.showInWatchtower(item) })
                        .help(issue != nil ? Text("Show in Watchtower") : Text(verbatim: ""))
                    }
                    if let notes = item.notes, !notes.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Notes").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                    .textCase(.uppercase).tracking(0.6)
                                Spacer()
                                DetailCopyButton(value: notes, label: String(localized: "Notes"))
                            }
                            Text(verbatim: notes).font(.system(size: 13)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 14)
                        .overlay(alignment: .top) { Divider().opacity(0.6) }
                    }
                }
                .background(Color.panelStrong, in: .rect(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.panelEdge))

                if item.isSupported && (!item.attachments.isEmpty || !item.isDeleted) {
                    AttachmentsSection(item: item)
                }

                // When it was made and changed, and the passwords it had before.
                if item.revised != nil || item.created != nil || !item.passwordHistory.isEmpty {
                    ItemHistoryCard(item: item)
                }
            }
            .padding(.leading, Self.detailInset)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
        }
        .modifier(SideOverflowClip())
        .thinScroller()
        .appContextMenu(model.itemContextActions(item))
        .dropDestination(for: URL.self) { urls, _ in
            guard item.isSupported, !item.isDeleted, !urls.isEmpty else { return false }
            Task { await model.addAttachments(urls, to: item) }
            return true
        } isTargeted: { dropping = $0 }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.brand, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .background(Color.brand.opacity(0.06), in: .rect(cornerRadius: 18, style: .continuous))
                    .overlay {
                        Label("Drop to attach", systemImage: "paperclip")
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(.primary)
                    }
                    .padding(10)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: dropping)
        .toolbar {
            // Item actions sit in the header, top right (Liquid layout) — only while this detail is in view, and not
            // under the lock layer.
            if showsToolbar, model.phase.id == AppModel.Phase.vault.id, model.accountDoor == nil {
                ToolbarSpacer(.flexible)
                // Inset by the detail's own side padding, so the pill's edge lines up with the cards below.
                ToolbarItem { actions }
                    .sharedBackgroundVisibility(.hidden)
            }
        }
        .confirmationDialog("Delete “\(item.name)” forever?", isPresented: $confirmDelete) {
            Button("Delete Forever", role: .destructive) { Task { await model.deleteForever(item) } }
        } message: {
            Text("This can't be undone.")
        }
        .onChange(of: model.optionHeld, initial: true) { _, held in setOptionPeek(held) }
        .onDisappear { peekWait?.cancel() }
    }

    /// What Watchtower says about this password: the same checks as the list's mark.
    private var health: (text: LocalizedStringKey, tint: Color) {
        guard item.password != nil else { return ("", .secondary) }
        switch item.passwordIssue(breaches: model.breachCounts) {
        case .breached?: return ("Seen in \(model.breachCounts?[item.id] ?? 0) data breaches", .red)
        case .reused?: return ("Reused in \(item.reuseCount + 1) items", .orange)
        case .weak?: return ("Weak password", .orange)
        case .insecure?: return ("Sent unencrypted (http://)", .yellow)
        default: return ("Strong · unique", .green)
        }
    }

    private var actions: some View {
        HStack(spacing: 0) {
            if !item.isSupported {
                Label("Unsupported item", systemImage: "lock")
                    .font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 10)
            } else if item.isDeleted {
                toolbarButton("arrow.uturn.backward", help: "Restore", effect: .wiggleBack) { Task { await model.restore(item) } }
                toolbarButton("trash.slash", help: "Delete Forever", effect: .bounce) { confirmDelete = true }
                    .foregroundStyle(.red)
            } else {
                // Reveal, then a divider, whenever the item has anything secret (password, private key, card code…).
                if item.password != nil || item.fields.contains(where: \.secret) {
                    toolbarButton(secretsVisible ? "eye.slash" : "eye", help: secretsVisible ? "Hide" : "Reveal (hold ⌥)",
                                  spoken: secretsVisible ? "Hide" : "Reveal") {
                        if secretsVisible {
                            revealToggle = false
                            optionPeek = false
                            peekWait?.cancel()
                        } else {
                            model.guarded(item) { revealToggle = true }
                        }
                    }
                    Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1, height: 16).padding(.horizontal, 3)
                }
                toolbarButton(item.isArchived ? "archivebox.fill" : "archivebox", help: item.isArchived ? "Unarchive" : "Archive",
                              spoken: item.isArchived ? "Unarchive" : "Archive", effect: .bounceDown) {
                    Task { await model.setArchived(item, !item.isArchived) }
                }
                toolbarButton(item.favorite ? "star.fill" : "star", help: "Favorite", effect: .bounce) {
                    if !item.favorite { starBurst += 1 }
                    Task { await model.toggleFavorite(item) }
                }
                    .foregroundStyle(item.favorite ? .yellow : .primary)
                    .overlay { Burst(trigger: starBurst) }
                toolbarButton("paperplane", help: "Share by Link…", spoken: "Share by Link") { model.shareItemByLink(item) }
                toolbarButton("pencil", help: "Edit (⌘E)", spoken: "Edit", effect: .wiggle) { model.guarded(item) { model.beginEditing(EditRequest(mode: .edit(item))) } }
                toolbarButton("trash", help: "Move to Trash… (⌘⌫)", spoken: "Move to Trash", effect: .bounce) { model.confirmTrash(item) }
            }
        }
        .accessibilityElement(children: .contain)
        .padding(.horizontal, 3)
        .frame(height: 32)
        .modifier(HeaderChrome(shape: .capsule))
    }

    /// `spoken`: the VoiceOver label when the tooltip carries a shortcut hint, e.g. "Edit" for "Edit (⌘E)".
    private func toolbarButton(_ symbol: String, help: LocalizedStringKey, spoken: LocalizedStringKey? = nil,
                               effect: ToolbarSymbolButton.Effect = .none, action: @escaping () -> Void) -> some View {
        ToolbarSymbolButton(symbol: symbol, label: spoken ?? help, effect: effect, action: action)
            .help(Text(help))
    }
}

extension HeroCard {
    /// The password and one-time-code tiles. `stacked`: one above the other, each the column's full width.
    @ViewBuilder func tiles(_ style: HeroStyle, stacked: Bool = false) -> some View {
        if let password = item.password {
            Tile(style: style) {
                passwordArmed = model.copyCount
                model.copyPassword(item)
            } content: {
                let strength = StrengthMeter(password: password).level
                HStack(spacing: 6) {
                    Text("Password")
                    Spacer(minLength: 6)
                    Text(strength.1)
                    CopyStatusIcon(copied: passwordCopied)
                }
                .font(.system(size: 12)).foregroundStyle(style.muted)
                MaskedSecret(secret: password, revealed: reveal)
                    .font(.system(size: 16, weight: .semibold, design: .monospaced))
                    .tracking(0.5)
                    .lineLimit(1)
                    .frame(height: 24, alignment: .leading)
                // Same place and size as the code's countdown bar, so the tiles line up.
                LevelBar(level: strength.0, color: strength.0 <= 1 ? .red : strength.0 == 2 ? .orange : .green)
            }
            .help(Text("Copy password"))
            .accessibilityLabel(Text("Copy Password"))
            .copyTick(armed: $passwordArmed, copied: $passwordCopied)
        }
        if let totp = item.totp {
            // The code and ring read the app's shared clock; the tile itself never ticks.
            Tile(style: style) {
                codeArmed = model.copyCount
                model.guarded(item) { model.copy(totp.code(at: .now), label: String(localized: "Code")) }
            } content: {
                HStack(spacing: 6) {
                    Text("One-time code")
                    Spacer(minLength: 6)
                    CopyStatusIcon(copied: codeCopied)
                }
                .font(.system(size: 12)).foregroundStyle(style.muted)
                // The row takes the tile's slack and sits at its bottom, level with the password's strength bar.
                HStack(alignment: .center, spacing: 12) {
                    LiveOTPCode(totp: totp, size: 22)
                    // The ring sits at the tile's trailing edge, under the copy icon, at any tile width.
                    Spacer(minLength: 12)
                    LiveCountdownRing(totp: totp, size: 24, digits: 0.38)
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 2)
            }
            // Beside the password it keeps its own width, as before. Stacked, it takes the column's width instead:
            // hugging there left the ring floating mid-column with a gap after it.
            .frame(minWidth: stacked || item.password == nil ? nil : 220,
                   maxWidth: stacked || item.password == nil ? .infinity : nil)
            .fixedSize(horizontal: !stacked && item.password != nil, vertical: false)
            .help(Text("Copy one-time code"))
            .accessibilityLabel(Text("Copy One-time code"))
            .copyTick(armed: $codeArmed, copied: $codeCopied)
        }
    }
}

private struct CopyStatusIcon: View {
    let copied: Bool

    var body: some View {
        ZStack {
            Image(systemName: "doc.on.doc")
                .opacity(copied ? 0 : 1)
                .scaleEffect(copied ? 0.75 : 1)
            Image(systemName: "checkmark")
                .opacity(copied ? 1 : 0)
                .scaleEffect(copied ? 1 : 0.75)
        }
        .frame(width: 32, height: 16)
    }
}

/// Light: a plain white card. Dark: the deep neutral card. Same layout in both.
private struct HeroStyle {
    let dark: Bool
    var ink: Color { dark ? .white : Color(red: 0.07, green: 0.09, blue: 0.16) }
    var muted: Color { dark ? .white.opacity(0.72) : Color(red: 0.07, green: 0.09, blue: 0.16).opacity(0.58) }
    var track: Color { dark ? .white.opacity(0.15) : Color.brand.opacity(0.14) }
    var bar: Color { dark ? .white : .brand }
    var avatar: Color { dark ? .white.opacity(0.14) : Color.brand.opacity(0.10) }
    var avatarInk: Color { dark ? .white : .brand }
    var secondaryButton: Color { dark ? .white.opacity(0.14) : Color.primary.opacity(0.06) }
}

private struct HeroCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let item: VaultItem
    let reveal: Bool
    @State var passwordArmed: Int?
    @State var passwordCopied = false
    @State var codeArmed: Int?
    @State var codeCopied = false

    var body: some View {
        let style = HeroStyle(dark: scheme == .dark)
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                // Same icon as the list row (website icon, else the letter tile).
                ItemIcon(item: item, size: 52)
                    .shadow(color: .black.opacity(style.dark ? 0.3 : 0.08), radius: 6, y: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.system(size: 30, weight: .heavy)).tracking(-0.8).lineLimit(1)
                    let subtitle = item.isAPIKey && model.showsAPIKeyTools ? item.apiKeyService : item.kind == .login ? (item.host ?? "")
                        : [item.username, item.host].compactMap { $0 }.joined(separator: " · ")
                    if !subtitle.isEmpty {
                        Text(verbatim: subtitle).foregroundStyle(style.muted).lineLimit(1)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                Color.panelStrong
                    .clipShape(.rect(cornerRadius: 24, style: .continuous))
            }
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(style.dark ? Color.white.opacity(0.08) : Color.panelEdge))
            .shadow(color: .black.opacity(style.dark ? 0.3 : 0.07), radius: style.dark ? 24 : 18, y: style.dark ? 16 : 8)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("Item Hero Header")

            if item.kind == .login, let username = item.username, !username.isEmpty {
                FieldLine(item: item, field: ItemField(label: String(localized: "Username"), value: username),
                          reveal: reveal, rowCopies: true)
                    .background(Color.panelStrong, in: .rect(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(style.dark ? Color.white.opacity(0.08) : Color.panelEdge))
            }

            if item.password != nil || item.totp != nil {
                // Tiles share one height: the row sizes to the tallest, each tile fills it. Stacked when narrow.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 10) { tiles(style) }
                        .frame(minWidth: 0, idealWidth: 440, maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 10) { tiles(style, stacked: true) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(style.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Tile<Content: View>: View {
    let style: HeroStyle
    let action: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) { content }
                .padding(.horizontal, 16).padding(.vertical, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.panelStrong, in: .rect(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(style.dark ? Color.white.opacity(0.08) : Color.panelEdge))
                .contentShape(.rect)
        }
        .buttonStyle(RowPressHighlight())
    }
}

private struct RowPressHighlight: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.06 : 0),
                        in: .rect(cornerRadius: 16, style: .continuous))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Custom fields as one card. Its own view type so StaggeredStack's Group(subviews:)
/// does not flatten the rows — same-named fields would then share a Subview id.
private struct ItemFieldsCard: View {
    let item: VaultItem
    let fields: [ItemField]
    let reveal: Bool

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(fields.enumerated()), id: \.offset) { index, field in
                FieldLine(item: item, field: field, reveal: reveal)
                    .accessibilityIdentifier("item-field-\(index)")
                    .overlay(alignment: .top) { if index > 0 { Divider().opacity(0.6).padding(.leading, 16) } }
            }
        }
        .background(Color.panelStrong, in: .rect(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.panelEdge))
    }
}

/// A label/value row with copy; secrets stay masked until revealed.
private struct FieldLine: View {
    @Environment(AppModel.self) private var model
    let item: VaultItem
    let field: ItemField
    let reveal: Bool
    var rowCopies = false
    @State private var armed: Int?
    @State private var copied = false

    /// Card numbers are shown grouped (4-4-4-4 / Amex 4-6-5); the clipboard still gets the raw digits.
    private var shown: String {
        item.kind == .card && field.label == String(localized: "Card number")
            ? field.value.formattedAsCardNumber : field.value
    }

    var body: some View {
        Group {
            if rowCopies {
                Button(action: copyRow) {
                    line(copied: copied)
                        .contentShape(.rect)
                }
                .buttonStyle(RowPressHighlight())
                .accessibilityLabel(Text("Copy \(field.label)"))
                .accessibilityValue(copied ? Text("Copied") : Text(""))
                .help(copied ? Text("Copied") : Text("Copy \(field.label)"))
                .copyTick(armed: $armed, copied: $copied)
            } else {
                line(copied: nil)
            }
        }
        .onChange(of: field.value) {
            armed = nil
            copied = false
        }
    }

    private func line(copied: Bool?) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: field.label)
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Group {
                    if field.secret {
                        MaskedSecret(secret: shown, revealed: reveal, dots: 10)
                    } else {
                        Text(verbatim: shown)
                            .contentTransition(.opacity)
                            .textSelection(.enabled)
                    }
                }
                .font(.system(size: 13, design: field.monospaced ? .monospaced : .default))
                .lineLimit(field.secret ? 3 : nil)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let copied {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(copied ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .frame(width: 32, height: 32)
                    .symbolEffect(.bounce, value: copied)
            } else {
                DetailCopyButton(value: field.value, label: field.label, guardedItem: field.secret ? item : nil)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(minHeight: 44)
    }

    private func copyRow() {
        armed = model.copyCount
        if field.secret {
            model.guarded(item) { model.copy(field.value, label: field.label) }
        } else {
            model.copy(field.value, label: field.label)
        }
    }
}

/// A folder path as breadcrumbs ("Northwind › Engineering › Frontend"): small chevrons between the parts, the last
/// part (where the item is) a little stronger; `lead` sets the first one (the vault) in medium weight too. Long paths
/// give way in the middle.
struct PathCrumbs: View {
    let parts: [String]
    var lead = false

    /// "Engineering/Frontend" → ["Engineering", "Frontend"] (folders nest by name).
    static func split(_ path: String) -> [String] {
        path.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if index > 0 {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
                }
                Text(verbatim: part)
                    .fontWeight(index == parts.count - 1 || (lead && index == 0) ? .medium : .regular)
                    .foregroundStyle(index == parts.count - 1 ? AnyShapeStyle(.primary.opacity(0.75)) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(index == parts.count - 1 || index == 0 ? 1 : 0)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: parts.joined(separator: ", ")))
    }
}

/// A detail row that does something on click: a soft highlight on hover, and the action for VoiceOver too.
struct TappableRow: ViewModifier {
    var enabled: Bool
    let action: () -> Void
    @State private var hovering = false

    func body(content: Content) -> some View {
        if enabled {
            content
                .background(Color.primary.opacity(hovering ? 0.04 : 0))
                .contentShape(.rect)
                .onTapGesture(perform: action)
                .onHover { hovering = $0 }
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { action() }
        } else {
            content
        }
    }
}

struct DetailRow<Value: View>: View {
    let symbol: String
    let title: LocalizedStringKey
    @ViewBuilder let value: Value

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(title).font(.system(size: 13, weight: .medium))
            Spacer()
            value.font(.system(size: 13))
        }
        .padding(.horizontal, 16).frame(minHeight: 46)
    }
}

struct ToastView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            if let toast = model.toast {
                HStack(spacing: 14) {
                    Label {
                        Text(toast).contentTransition(.opacity)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").symbolEffect(.bounce, options: .speed(1.3), value: toast)
                    }
                    if let action = model.toastAction {
                        Button(action.title) { action.run() }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 12).frame(height: 28)
                            .background(.white.opacity(0.2), in: .capsule)
                            .contentShape(.capsule)
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.leading, 18).padding(.trailing, model.toastAction == nil ? 18 : 8)
                .frame(height: 44)
                .background(Color.hero, in: .capsule)
                .shadow(color: .black.opacity(0.3), radius: 16, y: 10)
                .transition(.move(edge: .bottom).combined(with: .scale(scale: 0.9)).combined(with: .opacity))
            }
        }
        .padding(.bottom, 28)
        .animation(.spring(duration: 0.35, bounce: 0.35), value: model.toast)
    }
}

/// In the footer, before Sync, while a copied secret waits on the clipboard: a ring draining to the moment it's cleared, the seconds
/// counting down. Clicking clears it now.
private struct ClipboardCountdown: View {
    @Environment(AppModel.self) private var model
    @Environment(\.reduceMotion) private var reduceMotion
    @Environment(\.windowVisible) private var windowVisible
    @State private var hovering = false
    @State private var labelWidth: CGFloat = 0

    var body: some View {
        if let clears = model.clipboardClearsAt, let total = model.clipboardHoldSeconds {
            Button { model.clearClipboardNow() } label: {
                HStack(spacing: 0) {
                    // Hovering unrolls the label leftwards out of the ring: its width opens from 0 (clipped, so the
                    // words are revealed rather than squeezed) while it fades in, all on one spring.
                    Text("Clear Clipboard Now")
                        .font(.system(size: 11, weight: .medium))
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { labelWidth = $0 }
                        .padding(.leading, 9).padding(.trailing, 6)
                        .frame(width: hovering ? labelWidth + 15 : 0, alignment: .trailing)
                        .clipped()
                        .opacity(hovering ? 1 : 0)
                    // The same ring as a one-time code's: draining, the seconds inside. Only it redraws with the clock,
                    // and not while the window can't be seen.
                    TimelineView(.animation(minimumInterval: 1 / 15, paused: !windowVisible)) { context in
                        let remaining = max(0, clears.timeIntervalSince(context.date))
                        CountdownRing(fraction: remaining / total, seconds: Int(remaining.rounded(.up)), size: 20, digits: 0.46)
                    }
                    .padding(3)
                }
                .foregroundStyle(.secondary)
                .frame(height: 26)
                .background(Color.primary.opacity(hovering ? 0.07 : 0), in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .onHover { h in
                withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(duration: 0.34, bounce: 0)) { hovering = h }
            }
            .help(Text("Clipboard clears"))
            .accessibilityLabel(Text("Clear Clipboard Now"))
        }
    }
}

/// Colored initial tile; color is derived from the name so it stays stable.
struct Monogram: View {
    let name: String
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    /// The same tile as a site's icon (white, hairline edge), with the initial in dark grey, so letters and logos sit
    /// together as one family. (The tile is always light, so the letter is a fixed dark, not the text colour.)
    var body: some View {
        let dark = scheme == .dark
        Text(name.prefix(1).uppercased())
            .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
            .foregroundStyle(Color.black.opacity(0.62))
            .frame(width: size, height: size)
            .background(dark ? Color(white: 0.96) : .white, in: .rect(cornerRadius: size * 0.29, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: size * 0.29, style: .continuous).strokeBorder(.black.opacity(0.08)))
            .accessibilityHidden(true) // decorative: the name is read next to it
    }
}

/// Unlock one locked account in place (from the sidebar), without leaving the vault.
struct AccountUnlockPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let account: SavedAccount
    @State private var password = ""
    @State private var usePassword = false
    @State private var refusals = 0
    /// Asks the password field to take the keyboard. A plain flag, because a FocusState that no view is
    /// attached to with `.focused(_:)` ignores every write, so the request never reached the field.
    @State private var focused = false

    private var hasPIN: Bool { model.isPINEnabled(account.id) }
    private var pinMode: Bool { hasPIN && !usePassword }
    var body: some View {
        VStack(spacing: 0) {
            // Whose vault: the account's own avatar, so it reads as the one picked in the switcher.
            AccountAvatar(account: account, size: 52, showsLock: true)
                .padding(.bottom, 14)
            Text(verbatim: account.email)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1).truncationMode(.middle)
            Text("Locked · \(account.serverSummary)")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
                .padding(.top, 2)

            UnlockCapsuleField(pinMode: pinMode, password: $password, focused: $focused, submit: submit)
                .shake(on: refusals)
                .padding(.top, 20)

            status
                .font(.system(size: 11, weight: .medium))
                .lineLimit(2).multilineTextAlignment(.center)
                .frame(minHeight: 28)
                .padding(.top, 6)
                .animation(.easeOut(duration: 0.2), value: model.errorMessage)

            if model.isTouchIDEnabled(account.id) {
                Button { Task { await model.unlockWithTouchID() } } label: {
                    let method = AccountStore.quickUnlockMethod(account.id) ?? .touchID
                    Label("Unlock with \(method.name)", systemImage: method.symbol)
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity).frame(height: 32)
                        .background(Color.primary.opacity(0.06), in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }

            HStack(spacing: 6) {
                if hasPIN {
                    Button(pinMode ? "Use master password" : "Use PIN") {
                        usePassword.toggle(); password = ""; model.errorMessage = nil; focused = true
                    }
                }
                if hasPIN && canShowAll { Text(verbatim: "·").foregroundStyle(.tertiary) }
                if canShowAll {
                    Button("Show all accounts") {
                        model.errorMessage = nil
                        withAnimation(.snappy(duration: 0.3)) { model.accountFocus = nil }
                    }
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.top, 14)
        }
        .frame(maxWidth: 280)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.panel, in: .rect(cornerRadius: 18, style: .continuous))
        .padding(.horizontal, 6)
        .onAppear { focused = true }
        .onChange(of: account.id) { password = ""; usePassword = false; model.errorMessage = nil; focused = true }
        .onChange(of: model.errorMessage) { _, message in
            guard message != nil else { return }
            refusals += 1
            password = ""
            Task { @MainActor in focused = true }
        }
        .onChange(of: password) { _, typed in if !typed.isEmpty, model.errorMessage != nil { model.errorMessage = nil } }
    }

    /// Only when this account is in focus (picked in the switcher) and there are others to go back to.
    private var canShowAll: Bool { model.focusedAccountID == account.id && model.accounts.count > 1 }

    @ViewBuilder private var status: some View {
        if let message = model.errorMessage {
            Text(verbatim: message).foregroundStyle(scheme == .dark ? Color(red: 1, green: 0.55, blue: 0.55) : Color(red: 0.8, green: 0.2, blue: 0.2))
        } else if model.isBusy {
            Text("Unlocking…").foregroundStyle(.secondary)
        } else {
            UnlockReturnHint(hasInput: !password.isEmpty)
        }
    }

    private func submit() {
        guard !password.isEmpty, !model.isBusy else { return }
        let typed = password
        Task {
            if pinMode { await model.unlockWithPIN(typed, accountId: account.id) } else { await model.unlock(password: typed, accountId: account.id) }
            if model.isUnlocked(account.id) { password = "" }
        }
    }
}

/// Marks every case/diacritic-insensitive occurrence of `query` with a tinted background.
enum Highlight {
    static func marked(_ text: String, _ query: String) -> AttributedString {
        var out = AttributedString(text)
        // Each word on its own: the list matches them anywhere, in any order.
        for q in query.split(separator: " ").map(String.init) {
            var start = text.startIndex
            while let range = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], range: start..<text.endIndex) {
                if let r = Range(range, in: out) {
                    out[r].backgroundColor = Color.brand.opacity(0.22)
                    out[r].foregroundColor = .primary
                }
                start = range.upperBound
            }
        }
        return out
    }
}

/// Files on an item: Quick Look, Save As, delete; add with the button or by dropping files on the item.
private struct AttachmentsSection: View {
    @Environment(AppModel.self) private var model
    let item: VaultItem
    @State private var pendingDelete: VaultItem.Attachment?
    @State private var choosing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Attachments").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .textCase(.uppercase).tracking(0.6)
                Spacer()
                if model.attachmentBusy.contains(item.id) { ProgressView().controlSize(.small) }
                if !item.isDeleted {
                    Button { choosing = true } label: { Label("Add Files…", systemImage: "plus") }
                        .buttonStyle(.borderless).font(.system(size: 12, weight: .medium))
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            if item.attachments.isEmpty {
                Text("Drop files here to attach them, encrypted.")
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 16).padding(.bottom, 14)
            }
            ForEach(item.attachments) { file in
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: (file.fileName as NSString).pathExtension) ?? .data))
                        .resizable().frame(width: 26, height: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: file.fileName).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: file.sizeName).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.attachmentBusy.contains(file.id) {
                        ProgressView().controlSize(.small)
                    }
                    Button { Task { await model.previewAttachment(file, of: item) } } label: {
                        Image(systemName: "eye").accessibilityLabel(Text("Quick Look"))
                    }
                    .help(Text("Quick Look"))
                    Button { Task { await model.saveAttachment(file, of: item) } } label: {
                        Image(systemName: "square.and.arrow.down").accessibilityLabel(Text("Save As…"))
                    }
                    .help(Text("Save As…"))
                    if !item.isDeleted {
                        Button { pendingDelete = file } label: {
                            Image(systemName: "trash").accessibilityLabel(Text("Delete"))
                        }
                        .help(Text("Delete"))
                    }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .overlay(alignment: .top) { Divider().opacity(0.6) }
                .contentShape(.rect)
                .onTapGesture(count: 2) { Task { await model.previewAttachment(file, of: item) } }
            }
        }
        .background(Color.panelStrong, in: .rect(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.panelEdge))
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await model.addAttachments(urls, to: item) } }
        }
        .confirmationDialog("Delete “\(pendingDelete?.fileName ?? "")”?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let file = pendingDelete { Task { await model.deleteAttachment(file, of: item) } }
            }
        } message: {
            Text("The file is removed from your vault on every device.")
        }
    }
}

/// One look for every header control: the same fill, hairline edge and soft shadow.
struct HeaderChrome: ViewModifier {
    enum Shape { case capsule, circle }
    let shape: Shape
    var hovering = false
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        switch shape {
        case .capsule: chrome(content, Capsule(), dark: dark)
        case .circle: chrome(content, Circle(), dark: dark)
        }
    }

    /// Dark: a quiet translucent fill. Light: glass — a bright top edge fading to a faint shade below, and a soft
    /// shadow like the cards'. Composited as one layer so the toolbar's vibrancy can't wash the edge and fill out.
    private func chrome<S: InsettableShape>(_ content: Content, _ shape: S, dark: Bool) -> some View {
        let fill = dark ? Color.white.opacity(hovering ? 0.14 : 0.10) : Color.white.opacity(hovering ? 0.95 : 0.78)
        return content
            .background {
                if dark {
                    shape.fill(fill)
                } else {
                    shape.fill(fill)
                        .adaptiveMaterial(.ultraThinMaterial, in: shape)
                        .shadow(color: .black.opacity(hovering ? 0.06 : 0.03), radius: 3, y: 1)
                }
            }
            .overlay {
                if dark {
                    shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                } else {
                    shape.strokeBorder(LinearGradient(colors: [.white, .white.opacity(0.4), .black.opacity(0.07)],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 1)
                }
            }
            .compositingGroup()
    }
}

/// Icon buttons inside the header pill: a soft highlight on hover and press.
struct HeaderIconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverHighlight(pressed: configuration.isPressed) { configuration.label }
    }

    private struct HoverHighlight<Label: View>: View {
        let pressed: Bool
        @ViewBuilder let label: Label
        @State private var hovering = false
        var body: some View {
            label
                .background(Color.primary.opacity(pressed ? 0.12 : hovering ? 0.07 : 0), in: .capsule)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

/// New Folder, in the same form language as the item and Send forms.
/// Renames a folder: its last part ("Servers" in Work/Servers); its subfolders move with it.
struct RenameFolderSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let path: String
    @State private var name = ""
    @State private var saving = false
    @FocusState private var focused: Bool

    private var current: String { path.split(separator: "/").last.map(String.init) ?? path }
    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    private var hasSubfolders: Bool { model.visibleFolders.contains { $0.name.hasPrefix(path + "/") } }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                FormHeader(symbol: "folder", title: "Rename Folder", subtitle: "“\(path)”")
                FormCard {
                    FormField(label: "Name", note: hasSubfolders ? "Its subfolders move with it." : nil) {
                        TextField("Name", text: $name, prompt: Text(verbatim: current))
                            .textFieldStyle(SoftFieldStyle())
                            .focused($focused)
                            .onSubmit(save)
                    }
                }
            }
            .padding(20)
            FormFooter(action: "Rename", busy: saving, disabled: trimmed.isEmpty || trimmed == current || trimmed.contains("/"),
                       cancel: { dismiss() }, submit: save)
        }
        .frame(width: 440)
        .background(Color.windowBase)
        .onAppear { name = current; focused = true }
    }

    private func save() {
        guard !trimmed.isEmpty, trimmed != current, !trimmed.contains("/"), !saving else { return }
        saving = true
        Task {
            if await model.renameFolder(path, to: trimmed) { dismiss() }
            saving = false
        }
    }
}

struct NewFolderSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// The folder it goes inside (a path), or nil for the top level.
    var parent: String?
    @State private var name = ""
    @State private var accountId: String?
    @State private var saving = false
    @FocusState private var focused: Bool

    private var destinationSessions: [AccountSession] { model.sessions.filter { model.folderContextAccountIDs?.contains($0.id) ?? true } }
    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    /// The whole path to create: the parent's, then what was typed.
    private var fullName: String { parent.map { $0 + "/" + trimmed } ?? trimmed }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                if let parent {
                    FormHeader(symbol: "folder.badge.plus", title: "New Subfolder", subtitle: "Inside “\(parent)”.")
                } else {
                    FormHeader(symbol: "folder.badge.plus", title: "New Folder", subtitle: "Group items; folders can nest.")
                }
                FormCard {
                    if destinationSessions.count > 1 {
                        FormField(label: "Account") {
                            SoftMenu(options: [(nil, String(localized: "Choose an account…"))] + destinationSessions.map { (String?.some($0.id), $0.account.email) }, selection: $accountId,
                                     accessibilityLabel: "Account")
                        }
                    }
                    FormField(label: "Name", note: parent == nil ? "Use / to nest, e.g. Work/Servers." : nil) {
                        TextField("Name", text: $name, prompt: parent == nil ? Text("e.g. Work/Servers") : Text("e.g. Servers"))
                            .textFieldStyle(SoftFieldStyle())
                            .focused($focused)
                            .onSubmit(create)
                    }
                }
            }
            .padding(20)
            FormFooter(action: "Create", busy: saving, disabled: trimmed.isEmpty || accountId == nil, cancel: { dismiss() }, submit: create)
        }
        .frame(width: 440)
        .background(Color.windowBase)
        .onAppear {
            if let ids = model.folderContextAccountIDs { accountId = ids.count == 1 ? ids.first : nil }
            else { accountId = parent.flatMap { path in
                model.sessions.first { $0.folders.contains { $0.name == path || $0.name.hasPrefix(path + "/") } }?.id
            } ?? model.defaultAccountId }
            focused = true
        }
    }

    private func create() {
        guard !trimmed.isEmpty, accountId != nil, !saving else { return }
        saving = true
        Task {
            if await model.createFolder(name: fullName, accountId: accountId) != nil { dismiss() }
            saving = false
        }
    }
}

/// The vault picker (from the vault chip): All vaults, then each vault with its icon, item count and a checkbox; "Only" on hover
/// shows just that one. Checks animate in and out; the popover stays open so several can be picked.
struct VaultSwitcherPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            VaultPickerRow(title: String(localized: "All vaults"), symbol: "square.stack.3d.up", count: model.vaultCount(nil),
                           checked: model.vaultFilter == .all, radio: true) {
                withAnimation(.snappy(duration: 0.25)) { model.vaultFilter = .all }
            }
            Divider().padding(.vertical, 4).padding(.horizontal, 8)
            VaultPickerRow(title: String(localized: "My vault"), symbol: "person", count: model.vaultCount(AppModel.VaultFilter.personalKey),
                           checked: model.vaultShown(AppModel.VaultFilter.personalKey),
                           only: { withAnimation(.snappy(duration: 0.25)) { model.showOnlyVault(AppModel.VaultFilter.personalKey) } }) {
                withAnimation(.snappy(duration: 0.25)) { model.toggleVault(AppModel.VaultFilter.personalKey) }
            }
            ForEach(model.visibleOrganizations) { org in
                VaultPickerRow(title: org.name, symbol: "building.2", count: model.vaultCount(org.id), checked: model.vaultShown(org.id),
                               only: { withAnimation(.snappy(duration: 0.25)) { model.showOnlyVault(org.id) } }) {
                    withAnimation(.snappy(duration: 0.25)) { model.toggleVault(org.id) }
                }
            }
            Text("Check several to see them together.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 2)
        }
        .padding(6)
        .frame(width: 280)
    }
}

/// One vault in the picker. The whole row toggles; the check is a filled circle that pops in.
private struct VaultPickerRow: View {
    let title: String
    let symbol: String
    let count: Int
    let checked: Bool
    /// All vaults: a radio (filled when every vault shows), not a checkbox.
    var radio = false
    var only: (() -> Void)?
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.reduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 7, style: .continuous))
                Text(verbatim: title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer(minLength: 6)
                if let only, hovering, !radio {
                    Button("Only", action: only)
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 7).frame(height: 20)
                        .background(Color.primary.opacity(0.08), in: .capsule)
                        .help(Text("Show only this vault"))
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
                Text(count, format: .number).font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(.tertiary)
                Image(systemName: checked ? (radio ? "largecircle.fill.circle" : "checkmark.circle.fill") : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(checked ? Color.primary : Color.secondary.opacity(0.6))
                    .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
            }
            .padding(.horizontal, 8).frame(height: 36)
            .background(Color.primary.opacity(hovering ? 0.06 : 0), in: .rect(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

/// My vault and each shared vault as checkable menu items (the filter menu); a click shows or hides one.
struct VaultToggles: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        toggle(AppModel.VaultFilter.personalKey, String(localized: "My vault"))
        ForEach(model.visibleOrganizations) { org in toggle(org.id, org.name) }
    }

    private func toggle(_ key: String, _ title: String) -> some View {
        Toggle(isOn: Binding(get: { model.vaultShown(key) },
                             set: { _ in withAnimation(.snappy(duration: 0.25)) { model.toggleVault(key) } })) {
            Text(verbatim: title)
        }
    }
}

/// When the item was made and last edited, when its password last changed, and its earlier passwords.
struct ItemHistoryCard: View {
    @Environment(AppModel.self) private var model
    let item: VaultItem
    @State private var showingPasswords = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Item history").font(.system(size: 13, weight: .semibold))
            VStack(spacing: 8) {
                if let revised = item.revised { row("Last edited", revised) }
                if let created = item.created { row("Created", created) }
                if item.kind == .login, let since = item.passwordSince { row("Password updated", since) }
            }
            if !item.passwordHistory.isEmpty {
                Divider().opacity(0.6)
                Button { model.guarded(item) { showingPasswords = true } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                        Text("Password history")
                        Spacer()
                        Text(item.passwordHistory.count, format: .number).foregroundStyle(.secondary).monospacedDigit()
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                    }
                    .font(.system(size: 13))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.panel, in: .rect(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.panelEdge))
        .sheet(isPresented: $showingPasswords) { PasswordHistorySheet(item: item) }
    }

    /// "Tue, 6 Oct 2026 at 22:50:12", and under it how long ago (kept fresh).
    private func row(_ label: LocalizedStringKey, _ date: Date) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 1) {
                Text(date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute().second()))
                    .monospacedDigit()
                    .textSelection(.enabled)
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(Self.ago(date, now: context.date)).font(.system(size: 11)).foregroundStyle(.tertiary)
                }
            }
            .help(Text(date.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute().second().timeZone())))
        }
        .font(.system(size: 12))
    }

    private static func ago(_ date: Date, now: Date) -> String {
        now.timeIntervalSince(date) < 60 ? String(localized: "Just now") : date.formatted(.relative(presentation: .named, unitsStyle: .wide))
    }
}

/// The passwords an item had before, newest first: hidden until revealed (one at a time or all), then coloured
/// like the generator's, each a click from the clipboard.
struct PasswordHistorySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: VaultItem
    @State private var revealed: Set<Int> = []

    private var entries: [VaultItem.PastPassword] {
        item.passwordHistory.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Password history").font(.system(size: 17, weight: .semibold))
                    Text(verbatim: item.name).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button(revealed.count == entries.count ? "Hide All" : "Reveal All") {
                    withAnimation(.snappy(duration: 0.2)) {
                        revealed = revealed.count == entries.count ? [] : Set(entries.indices)
                    }
                }
                .buttonStyle(.appSecondarySmall)
            }
            .padding(20)

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(Array(entries.enumerated()), id: \.offset) { index, past in
                        entry(index, past)
                    }
                }
                .padding(.horizontal, 20)
            }
            .thinScroller()
            .frame(maxHeight: 360)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text("Kept by the server when a password is changed: the last five.")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                Spacer()
                Button("Close") { dismiss() }
                    .buttonStyle(.appSecondary)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(20)
        }
        .frame(width: 460)
    }

    private func entry(_ index: Int, _ past: VaultItem.PastPassword) -> some View {
        let shown = revealed.contains(index)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Group {
                    if shown {
                        ColoredSecret(value: past.password).foregroundStyle(.primary)
                    } else {
                        Text(verbatim: String(repeating: "•", count: 14)).foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 14, design: .monospaced))
                .lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
                .contentTransition(.opacity)
                if let date = past.date {
                    Text("Replaced \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button {
                withAnimation(.snappy(duration: 0.2)) { if shown { revealed.remove(index) } else { revealed.insert(index) } }
            } label: {
                Image(systemName: shown ? "eye.slash" : "eye").frame(width: 26, height: 26).contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .help(shown ? Text("Hide") : Text("Reveal"))
            Button { model.copy(past.password, label: String(localized: "Password")) } label: {
                Image(systemName: "doc.on.doc").frame(width: 26, height: 26).contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .help(Text("Copy"))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
    }
}

/// "Ask for master password": the item's secrets wait for the master password (or Touch ID).
private struct RepromptSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: AppModel.RepromptRequest
    @State private var password = ""
    @State private var wrong = false
    /// Asks the password field to take the keyboard. A plain flag, because a FocusState that no view is
    /// attached to with `.focused(_:)` ignores every write, so the request never reached the field.
    @State private var focused = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                FormHeader(symbol: "lock.shield", title: "Confirm it's you",
                           subtitle: "“\(request.item.name)” asks for your master password.")
                FormCard {
                    PasswordField(title: "Master password", text: $password, prompt: "Master password",
                                  isFocused: $focused, onSubmit: submit)
                    if wrong {
                        Label("That's not your master password.", systemImage: "exclamationmark.circle.fill")
                            .font(.system(size: 12)).foregroundStyle(.red)
                    }
                    if AccountStore.isTouchIDEnabled(request.item.accountId) {
                        let method = AccountStore.quickUnlockMethod(request.item.accountId) ?? .touchID
                        Button { Task { await touchID() } } label: { Label("Use \(method.name)", systemImage: method.symbol) }
                            .buttonStyle(.appSecondary)
                    }
                }
            }
            .padding(20)
            FormFooter(action: "Continue", disabled: password.isEmpty, cancel: { dismiss() }, submit: submit)
        }
        .frame(width: 420)
        .background(Color.windowBase)
        .onAppear { focused = true }
    }

    private func submit() {
        guard !password.isEmpty else { return }
        if model.verifyMasterPassword(password, accountId: request.item.accountId) {
            model.passReprompt(request)
        } else {
            withAnimation(.snappy) { wrong = true }
            password = ""
        }
    }

    private func touchID() async {
        let keys = await AccountStore.unlockAllWithTouchID([request.item.accountId], reason: String(localized: "show this item"))
        if !keys.isEmpty { model.passReprompt(request) }
    }
}

/// "Are you trying to sign in?": another device asks to sign in with this Mac's approval.
private struct SignInApprovalSheet: View {
    @Environment(AppModel.self) private var model
    let prompt: AppModel.SignInPrompt
    @State private var busy = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                FormHeader(symbol: "person.badge.key", title: "Are you trying to sign in?",
                           subtitle: "A device wants to sign in to \(prompt.email) without the master password.")
                FormCard {
                    LabeledContent("Device") { Text(verbatim: prompt.request.deviceType).foregroundStyle(.secondary) }
                    LabeledContent("IP address") { Text(verbatim: prompt.request.ipAddress).foregroundStyle(.secondary) }
                    if let created = prompt.request.created.flatMap(VaultDecoder.date) {
                        LabeledContent("Asked") { Text(created, format: .relative(presentation: .named)).foregroundStyle(.secondary) }
                    }
                    FormField(label: "Fingerprint phrase", note: "Approve only if it matches the phrase on the other device.") {
                        Text(verbatim: prompt.fingerprint.joined(separator: "-"))
                            .font(.system(size: 15, weight: .semibold, design: .monospaced)).foregroundStyle(.primary)
                            .textSelection(.enabled)
                    }
                }
                .font(.system(size: 13))
            }
            .padding(20)
            HStack(spacing: 10) {
                Spacer()
                Button("Deny") { answer(false) }.buttonStyle(.appSecondary).keyboardShortcut(.cancelAction)
                Button {
                    answer(true)
                } label: {
                    HStack(spacing: 6) { if busy { ProgressView().controlSize(.small).tint(.white) }; Text("Approve") }
                }
                .buttonStyle(.appPrimary)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(alignment: .top) { Divider().opacity(0.5) }
        }
        .frame(width: 460)
        .background(Color.windowBase)
        .interactiveDismissDisabled()
    }

    private func answer(_ approve: Bool) {
        busy = true
        Task { await model.answerSignIn(prompt, approve: approve) }
    }
}

/// A sidebar row's label with its icon in the text's quiet secondary colour (the sidebar would tint it brand blue).
struct SidebarLabel: View {
    let title: Text
    let symbol: String
    /// The row's own selection: its icon bounces when it becomes the selected one.
    var tag: SidebarSelection?
    /// A count at the end of the row that rolls to its new value (hidden at 0, like a badge).
    var count: Int?

    @Environment(\.sidebarCurrent) private var current
    @State private var pulse = 0

    init(_ title: LocalizedStringKey, symbol: String, tag: SidebarSelection? = nil, count: Int? = nil) {
        self.title = Text(title); self.symbol = symbol; self.tag = tag; self.count = count
    }
    /// User data (folder and collection names), shown as is.
    init<S: StringProtocol>(verbatim title: S, symbol: String, tag: SidebarSelection? = nil, count: Int? = nil) {
        self.title = Text(title); self.symbol = symbol; self.tag = tag; self.count = count
    }

    private var selected: Bool { tag != nil && tag == current }

    var body: some View {
        Label {
            HStack(spacing: 6) {
                title
                Spacer(minLength: 4)
                if let count, count > 0 {
                    Text(count, format: .number)
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText(value: Double(count)))
                        .transition(.opacity.combined(with: .scale(scale: 0.6)))
                }
            }
            .animation(.snappy(duration: 0.3), value: count)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.secondary)
                .symbolEffect(.bounce.down, options: .speed(1.4), value: pulse)
        }
        .onChange(of: selected) { _, now in if now { pulse += 1 } }
        // Something landed here (trashed, archived, starred…): a jump of one or two, not a whole sync arriving.
        .onChange(of: count ?? 0) { old, new in if new > old, new - old <= 2, old > 0 || new == 1 { pulse += 1 } }
    }
}

extension EnvironmentValues {
    /// The sidebar's selection, for its rows (their icons answer being picked).
    @Entry var sidebarCurrent: SidebarSelection?
}

/// A toolbar icon that answers its click with its own motion: the star bounces as it fills, the archive box bounces
/// down as if something dropped in, the pencil wiggles, the trash bounces; a changed symbol morphs into the new one.
/// (Reduce Motion: the symbols only swap.)
struct ToolbarSymbolButton: View {
    enum Effect { case none, bounce, bounceDown, wiggle, wiggleBack }

    let symbol: String
    let label: LocalizedStringKey
    var effect: Effect = .none
    let action: () -> Void
    @State private var taps = 0

    var body: some View {
        Button {
            taps += 1
            action()
        } label: {
            animated(Image(systemName: symbol).font(.system(size: 13, weight: .medium)))
                .contentTransition(.symbolEffect(.replace.magic(fallback: .downUp.byLayer))) // star ↔ star.fill, eye ↔ eye.slash
                .frame(width: 30, height: 26).contentShape(.rect)
        }
        .buttonStyle(HeaderIconStyle())
        .accessibilityLabel(Text(label))
    }

    @ViewBuilder private func animated(_ image: some View) -> some View {
        switch effect {
        case .none: image
        case .bounce: image.symbolEffect(.bounce, options: .speed(1.2), value: taps)
        case .bounceDown: image.symbolEffect(.bounce.down, options: .speed(1.2), value: taps)
        case .wiggle: image.symbolEffect(.wiggle, value: taps)
        case .wiggleBack: image.symbolEffect(.wiggle.backward, value: taps)
        }
    }
}

/// At the top of the Trash: when its items are deleted for good, which depends on the server.
private struct TrashNotice: View {
    @Environment(AppModel.self) private var model
    let items: [VaultItem]

    var body: some View {
        let cloud = items.contains { model.isCloud($0.accountId) }
        let own = items.contains { !model.isCloud($0.accountId) }
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "clock.badge.exclamationmark")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.orange)
            Group {
                if cloud && own {
                    Text("Bitwarden deletes items for good \(AppModel.cloudTrashDays) days after they go to the Trash. Your own server keeps them until you delete them, unless its admin set it to empty the Trash.")
                } else if cloud {
                    Text("Bitwarden deletes items for good \(AppModel.cloudTrashDays) days after they go to the Trash.")
                } else {
                    Text("Items stay here until you delete them, unless your server's admin set it to empty the Trash after a while.")
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.primary.opacity(0.85))
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.1), in: .rect(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.22)))
        .padding(.horizontal, 6)
    }
}

/// "Deleted in 12 days" on a trashed item, orange in its last three days.
private struct PurgeChip: View {
    let date: Date

    var body: some View {
        let days = max(0, Int((date.timeIntervalSinceNow / 86_400).rounded(.up))) // a day and a bit left reads "2 days"
        let soon = days <= 3
        HStack(spacing: 3) {
            Image(systemName: "clock").font(.system(size: 9, weight: .bold))
            Text(days == 0 ? "Deleted today" : "Deleted in ^[\(days) day](inflect: true)")
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(soon ? Color.orange : .secondary)
        .padding(.horizontal, 6).frame(height: 17)
        .background((soon ? Color.orange : Color.primary).opacity(soon ? 0.14 : 0.07), in: .capsule)
        .help(Text(date.formatted(date: .complete, time: .shortened)))
    }
}

/// AppKit recomputes row emphasis on focus, reuse and appearance changes. Keep observing it
/// for the lifetime of each visible sidebar row instead of applying a one-time override.
struct SidebarCalmSelection: NSViewRepresentable {
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) { view.apply() }
    static func dismantleNSView(_ view: Finder, coordinator: ()) { view.stop() }

    final class Finder: NSView {
        /// The compact sidebar row height and the gap kept between neighbouring rows.
        static let pillHeight: CGFloat = 28
        static let pillGap: CGFloat = 6

        private struct RowState {
            let emphasis: NSKeyValueObservation
            let trackingArea: NSTrackingArea
            let tracker: HoverTracker
        }

        private final class HoverTracker: NSResponder {
            weak var row: NSTableRowView?
            weak var outline: NSOutlineView?
            private let hoverLayer = CALayer()
            private var hovering = false

            init(row: NSTableRowView, outline: NSOutlineView) {
                self.row = row
                self.outline = outline
                super.init()
                row.wantsLayer = true
                hoverLayer.cornerRadius = 8
                hoverLayer.cornerCurve = .continuous
                row.layer?.insertSublayer(hoverLayer, at: 0)
            }

            required init?(coder: NSCoder) {
                fatalError("HoverTracker is created in code")
            }

            override func mouseEntered(with event: NSEvent) {
                hovering = true
                apply()
            }

            override func mouseExited(with event: NSEvent) {
                hovering = false
                apply()
            }

            /// A quiet neutral selection that follows the sidebar material instead of looking like a white card.
            private static let selectedFill = NSColor(name: nil) { a in
                a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.075)
            }
            private static let hoverFill = NSColor(name: nil) { a in
                a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor.white.withAlphaComponent(0.06) : NSColor.black.withAlphaComponent(0.04)
            }

            func apply() {
                guard let row, let outline else { return }
                let index = outline.row(for: row)
                let selected = index >= 0 && outline.selectedRowIndexes.contains(index)
                let fullRow = outline.visibleRect.insetBy(dx: 10, dy: 0)
                let localRow = row.convert(fullRow, from: outline)
                // The pill is `Self.pillHeight` tall and centred in its row; the row's spare height is the gap.
                let height = min(Finder.pillHeight, row.bounds.height)
                hoverLayer.frame = CGRect(x: localRow.minX, y: (row.bounds.height - height) / 2,
                                          width: localRow.width, height: height)
                row.effectiveAppearance.performAsCurrentDrawingAppearance {
                    let dark = row.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    hoverLayer.backgroundColor = selected
                        ? Self.selectedFill.cgColor
                        : hovering ? Self.hoverFill.cgColor : NSColor.clear.cgColor
                    hoverLayer.shadowOpacity = selected ? (dark ? 0.12 : 0.04) : 0
                }
                hoverLayer.shadowColor = NSColor.black.cgColor
                hoverLayer.shadowRadius = 4
                hoverLayer.shadowOffset = CGSize(width: 0, height: -2)
                row.isSelected = selected
                if row.isEmphasized { row.isEmphasized = false }
            }

            func detach() {
                hoverLayer.removeFromSuperlayer()
            }
        }

        private var notifications: [NSObjectProtocol] = []
        private var rows: [ObjectIdentifier: RowState] = [:]

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            let names: [Notification.Name] = [
                NSOutlineView.selectionDidChangeNotification,
                NSOutlineView.itemDidExpandNotification,
                NSOutlineView.itemDidCollapseNotification,
                NSView.boundsDidChangeNotification,
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
            ]
            notifications = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.apply()
                }
            }
            apply()
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        override func layout() { super.layout(); apply() }
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            apply()
        }

        func apply() {
            guard let root = window?.contentView else { return }
            var visible: Set<ObjectIdentifier> = []
            for outline in Self.outlines(in: root) where outline.style == .sourceList {
                outline.refusesFirstResponder = false
                outline.selectionHighlightStyle = .none
                outline.rowHeight = 21
                // SwiftUI sizes each cell at 36 pt; the spacing tops it up so a row is pill + gap tall.
                outline.intercellSpacing = NSSize(width: outline.intercellSpacing.width,
                                                  height: Self.pillHeight + Self.pillGap - 36)
                for index in 0..<outline.numberOfRows {
                    guard let row = outline.rowView(atRow: index, makeIfNecessary: false) else { continue }
                    let id = ObjectIdentifier(row)
                    visible.insert(id)
                    if rows[id] == nil {
                        let emphasis = row.observe(\.isEmphasized, options: [.new]) { row, _ in
                            // Setting false emits a second observation; the guard ends that recursion.
                            if row.isEmphasized { row.isEmphasized = false }
                        }
                        let tracker = HoverTracker(row: row, outline: outline)
                        let trackingArea = NSTrackingArea(rect: .zero,
                                                          options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                                          owner: tracker,
                                                          userInfo: nil)
                        row.addTrackingArea(trackingArea)
                        rows[id] = RowState(emphasis: emphasis, trackingArea: trackingArea, tracker: tracker)
                    }
                    rows[id]?.tracker.apply()
                }
            }
            let stale = rows.filter { !visible.contains($0.key) }
            for (id, state) in stale {
                state.tracker.detach()
                state.tracker.row?.removeTrackingArea(state.trackingArea)
                rows.removeValue(forKey: id)
            }
        }

        func stop() {
            notifications.forEach(NotificationCenter.default.removeObserver)
            notifications.removeAll()
            for state in rows.values {
                state.tracker.detach()
                state.tracker.row?.removeTrackingArea(state.trackingArea)
            }
            rows.removeAll()
        }

        private static func outlines(in view: NSView) -> [NSOutlineView] {
            (view as? NSOutlineView).map { [$0] } ?? view.subviews.flatMap(outlines)
        }
    }
}

/// API-key navigation for the vault window: following a request to show a key, hiding Secrets and Access when the
/// feature is turned off, and the guide and helper sheets.
private struct APIKeyNavigation: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var section: SidebarSelection
    @Binding var query: String
    @Binding var depth: Int
    let compact: Bool
    let hideIfIdle: () -> Void

    func body(content: Content) -> some View {
        @Bindable var model = model
        return content
            .onChange(of: model.showsAPIKeyTools) { _, visible in
                if !visible { hideIfIdle() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { _ in hideIfIdle() }
            .onChange(of: model.newItemForm == nil) { _, closed in if closed { hideIfIdle() } }
            .onChange(of: model.toolLaunchReference == nil) { _, closed in if closed { hideIfIdle() } }
            .onChange(of: model.showingToolGuide) { _, showing in if !showing { hideIfIdle() } }
            .onChange(of: model.requestedVaultItem) { _, destination in
                guard let destination else { return }
                guard let item = model.items.first(where: { $0.accountId == destination.accountID && $0.id == destination.itemID }),
                      model.isUnlocked(destination.accountID), !item.isDeleted, !item.isArchived else {
                    model.requestedVaultItem = nil
                    model.flash(String(localized: "This key is no longer available. Unlock its account and try again."))
                    return
                }
                model.accountFocus = destination.accountID
                model.clearSearchFilters()
                query = ""
                let target = SidebarSelection.section(item.isAPIKey && model.showsAPIKeyTools ? .apiKeys : .all)
                let changesSection = section != target
                section = target
                model.selectedID = item.id
                if !changesSection {
                    if compact { depth = 2 }
                    model.requestedVaultItem = nil
                }
            }
            .sheet(isPresented: $model.showingToolGuide) { ToolSetupGuide().environment(model) }
            .sheet(isPresented: $model.showingHelperSetup) { TerminalHelperSetup().environment(model) }
    }
}

/// Another account in focus: an open folder it doesn't have isn't in the sidebar any more, so go back to All Items.
/// Import and export sheets, and the import another app sent while the vault was locked.
private struct TransferSheets: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .sheet(item: $model.transfer) { transfer in
                switch transfer {
                case .export(let accountId): ExportSheet(initialAccount: accountId)
                case .importFile(let url): ImportSheet(initialFile: url)
                case .importPreview(_, let sourceName, let preview): ImportSheet(initialPreview: preview, sourceName: sourceName)
                }
            }
            .onAppear { model.presentPendingCredentialExchangeIfReady() }
            .onChange(of: model.sessions.count) { _, _ in model.presentPendingCredentialExchangeIfReady() }
    }
}

private struct FolderFocusReset: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var section: SidebarSelection

    func body(content: Content) -> some View {
        content.onChange(of: model.focusedAccountID) {
            guard case .folder(let open) = section,
                  !FolderScope.containsPath(open, in: model.visibleFolders) else { return }
            section = .section(.all)
        }
    }
}

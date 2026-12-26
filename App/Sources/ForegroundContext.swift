import AppKit
import SwiftUI

/// Where the user was when they called the palette or opened the menu bar panel: the app, and, when they have
/// turned it on, the site of a browser's front tab. The palette and the panel put that site's (or app's) logins first.
struct ForegroundContext: Equatable {
    let app: String
    let bundleID: String
    let pid: pid_t
    /// The front tab's host, once the browser has answered (nil for other apps, or if the user declined).
    var host: String?
    /// The front tab's full address. Memory-only, and available under the same opt-in browser permission as `host`.
    var pageURL: URL?
    /// The window's title, when an auto-type rule needs it and the helper has answered. Memory-only.
    var title: String?
    /// The helper has been asked for the title and hasn't answered yet.
    var titlePending = false

    var isBrowser: Bool { Self.browsers[bundleID] != nil }

    /// Any browser, listed below or not, and websites installed as apps. Apps that open web links count, except terminals
    /// (iTerm2), which open ssh:// links too.
    @MainActor var showsWebPages: Bool {
        if isBrowser || bundleID.hasPrefix("com.apple.Safari.WebApp") { return true }
        if Self.browsers.keys.contains(where: { bundleID.hasPrefix($0 + ".app.") }) { return true }
        func opens(_ link: String) -> Bool {
            NSWorkspace.shared.urlsForApplications(toOpen: URL(string: link)!).contains { Bundle(url: $0)?.bundleIdentifier == bundleID }
        }
        return opens("https://example.com") && !opens("ssh://example.com")
    }

    /// Browsers whose front tab we can ask for, and how (see `pageURL`). Each needs its bundle ID in the
    /// `temporary-exception.apple-events` entitlement; macOS asks the user once per browser.
    static let browsers: [String: Kind] = [
        "com.apple.Safari": .safari, "com.apple.SafariTechnologyPreview": .safari,
        "com.google.Chrome": .chromium, "com.google.Chrome.beta": .chromium, "com.google.Chrome.canary": .chromium,
        "com.google.chrome.for.testing": .chromium,
        "com.brave.Browser": .chromium, "com.microsoft.edgemac": .chromium, "company.thebrowser.Browser": .chromium,
        "company.thebrowser.dia": .chromium, "com.vivaldi.Vivaldi": .chromium, "org.chromium.Chromium": .chromium,
        "com.operasoftware.Opera": .chromium, "net.imput.helium": .chromium,
    ]
    enum Kind { case safari, chromium }

    init(app: String, bundleID: String, pid: pid_t, host: String?, pageURL: URL? = nil) {
        self.app = app; self.bundleID = bundleID; self.pid = pid; self.host = host; self.pageURL = pageURL
    }

    init(_ app: NSRunningApplication) {
        self.app = app.localizedName ?? ""
        bundleID = app.bundleIdentifier ?? ""
        pid = app.processIdentifier
    }

    /// The front tab's address, asked over Apple Events off the main thread (the first time, macOS shows its
    /// permission prompt and this waits for the answer). nil when there's no window or the user said no.
    static func pageURL(bundleID: String) async -> URL? {
        guard let kind = browsers[bundleID] else { return nil }
        let source = switch kind {
        case .safari: "tell application id \"\(bundleID)\" to return URL of front document"
        case .chromium: "tell application id \"\(bundleID)\" to return URL of active tab of front window"
        }
        let text = await Task.detached(priority: .userInitiated) { () -> String? in
            var error: NSDictionary?
            return NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue
        }.value
        guard let text, let url = URL(string: text), ["http", "https"].contains(url.scheme ?? "") else { return nil }
        return url
    }

    /// The vault's items for this context: logins for the site (equivalent domains count), or for another app,
    /// items named after it ("Discord" in Discord).
    @MainActor func items(in model: AppModel) -> [VaultItem] {
        if let host {
            // Read both observable inputs on cache hits too. AppModel invalidates the offsets
            // on every items mutation, including account switches and lock.
            let items = model.items
            let equivalents = model.equivalentDomains
            if let cached = model.frontTabMatches, cached.host == host, cached.page == pageURL, cached.groups == equivalents.groups {
                return cached.indices.map { items[$0] }
            }
            let matches = equivalents.matcher(for: host, page: pageURL)
            var indices: [Int] = []
            for i in items.indices {
                let item = items[i]
                guard item.kind == .login, !item.isDeleted, !item.isArchived, matches(item) else { continue }
                indices.append(i)
                if indices.count == 6 { break }
            }
            model.frontTabMatches = (host, pageURL, equivalents.groups, indices)
            return indices.map { items[$0] }
        }
        guard !isBrowser, app.count >= 3 else { return [] }
        let name = app.lowercased()
        let compactName = name.replacingOccurrences(of: " ", with: "")
        return Array(model.items.lazy.filter { item in
            item.kind == .login && !item.isDeleted && !item.isArchived &&
                (item.name.lowercased().contains(name) || item.host?.lowercased().contains(compactName) == true)
        }.prefix(6))
    }

    /// What the palette and the panel call it: "github.com" for a page, else the app's name.
    var label: String { host ?? app }
}

extension AppModel {
    /// Remembers the app the user was last in (anything but us), so the palette and the panel know where they
    /// were called from even after Triwarden comes forward.
    func trackForegroundApps() {
        lastOtherApp = NSWorkspace.shared.frontmostApplication.flatMap { $0 == .current ? nil : $0 }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                                                          queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app != .current else { return }
            MainActor.assumeIsolated { self?.lastOtherApp = app }
        }
    }

    /// Notes where the user is (the front app, or the last one before Triwarden). A browser's front tab is
    /// asked only after the person turns on matching. Call it before Triwarden takes focus.
    func captureForeground() {
        guard !foregroundPinned else { return }
        let front = NSWorkspace.shared.frontmostApplication
        guard let app = (front == .current ? lastOtherApp : front), !app.isTerminated else { foreground = nil; return }
        // The same browser process may now be showing a different site. Never offer or
        // automatically type the previous tab's login while this read is outstanding.
        foreground = ForegroundContext(app)
        readFrontTab()
    }

    /// Turns front-tab matching on or off. On asks the browser already in front; off forgets the address and
    /// keeps the reminder from coming back.
    func setMatchFrontTab(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Pref.matchFrontTab)
        if on {
            readFrontTab()
        } else {
            UserDefaults.standard.set(true, forKey: Pref.matchFrontTabDismissed)
            frontTabRead?.cancel()
            foreground?.host = nil
            foreground?.pageURL = nil
        }
    }

    func dismissFrontTabPrompt() {
        UserDefaults.standard.set(true, forKey: Pref.matchFrontTabDismissed)
    }

    /// The front tab's host, when matching is on. This is the call that makes macOS show its Automation prompt.
    private func readFrontTab() {
        frontTabRead?.cancel()
        frontTabRead = nil
        guard UserDefaults.standard.bool(forKey: Pref.matchFrontTab), let context = foreground, context.isBrowser else { return }
        frontTabRead = Task { [weak self] in
            let pageURL = await ForegroundContext.pageURL(bundleID: context.bundleID)
            let host = pageURL?.host()?.lowercased()
            guard !Task.isCancelled, let self, foreground?.pid == context.pid else { return }
            foreground?.pageURL = pageURL
            foreground?.host = host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
        }
    }

    /// The global "fill" shortcut: types the one login for the page or app you're in. With several (or none),
    /// or while locked, the palette opens instead, already showing them.
    func fillForeground() {
        guard isUnlocked else { openPalette(); return }
        captureForeground()
        readWindowTitle()
        let read = frontTabRead
        let titleRead = windowTitleRead
        Task {
            await titleRead?.value
            // Pressed again, or the palette opened meanwhile: that one has its own read.
            guard titleRead?.isCancelled != true else { return }
            if UserDefaults.standard.bool(forKey: Pref.matchFrontTab),
               let context = foreground, context.isBrowser, context.host == nil {
                // Wait (briefly) for the browser to say which page it's on.
                for _ in 0..<20 where foreground?.host == nil && foreground?.pid == context.pid {
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            guard read?.isCancelled != true, isUnlocked else { return }
            guard let context = foreground else { openPalette(); return }
            // A title is only a hint: a remote server can set a terminal's. Show which login it named, don't type it.
            guard titleMatches(in: context).isEmpty else { openPalette(); return }
            let logins = context.items(in: self).filter { $0.password != nil }
            guard logins.count == 1, let item = logins.first else { openPalette(); return }
            fillLogin(item, into: context)
        }
    }

    /// Types a login into the app (or page) it's for: username, Tab, password, and Return when `submit`.
    /// Without Accessibility for the helper yet, the password is copied instead.
    func fillLogin(_ item: VaultItem, into context: ForegroundContext, submit: Bool = false) {
        var steps: [AutoType.Step] = [item.username.map(AutoType.Step.text), item.username != nil && item.password != nil ? .tab : nil,
                                      item.password.map(AutoType.Step.text)].compactMap { $0 }
        guard !steps.isEmpty else { return }
        if submit { steps.append(.enter) }
        guarded(item) {
            self.autoType(steps, into: context, fallback: item.password.map { (value: $0, label: String(localized: "Password")) })
        }
    }

    /// Hands focus back to the app the palette was called from (after copying something for it).
    func returnToForeground() {
        guard let foreground, let app = NSRunningApplication(processIdentifier: foreground.pid) else { return }
        app.activate()
    }
}

/// Shown over a browser while front-tab matching is still off, so the Automation prompt is a choice.
struct FrontTabMatchPrompt: View {
    var horizontalPadding: CGFloat = 0
    @Environment(AppModel.self) private var model
    @AppStorage(Pref.matchFrontTab) private var enabled = false
    @AppStorage(Pref.matchFrontTabDismissed) private var dismissed = false

    private var appName: String? {
        guard model.isUnlocked, !enabled, !dismissed, let context = model.foreground, context.isBrowser else { return nil }
        return context.app
    }

    var body: some View {
        if let appName {
            VStack(alignment: .leading, spacing: 8) {
                Text("Match \(appName)'s front tab?")
                    .font(.system(size: 13, weight: .semibold))
                Text("Triwarden can read the address of \(appName)'s front tab so that site's logins come first. macOS will ask to let Triwarden control the browser. Automation can reach documents and perform actions; Triwarden only asks for the front tab's http or https address. It does not read the page or change the browser.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Turn On") { model.setMatchFrontTab(true) }
                        .buttonStyle(.appPrimarySmall)
                        .controlSize(.small)
                    Button("Not Now") { model.dismissFrontTabPrompt() }
                        .controlSize(.small)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, horizontalPadding == 0 ? 0 : 8)
        }
    }
}

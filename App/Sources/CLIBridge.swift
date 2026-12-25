import AppKit
import TriCrypto
import Foundation
import LocalAuthentication
import Observation
import SSHAgent
import UserNotifications
import VaultwardenAPI

/// Answers the `tw` command over a socket in the App Group container. Anything that reveals vault
/// data needs the vault unlocked plus an approval (Touch ID or the Mac password) naming the program.
@MainActor @Observable
final class CLIBridge {
    static var defaultSocket: URL {
        URL(fileURLWithPath: (try? UnixSocketLocation.plannedPath(kind: .cli))
            ?? UnixSocketLocation.connectPath(kind: .cli))
    }

    /// Where the bundled tool lives, for the install command.
    static var toolPath: String { Bundle.main.bundleURL.appending(path: "Contents/MacOS/tw").path }

    private(set) var isRunning = false
    /// A browser whose extension has reached us: when, and for Chromium the extension's id. It is what Settings › Browser
    /// shows as Connected (the app is sandboxed and cannot read the browsers' folders). Kept across launches.
    struct Seen: Codable, Equatable { var date: Date; var extensionID: String? }
    private(set) var seenBrowsers: [String: Seen] = {
        UserDefaults.standard.data(forKey: "browserSeen").flatMap { try? JSONDecoder().decode([String: Seen].self, from: $0) } ?? [:]
    }()

    private func noteBrowser(_ request: CLIRequest) {
        guard let id = request.browser, id.count < 120 else { return }
        let extensionID = request.origin.flatMap { $0.hasPrefix("chrome-extension://") ? String($0.dropFirst(19).dropLast()) : nil }
        // A minute is fine-grained enough for "last used", and keeps the defaults from being written on every request.
        if let seen = seenBrowsers[id], seen.extensionID == extensionID, Date.now.timeIntervalSince(seen.date) < 60 { return }
        seenBrowsers[id] = Seen(date: .now, extensionID: extensionID)
        UserDefaults.standard.set(try? JSONEncoder().encode(seenBrowsers), forKey: "browserSeen")
    }

    private(set) var lastError: String?
    private var server: FramedSocketServer?
    /// True when this instance bound the managed short socket (so stop() can drop the pointer).
    private var managesLocation = false
    private var approvedUntil: [String: Date] = [:]
    /// Sites whose one-time codes were approved for the browser extension a moment ago, so the code on the screen can
    /// roll over, and the fill that follows, without asking again. In memory only, per site, and dropped on lock.
    private var revealedSites: [String: Date] = [:]
    private static let revealSeconds: TimeInterval = 60
    /// When each login was last filled into a page, so the ones you use come first. In memory only, dropped on lock.
    private var lastFilled: [String: Date] = [:]
    /// Logins filled from a search, by site: submitting one is not a new login to save. In memory only, dropped on lock.
    private var filledFromSearch: [String: Set<String>] = [:]
    /// "Fill and remember" approvals waiting for the `remember` that follows the fill: login id and site. Used once.
    private var approvedRemember: (id: String, host: String, until: Date)?
    private weak var model: AppModel?
    /// Self-test hook: skip the Touch ID prompt.
    var approveOverride: ((String) -> Bool)?

    /// Logins the browser extension saw you submit, newest last. They wait in the bell, the menu bar panel and a
    /// banner for Save or Not Now; nothing is written until you answer. Kept in memory only and dropped on lock.
    private(set) var pendingSaves: [PendingLoginSave] = []
    /// Attempts (site + username + password) you said Not Now to. They stay quiet until the vault locks; a new password
    /// for the same login asks again.
    private var declinedSaves: Set<String> = []
    /// A save arrived since the vault window was last brought forward: bringing it forward opens the bell.
    var revealSavesOnActivate = false

    /// Runs while the command line or the browser extension is turned on.
    func refreshRunning() {
        let wanted = UserDefaults.standard.bool(forKey: Pref.cli) || UserDefaults.standard.bool(forKey: Pref.browser)
        // Mirror into the App Group so Safari/`tw` can tell "open the app" from "turn the setting on"
        // even after quit unlinks cli.sock.
        UserDefaults(suiteName: AccountStore.appGroup)?.set(wanted, forKey: BridgeStatus.wantedKey)
        if wanted { start() } else { stop() }
    }

    init(model: AppModel) { self.model = model }

    func start(at socket: URL? = nil) {
        guard server == nil else { return }
        let managed = socket == nil
        let url: URL
        if let socket {
            url = socket
        } else {
            do {
                url = URL(fileURLWithPath: try UnixSocketLocation.prepareBindPath(kind: .cli))
            } catch {
                lastError = Self.startError(error)
                return
            }
        }
        let server = FramedSocketServer(socketURL: url) { [weak self] request, peer in
            let response: CLIResponse
            if let decoded = try? JSONDecoder().decode(CLIRequest.self, from: request) {
                response = await self?.handle(decoded, peer: peer) ?? .failure("Triwarden is quitting.")
            } else {
                response = .failure("Unreadable request — is tw from the same version as the app?")
            }
            return (try? JSONEncoder().encode(response)) ?? Data()
        }
        do {
            try server.start()
            if managed {
                try UnixSocketLocation.publish(kind: .cli, socketPath: url.path)
            }
            self.server = server
            self.managesLocation = managed
            isRunning = true
            lastError = nil
        } catch {
            server.stop()
            lastError = Self.startError(error)
        }
    }

    private static func startError(_ error: Error) -> String {
        if case FramedSocketServer.Failure.pathTooLong = error {
            return String(localized: "Couldn't start the command-line bridge: \(UnixSocketLocation.pathTooLongMessage)")
        }
        if case UnixSocketLocation.Failure.pathTooLong = error {
            return String(localized: "Couldn't start the command-line bridge: \(UnixSocketLocation.pathTooLongMessage)")
        }
        return String(localized: "Couldn't start the command-line bridge: \(error.localizedDescription)")
    }

    func stop() {
        server?.stop()
        server = nil
        if managesLocation {
            UnixSocketLocation.unpublish(kind: .cli)
            managesLocation = false
        }
        isRunning = false
    }

    func reset() {
        approvedUntil = [:]
        revealedSites = [:]
        lastFilled = [:]
        filledFromSearch = [:]
        approvedRemember = nil
        LoginSaveNotifier.withdraw(pendingSaves.map(\.id))
        pendingSaves = []
        declinedSaves = []
        revealSavesOnActivate = false
    }

    // MARK: Saving from the browser

    typealias SaveDecision = LoginSaveDecision

    /// What a submitted login means for the vault (see `LoginSaveRules`).
    static func decide(host: String, username: String, password: String, currentPassword: String? = nil,
                       items: [VaultItem]) -> SaveDecision {
        LoginSaveRules.decide(host: host, username: username, password: password, currentPassword: currentPassword,
                              items: items)
    }

    /// Queues a submitted login for you to answer later, without taking the screen. Returns what happened.
    /// With `provider`, it is a "Sign in with" to remember: `password` is empty and `username` the provider's email.
    /// `currentPassword`: the old password, when the page was a change-password form.
    func queueSave(host: String, scheme: String, username: String, password: String, currentPassword: String? = nil,
                   provider: SignInProvider? = nil, items: [VaultItem]) -> String {
        let existing: (id: String, name: String)?
        let decision = provider.map { LoginSaveRules.decide(host: host, username: username, provider: $0, items: items) }
            ?? Self.decide(host: host, username: username, password: password, currentPassword: currentPassword, items: items)
        switch decision {
        case .unchanged: return "unchanged"
        case .ignore: return "ignored"
        case .add: existing = nil
        case .update(let id, let name): existing = (id, name)
        }
        let key = PendingLoginSave.key(host: host, username: username, provider: provider)
        // Not Now puts away that attempt only: the same login with a new password asks again.
        guard !declinedSaves.contains(key + "\u{0}" + password) else { return "skipped" }
        // One entry per site and username: a retry after a typo replaces the first attempt instead of piling up. The same
        // password under another username on the site is the same attempt with the username edited (offered when a
        // suggested password was used, then again on submit), so it replaces too.
        // With more than one unlocked account every prompt names the one Save writes to — captured here, used at
        // answer time, so what the card says is what happens. An update writes in the existing login's account, so
        // that account is the one named; a new login goes to the default account.
        let accounts = model?.sessions ?? []
        let accountID = (existing?.id).flatMap { id in items.first { $0.id == id }?.accountId }
            ?? (accounts.count > 1 ? model?.defaultAccountId : nil)
        let accountEmail = accountID.flatMap { id in accounts.first { $0.id == id }?.account.email }
        let replaced = pendingSaves.filter { $0.key == key || ($0.host == host && $0.password == password) }
        if let same = replaced.first(where: { $0.key == key }), same.password == password, same.existingID == existing?.id {
            return "pending"
        }
        pendingSaves.removeAll { old in replaced.contains { $0.id == old.id } }
        LoginSaveNotifier.withdraw(replaced.map(\.id))
        let pending = PendingLoginSave(host: host, scheme: scheme, username: username, password: password,
                                       existingID: existing?.id, existingName: existing?.name,
                                       accountID: accountID, accountEmail: accountEmail, provider: provider)
        pendingSaves.append(pending)
        if pendingSaves.count > Self.maxPendingSaves {
            let dropped = pendingSaves.prefix(pendingSaves.count - Self.maxPendingSaves)
            LoginSaveNotifier.withdraw(dropped.map(\.id))
            pendingSaves.removeFirst(dropped.count)
        }
        revealSavesOnActivate = true
        LoginSaveNotifier.post(pending)
        return "pending"
    }

    private static let maxPendingSaves = 8

    /// Save (or update) a waiting login, or put it away with Not Now. False when it couldn't be written.
    @discardableResult
    /// `accountID` sends a new login to another unlocked account than the one the prompt named.
    func answerSave(_ id: String, save: Bool, accountID: String? = nil) async -> Bool {
        guard let index = pendingSaves.firstIndex(where: { $0.id == id }) else { return false }
        let pending = pendingSaves.remove(at: index)
        LoginSaveNotifier.withdraw([pending.id])
        if pendingSaves.isEmpty { revealSavesOnActivate = false }
        guard save else {
            declinedSaves.insert(pending.key + "\u{0}" + pending.password)
            return true
        }
        guard let model, model.isUnlocked else { return false }
        let written: Bool
        // The login it would update may have gone since: then it is a new login after all.
        if let existingID = pending.existingID,
           model.items.contains(where: { $0.id == existingID && !$0.isDeleted && !$0.isArchived }) {
            // A "Sign in with" login gets the email it was missing; it has no password to replace.
            let edit = pending.provider == nil ? CipherEdit(password: pending.password) : CipherEdit(username: pending.username)
            written = await model.updateItem(existingID, edit: edit)
        } else {
            let name = pending.host.hasPrefix("www.") ? String(pending.host.dropFirst(4)) : pending.host
            var edit = CipherEdit(name: name, username: pending.username, password: pending.password,
                                  uri: "\(pending.scheme)://\(pending.host)")
            // A plain custom field, so every Bitwarden client shows it and an export keeps it.
            if let provider = pending.provider {
                edit.password = nil
                edit.customFields = [CustomField(name: SignInProvider.fieldName, value: provider.displayName, kind: .text)]
            }
            written = await model.createItem(.login, edit: edit, accountId: accountID ?? pending.accountID)
        }
        // Offline or refused: keep it in the bell to try again, unless the vault locked meanwhile.
        if !written, model.isUnlocked, !pendingSaves.contains(where: { $0.key == pending.key }) {
            pendingSaves.append(pending)
        }
        return written
    }

    private func handle(_ request: CLIRequest, peer: FramedSocketServer.Peer) async -> CLIResponse {
        guard let model else { return .failure("Triwarden is quitting.") }
        let browserCommand = request.command.isForBrowser
        if browserCommand { noteBrowser(request) }
        let enabled = UserDefaults.standard.bool(forKey: browserCommand ? Pref.browser : Pref.cli) || approveOverride != nil
        guard enabled else {
            return .failure(browserCommand ? "Turn on the browser extension in Triwarden › Settings › Browser."
                                           : "Turn on “Answer the tw command” in Triwarden › Settings › Developer.")
        }
        switch request.command {
        case .match:
            // Names, usernames and site icons only, for the page's site, and only for our own extension/host binaries.
            // The one-time codes shown on a code field are secrets like the ones `fill` returns: they wait for the same
            // approval, and a refusal still lists the logins, just without the digits.
            guard Self.isOwnBinary(peer) else { return .failure("Unknown client.") }
            let autoShow = UserDefaults.standard.bool(forKey: Pref.browserAutoShow)
            guard model.isUnlocked else {
                // Icon / shortcut set `foreground` and `reveal`. Background match (page load, OTP tick,
                // right-click rebuild) sets `silent`. An older `tw` may drop unknown keys, so `reveal`
                // (already on the wire for a clicked code field) is the fallback.
                if request.silent != true, request.foreground == true || request.reveal == true {
                    offerUnlock()
                }
                var locked = CLIResponse.failure(Self.locked, code: Self.lockedCode)
                locked.autoShow = autoShow // the setting is known even while the vault is locked
                return locked
            }
            guard let host = request.url.flatMap(URL.init(string:))?.host()?.lowercased() else {
                return .list([], autoShow: autoShow)
            }
            let matches = Self.logins(for: host, page: request.url.flatMap(URL.init(string:)), in: model.items, equivalents: model.equivalentDomains)
            // Codes are secrets: they only come when the person asked for them (the icon in the field, the shortcut),
            // never because a field was focused. One approval covers that site for a minute, so a code that rolls over
            // or the fill that follows does not ask again.
            var withCodes = false
            if request.codes == true, request.reveal == true, matches.contains(where: { $0.totp != nil && !$0.reprompt }) {
                if let until = revealedSites[host], until > .now {
                    withCodes = true
                } else if await approve(String(localized: "show one-time codes for \(host)"), peer: peer, browser: true, browserBundleID: request.browser) {
                    revealedSites[host] = .now.addingTimeInterval(Self.revealSeconds)
                    withCodes = true
                }
            }
            // Exact address first, then the logins filled most recently, then by name.
            let ordered = matches.sorted { a, b in
                let ea = a.hosts.contains(host), eb = b.hosts.contains(host)
                if ea != eb { return ea }
                let da = lastFilled[a.id] ?? .distantPast, db = lastFilled[b.id] ?? .distantPast
                if da != db { return da > db }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            var reply = CLIResponse.list(ordered.map {
                CLIResponse.Row(id: $0.id, name: $0.name, detail: $0.username ?? "", totpPeriod: $0.totp?.period,
                                icon: Self.iconPNG(for: $0, model: model),
                                code: withCodes && !$0.reprompt ? $0.totp?.code() : nil,
                                exact: $0.hosts.contains(host), passkey: $0.hasPasskey,
                                provider: $0.signInProvider?.rawValue)
            }, autoShow: autoShow)
            reply.canSearch = true
            return reply
        case .search:
            guard Self.isOwnBinary(peer) else { return .failure("Unknown client.") }
            guard model.isUnlocked else { return lockedFillOrCopy() }
            return .list(LoginSaveRules.search(request.query ?? "", withCode: request.codes == true, in: model.items).map {
                CLIResponse.Row(id: $0.id, name: $0.name, detail: $0.username ?? "", totpPeriod: $0.totp?.period,
                                icon: Self.iconPNG(for: $0, model: model))
            })
        case .remember:
            guard Self.isOwnBinary(peer) else { return .failure("Unknown client.") }
            guard model.isUnlocked else { return .failure(Self.locked, code: Self.lockedCode) }
            guard let url = request.url.flatMap(URL.init(string:)), let host = url.host()?.lowercased(),
                  let approved = approvedRemember, approved.id == request.query, approved.host == host, approved.until > .now else {
                return .failure(Self.denied)
            }
            approvedRemember = nil
            guard let item = model.items.first(where: { $0.id == approved.id && !$0.isDeleted && !$0.isArchived }) else {
                return .failure("That login is no longer in your vault.")
            }
            let site = "\(url.scheme ?? "https")://\(host)" + (url.port.map { ":\($0)" } ?? "")
            var edit = CipherEdit()
            // Already listed but set to Never, say: back to the default, which is what remembering asks for.
            edit.uris = item.websites.contains(site) ? item.websites : item.websites + [site]
            edit.uriMatches = item.uriMatches.filter { $0.key != site }
            return await model.updateItem(item.id, edit: edit)
                ? .success("remembered") : .failure("Couldn't add the site to “\(item.name)”.")
        case .fill:
            guard Self.isOwnBinary(peer) else { return .failure("Unknown client.") }
            guard model.isUnlocked else { return lockedFillOrCopy() }
            guard let item = model.items.first(where: { $0.id == request.query && !$0.isDeleted && !$0.isArchived }) else {
                return .failure("That login is no longer in your vault.")
            }
            let host = request.url.flatMap(URL.init(string:))?.host() ?? ""
            // Only fill a login on the site it belongs to, unless the person searched for it: then every fill is asked
            // about, naming the site, and no earlier approval covers it.
            let belongs = Self.logins(for: host.lowercased(), page: request.url.flatMap(URL.init(string:)), in: [item], equivalents: model.equivalentDomains).count == 1
            guard belongs || (request.anySite == true && !host.isEmpty) else { return .failure("“\(item.name)” isn't for \(host).") }
            // A code reveal a moment ago on this site covers the fill that follows, except for logins that ask for the
            // master password: those are never waved through.
            let revealed = !item.reprompt && (revealedSites[host.lowercased()].map { $0 > .now } ?? false)
            // Refused before Touch ID: there is nothing to fill, so nothing to approve.
            if item.password == nil, let provider = item.signInProvider {
                return .failure("“\(item.name)” signs in with \(provider.displayName): use that button on the page.")
            }
            if !belongs {
                let remember = request.remember == true
                let action = remember
                    ? String(localized: "fill “\(item.name)” on \(host) and add this site to the login")
                    : String(localized: "fill “\(item.name)” on \(host), a site it isn’t saved for")
                guard await approve(action, peer: peer, browser: true, browserBundleID: request.browser, once: true) else { return .failure(Self.denied) }
                filledFromSearch[host.lowercased(), default: []].insert(item.id)
                approvedRemember = remember ? (item.id, host.lowercased(), .now.addingTimeInterval(Self.revealSeconds)) : nil
            } else if !revealed {
                guard await approve(String(localized: "fill “\(item.name)” on \(host)"), peer: peer, browser: true, browserBundleID: request.browser) else { return .failure(Self.denied) }
            }
            lastFilled[item.id] = .now
            guard let totp = item.totp else { return .credentials(username: item.username, password: item.password, totp: nil) }
            let fresh = await Self.freshCode(totp)
            // Same approval as the fill. Settings › Browser copies the code so the next page can paste it
            // without a second Touch ID. The extension sends copyTotp:false when it filled an OTP field;
            // a missing flag (older content script) still copies — otherwise the setting does nothing.
            var copied = false
            if UserDefaults.standard.bool(forKey: Pref.browserCopyTotpAfterFill), request.copyTotp != false {
                model.copy(fresh.code, label: String(localized: "Code"))
                copied = true
            }
            return .credentials(username: item.username, password: item.password, totp: fresh.code,
                                totpRemaining: fresh.remaining, totpPeriod: totp.period,
                                totpCopied: copied ? true : nil)
        case .copy:
            guard Self.isOwnBinary(peer) else { return .failure("Unknown client.") }
            guard model.isUnlocked else { return lockedFillOrCopy() }
            guard let item = model.items.first(where: { $0.id == request.query && !$0.isDeleted && !$0.isArchived }) else {
                return .failure("That login is no longer in your vault.")
            }
            let host = request.url.flatMap(URL.init(string:))?.host() ?? ""
            guard Self.logins(for: host.lowercased(), page: request.url.flatMap(URL.init(string:)), in: [item], equivalents: model.equivalentDomains).count == 1 else { return .failure("“\(item.name)” isn't for \(host).") }
            let field = (request.field ?? "password").lowercased()
            guard ["username", "password", "totp"].contains(field) else { return .failure("Unsupported request.") }
            guard Self.value(field, of: item) != nil else {
                return .failure("“\(item.name)” has no \(field == "totp" ? "one-time code" : field).")
            }
            // A login that asks for the master password is not copied from a browser menu.
            guard !item.reprompt || field == "username" else { return .failure("“\(item.name)” asks for your master password; open it in Triwarden.") }
            let what = field == "totp" ? String(localized: "the one-time code") : field
            guard await approve(String(localized: "copy \(what) of “\(item.name)”"), peer: peer, browser: true, browserBundleID: request.browser) else {
                return .failure(Self.denied)
            }
            lastFilled[item.id] = .now
            switch field {
            case "username": model.copy(item.username ?? "", label: String(localized: "Username"))
            case "totp": if let totp = item.totp { model.copy(totp.code(), label: String(localized: "Code")) }
            default: model.copy(item.password ?? "", label: String(localized: "Password"))
            }
            return .success("copied")
        case .save:
            guard Self.isOwnBinary(peer) else { return .failure("Unknown client.") }
            guard model.isUnlocked else { return .failure(Self.locked) }
            guard let url = request.url.flatMap(URL.init(string:)), let host = url.host()?.lowercased() else {
                return .failure("Nothing to save.")
            }
            let username = (request.username ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // "Sign in with": only a provider on our own list. An account name that is not email-shaped (the page chose
            // it) is dropped, not the save: the sign-in method is still worth remembering.
            if let raw = request.provider {
                guard let provider = SignInProvider(rawValue: raw), request.password == nil else { return .failure("Nothing to save.") }
                let email = SignInProvider.isEmail(username) ? username : ""
                return .success(queueSave(host: host, scheme: url.scheme ?? "https", username: email, password: "",
                                          provider: provider, items: model.items))
            }
            guard let password = request.password, !password.isEmpty else { return .failure("Nothing to save.") }
            // Filled from a search a moment ago, by choice without adding the site: not a new login.
            if let ids = filledFromSearch[host], model.items.contains(where: {
                ids.contains($0.id) && $0.password == password
                    && (username.isEmpty || ($0.username ?? "").caseInsensitiveCompare(username) == .orderedSame)
            }) { return .success("unchanged") }
            return .success(queueSave(host: host, scheme: url.scheme ?? "https", username: username, password: password,
                                      currentPassword: request.currentPassword, items: model.items))
        case .pending:
            // The page's own save prompt: same waiting logins as the bell, for this site only, and only our extension.
            guard Self.isOwnBinary(peer) else { return .failure("Unknown client.") }
            guard model.isUnlocked else { return .failure(Self.locked) }
            guard let host = request.url.flatMap(URL.init(string:))?.host()?.lowercased() else { return .list([]) }
            guard let id = request.query else {
                var reply = CLIResponse.list(pendingSaves.filter { $0.host == host }.map {
                    CLIResponse.Row(id: $0.id, name: $0.existingName ?? "", detail: $0.username, account: $0.accountEmail,
                                    provider: $0.provider?.rawValue)
                })
                // More than one unlocked account: the card can send a new login to another one.
                if model.sessions.count > 1 {
                    reply.accounts = model.sessions.map { CLIResponse.Row(id: $0.id, name: $0.account.email, detail: "") }
                }
                return reply
            }
            guard let pending = pendingSaves.first(where: { $0.id == id && $0.host == host }) else {
                return .failure("Already answered in Triwarden.")
            }
            let save = request.field == "save"
            // Replacing a saved password from a page is approved like a fill: a page script could submit its own form.
            if save, let name = pending.existingName {
                guard await approve(String(localized: "update the password of “\(name)”"), peer: peer, browser: true, browserBundleID: request.browser) else {
                    return .failure(Self.denied)
                }
            }
            // Another account, picked on the card: only for a new login (an update stays where the login is), and only
            // one that is unlocked now.
            let account = request.account.flatMap { model.session(for: $0) == nil ? nil : $0 }
            if save, request.account != nil, account == nil || pending.isUpdate {
                return .failure("Choose an unlocked account.")
            }
            return await answerSave(id, save: save, accountID: account)
                ? .success("done") : .failure("Couldn't save it. It's still waiting in Triwarden.")
        case .status:
            return .success(model.isUnlocked
                ? "unlocked · \(model.sessions.count) account(s) · \(model.items.filter { !$0.isDeleted && !$0.isArchived }.count) items"
                : "locked")
        case .generate:
            // `field: passphrase` (or query) asks for a diceware phrase; otherwise a password. Works while locked.
            // Optional charset / passphrase fields mirror the app Generator and persist into the same UserDefaults keys.
            let kind = (request.field ?? request.query)?.lowercased()
            if kind == "username" || kind == "email" {
                // A sign-up's username / email field: a new one from the Generator's username prefs (an email field
                // gets a private address even when the prefs say random word), plus your own emails for our extension
                // only, and only while unlocked.
                var gen = UserDefaults.standard.data(forKey: "usernameGenerator")
                    .flatMap { try? JSONDecoder().decode(UsernameGenerator.self, from: $0) } ?? UsernameGenerator()
                let emails = Self.isOwnBinary(peer) && model.isUnlocked ? SignUpEmails.ranked(accounts: model.sessions.map(\.account.email), usernames: model.items
                    .filter { $0.kind == .login && !$0.isDeleted && !$0.isArchived }.compactMap(\.username)) : []
                if gen.email.isEmpty { gen.email = emails.first ?? "" }
                if kind == "email", gen.kind == .randomWord { gen.kind = .plusAddressed }
                return CLIResponse(ok: true, value: gen.generate(),
                                   rows: emails.map { CLIResponse.Row(id: $0, name: $0, detail: "") })
            }
            let wantsPhrase = kind == "passphrase"
            if wantsPhrase {
                var phrase = UserDefaults.standard.data(forKey: "passphraseGenerator")
                    .flatMap { try? JSONDecoder().decode(PassphraseGenerator.self, from: $0) } ?? PassphraseGenerator()
                let touched = Self.applyPassphraseOptions(&phrase, from: request)
                if touched { UserDefaults.standard.set(try? JSONEncoder().encode(phrase), forKey: "passphraseGenerator") }
                let value = rememberGenerated(phrase.generate(), kind: "passphrase", for: request, model: model)
                return Self.generateReply(value: value, passphrase: phrase)
            }
            var generator = PasswordGenerator.saved
            let touched = Self.applyPasswordOptions(&generator, from: request)
            if touched { UserDefaults.standard.set(try? JSONEncoder().encode(generator), forKey: "generator") }
            let value = rememberGenerated(generator.generate(), kind: "password", for: request, model: model)
            return Self.generateReply(value: value, password: generator)
        case .lock:
            model.lock()
            return .success("locked")
        case .list:
            guard model.isUnlocked else { return .failure(Self.locked) }
            guard await approve(String(localized: "list your vault items"), peer: peer) else { return .failure(Self.denied) }
            let q = request.query ?? ""
            // With more than one unlocked account, each row names its own, as the Save prompt does.
            let accounts = model.sessions.count > 1 ? model.sessions : []
            let rows = model.items.filter { !$0.isDeleted && !$0.isArchived && (q.isEmpty || Self.matches($0, q)) }.map { item in
                CLIResponse.Row(id: item.id, name: item.name, detail: item.username ?? item.host ?? "",
                                account: accounts.first { $0.id == item.accountId }?.account.email)
            }
            return .list(rows)
        case .get, .code:
            guard model.isUnlocked else { return .failure(Self.locked) }
            let item: VaultItem
            switch Self.resolve(request.query ?? "", in: model.items) {
            case .success(let found): item = found
            case .failure(let message): return .failure(message.text)
            }
            let field = request.command == .code ? "totp" : (request.field ?? "password").lowercased()
            guard let value = Self.value(field, of: item) else {
                return .failure("“\(item.name)” has no \(field == "totp" ? "one-time code" : field).")
            }
            let what = field == "totp" ? String(localized: "the one-time code") : field
            guard await approve(String(localized: "read \(what) of “\(item.name)”"), peer: peer) else { return .failure(Self.denied) }
            return .success(value)
        }
    }

    /// Apply password options from a generate request. Returns whether any field was set (so the prefs should be saved).
    private static func applyPasswordOptions(_ generator: inout PasswordGenerator, from request: CLIRequest) -> Bool {
        var touched = false
        if let length = request.length {
            generator.length = min(max(length, PasswordGenerator.lengthRange.lowerBound), PasswordGenerator.lengthRange.upperBound)
            touched = true
        }
        if let v = request.uppercase { generator.uppercase = v; touched = true }
        if let v = request.lowercase { generator.lowercase = v; touched = true }
        if let v = request.digits { generator.digits = v; touched = true }
        if let v = request.symbols { generator.symbols = v; touched = true }
        if let v = request.avoidAmbiguous { generator.avoidAmbiguous = v; touched = true }
        if let v = request.minNumbers { generator.minNumbers = min(max(v, 0), 9); touched = true }
        if let v = request.minSpecial { generator.minSpecial = min(max(v, 0), 9); touched = true }
        return touched
    }

    /// Apply passphrase options from a generate request. Returns whether any field was set.
    private static func applyPassphraseOptions(_ phrase: inout PassphraseGenerator, from request: CLIRequest) -> Bool {
        var touched = false
        if let words = request.length {
            phrase.words = min(max(words, PassphraseGenerator.wordRange.lowerBound), PassphraseGenerator.wordRange.upperBound)
            touched = true
        }
        if let sep = request.separator {
            phrase.separator = String(sep.prefix(3))
            touched = true
        }
        if let v = request.capitalize { phrase.capitalize = v; touched = true }
        if let v = request.includeNumber { phrase.includeNumber = v; touched = true }
        return touched
    }

    private static func generateReply(value: String, password: PasswordGenerator) -> CLIResponse {
        CLIResponse(ok: true, value: value, length: password.length, uppercase: password.uppercase,
                    lowercase: password.lowercase, digits: password.digits, symbols: password.symbols,
                    avoidAmbiguous: password.avoidAmbiguous, minNumbers: password.minNumbers,
                    minSpecial: password.minSpecial, entropyBits: password.entropyBits)
    }

    private static func generateReply(value: String, passphrase: PassphraseGenerator) -> CLIResponse {
        CLIResponse(ok: true, value: value, length: passphrase.words, separator: passphrase.separator,
                    capitalize: passphrase.capitalize, includeNumber: passphrase.includeNumber,
                    entropyBits: passphrase.entropyBits)
    }

    /// A value generated for a web page goes into the Generator's history (with the page's site), so it isn't lost when
    /// the page navigates before the save offer, or the offer is dismissed. `tw generate` in a terminal is not kept:
    /// it prints the value where the person already has it.
    private func rememberGenerated(_ value: String, kind: String, for request: CLIRequest, model: AppModel) -> String {
        if let site = GeneratorHistory.site(fromPageURL: request.url) {
            model.rememberGenerated(value, kind: kind, site: site)
        }
        return value
    }

    static let locked = "The vault is locked. Unlock Triwarden first."
    static let lockedCode = "vault_locked"
    static let denied = "Not approved."

    /// Fill, copy, or the in-page icon: the person asked Triwarden to do something. Open unlock where
    /// Settings › Browser says (window, palette, or menu bar). Background `match` does not.
    private func lockedFillOrCopy() -> CLIResponse {
        offerUnlock()
        return .failure(Self.locked, code: Self.lockedCode)
    }

    private func offerUnlock() {
        // Present after this method returns. `handle` runs on the main actor while the
        // connection thread is blocked in `FramedSocketServer`; a nested MainActor task
        // queued from here does not run. The main queue does, once `handle` returns.
        DispatchQueue.main.async { [weak self] in self?.model?.offerUnlockFromBrowser() }
    }

    /// `browser`: asked on behalf of the browser extension. It has its own window (Settings › Browser), apart from the
    /// `tw` command's, and its own grants, so approving a browser does not approve the terminal. The prompt names the
    /// browser (not the `tw` host). The grant key is the browser's bundle id when known, so two browsers do not share
    /// a grant.
    /// `once`: always asks, and the answer covers nothing else.
    private func approve(_ action: String, peer: FramedSocketServer.Peer, browser: Bool = false, browserBundleID: String? = nil,
                         once: Bool = false) async -> Bool {
        let who: (grantKey: String, displayName: String)
        if browser {
            who = Self.browserApprovalIdentity(peer: peer, bundleID: browserBundleID)
        } else {
            who = (peer.processName, peer.processName)
        }
        let grant = who.grantKey
        if !once, let until = approvedUntil[grant], until > .now { return true }
        let allowed: Bool
        if let approveOverride {
            allowed = approveOverride(action)
        } else {
            let context = LAContext()
            context.localizedCancelTitle = String(localized: "Deny")
            let reason = String(localized: "allow “\(who.displayName)” to \(action)")
            allowed = (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true
        }
        let window = UserDefaults.standard.integer(forKey: browser ? Pref.browserApprovalSeconds : Pref.cliApprovalSeconds)
        // 0 asks every time; -1 (browser only) asks once and holds until the vault locks, which clears every grant.
        if once { /* no grant */ }
        else if allowed, window > 0 { approvedUntil[grant] = .now.addingTimeInterval(TimeInterval(window)) }
        else if allowed, window < 0, browser { approvedUntil[grant] = .distantFuture }
        if allowed { model?.noteActivity() }
        return allowed
    }

    /// The site's icon from the vault list's cache (so only the icon service you already use is asked, and only when
    /// icons are on), as a base64 PNG. A site not cached yet starts loading and appears the next time.
    static func iconPNG(for item: VaultItem, model: AppModel) -> String? {
        guard IconStore.enabled, item.kind == .login, let host = item.host else { return nil }
        let store = IconStore.shared
        store.request(host: host, environment: model.session(for: item.accountId)?.environment ?? store.fallbackEnvironment)
        guard let image = store.image(for: host),
              let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:])?.base64EncodedString()
    }

    /// A code that will still be valid when the page submits it. One with a few seconds left would often expire on
    /// the way, so wait for the next one. (Short periods are left alone: they would always be waiting.)
    static func freshCode(_ totp: TOTP) async -> (code: String, remaining: Int) {
        let margin = 3
        if totp.period > 10, totp.secondsRemaining() <= margin {
            try? await Task.sleep(for: .seconds(Double(totp.secondsRemaining()) + 0.1))
        }
        return (totp.code(), totp.secondsRemaining())
    }

    /// The browser's name for the approval reason, and a grant key that stays specific to that browser.
    ///
    /// `tw` already sends the launching browser's bundle id. When that is missing, walk the parent processes of `tw`
    /// to the first app that is not Triwarden itself. Fall back to `tw` only when no browser is found.
    static func browserApprovalIdentity(peer: FramedSocketServer.Peer, bundleID: String?) -> (grantKey: String, displayName: String) {
        BrowserApprovalIdentity.resolve(
            processName: peer.processName,
            isOwnBinary: Self.isOwnBinary(peer),
            reportedBundleID: bundleID,
            parentBundlePath: {
                guard let node = SSHProcess.node(peer.pid) else { return nil }
                return BrowserApprovalIdentity.parentApp(
                    startPID: node.parent,
                    skipBundlePath: Bundle.main.bundleURL.resolvingSymlinksInPath().path,
                    lookup: SSHProcess.node
                )?.path
            },
            bundleIDAtPath: { Bundle(url: URL(fileURLWithPath: $0))?.bundleIdentifier },
            nameForBundleID: runningOrInstalledBrowserName,
            bundleNameAtPath: { bundleDisplayName(at: URL(fileURLWithPath: $0)) }
        )
    }

    /// The name of a running copy of the app, or the name on disk if it is installed but not running.
    static func runningOrInstalledBrowserName(bundleID: String) -> String? {
        if let name = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .compactMap(\.localizedName).first(where: { !$0.isEmpty }) {
            return name
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return bundleDisplayName(at: url)
        }
        return nil
    }

    static func bundleDisplayName(at url: URL) -> String? {
        let info = Bundle(url: url)
        let name = (info?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (info?.object(forInfoDictionaryKey: "CFBundleName") as? String)
        guard let name, !name.isEmpty else { return nil }
        return name
    }

    /// Our Safari extension and the bundled `tw` (Chrome's native-messaging host) live inside the app.
    static func isOwnBinary(_ peer: FramedSocketServer.Peer) -> Bool {
        guard let path = peer.path else { return false }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path.hasPrefix(Bundle.main.bundleURL.resolvingSymlinksInPath().path + "/")
    }

    /// Logins for `host` (see `LoginSaveRules.logins`).
    static func logins(for host: String, page: URL? = nil, in items: [VaultItem], equivalents: EquivalentDomains = .none) -> [VaultItem] {
        LoginSaveRules.logins(for: host, page: page, in: items, equivalents: equivalents)
    }

    // MARK: Lookup

    struct Message: Error { let text: String }

    static func matches(_ item: VaultItem, _ q: String) -> Bool {
        item.name.localizedCaseInsensitiveContains(q) || (item.username?.localizedCaseInsensitiveContains(q) ?? false)
            || (item.host?.localizedCaseInsensitiveContains(q) ?? false)
            || item.websites.contains { $0.localizedCaseInsensitiveContains(q) }
    }

    /// Id, then exact name, then a unique partial match.
    static func resolve(_ query: String, in items: [VaultItem]) -> Result<VaultItem, Message> {
        let live = items.filter { !$0.isDeleted && !$0.isArchived }
        if let byID = live.first(where: { $0.id == query }) { return .success(byID) }
        let exact = live.filter { $0.name.caseInsensitiveCompare(query) == .orderedSame }
        if exact.count == 1 { return .success(exact[0]) }
        let partial = exact.isEmpty ? live.filter { matches($0, query) } : exact
        switch partial.count {
        case 1: return .success(partial[0])
        case 0: return .failure(Message(text: "No item matches “\(query)”."))
        default:
            let names = partial.prefix(5).map { "\($0.name) (\($0.id))" }.joined(separator: ", ")
            return .failure(Message(text: "“\(query)” matches \(partial.count) items: \(names). Use the id or a more exact name."))
        }
    }

    static func value(_ field: String, of item: VaultItem) -> String? {
        switch field {
        case "password": return item.password
        case "username": return item.username
        case "uri", "url": return item.uri
        case "notes": return item.notes
        case "totp", "code": return item.totp?.code()
        default:
            return item.customFields.first { $0.name.caseInsensitiveCompare(field) == .orderedSame }?.value
                ?? item.properties.first { $0.key.caseInsensitiveCompare(field) == .orderedSame }?.value
        }
    }
}

/// A login the browser extension saw you submit, waiting for Save or Not Now.
struct PendingLoginSave: Identifiable, Equatable, Sendable {
    let id = UUID().uuidString
    let host: String
    let scheme: String
    let username: String
    let password: String
    /// The login whose password this replaces; nil saves a new login.
    let existingID: String?
    let existingName: String?
    /// Where Save writes: set only with more than one unlocked account, so every prompt can say which one.
    let accountID: String?
    let accountEmail: String?
    /// Remembers a "Sign in with" instead of a password (`password` is then empty).
    var provider: SignInProvider? = nil
    let date = Date.now

    var key: String { Self.key(host: host, username: username, provider: provider) }
    static func key(host: String, username: String, provider: SignInProvider? = nil) -> String {
        host + "\u{0}" + username.lowercased() + (provider.map { "\u{0}" + $0.rawValue } ?? "")
    }

    var isUpdate: Bool { existingID != nil }
    var title: String {
        if let provider {
            let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            return String(localized: "Remember that you sign in to \(site) with \(provider.displayName)?")
        }
        if let existingName { return String(localized: "Update the password for “\(existingName)”?") }
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return String(localized: "Save the login for \(site)?")
    }
    var detail: String {
        [username.isEmpty ? nil : username, host, accountEmail].compactMap(\.self).joined(separator: " · ")
    }
}

/// The banner for a login waiting to be saved. Save and Not Now answer it right there; a click on the banner opens
/// the bell. It never carries the password.
enum LoginSaveNotifier {
    static let saveCategory = "login-save"
    static let updateCategory = "login-update"
    static let saveAction = "login-save.save"
    static let notNowAction = "login-save.not-now"
    static let userInfoKey = "loginSave"

    /// The banner buttons. Called once at launch.
    static func registerCategories() {
        let notNow = UNNotificationAction(identifier: notNowAction, title: String(localized: "Not Now"), options: [])
        let save = UNNotificationAction(identifier: saveAction, title: String(localized: "Save"), options: [])
        let update = UNNotificationAction(identifier: saveAction, title: String(localized: "Update"), options: [])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: saveCategory, actions: [save, notNow], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: updateCategory, actions: [update, notNow], intentIdentifiers: [], options: []),
        ])
    }

    static func post(_ pending: PendingLoginSave) {
        // The self-tests answer saves directly; they shouldn't ask for notification permission or leave banners.
        guard !CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") || $0 == "--snapshot" }) else { return }
        let id = pending.id, title = pending.title, isUpdate = pending.isUpdate
        let body = pending.username.isEmpty
            ? String(localized: "From your browser · \(pending.host)")
            : String(localized: "\(pending.username) · from your browser")
        // The account name only when it's ambiguous which vault Save writes to.
        let bodyWithAccount = pending.accountEmail.map { body + " · " + $0 } ?? body
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted { add(id: id, title: title, body: bodyWithAccount, isUpdate: isUpdate, center: center) }
                }
            case .authorized, .provisional:
                add(id: id, title: title, body: bodyWithAccount, isUpdate: isUpdate, center: center)
            default:
                break // The bell and the menu bar panel still show it.
            }
        }
    }

    private static func add(id: String, title: String, body: String, isUpdate: Bool, center: UNUserNotificationCenter) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = isUpdate ? updateCategory : saveCategory
        content.userInfo = [userInfoKey: id]
        center.add(UNNotificationRequest(identifier: "login-save-" + id, content: content, trigger: nil))
    }

    static func withdraw(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let identifiers = ids.map { "login-save-" + $0 }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}


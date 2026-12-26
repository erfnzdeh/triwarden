import Foundation

/// Settings the command palette can find by name ("unlock with pin", "quick open"), each opening the page it lives on.
/// Titles are the labels Settings shows, so they match in every language the app speaks; keywords add the words
/// people reach for instead (English, like the palette's other keywords).
enum PaletteSettings {
    private struct Entry {
        let id: String
        let title: String
        let pane: SettingsView.Pane
        var keywords: [String] = []
    }

    private static var entries: [Entry] {
        [
            // General
            Entry(id: "appearance", title: String(localized: "Appearance"), pane: .general,
                  keywords: ["theme", "dark mode", "light mode"]),
            Entry(id: "lock-screen", title: String(localized: "Lock screen"), pane: .general,
                  keywords: ["classic", "transparent", "vault door"]),
            Entry(id: "door-animation", title: String(localized: "Full vault-door animation"), pane: .general,
                  keywords: ["animation", "motion"]),
            Entry(id: "reduce-motion", title: String(localized: "Reduce motion"), pane: .general,
                  keywords: ["animation", "cpu", "battery", "performance", "spinner"]),
            Entry(id: "reduce-transparency", title: String(localized: "Reduce transparency"), pane: .general,
                  keywords: ["blur", "glass", "solid", "opaque", "gpu", "cpu", "performance"]),
            Entry(id: "open-at-login", title: String(localized: "Open at login"), pane: .general,
                  keywords: ["startup", "launch at login", "login items"]),
            Entry(id: "menu-bar", title: String(localized: "Show Triwarden in the menu bar"), pane: .general,
                  keywords: ["menu bar", "status item"]),
            Entry(id: "keep-running", title: String(localized: "Keep running in the menu bar when the window is closed"), pane: .general,
                  keywords: ["background", "quit"]),
            Entry(id: "palette-position", title: String(localized: "Remember where the palette was moved"), pane: .general,
                  keywords: ["command palette", "position"]),
            Entry(id: "match-website", title: String(localized: "Match logins to the open website"), pane: .general,
                  keywords: ["browser tab", "front tab", "site"]),
            Entry(id: "site-only", title: String(localized: "Save new logins with the site address only"), pane: .general,
                  keywords: ["url", "website address"]),
            Entry(id: "autofill-unlocked", title: String(localized: "Don't ask again while Triwarden is unlocked"), pane: .general,
                  keywords: ["autofill", "prompt", "touch id"]),
            Entry(id: "website-icons", title: String(localized: "Show website icons"), pane: .general,
                  keywords: ["favicon", "icons"]),
            Entry(id: "standard-lists", title: String(localized: "Use standard macOS lists"), pane: .general,
                  keywords: ["voiceover", "accessibility", "switch control"]),
            // Security
            Entry(id: "lock-inactivity", title: String(localized: "Lock after inactivity"), pane: .security,
                  keywords: ["auto-lock", "autolock", "timeout", "idle"]),
            Entry(id: "lock-sleep", title: String(localized: "Lock when the Mac sleeps or the screen locks"), pane: .security,
                  keywords: ["auto-lock", "autolock", "sleep", "screen saver"]),
            Entry(id: "clear-clipboard", title: String(localized: "Clear copied items after"), pane: .security,
                  keywords: ["clipboard", "pasteboard"]),
            Entry(id: "screen-sharing", title: String(localized: "Hide Triwarden from screen sharing and screenshots"), pane: .security,
                  keywords: ["privacy", "screen recording", "meeting"]),
            // Shortcuts
            Entry(id: "palette-shortcut", title: String(localized: "Command palette"), pane: .shortcuts,
                  keywords: ["quick open", "quick access", "quick search", "global shortcut", "hotkey", "keyboard shortcut"]),
            Entry(id: "fill-shortcut", title: String(localized: "Fill this page or app"), pane: .shortcuts,
                  keywords: ["auto-type", "autofill shortcut", "hotkey"]),
            Entry(id: "show-shortcut", title: String(localized: "Show Triwarden"), pane: .shortcuts,
                  keywords: ["window shortcut", "hotkey"]),
            Entry(id: "generate-shortcut", title: String(localized: "Copy a new password"), pane: .shortcuts,
                  keywords: ["generate", "generator shortcut", "hotkey"]),
            Entry(id: "auto-type", title: String(localized: "Type into other apps"), pane: .shortcuts,
                  keywords: ["auto-type", "accessibility"]),
            Entry(id: "window-title", title: String(localized: "Match the window's title"), pane: .shortcuts,
                  keywords: ["auto-type", "autotype rule", "terminal", "ssh", "sudo"]),
            // Browser
            Entry(id: "browser-extension", title: String(localized: "Allow the browser extension"), pane: .browser,
                  keywords: ["chrome", "firefox", "edge", "brave", "safari", "extension"]),
            Entry(id: "browser-suggestions", title: String(localized: "Show suggestions when a field is focused"), pane: .browser,
                  keywords: ["browser extension", "inline menu"]),
            Entry(id: "browser-totp", title: String(localized: "Copy one-time code after filling a login"), pane: .browser,
                  keywords: ["totp", "2fa", "verification code"]),
            Entry(id: "browser-ask", title: String(localized: "Ask before filling"), pane: .browser,
                  keywords: ["browser extension", "confirm"]),
            Entry(id: "connect-browser", title: String(localized: "Connect a browser"), pane: .browser,
                  keywords: ["chrome", "firefox", "edge", "brave", "vivaldi", "native messaging"]),
            // Developer
            Entry(id: "show-secrets", title: String(localized: "Show Secrets"), pane: .developer,
                  keywords: ["api keys", "developer"]),
            Entry(id: "access-status", title: String(localized: "Show active access at the top of the screen"), pane: .developer,
                  keywords: ["notch", "temporary access"]),
            Entry(id: "ssh-agent", title: String(localized: "Use Triwarden as SSH agent"), pane: .developer,
                  keywords: ["ssh", "git signing"]),
            Entry(id: "tw-command", title: String(localized: "Answer the tw command"), pane: .developer,
                  keywords: ["cli", "terminal", "command line"]),
            // Server
            Entry(id: "certificates", title: String(localized: "Trusted certificates"), pane: .server,
                  keywords: ["ca", "self-signed", "tls", "ssl"]),
            Entry(id: "headers", title: String(localized: "Extra request headers"), pane: .server,
                  keywords: ["cloudflare access", "service token"]),
            // About
            Entry(id: "updates", title: String(localized: "Check for updates automatically"), pane: .about,
                  keywords: ["update", "upgrade", "new version"]),
        ]
    }

    /// One command per setting above, one per Settings page ("Security", opening that page), and the per-account
    /// unlock settings, which open that account's details in Settings › Accounts.
    @MainActor
    static func commands(model: AppModel) -> [PaletteCommand] {
        let settings = String(localized: "Settings")
        var list = entries.map { entry in
            PaletteCommand(id: "setting-\(entry.id)", title: entry.title, symbol: entry.pane.symbol,
                           keywords: entry.keywords, detail: "\(settings) › \(entry.pane.title)") {
                model.showSettings(entry.pane)
            }
        }
        list += SettingsView.Pane.allCases.filter { $0 != .secrets || model.showsAPIKeyTools }.map { pane in
            PaletteCommand(id: "settings-page-\(pane.rawValue)", title: pane.title, symbol: pane.symbol,
                           keywords: ["settings", "preferences"], detail: settings) {
                model.showSettings(pane)
            }
        }
        let several = model.accounts.count > 1
        for account in model.accounts {
            let detail = several ? "\(settings) › \(account.email)" : "\(settings) › \(SettingsView.Pane.accounts.title)"
            let method = AccountStore.quickUnlockMethod(account.id) ?? AccountStore.quickUnlockMethod ?? .touchID
            list.append(PaletteCommand(id: "setting-pin-\(account.id)", title: String(localized: "Unlock with PIN"),
                                       symbol: "circle.grid.3x3", keywords: ["pin", "passcode", "unlock"],
                                       detail: detail) { model.showSettings(account: account.id) })
            list.append(PaletteCommand(id: "setting-quick-unlock-\(account.id)", title: String(localized: "Unlock with \(method.name)"),
                                       symbol: method.symbol, keywords: ["touch id", "fingerprint", "apple watch", "unlock"],
                                       detail: detail) { model.showSettings(account: account.id) })
        }
        return list
    }
}

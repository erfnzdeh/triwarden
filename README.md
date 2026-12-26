<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="Triwarden app icon">
</p>

<h1 align="center">Triwarden</h1>

<p align="center">
  A native Mac password manager for <a href="https://github.com/dani-garcia/vaultwarden">Vaultwarden</a> and Bitwarden.<br>
  Swift and SwiftUI, built for macOS 26.
</p>

<p align="center">
  English ·
  <a href="README.zh-Hant.md">繁體中文</a> ·
  <a href="README.zh-HK.md">粵語</a> ·
  <a href="README.zh-Hans.md">简体中文</a> ·
  <a href="README.ja.md">日本語</a> ·
  <a href="README.ko.md">한국어</a> ·
  <a href="README.fr.md">Français</a> ·
  <a href="README.es.md">Español</a> ·
  <a href="README.de.md">Deutsch</a> ·
  <a href="README.tr.md">Türkçe</a>
  <a href="README.de.md">Deutsch</a> · <a href="README.pl.md">Polski</a> · <a href="README.uk.md">Українська</a>
</p>

<p align="center">
  <a href="https://github.com/sinhong2011/triwarden/releases/latest/download/Triwarden.dmg"><img src="https://img.shields.io/badge/Download-for%20macOS-000000?style=for-the-badge&amp;logo=apple&amp;logoColor=white" alt="Download the latest Triwarden DMG for macOS"></a>
</p>

<p align="center">
  <a href="https://github.com/sinhong2011/triwarden/actions/workflows/ci.yml"><img src="https://github.com/sinhong2011/triwarden/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue" alt="License: GPL-3.0"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-black?logo=apple" alt="macOS 26+">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
</p>

<p align="center">
  <img src="promo/public/shots/vault-dark.png" width="820" alt="The vault in dark theme: sidebar, item list, and a login with its password, live one-time code and details">
</p>

> **Status:** early releases (0.x). It works with real Vaultwarden and Bitwarden accounts and is tested against both,
> but keep your usual client around until 1.0. Screenshots show the built-in demo vault, not a real account.

## Install

Requires macOS 26 (Tahoe) or later.

```bash
brew install --cask sinhong2011/tap/triwarden
```

Or download the signed, notarized DMG from the [latest release](https://github.com/sinhong2011/triwarden/releases/latest).
Triwarden can check for signed updates in **Settings › About**. Automatic checks and installation are opt-in.
Homebrew users can update with `brew upgrade --cask triwarden`.

**Browser extension:** Safari's comes with the app. Chrome, Edge and Brave: [Chrome Web Store](https://chromewebstore.google.com/detail/triwarden/deiehcliaaoigminkkbnjlgmaoagimdm). Firefox and Zen: [Firefox Add-ons](https://addons.mozilla.org/firefox/addon/triwarden/).

## Start here

1. Open Triwarden and choose your Vaultwarden server, Bitwarden US or Bitwarden EU. Sign in with your existing account.
2. Enable Triwarden in **System Settings › General › AutoFill & Passwords** to fill passwords, passkeys and verification codes.
3. Use **⌘F** to filter the vault list, or **⇧⌘Space** to open the command palette, in Triwarden or any other app.
   Auto-type needs Accessibility permission for **Triwarden Auto-Type**; configure it in **Settings › Shortcuts**.
   The browser extension is optional; its integration controls are in Settings.

**Offline:** you can unlock and read the encrypted vault saved on this Mac. Creating, editing, importing and deleting
items require a connection to the account's server; changes are not queued for later.

**Official builds and payment:** personal use can continue without a paid key, with all features available and no time limit.
After about 30 days, an unregistered official build may show a purchase reminder at launch, at most once a week.
A one-time paid key removes the reminder and covers one person on all their Macs. Using an official build with work
accounts requires one paid key per person. See [paid license terms](docs/LICENSE-TERMS.md). Source builds retain the GPL rights described below.

## Features

**Your vault, natively**
- Logins, secure notes, cards, identities, SSH keys, bank accounts, driver's licences and passports, with folders, favorites, custom fields, Archive and Trash;
  password history, clone, and "ask for master password" on sensitive items. Add, rename, replace, download and remove attachments in the item editor.
- Several accounts at once, across servers: self-hosted Vaultwarden or Bitwarden, and Bitwarden cloud (US and EU).
  Password, two-step and single sign-on (SSO) login are supported.
- Support for both Bitwarden V1 and V2 encryption since v0.15.1. You can keep your existing server and
  master password. No manual vault migration is needed.
- Shared vaults (Bitwarden organizations) and their shared folders (collections): a Vaults section (My vault and
  each shared vault; ⌘-click to see several together), shared folders nested like your own, move items into a shared vault, change shared folders, event logs for admins; live
  sync over WebSocket.
- Pick many items (⌘-click, ⇧-click, ⌘A) to move (or drag into a folder), archive, trash or restore them at once.
- Item history: when it was created and last edited, when its password changed, and its earlier passwords.
- Works offline from the encrypted cache; edits go straight to the server.
- Future item types remain visible and read-only, with their encrypted data preserved. Writes and exports
  that cannot safely handle them stop with an explanation.

**Fast to reach**
- One search over every vault (⌘F), with filters that stay on between launches: type, folder, vault, favorites,
  one-time code, passkey and Watchtower issue. Pick them from the filter menu or type them — `type:card`, `has:otp`,
  `#Work` — with suggestions as you type; ⌫ takes the last one off. See [Search](docs/search.md).
- Every shortcut on one page: Help › Keyboard Shortcuts (⌃⇧/).
- A command palette from anywhere (⇧⌘Space in any app, Triwarden included, or a shortcut you choose) to find any item, jump to a setting, or run any
  command. Called over a browser or an app, it puts that page's (or app's) logins first, and ↵ types the username
  and password in, like KeePass auto-type (⌃↵ username, ⌥↵ password, ⇧ also submits). The menu bar panel shows the
  page's logins too. A login whose first website is `ssh://root@web-1` is a server: ⌘O connects to it. It can also find
  the login by the window's title and answer `sudo` in a terminal. See [Auto-type by window title](docs/auto-type.md).
- Global shortcuts you set in Settings › Shortcuts: the palette, fill the page or app you're in (⌥⌘\\ types its
  only login), show the window, copy a new password, lock. Menu shortcuts change in System Settings like any app's.
- A menu bar panel with the item you need, one-time codes and the generator.
- Create a login from the active browser tab to prefill its name and website.
- Two-finger swipes between sidebar, list and item on narrow windows.

**Deep macOS integration**
- System AutoFill for passwords, **passkeys** and one-time codes, in Safari, Chrome and apps; equivalent domains
  (a google.com login fills on youtube.com).
- Touch ID or PIN unlock, one touch for every account; a lock timeout per account, and log out instead of lock if you
  prefer.
- Copied secrets clear themselves from the clipboard, with a countdown in the window's footer.
- An SSH agent backed by your vault's SSH keys (sign git commits too).
- A browser extension that fills and saves logins with approval in the app: Safari, Chrome, Edge, Brave, Arc and
  Firefox, plus Vivaldi, Opera, Helium, Zen, LibreWolf and most other Chromium- or Firefox-based browsers
  (connect them in Settings). On sign-up forms it suggests a strong password and your email or a private
  `you+tag@` address, then asks "Save this login?" in the page.
  Passkey sign-in uses macOS System AutoFill; it is not yet handled by the browser extension.
- When a site has no login, search the whole vault from the page: fill once, or fill and remember the site
- Logins match their whole base domain, as in Bitwarden (`www.example.com` fills on `login.example.com`), with match
  detection per website: base domain, host, exact, starts with, regular expression or never
- App Intents and Shortcuts; a `tw` command-line tool; in-app Reduce motion and Reduce transparency modes in Settings › General; and an option to hide Triwarden from screenshots, recordings and screen sharing.

**Security tools**
- Watchtower: weak, reused, breached and unsecured (http://) passwords, and sites that offer two-step login you
  haven't set up (k-anonymity for breaches; nothing leaves in the clear). The list marks each item's issue, and
  "Change on Site" opens the site's own change-password page. Reused passwords become a guided cleanup: pick the
  login to keep, then change or remove the rest.
- Account security: fingerprint phrase, two-step login (authenticator app, email, recovery code), change the master
  password or KDF, devices, sign out everywhere, and approve sign-ins from your other devices.
- Emergency access: trusted contacts who can view or take over your vault after a wait you choose.
- A generator for passwords, passphrases (EFF wordlist) and usernames, with history.
- Send: share text, files or vault items with an encrypted link; edit it later and keep the same link.
- Self-hosted-server support for private certificate authorities and extra request headers such as Cloudflare Access tokens.
- Import from Bitwarden, 1Password, LastPass, KeePass, Proton Pass, Dashlane, Apple Passwords, Chrome and Firefox;
  export in Bitwarden's formats, including password-protected JSON, or as a password-protected KeePass (.kdbx)
  database that opens in KeePassXC, KeePassium and Strongbox.

<p align="center">
  <img src="docs/images/search.jpg" width="820" alt="One search over My vault and the Northwind shared vault at once, with filter chips, and Northwind's shared folders nested in the sidebar">
  <br><sub>One search over several vaults at once, filters as chips, shared folders nested like your own</sub>
</p>

<table>
  <tr>
    <td><img src="docs/images/palette.jpg" alt="Command palette"></td>
    <td><img src="docs/images/palette-site.jpg" alt="The palette over Safari, putting the page's login first to type it in"></td>
  </tr>
  <tr>
    <td align="center"><sub>Command palette</sub></td>
    <td align="center"><sub>Over a browser: the page's logins first, ↵ types them in</sub></td>
  </tr>
  <tr>
    <td><img src="docs/images/codes.jpg" alt="One-time codes with countdown rings"></td>
    <td><img src="docs/images/generator.jpg" alt="Generator"></td>
  </tr>
  <tr>
    <td align="center"><sub>One-time codes</sub></td>
    <td align="center"><sub>Generator</sub></td>
  </tr>
  <tr>
    <td><img src="docs/images/watchtower.jpg" alt="Watchtower with its score, breached and reused passwords"></td>
    <td><img src="docs/images/appearance.jpg" alt="The same vault in light and dark mode, split on a diagonal"></td>
  </tr>
  <tr>
    <td align="center"><sub>Watchtower</sub></td>
    <td align="center"><sub>Light and dark mode</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/images/menubar.jpg" width="240" alt="The menu bar panel: the page's login first, favorites with live codes, quick actions and the generator"></td>
    <td><img src="docs/images/signin.jpg" alt="Signing in to a self-hosted Vaultwarden"></td>
  </tr>
  <tr>
    <td align="center"><sub>Menu bar</sub></td>
    <td align="center"><sub>Sign in to Vaultwarden or Bitwarden</sub></td>
  </tr>
</table>

The optional full vault-door animation is enabled in **Settings › General**. You type the master password at its hub; each character lights one of the
pins' runes and turns the rings (the tumbler carries the twelve signs of the zodiac). Each of the three rings has a
notch. On unlock they turn, outside in, until the notches line up into one keyway and light runs down it to the hub;
only then does the door take itself apart, and the screen parts like a vault's inner gate:

<p align="center"><img src="docs/images/door-sequence.jpg" width="820" alt="The vault door: typing, the rings turning, the notches lined up into a keyway, unlatching, coming apart"></p>
<p align="center"><img src="docs/images/gate.jpg" width="820" alt="The lock screen in light and dark"></p>

## Build from source

Most people should install the signed release above. Build it yourself to read the code you run or to contribute.

**You need:** macOS 26 (Tahoe) and Xcode 26 (from the App Store; open it once to install its components), plus
[XcodeGen](https://github.com/yonaskolb/XcodeGen), Node.js and pnpm. No Apple developer account is needed.

```bash
xcode-select --install                 # command-line tools, if you haven't already
brew install xcodegen node pnpm
```

**Build the latest release** (not `main`, which may contain unreleased work):

```bash
git clone https://github.com/sinhong2011/triwarden.git
cd triwarden
git checkout "$(git describe --tags --abbrev=0)"   # newest release tag, e.g. v0.15.0
make run                                           # generate the project, build and open the app
```

The first build downloads Swift packages and takes a few minutes. The app is at
`build/Build/Products/Debug/Triwarden.app`.

**Check what you built.** Open **Settings › About**. Under **Updates** you should see the release version and the
exact source, for example `v0.15.0`, with *Built from source*. A source build never offers to update itself, so it
can't be replaced by a download you didn't check. To update, run `git fetch --tags`, check out the new tag, and
`make run` again.

**Signing.** Without the maintainer's Apple team, `make` signs the app for this Mac only (ad-hoc, `SIGNING=adhoc`).
The app itself (vault, sync, editing, Watchtower, Send, import/export, the SSH agent, the `tw` command) is meant to
work. Features that macOS only grants to apps signed by a registered developer don't: **Password AutoFill**, the
**Safari extension**, and **Local API keys** profiles. For those, install the signed release. Contributors with their own Apple team can
change `DEVELOPMENT_TEAM`, the bundle identifiers and the App Group in `project.yml`.

<details>
<summary>Common problems</summary>

- **`xcodegen: command not found`** — run `brew install xcodegen`, then `make run` again.
- **`xcode-select: error: tool 'xcodebuild' requires Xcode`** — install Xcode 26, then
  `sudo xcode-select -s /Applications/Xcode.app`.
- **`requires macOS 26` / SDK errors** — the app needs the macOS 26 SDK from Xcode 26; older Xcode versions can't
  build it.
- **Signing errors mentioning team `FX3VR69P5K`** — force an ad-hoc build with `make run SIGNING=adhoc`.
- **macOS asks to let Triwarden use the login keychain** after a rebuild — each ad-hoc build has a new signature, so
  macOS asks again before it reads your saved sign-in. Choose **Always Allow**.
- **The installed app opens instead of your build** — `make run` quits other copies first; if `/Applications`
  still wins, quit it and run `make run` again.
- **Anything else** — the full log is in `build/build.log`. Please
  [open an issue](https://github.com/sinhong2011/triwarden/issues/new/choose) with only the relevant error lines, after removing personal details.

</details>

### Development commands

| Command | What it does |
| --- | --- |
| `make` | List all commands |
| `make test` | Unit tests for the crypto, API, import/export and SSH agent (`Packages/VaultCore`) |
| `make test-dev` | Integration tests against the disposable Vaultwarden environments on the configured remote Docker host |
| `make selftest` | End-to-end app self-test against that remote development environment (`DevServer/`) |
| `make selftest-compatibility` | Offline synthetic checks for future item types, cache reopen and mutation protection |
| `make selftest-secrets` | Signed-app Keychain and local API-key profile checks using isolated test data |
| `make uitest` | Click-through UI tests on a demo vault (quit any running copy first) |
| `make snapshots` | Light and dark renders of every screen into `build/snapshots` (`ONLY=login,send` for just those) |

Core logic lives in the `Packages/VaultCore` Swift package: `TriCrypto` (KDFs, EncString, keys, TOTP,
generators, passkeys), `VaultwardenAPI` (login, 2FA, SSO, sync, edits, attachments, Send, import/export),
`SSHAgent` (SSH approvals and browser native messaging), and `SecretsAgent` (approved local tool launches).
The app is in `App/`, the AutoFill extension in `AutoFill/`, browser extensions in `BrowserExtension/`.

## Command line

For vault lookups, turn on **Settings > Developer > Answer the tw command**.
Open **Terminal Helper Setup…** on that page (or **Triwarden › Install Terminal Helper…**) and choose **Copy & Open Terminal**.
Paste the command, enter your Mac password, and the sheet notices when `tw` is installed. **Show command** shows exactly what runs.

`tw status`, `tw get github | pbcopy`, `tw code github`, `tw list mail`, `tw generate --length 32`, `tw lock`.
Reading from the vault asks for Touch ID in the app.

Local API-key tools are optional developer features. New users start with these pages hidden.
Enable **Settings > Developer > Show Secrets**, then open **Secrets**.
Start with **Import from an .env file**, **Use a key already in the vault**, or **Walk me through it**.
The guide covers key storage, tool setup, helper installation, first approval, and repeat use.
It includes a dummy-key exercise that needs no provider account or API charges.

Use the copied launch command or its `tw-` alias to start the saved tool. Once remains the default approval.
While a tool has temporary access, a status at the top of the screen can show the time left and let you end it.
Use `tw run` to choose a saved tool in Terminal and `tw tools list` to see its exact launch commands.
Each API-key item shows which tools use it; **Access › Permissions** and **Access › History** show active grants and previous decisions.
The program receives the selected keys and can retain or transmit them.
Start with [Getting started](docs/local-api-keys-getting-started.md).
See the [Terminal guide](docs/local-secrets-dx.md) for commands and [Local API credentials](docs/local-secrets.md) for security limits.

## Security & Privacy

- **End-to-end encrypted.** Triwarden encrypts vault contents on your Mac before uploading them. Your master
  password never leaves your Mac and is never written to disk.
- **V2 account verification.** When you sign in with a password or sync a V2 account, Triwarden verifies
  signatures on the account’s security version and public key. If verification fails, it stops sign-in or
  rejects the incoming sync.
- **Stored locally, protected by the Mac.** The offline cache stays encrypted. Touch ID unlock uses a Secure Enclave
  key tied to your current fingerprints, and sign-in tokens live in the Keychain on this Mac only.
- **No Triwarden servers, accounts or analytics.** The app talks to your own vault server. It contacts other
  services only when you use the feature that needs them: leaked-password checks (5 characters of a hash) and the
  2FA list in Watchtower, website icons from your server, and update checks you turn on.
- **Off until you turn it on.** The SSH agent, the `tw` command, the browser extension, Auto-Type, update checks and
  API-key tools do nothing until enabled. Each local connection checks the other side's code signature.
- **Verifiable.** Releases are built by GitHub Actions from tagged commits, signed with a Developer ID (team
  `FX3VR69P5K`) and notarized by Apple. Updates carry an EdDSA signature the app checks before installing.

Read [How Triwarden keeps your vault safe](docs/security-overview.md) for the plain-language explanation, every
network connection, the permissions macOS asks for, and how to verify your copy. [SECURITY.md](SECURITY.md) has the
technical reference and threat model, and explains how to report a vulnerability privately.

## Accessibility and languages

The app provides VoiceOver labels, keyboard shortcuts, Increase Contrast and Reduce Motion support.
Validation limits and remaining gaps are documented in
[ACCESSIBILITY.md](ACCESSIBILITY.md). The app speaks English, Deutsch, 繁體中文, 粵語, 简体中文, 日本語, 한국어, Français, Español, Polski, Українська and ไทย.

## Support

Email [support@triwarden.cc](mailto:support@triwarden.cc) for purchase or product questions. For bugs, open
a [GitHub issue](https://github.com/sinhong2011/triwarden/issues); for security reports, see [SECURITY.md](SECURITY.md).

## Contributing

Issues and pull requests are welcome. Commits follow [Conventional Commits](https://www.conventionalcommits.org)
(`feat:`, `fix:`, …), which drive the changelog and releases; see [docs/RELEASING.md](docs/RELEASING.md).
The [roadmap](docs/ROADMAP.md) and [open issues](https://github.com/sinhong2011/triwarden/issues) show what's next.

## License

Triwarden is free software under the [GNU General Public License v3.0](LICENSE): you may use, study, share and
change it, and anyone who distributes a modified version must publish its full source under the same license.
Third-party components and their licenses are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md); the app
shows them in Settings › About › Acknowledgements.

**Name and icon.** The license covers the code, not the name. "Triwarden" and the app icon may not be used for
modified versions or other products without permission: forks must use their own name and icon, and must not
suggest they are the official app.

Triwarden is not affiliated with Bitwarden, Inc. or the Vaultwarden project. Bitwarden is a trademark of
Bitwarden, Inc.

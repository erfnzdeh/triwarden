# How Triwarden keeps your vault safe

This page explains, in plain terms, what Triwarden does with your passwords, what leaves your Mac, and how you can
check that the app you run is the one published here. For the technical reference (every key, file and Keychain
item, the threat model, and how to report a vulnerability) see [SECURITY.md](../SECURITY.md).

## The short version

- **Your vault is encrypted on your Mac before anything is sent.** Your Vaultwarden or Bitwarden server stores
  ciphertext it can't read. This is the same end-to-end encryption the official Bitwarden apps use.
- **Your master password never leaves your Mac**, and is never written to disk.
- **There is no Triwarden account, server or analytics.** The app talks to your own vault server, and to a few
  public services only when you use the feature that needs them (listed [below](#every-network-connection)).
- **Extra features start switched off.** The SSH agent, the `tw` command, the browser extension, Auto-Type, update
  checks and API-key tools all do nothing until you turn them on.
- **The app is open source and sandboxed.** Releases are signed with a Developer ID and notarized by Apple, and
  updates are checked against a signing key built into the app.

## How your vault is encrypted

```mermaid
flowchart LR
    subgraph mac["Your Mac"]
        pw["Master password<br/>(memory only)"] -->|"PBKDF2 or Argon2id"| mk["Master key"]
        mk -->|"decrypts"| uk["Vault key"]
        uk -->|"directly or via other keys"| items["Your logins, notes,<br/>cards, passkeys"]
    end
    subgraph server["Your Vaultwarden / Bitwarden server"]
        hash["Password hash<br/>(for sign-in)"]
        enc["Encrypted vault key<br/>+ encrypted items"]
    end
    mk -. "hash only" .-> hash
    enc <-. "ciphertext only" .-> uk
```

1. When you sign in, Triwarden turns your master password into a **master key** using the server's key-derivation
   settings (PBKDF2-SHA256 or Argon2id). It checks those settings, so a hostile server can't make them weak.
2. The master key unlocks your **vault key**. Triwarden uses it to decrypt personal items or to unlock
   other keys that protect individual items. Decryption happens in memory on your Mac.
3. Triwarden sends a password hash for sign-in and encrypts your items before uploading them.
4. **Locking** drops the keys and decrypted items from memory. By default the vault locks after inactivity, when
   the Mac sleeps or the screen locks, and on a user switch.

**Bitwarden V2 accounts.** Starting with 0.15.1, Triwarden supports both V1 and V2 accounts. Updating
Triwarden leaves your existing keys in place. Keep using the same server and master password.

When you sign in with a password or sync a V2 vault, Triwarden checks the signatures on your account’s
security version and public key. If those checks fail, Triwarden stops the sign-in or rejects that sync.
A V2 vault can still contain items protected by older keys. See [how the two formats work](../SECURITY.md#cryptography).

**Touch ID** doesn't store your password. It keeps a copy of the vault key encrypted under a key that lives in your
Mac's **Secure Enclave** and only works with your current fingerprints. If you add or remove a fingerprint, you need
the master password again.

## What is stored on your Mac

| What | Where | Readable by others? |
| --- | --- | --- |
| Vault cache | The app's private container | No. It is the server's encrypted copy: names, usernames, passwords and notes are still encrypted. |
| Touch ID unlock key | The app's private container | No. Encrypted with a Secure Enclave key that needs your fingerprint. |
| Sign-in session (refresh token), custom server headers | Keychain, this Mac only | No. Never synced to iCloud. |
| Website icons | The app's cache | Encrypted, under hashed file names, so the cache doesn't show which sites you use. |
| Copied passwords | Clipboard | Marked so clipboard managers skip them, then cleared after 30 seconds. |
| Settings | Standard preferences | Contain no secrets. |

The full table, including attachments, Send, passkeys and exports, is in
[SECURITY.md › Where secrets live](../SECURITY.md#where-secrets-live).

## Every network connection

| Destination | When | What is sent |
| --- | --- | --- |
| **Your vault server** (self-hosted, or Bitwarden US/EU cloud) | Sign-in, sync and edits | Your email, a password hash, and encrypted items. Public `http://` servers are refused; plain HTTP is allowed only on your local network. |
| Your vault server's **icon service** | While website icons are on (Settings › General) | Website domain names, to fetch their icons. Turn icons off to stop this. |
| **Have I Been Pwned** (`api.pwnedpasswords.com`) | Only when you run a leaked-password check in Watchtower | The first 5 characters of each password's SHA-1 hash. Never the password or the full hash. |
| **2FA Directory** (`api.2fa.directory`) | When you open Watchtower, at most once a week | Nothing about your vault. It downloads the public list of sites that offer one-time codes. |
| A saved **website** | Only when you click **Change on Site** in Watchtower | A request for that site's `/.well-known/change-password` page. |
| **GitHub** (release appcast) | Only when you check for updates, or after you turn on automatic checks | A standard request for the update list. No vault data and no identifier. |

There is no analytics, crash reporting, advertising or account with Triwarden. A license key is checked offline,
inside the app. Buying one opens a checkout page in your browser; the app itself never contacts the store.
See [PRIVACY.md](PRIVACY.md) for the privacy policy summary.

## Permissions macOS may ask for

| Permission | Why | When |
| --- | --- | --- |
| Touch ID / Mac password | Unlock, and approve copying, AutoFill and SSH signing | When you turn on Touch ID unlock or use those features |
| Password AutoFill provider | Fill logins and passkeys in Safari and other apps | When you enable Triwarden in System Settings › General › AutoFill & Passwords |
| Notifications | SSH and command-line approval prompts, update notices | The first time one of those features needs it |
| Automation (Apple Events) for your browser | Read the front tab's address, so that site's logins come first. It never changes anything in the browser. | Only if you turn on browser-tab matching |
| Accessibility | Typing a login into another app (Auto-Type). Only the separate *Triwarden Auto-Type* helper holds it, so the main app stays sandboxed. | Only if you turn on Auto-Type |

## How the parts of the app protect each other

```mermaid
flowchart TB
    app["Triwarden app<br/>(sandboxed, holds the keys)"]
    autofill["AutoFill extension"] -->|"fills only while you've<br/>unlocked, or asks first"| app
    tw["tw command"] -->|"private socket +<br/>code-signature check"| app
    ssh["ssh / git"] -->|"SSH agent socket,<br/>you approve each app"| app
    browser["Browser extension"] -->|"via tw, names and<br/>usernames for that site only"| app
    autotype["Auto-Type helper"] <-->|"answers only its own<br/>signed Triwarden"| app
```

- **Only the app holds keys.** The extensions, the `tw` command and the helpers ask the app, and the app asks you.
- **Local connections are checked.** They go through private sockets owned by your user. Both sides verify the
  other's code signature, so a copied or modified helper is refused.
- **Nothing fills while the vault is locked.** AutoFill fills straight away only while you have Triwarden unlocked,
  and asks for Touch ID or your master password once it locks. To be asked every time, turn off
  **Settings › General › Don't ask again while Triwarden is unlocked**. The browser extension only fills a login on
  its own site. SSH signing names the requesting app and waits for your approval.
- **API keys for local tools** are passed to the one program you approved, at launch, without writing a `.env` file.
  That program can still keep or send what it receives. See [Local API credentials](local-secrets.md) for the limits.

## Checking what you run

**Official releases** are built by GitHub Actions from a tagged commit on `main`
([.github/workflows/release.yml](../.github/workflows/release.yml)). They are signed with the Developer ID of team
`FX3VR69P5K` and notarized by Apple. To check a copy you downloaded:

```bash
codesign --verify --deep --strict --verbose=2 /Applications/Triwarden.app
codesign --display --verbose=2 /Applications/Triwarden.app 2>&1 | grep -E "Authority|TeamIdentifier"
spctl --assess --type execute --verbose /Applications/Triwarden.app   # "accepted, source=Notarized Developer ID"
```

`TeamIdentifier` should be `FX3VR69P5K`. The Homebrew cask pins the DMG's SHA-256 too.

**Updates** come from the appcast attached to the latest GitHub release. Before installing, Triwarden checks the
update's EdDSA signature against the public key built into the app, and macOS checks Apple's notarization. Update
checks are off until you turn them on.

**Builds from source** never update themselves. Settings › About shows the exact commit they were built from (for
example `v0.15.0-3-gabc1234`), and you update them by pulling and building again. See
[Build from source](../README.md#build-from-source).

**Testing.** The cryptography (PBKDF2, Argon2id, key stretching, encrypted strings, V2 account key verification,
TOTP and passkey signatures) is checked against known-answer test vectors in `Packages/VaultCore`. V2 account key
tests use public Bitwarden SDK test fixtures. Integration tests run against real Vaultwarden servers. Apple
primitives come from CryptoKit, CommonCrypto and Security. Argon2id uses the pinned reference implementation, and
ML-DSA-44 signature verification uses SwiftDilithium.

## What Triwarden can't protect against

No password manager can protect you from:

- Malware already running as your user while the vault is **unlocked**. It can read the screen, the clipboard or
  memory.
- Someone who knows your master password, or a master password that is easy to guess.
- A server that deletes or rolls back your data. It still can't read the data.

The full threat model is in [SECURITY.md › Threat model](../SECURITY.md#threat-model).

## Found a problem?

Please report it privately through
[GitHub › Security › Report a vulnerability](https://github.com/sinhong2011/triwarden/security/advisories/new),
not in a public issue. You should get an answer within a week.

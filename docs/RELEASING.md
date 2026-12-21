# Releasing

A release is an annotated `vX.Y.Z` tag on `main`. The tag is the only place the version lives: nothing in the
repository is bumped, so the app, its Safari extension and the Chrome/Firefox zips can't disagree.

1. Pull request titles use [Conventional Commits](https://www.conventionalcommits.org): `feat: …`, `fix: …`,
   `perf: …`, `security: …`, `ui: …` show up in the release notes; `docs:`, `chore:`, `test:`, `ci:`,
   `refactor:`, `build:` don't. `feat!:` or a `BREAKING CHANGE:` footer lists a change under Breaking changes.
   CI checks every PR title (the `Conventional title` job in `.github/workflows/ci.yml`). Squash-merge, so the
   title is the commit on `main` the notes are written from. Write it for someone reading the release notes.
2. When `main` is ready and its CI has passed, start the release:

   ```bash
   make tag VERSION=0.11.0 ARGS=--edit  # or scripts/tag-release.sh 0.11.0 [--edit] [--dry-run]
   ```

   `scripts/tag-release.sh` checks the version is newer than the last tag and that CI passed on `main`'s newest
   commit, writes the notes from the PR titles merged since the last tag (`scripts/release-notes.py`), shows
   them, and after you confirm pushes an annotated tag on `origin/main` whose message is those notes.

   Use `--edit` for any release with something to tell users. It opens the PR titles in `$EDITOR` under a short
   guide (removed before tagging): rewrite them as **Highlights** and **Fixes** in plain sentences, saying what
   someone can now do or will notice, most important first, with the opening words of each point in bold. Leave
   out release, CI and test changes. These notes are what the update window shows, and they head the release
   page.
3. The tag starts `.github/workflows/release.yml`. It checks the tag is annotated and on `main`, runs the whole
   CI on that commit again unless its push CI already passed, then runs `scripts/release.sh X.Y.Z --publish`:
   - archive a Release build with `MARKETING_VERSION` = the tag and build number = commit count. The Safari
     extension is built with the same version (`scripts/build-safari-extension.sh`), and the build stops if its
     `manifest.json` reports any other;
   - Developer ID export, signature check, notarize and staple the app and the DMG (built with
     [dmgbuild](https://github.com/dmgbuild/dmgbuild) from `scripts/dmg-settings.py`; the window background comes
     from `python3 Design/DMG/generate.py`; by hand you need `pipx install dmgbuild`);
   - sign the zip for Sparkle and write `appcast.xml`, with the tag's notes embedded as the release notes the
     update window shows;
   - create the GitHub release with, in the same step, the DMG, the zip, `appcast.xml` and the Homebrew cask
     (`triwarden.rb`), so `/releases/latest` never lacks them. The page (`scripts/release-page.sh`) is the tag's
     notes, then GitHub's list of every pull request since the last release with authors and a Full Changelog
     link, then how to install or update. Preview it with `scripts/release-page.sh X.Y.Z notes.md`;
   - push the cask to `Casks/triwarden.rb` in `sinhong2011/homebrew-tap`.
   - start the **Site** workflow on `main`, so the website's version, size and download line show the new
     release (a release created by the workflow's token can't trigger it any other way). To redeploy the site
     by hand: **Actions › Site › Run workflow**.
4. Installed copies with automatic checks on find the update through
   `https://github.com/sinhong2011/triwarden/releases/latest/download/appcast.xml`. They verify the EdDSA
   signature and the notarization, install, and relaunch. Everyone else gets it from **Check for Updates…**.
5. Only when the extension itself changed, submit it to the Chrome Web Store and Firefox Add-ons:
   **Actions › Publish browser extension**, with the release tag (e.g. `v0.11.0`). The zips are built from that
   tag with its version. Run it with **dry_run** first; after a real submission the zips that were sent
   (`triwarden-extension-X.Y.Z-chrome.zip`, `-firefox.zip`, `-sources.zip`) are attached to that release as
   the record of what each store received. People install from the stores, which the release page links. Each store reviews every upload, so skip this for app-only releases; the store version
   then jumps to the next submitted app version, which both stores accept.

Local builds report version `0.0.0` (`project.yml`, `package.json`): only a release sets the real one.
`CHANGELOG.md` is the history up to 0.10.0; later notes are on GitHub Releases.

## Release notes

The notes are written for someone deciding whether to update, not for the people who wrote the code. Before you
tag, check every point against this bar:

- **Say what changed for the user.** Each Highlight or Fix states what someone can now do, or what they'll notice,
  in their words. "**Send links open again on Vaultwarden 1.37.5.** Recipients no longer see *Not found*" beats
  "fix send access route".
- **Name the condition.** If it only affects some people, say who: a server version, Bitwarden cloud, a browser,
  an account setting.
- **Say what they need to do**, if anything: sign in again, update the browser extension, change a server setting.
  Say so when nothing is needed but people might expect otherwise.
- **Server compatibility is user-facing.** A newly supported or newly required Vaultwarden or Bitwarden version,
  or a change in sign-in or two-step login, goes in the notes, with the versions. Keep
  [COMPATIBILITY.md](COMPATIBILITY.md) in step.
- **Leave out** release, CI, test and refactoring work, and anything a user can't observe.
- **Write it yourself.** Don't paste another project's release notes or changelog, even for a matching fix.

When a release changes behaviour that a README describes (features, supported servers, install or sign-in steps),
update `README.md` and every translation in the same pull request: `README.es.md`, `README.fr.md`, `README.ja.md`,
`README.ko.md`, `README.zh-Hans.md`, `README.zh-Hant.md` and `README.zh-HK.md`. If you can't translate a change,
say so in the pull request rather than leaving the translations to disagree silently.

## One-time setup (maintainer)

These are your credentials, so run each step yourself. Nothing secret goes into the repository.

### 1. Update-signing key (Sparkle)

```bash
make sparkle-keys
```

This creates an EdDSA key pair in your login keychain and writes the **public** key to `project.yml`
(`SPARKLE_PUBLIC_KEY`). Commit that change. Back up the private key; without it, installed copies can't verify
any future update:

```bash
build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle-private-key.txt
```

### 2. GitHub secrets for the `release` environment

Create an environment named `release` (Settings › Environments) and add the secrets:

| Secret | What |
| --- | --- |
| `DEVELOPER_ID_P12` | Your *Developer ID Application* certificate and key, exported as .p12, base64-encoded |
| `DEVELOPER_ID_P12_PASSWORD` | The .p12 export password |
| `ASC_KEY_P8` | An App Store Connect API key (Users and Access › Integrations; role *Admin* — creating Developer ID provisioning profiles needs it), the .p8 contents |
| `ASC_KEY_ID`, `ASC_ISSUER_ID` | That key's ID and the issuer ID |
| `SPARKLE_PRIVATE_KEY` | The contents of `sparkle-private-key.txt` from step 1 (then delete that file) |
| `HOMEBREW_TAP_DEPLOY_KEY` | The private half of a write deploy key on `sinhong2011/homebrew-tap` (see [Homebrew](#homebrew)) |

For example:

```bash
gh secret set DEVELOPER_ID_P12 --env release < <(base64 -i DeveloperID.p12)
gh secret set SPARKLE_PRIVATE_KEY --env release < sparkle-private-key.txt
```

The API key lets CI create the Developer ID provisioning profiles (App Group, AutoFill, Safari extension) and
notarize, without an Apple ID or password.

### 3. Licenses (Fork-style: paid, never locked)

Every feature works unregistered and there's no time limit. An unregistered official build asks at launch, no
more than once a week and never in the first 30 days, whether the user wants to buy a license. Debug builds, and
any build without `TW_STORE_URL`, never ask.

Every purchased key is an Ed25519-signed payload. Triwarden verifies it on the Mac and makes no activation request.
Stripe handles checkout; Komori validates the paid Checkout Session, signs one product-scoped key and sends it through
Resend. Refunds are recorded by Komori, but an already-issued offline key cannot be revoked remotely.

1. Keep the one-time Stripe product at **US$19.99**, quantity one. The live Managed Payments link is set as
   `TW_STORE_URL` in `project.yml` and `CHECKOUT_URL` in `site/src/config.ts`. Keep both values identical.
2. Keep Komori’s live `triwarden` product, Stripe price mapping and `triwarden-live` signing identity enabled. The
   private seed belongs only in Komori’s fulfillment secret. `TW_LICENSE_PUBLIC_KEY` must match that identity.
3. In Stripe, keep the Komori snapshot webhook enabled for Checkout completion, delayed payment, expiry and refund
   events. Komori must run its API and fulfillment worker; the worker needs both private and egress networks.
4. Before release, complete one real checkout. Confirm Stripe reports payment, Komori shows one paid order and issued
   license, Resend accepts the email, and the emailed key activates in the release build without a network request.

A key is for **one person** on all their Macs. It is not for resale or team sharing — see
[LICENSE-TERMS.md](LICENSE-TERMS.md).

## Releasing by hand (fallback)

On your Mac, with an Xcode account for team `FX3VR69P5K` and notary credentials in your keychain:

```bash
xcrun notarytool store-credentials triwarden-notary --apple-id <you@example.com> --team-id FX3VR69P5K
git checkout v0.3.0
scripts/release.sh 0.3.0 --publish
```

Check out the tag first, so the build and its notes match it. This uploads to the release `v0.3.0` if it exists, and
creates it otherwise. To try a local build without notarizing or publishing:
`ALLOW_DIRTY=1 scripts/release.sh 0.3.0 --skip-notarize`.

## Homebrew

Each release pushes its cask to `Casks/triwarden.rb` in
[sinhong2011/homebrew-tap](https://github.com/sinhong2011/homebrew-tap), using the `HOMEBREW_TAP_DEPLOY_KEY` secret
in the `release` environment: the private half of a deploy key that can write to that repository only. To replace
it, make a new key pair, add the public key to the tap under Settings › Deploy keys with write access, and store the
private key as that secret. Users run `brew install sinhong2011/tap/triwarden`. The cask also links `tw` onto the PATH. Homebrew users can update
with `brew upgrade` or in the app; both work.

## CI and release gates

`CI` runs for every PR and main push so required checks also finish on site-only changes. It runs VaultCore
unit tests, HTTPS integration tests against disposable native Vaultwarden 1.38.0, 1.37.5 and 1.30.5 servers, the app
build, an offline compatibility self-test and two UI smoke tests. No development server or signing secrets
are used. `Build app` fails if either the unit or server tests fail, even if its own build could succeed.
The server source revisions and Rust toolchains are pinned in `.github/workflows/ci.yml`; update them
explicitly when adding a new compatibility baseline. Pin `revision` to the commit the tag points to (not the
annotated tag object) and `rust` to the `channel` in that revision's `rust-toolchain.toml`. UI smoke tests cover demo launch/lock and edit/cancel;
they do not replace the broader manual UI, browser interoperability or physical Touch ID checks.
[COMPATIBILITY.md](COMPATIBILITY.md) lists which server behaviour each of these covers, and what to check when a
server changes its API.

Release automation starts from a pushed `vX.Y.Z` tag. The workflow refuses a tag that is not on `main`. When the
tagged commit has no passing push CI (a tag pushed by hand, or a rebuild through **Actions › Release › Run
workflow**), it runs the same CI against that exact commit before the release environment can be used. Releases
before v0.11.0 have lightweight tags; rebuilding one writes its notes from the log.

The Main ruleset requires a pull request and successful `VaultCore tests` and `Build app` checks with an
up-to-date branch, and prevents branch deletion and force pushes. Site deployment has its own build dependency.

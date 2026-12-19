# Triwarden — everyday commands. `make` lists them.
SHELL := /bin/bash
# Machine-specific values (dev box address) go in local.mk, which git ignores.
-include local.mk

DEV_HOST ?= devbox.local
DEV_IP   ?= 192.168.1.50
DEV_PASSWORD ?= chiikawa-dev-password
REGION   ?= us

# Always the local Debug product — never /Applications/Triwarden.app (same bundle id).
APP     := $(CURDIR)/build/Build/Products/Debug/Triwarden.app
BIN     := $(APP)/Contents/MacOS/Triwarden
XCB     := xcodebuild -project Triwarden.xcodeproj -scheme Triwarden -configuration Debug \
	-derivedDataPath $(CURDIR)/build -allowProvisioningUpdates
# A source build carries the latest release tag as its version and `git describe` (tag, commits since, commit,
# -dirty) so Settings and bug reports show exactly what was built. Only scripts/release.sh marks an official release,
# which is what turns on in-app updates.
SOURCE_VERSION  := $(shell git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null | sed 's/^v//')
SOURCE_DESCRIBE := $(shell git describe --tags --always --dirty --match 'v[0-9]*' 2>/dev/null)
STAMP   := $(if $(SOURCE_VERSION),MARKETING_VERSION=$(SOURCE_VERSION)) TW_SOURCE_DESCRIBE=$(SOURCE_DESCRIBE)
# Signing. `team` uses project.yml's Apple team (the maintainer's). Anyone else gets `adhoc`: signed for this Mac only,
# without entitlements, so it builds with no Apple account (AutoFill, the Safari extension and a few Keychain-backed
# features need a team-signed build). Force either with SIGNING=team or SIGNING=adhoc.
TEAM_ID := FX3VR69P5K
SIGNING ?= $(if $(shell security find-certificate -a -c "Apple Development" 2>/dev/null | grep -m1 -o '$(TEAM_ID)'; 	defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null | grep -m1 -o '$(TEAM_ID)'),team,adhoc)
ADHOC   := CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO CODE_SIGN_STYLE=Manual CODE_SIGN_ENTITLEMENTS="" \
	DEVELOPMENT_TEAM="" ENABLE_HARDENED_RUNTIME=NO
SIGN_ARGS := $(if $(filter adhoc,$(SIGNING)),$(ADHOC))
DEV_CA  := $(CURDIR)/DevServer/data/root.crt
# The app is sandboxed, so snapshots land in its App Group container (the only place outside the container it can
# write), and `make snapshots` copies them into build/snapshots.
SNAP_DIR := $(HOME)/Library/Group Containers/FX3VR69P5K.io.github.sinhong2011.triwarden/snapshots

.DEFAULT_GOAL := help
.PHONY: help project build run site extension test bench screenshots license license-keys test-dev selftest selftest-compatibility selftest-ssh-locked selftest-secrets selftest-secrets-online selftest-secrets-interactive selftest-secrets-presentation selftest-cloud snapshots dev-up dev-seed dev-status dev-logs tag release clean

help: ## Show this list
	@awk 'BEGIN {FS = ":.*## "} /^[a-z-]+:.*## / {printf "  \033[1m%-15s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

project: ## Regenerate the Xcode project from project.yml
	@xcodegen generate -q

build: project ## Build the Debug app into build/
	@mkdir -p build
	@echo "Building Triwarden $(or $(SOURCE_DESCRIBE),(no git tags)) with $(SIGNING) signing (build/build.log)"
	@set -o pipefail; $(XCB) $(STAMP) $(SIGN_ARGS) build 2>&1 | tee build/build.log && test -x "$(BIN)"

run: build ## Build and open the Debug app (quits any other Triwarden first)
	@# Launch Services resolves by bundle id; an already-running /Applications copy wins over this path.
	@pkill -x Triwarden 2>/dev/null || true
	@sleep 0.2
	@echo "Opening Debug: $(APP)"
	@open -n "$(APP)"

site: ## Run the website development server
	@pnpm --dir site dev --port 4321

extension: ## Develop the browser extension with WXT (Chrome; BROWSER=firefox for Firefox)
	@cd BrowserExtension/WebExtension && pnpm install --frozen-lockfile && pnpm exec wxt $(if $(BROWSER),-b $(BROWSER),)

test: ## VaultCore unit tests (dev-server tests skip themselves)
	@cd Packages/VaultCore && swift test

test-dev: ## VaultCore tests including both dev Vaultwarden servers and SSO
	@cd Packages/VaultCore && TRIWARDEN_DEV_HOST=$(DEV_IP) TRIWARDEN_DEV_IP=$(DEV_IP) TRIWARDEN_DEV_CA=$(DEV_CA) \
		swift test

selftest: build ## In-app self-test against the dev server (isolated storage)
	@# Momonga's TOTP key on the SSO server, when seed.py saved one (Vaultwarden 1.37+ issues its own).
	@TRIWARDEN_DEV_TOTP_SECRET=$$(cat DevServer/data/totp/18881.totp 2>/dev/null || echo JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP) \
	"$(BIN)" --selftest http://$(DEV_IP):18880 usagi@chiikawarden.test $(DEV_PASSWORD) \
		hachiware@chiikawarden.test $(DEV_PASSWORD) 2>&1

selftest-compatibility: build ## Offline checks for unsupported item types (synthetic data, isolated storage)
	@"$(BIN)" --selftest-compatibility

selftest-ssh-locked: build ## Offline: git signing while the vault is locked (real ssh-keygen, isolated storage)
	@"$(BIN)" --selftest-ssh-locked

selftest-secrets: build ## Signed-app Keychain and Secrets profile checks (isolated records, no real vault)
	@"$(BIN)" --selftest-secrets

.PHONY: selftest-tools-browser selftest-tools-preview
selftest-tools-browser: build ## Isolated tool search, selection and access-persistence checks
	@"$(BIN)" --selftest-tools-browser

selftest-tools-preview: build ## Render synthetic light/dark Tools and Access layouts; print the output folder
	@TRIWARDEN_SNAPSHOT_DIR="$(SNAP_DIR)" "$(BIN)" --selftest-tools-preview

selftest-secrets-online: build ## Native cancellation checks against the dev Vaultwarden at localhost:28880
	@"$(BIN)" --selftest-secrets-online

selftest-secrets-interactive: build ## Dummy-key native CLI launch; requires your Touch ID or Mac password
	@"$(BIN)" --selftest-secrets-interactive

.PHONY: selftest-env-reference-interactive selftest-env-import-online
selftest-env-reference-interactive: build ## Save and launch dummy-key references; requires desktop user authentication
	@"$(BIN)" --selftest-secrets-env-interactive

selftest-env-import-online: build ## Import two dummy keys into the disposable dev vault; keep the source unchanged
	@"$(BIN)" --selftest-env-import-online

selftest-secrets-presentation: build ## Check approval-card visibility while Triwarden is in the background (GUI desktop required)
	@"$(BIN)" --selftest-secrets-presentation

.PHONY: selftest-ssh-presentation
selftest-ssh-presentation: build ## Check standalone SSH approval without opening the vault (synthetic data, GUI desktop required)
	@"$(BIN)" --selftest-ssh-presentation

selftest-security: build ## Self-test plus the steps that sign in again (sign-in approval, password and KDF changes)
	@TRIWARDEN_SELFTEST_SECURITY=1 "$(BIN)" --selftest http://$(DEV_IP):18880 usagi@chiikawarden.test $(DEV_PASSWORD) \
		hachiware@chiikawarden.test $(DEV_PASSWORD) 2>&1

selftest-cloud: build ## Self-test against Bitwarden cloud with the account in .env (REGION=us|eu)
	@test -f .env || { echo "Create .env with BITWARDEN_ACCOUNT=… and BITWARDEN_PASSWORD=… (an empty test account)"; exit 64; }
	@set -a; . ./.env; set +a; "$(BIN)" --selftest-cloud $(REGION) 2>/dev/null

sparkle-keys: build ## One-time: create the update-signing key (kept in your keychain) and put its public half in project.yml
	@BIN=build/SourcePackages/artifacts/sparkle/Sparkle/bin; \
	"$$BIN/generate_keys" >/dev/null; \
	KEY=$$("$$BIN/generate_keys" -p); \
	sed -i '' -E "s|^( *SPARKLE_PUBLIC_KEY: )\"[^\"]*\"|\1\"$$KEY\"|" project.yml; \
	echo "Public key $$KEY written to project.yml — commit it."; \
	echo "For CI, export the private key and store it as the SPARKLE_PRIVATE_KEY secret (see docs/RELEASING.md)."

license-keys: ## One-time: create the license-signing key (kept in your keychain) and put its public half in project.yml
	@security find-generic-password -s triwarden-license-signing >/dev/null 2>&1 && { echo "A signing key already exists in your keychain."; exit 1; } || true
	@set -- $$(swift scripts/license.swift keygen); \
	security add-generic-password -s triwarden-license-signing -a triwarden -w "$$1"; \
	sed -i '' -E "s|^( *TW_LICENSE_PUBLIC_KEY: )\"[^\"]*\"|\1\"$$2\"|" project.yml; \
	echo "Public key $$2 written to project.yml — commit it. Back up the private key: security find-generic-password -s triwarden-license-signing -w"

license: ## Sign a license key: make license NAME="…" EMAIL=… ORDER=…
	@test -n "$(EMAIL)" -a -n "$(ORDER)" || { echo 'usage: make license NAME="Usagi" EMAIL=u@example.com ORDER=12345'; exit 64; }
	@TRIWARDEN_LICENSE_PRIVATE_KEY=$$(security find-generic-password -s triwarden-license-signing -w) \
		swift scripts/license.swift sign "$(NAME)" "$(EMAIL)" "$(ORDER)"

uitest: ## Click-through UI tests in --demo mode (quit any running Triwarden first)
	@xcodebuild -project Triwarden.xcodeproj -scheme Triwarden -derivedDataPath build -allowProvisioningUpdates \
		test -only-testing:TriwardenUITests

snapshots: build ## Render UI snapshots (light + dark) into build/snapshots; ONLY=login,send renders just those
	@set -e -o pipefail; dir=$$(TRIWARDEN_SNAPSHOT_ONLY="$(ONLY)" TRIWARDEN_SNAPSHOT_DIR="$(SNAP_DIR)" "$(BIN)" --snapshot | tail -1); \
		mkdir -p build/snapshots; n=$$(find "$$dir" -name '*.png' -newer "$(BIN)" | wc -l | tr -d ' '); \
		test "$$n" -gt 0 || { echo "No snapshots rendered; check ONLY and the snapshot output."; exit 1; }; \
		find "$$dir" -name '*.png' -newer "$(BIN)" -print0 | xargs -0 -I {} cp -f {} build/snapshots/; \
		echo "$$n images rendered into build/snapshots$(if $(ONLY), (only: $(ONLY)),)"

screenshots: build ## README images (docs/images) and store images (Design/Store) from the demo vault, light and dark
	@python3 scripts/screenshots.py

bench: ## Launch time, idle memory and unlock time into docs/benchmarks.md (RUNS=5; INTERACTIVE=5 adds real unlocks)
	@scripts/bench.sh --runs $(or $(RUNS),5) $(if $(INTERACTIVE),--interactive $(INTERACTIVE),)

dev-up: ## Start the dev servers on the dev box (Vaultwarden ×2, SSO + dex, Mailpit)
	@TRIWARDEN_DEV_HOST=$(DEV_HOST) TRIWARDEN_DEV_IP=$(DEV_IP) DevServer/dev.sh up

dev-seed: ## Seed test accounts and items
	@TRIWARDEN_DEV_HOST=$(DEV_HOST) TRIWARDEN_DEV_IP=$(DEV_IP) DevServer/dev.sh seed

dev-status: ## Dev server containers
	@TRIWARDEN_DEV_HOST=$(DEV_HOST) TRIWARDEN_DEV_IP=$(DEV_IP) DevServer/dev.sh status

dev-logs: ## Dev server logs (SERVICE=vaultwarden|vaultwarden-sso|dex|…)
	@TRIWARDEN_DEV_HOST=$(DEV_HOST) TRIWARDEN_DEV_IP=$(DEV_IP) DevServer/dev.sh logs $(SERVICE)

tag: ## Start a release: tag main as vX.Y.Z and push it (make tag VERSION=0.11.0 [ARGS=--dry-run])
	@test -n "$(VERSION)" || { echo "usage: make tag VERSION=0.11.0 [ARGS=--dry-run]"; exit 64; }
	@scripts/tag-release.sh $(VERSION) $(ARGS)

release: ## Build a release by hand (fallback): make release VERSION=0.11.0 [ARGS=--publish]
	@test -n "$(VERSION)" || { echo "usage: make release VERSION=0.3.0 [ARGS=--publish]"; exit 64; }
	@scripts/release.sh $(VERSION) $(ARGS)

clean: ## Remove build output
	@rm -rf build/Build build/Logs build/snapshots

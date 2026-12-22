#if DEBUG
import AppKit
import AuthenticationServices
import Foundation
import os
import TriCrypto
import VaultwardenAPI

/// Synthetic, offline checks of the shared decoder, the app's mutation boundaries and the menu bar's phase.
@MainActor
enum CompatibilitySelfTest {
    static func runIfRequested() {
        guard CommandLine.arguments.contains("--selftest-compatibility") else { return }
        AccountStore.namespace = "CompatibilitySelfTest"
        AutoFillIdentities.isEnabled = false
        Task {
            var failures = 0
            func check(_ ok: Bool, _ label: String) {
                print(ok ? "PASS" : "FAIL", label)
                if !ok { failures += 1 }
            }
            do {
                let key = try SymmetricKeyPair(combined: Data((0..<64).map(UInt8.init)))
                func enc(_ value: String) throws -> String {
                    try EncString.encrypt(Data(value.utf8), with: key).description
                }
                let blobSync = try JSONSerialization.data(withJSONObject: [
                    "profile": ["id": "user", "email": "user@example.com", "key": ""],
                    "ciphers": [["id": "blob", "type": 1, "name": NSNull(), "data": #"{"format_version":1}"#,
                                 "login": ["password": try enc("not usable")]]] as [[String: Any]]
                ] as [String: Any])
                let blobVault = try VaultDecoder.decode(blobSync, userKey: key)
                check(blobVault.items.first?.kind == .unsupported && blobVault.items.first?.password == nil
                      && blobVault.rawCiphers["blob"] != nil, "opaque sync item stays read-only and out of credentials")
                let sealedBlob = try DataEnvelope.sealBlob(.map([
                    (.text("version"), .text("1")),
                    (.text("content"), .map([
                        (.text("name"), .text("Sealed EU Login")),
                        (.text("notes"), .text("V2 note")),
                        (.text("typeData"), .map([
                            (.text("type"), .text("login")),
                            (.text("username"), .text("eu@example.com")),
                            (.text("password"), .text("s3cr3t")),
                            (.text("uris"), .array([.map([(.text("uri"), .text("https://eu.example.com")), (.text("match"), .null)])])),
                        ])),
                    ])),
                ]), wrappingKey: key)
                let sealedSync = try JSONSerialization.data(withJSONObject: [
                    "profile": ["id": "user", "email": "user@example.com", "key": ""],
                    "ciphers": [["id": "sealed-1", "type": 1, "name": NSNull(), "data": sealedBlob, "favorite": false]] as [[String: Any]]
                ] as [String: Any])
                let sealedVault = try VaultDecoder.decode(sealedSync, userKey: key)
                let sealedItem = sealedVault.items.first
                check(sealedItem?.kind == .login && sealedItem?.name == "Sealed EU Login"
                      && sealedItem?.username == "eu@example.com" && sealedItem?.password == "s3cr3t"
                      && sealedItem?.host == "eu.example.com" && sealedItem?.notes == "V2 note",
                      "V2 sealed cipher blob decodes into a readable login item")
                let editedRaw = try CipherEditor.updatedCipher(raw: sealedVault.rawCiphers["sealed-1"]!,
                                                               edit: CipherEdit(name: "Sealed EU Login 2", password: "new-secret"),
                                                               key: key)
                let editedCipher = try JSONSerialization.jsonObject(with: editedRaw) as! [String: Any]
                let editedSync = try JSONSerialization.data(withJSONObject: [
                    "profile": ["id": "user", "email": "user@example.com", "key": ""],
                    "ciphers": [editedCipher]
                ] as [String: Any])
                let editedItem = try VaultDecoder.decode(editedSync, userKey: key).items.first
                check(editedCipher["name"] is NSNull && editedItem?.name == "Sealed EU Login 2"
                      && editedItem?.password == "new-secret" && editedItem?.passwordHistory.first?.password == "s3cr3t",
                      "editing a V2 sealed cipher re-seals data and keeps history")
                let sendMaterial = try SendCrypto.newKeyMaterial()
                let sendKey = try SendCrypto.key(from: sendMaterial)
                let itemSendBlob = try CipherBlob(kind: .login, edit: CipherEdit(name: "Shared Item", username: "bob", password: "pw")).seal(key: sendKey)
                let itemSendSync = try JSONSerialization.data(withJSONObject: [
                    "profile": ["id": "user", "email": "user@example.com", "key": ""],
                    "ciphers": [] as [Any],
                    "sends": [[
                        "id": "send-item-1", "accessId": "acc1", "type": 2,
                        "name": try EncString.encrypt(Data("Shared Item".utf8), with: sendKey).description,
                        "key": try EncString.encryptBytes(sendMaterial, with: key).description,
                        "data": ["encryptionVersion": 1, "data": itemSendBlob],
                    ] as [String: Any]]
                ] as [String: Any])
                let decodedSend = try VaultDecoder.decode(itemSendSync, userKey: key).sends.first
                check(decodedSend?.kind == .item && decodedSend?.itemFields.contains { $0.value == "bob" } == true
                      && decodedSend?.itemFields.contains { $0.secret && $0.value == "pw" } == true,
                      "Item Send unseals its V2 cipher blob into readable fields")
                let multi = Set(["a", "c", "b"])
                check(VaultItemDrag.itemIDs(dragging: "b", multiSelection: multi, ordered: ["a", "b", "c", "d"]) == ["a", "b", "c"]
                      && VaultItemDrag.count(dragging: "b", multiSelection: multi) == 3,
                      "dragging a multi-selected item carries all selected items in list order")
                check(VaultItemDrag.itemIDs(dragging: "d", multiSelection: multi, ordered: ["a", "b", "c", "d"]) == ["d"]
                      && VaultItemDrag.count(dragging: "d", multiSelection: multi) == 1,
                      "dragging an unselected item carries only that item")
                let preset = APIKeyTemplate.fields
                check(preset.contains { $0.name == APIKeyTemplate.environmentField && $0.kind == .text && $0.value == "API_KEY" },
                      "new API keys include an explicit default variable")
                var apiEdit = CipherEdit(name: "Synthetic API key")
                apiEdit.customFields = [CustomField(name: APIKeyTemplate.keyField, value: "triwarden-test-only", kind: .hidden),
                                        CustomField(name: APIKeyTemplate.serviceField, value: "Anthropic", kind: .text),
                                        CustomField(name: APIKeyTemplate.environmentField, value: "MY_APP_TOKEN", kind: .text)]
                let apiData = try CipherEditor.newCipher(kind: .secureNote, edit: apiEdit, key: key)
                var apiCipher = try JSONSerialization.jsonObject(with: apiData) as! [String: Any]
                apiCipher["id"] = "api-key-synthetic"
                check(apiCipher["type"] as? Int == 2 && !String(decoding: apiData, as: UTF8.self).contains("triwarden-test-only"),
                      "API key preset uses an encrypted standard Secure Note")
                let apiSync = try JSONSerialization.data(withJSONObject: ["profile": ["id": "synthetic", "email": "test@example.com", "key": ""], "ciphers": [apiCipher]])
                let apiItem = try VaultDecoder.decode(apiSync, userKey: key, accountId: "synthetic").items[0]
                check(apiItem.isAPIKey && apiItem.apiKeyVariable == "MY_APP_TOKEN" && apiItem.fields.contains { $0.secret && $0.value == "triwarden-test-only" },
                      "API key round-trip preserves a custom variable instead of replacing it with the service suggestion")
                var legacyAPI = apiItem
                legacyAPI.customFields.removeAll { $0.name == APIKeyTemplate.environmentField }
                check(legacyAPI.apiKeyVariable == "ANTHROPIC_API_KEY", "older API keys retain their service-based variable fallback")
                var duplicateAPI = apiItem
                duplicateAPI.customFields.append(CustomField(name: APIKeyTemplate.keyField, value: "other", kind: .hidden))
                check(!duplicateAPI.isAPIKey, "ambiguous API key fields are not offered as a preset binding")
                let presetIDs = APIKeyTemplate.primaryFieldIDs(in: apiItem.customFields)
                check(presetIDs.count == 3 && apiItem.customFields.contains { $0.name == APIKeyTemplate.environmentField && presetIDs.contains($0.id) },
                      "the default variable is a primary editor field")
                let extras = duplicateAPI.customFields.filter { !presetIDs.contains($0.id) }
                check(extras.count == 1 && extras[0].value == "other", "duplicate reserved fields remain visible for repair")
                var duplicateVariable = apiItem.customFields
                let extraVariable = CustomField(name: APIKeyTemplate.environmentField, value: "OTHER_TOKEN", kind: .text)
                duplicateVariable.append(extraVariable)
                check(!APIKeyTemplate.primaryFieldIDs(in: duplicateVariable).contains(extraVariable.id),
                      "duplicate variable metadata remains editable under Additional fields")
                var archivedAPI = apiItem; archivedAPI.archived = .now
                var trashedAPI = apiItem; trashedAPI.isDeleted = true
                check(VaultSection.apiKeys.includes(apiItem) && !VaultSection.apiKeys.includes(archivedAPI) && !VaultSection.apiKeys.includes(trashedAPI),
                      "API key navigation respects archive and trash")
                let future: [String: Any] = [
                    "id": "future", "type": 99, "name": try enc("Future item"), "folderId": "folder",
                    "revisionDate": "2026-10-12T00:00:00Z", "favorite": true,
                    // A future type may reuse known keys. None of these may become usable credentials.
                    "notes": try enc("synthetic private note"),
                    "login": ["username": try enc("synthetic user"), "password": try enc("synthetic password"),
                              "totp": try enc("JBSWY3DPEHPK3PXP"), "uris": [["uri": try enc("https://example.com")]]],
                    "fields": [["name": try enc("token"), "value": try enc("synthetic token"), "type": 0]],
                    "future": ["UpperCaseKey": [NSNull(), false, 0, "", "測試"]]
                ]
                let known: [[String: Any]] = try (1...8).map { type in
                    ["id": "known-\(type)", "type": type, "name": try enc("Known \(type)")]
                }
                // A bank account with a property this version doesn't know: shown, kept, and still editable.
                let bank: [String: Any] = ["id": "bank", "type": 6, "name": try enc("Everyday"),
                    "bankAccount": ["bankName": try enc("Maple CU"), "iban": try enc("GB00 0000"), "overdraftLimit": try enc("500")]]
                let data = try JSONSerialization.data(withJSONObject: [
                    "profile": ["id": "synthetic", "email": "synthetic@example.com", "key": ""],
                    "folders": [["id": "folder", "name": try enc("Work")]], "ciphers": known + [bank, future]
                ])
                let decoded = try VaultDecoder.decode(data, userKey: key, accountId: "compatibility")
                let item = decoded.items.first { $0.id == "future" }!
                check(decoded.items.count == 10 && decoded.hiddenCount == 0, "unknown item remains discoverable")
                let bankItem = decoded.items.first { $0.id == "bank" }!
                check(bankItem.kind == .bankAccount && bankItem.username == "Maple CU"
                      && bankItem.fields.contains { $0.value == "GB00 0000" && $0.secret }
                      && bankItem.properties["overdraftLimit"] == "500" && bankItem.fields.contains { $0.label == "Overdraft limit" },
                      "bank account decodes its fields, subtitle and a property added later")
                check(VaultSection.documents.includes(bankItem) && !VaultSection.identities.includes(bankItem)
                      && bankItem.password == nil && bankItem.websites.isEmpty,
                      "bank account lists under Documents and never as a login")
                for kind in [VaultItem.Kind.bankAccount, .driversLicense, .passport] {
                    let keys = DocumentFormLayout.groups(for: kind).flatMap { $0.rows.joined().map(\.key) }
                    check(keys.count == Set(keys).count && Set(keys) == Set(DocumentField.fields(for: kind.documentKind!).map(\.key)),
                          "the \(kind) form lays out every Bitwarden field exactly once")
                }
                check(item.kind == .unsupported && item.unsupportedType == 99 && !item.isSupported,
                      "server type is retained without login fallback")
                check(item.name == "Future item" && item.folderName == "Work" && item.favorite && item.revised != nil,
                      "shared metadata remains readable")
                check(item.username == nil && item.password == nil && item.totp == nil && item.notes == nil &&
                      item.websites.isEmpty && item.fields.isEmpty && item.passkeys.isEmpty && item.attachments.isEmpty,
                      "unknown payload never becomes credentials or visible fields")
                check(decoded.items.filter(\.isSupported).count == 9, "all known item types (1–8) are supported")
                let raw = try JSONSerialization.jsonObject(with: decoded.rawCiphers["future"]!) as! NSDictionary
                check(raw == future as NSDictionary, "raw unknown payload is retained losslessly")

                let account = SavedAccount(id: "compatibility", email: "synthetic@example.com", serverKind: "selfHosted",
                                           serverURL: "https://example.invalid", kdf: .pbkdf2(iterations: 600_000), protectedUserKey: "")
                AccountStore.saveCache(data, account.id)
                defer { AccountStore.erase(account.id) }
                let session = AccountSession(account: account, userKey: key,
                    makeClient: { VaultClient(environment: $0, deviceIdentifier: "synthetic") }, makeSession: { .shared })
                check(session.items.first { $0.id == "future" }?.unsupportedType == 99,
                      "unknown item survives an offline cache reopen")
                try session.requireWritableItems(["known-1", "known-5", "known-6", "known-7", "known-8"])
                let writes: [(String, () async throws -> Void)] = [
                    ("edit", { try await session.update("future", edit: CipherEdit(name: "changed")) }),
                    ("move", { try await session.update("future", edit: CipherEdit(folderId: .some(nil))) }),
                    ("trash", { try await session.trash("future") }),
                    ("restore", { try await session.restore("future") }),
                    ("delete", { try await session.deleteForever("future") }),
                    ("archive", { try await session.archive("future") }),
                    ("unarchive", { try await session.unarchive("future") }),
                    ("share", { try await session.share("future", organizationId: "org", collectionIds: []) }),
                    ("collections", { try await session.setCollections("future", collectionIds: []) }),
                    ("add attachment", { try await session.addAttachment("future", name: "synthetic", contents: Data()) }),
                    ("delete attachment", { try await session.deleteAttachment("future", "attachment") }),
                    ("mixed batch", { try await session.bulk(.trash, ids: ["known-1", "future"]) })
                ]
                for (label, write) in writes {
                    do { try await write(); check(false, "reject \(label)") }
                    catch CipherEditor.CompatibilityError.unsupportedType(99) { check(true, "reject \(label) before a request") }
                    catch { check(false, "reject \(label) with compatibility error") }
                }
                check(AccountStore.loadCache(account.id) == data, "rejected operations leave encrypted cache unchanged")

                let model = AppModel()
                let browser = ForegroundContext(app: "Safari", bundleID: "com.apple.Safari", pid: 0, host: "example.com")
                model.items = (0..<9).map { i in
                    VaultItem(id: "site-\(i)", name: "Example", username: nil, host: nil, password: nil,
                              totp: nil, notes: nil, uris: ["https://other.test", "https://login.example.com"],
                              favorite: false, isDeleted: i == 0, archived: i == 1 ? .now : nil)
                }
                let expectedIDs = (2...7).map { "site-\($0)" }
                check(browser.items(in: model).map(\.id) == expectedIDs, "first six live logins match a secondary URI")
                check(browser.items(in: model).map(\.id) == expectedIDs, "cached front-tab matches preserve order")
                model.items[2].isDeleted = true
                check(browser.items(in: model).first?.id == "site-3", "deleting an item invalidates front-tab matches")
                var other = browser
                other.host = nil
                check(other.items(in: model).isEmpty, "pending tab lookup offers no stale logins")
                other.host = "unrelated.test"
                check(other.items(in: model).isEmpty, "another site cannot reuse front-tab matches")
                model.items = []
                check(model.frontTabMatches == nil && browser.items(in: model).isEmpty, "clearing the vault drops matches")
                model.items = decoded.items
                model.previewUnlocked = true
                model.foreground = browser
                model.foregroundPinned = true
                let palette = QuickSearchController(model: model)
                palette.show()
                let panel = NSApp.windows.first { $0 is QuickSearchPanel && $0.isVisible }
                palette.close()
                check(panel?.isVisible == false, "palette releases the window synchronously")
                palette.show()
                try await Task.sleep(for: .milliseconds(150))
                check(panel?.isVisible == true, "a rapid reopen survives the previous dismissal")
                palette.close()
                model.foregroundPinned = false
                model.foreground = nil
                model.beginEditing(EditRequest(mode: .edit(item)))
                check(model.editing == nil, "edit form cannot open")
                model.beginEditing(EditRequest(mode: .clone(item)))
                check(model.editing == nil, "clone form cannot open")
                await model.bulk(.trash, ["known-1", "future"])
                await model.toggleFavorite(item)
                await model.setArchived(item, true)
                check(model.items == decoded.items, "mixed batch and single actions cannot optimistically mutate unsupported items")
                check(model.itemContextActions(item).allSatisfy { !$0.enabled }, "context menu offers no unsafe actions")

                // The menu bar follows the window's phase: with nothing signed in there is no vault to unlock.
                model.previewUnlocked = false
                for (label, phase) in [("login", AppModel.Phase.login), ("two-step", .twoFactor(providers: [])),
                                       ("device verification", .deviceVerification), ("SSO password", .ssoPassword)] {
                    model.phase = phase
                    check(model.isSignedOut && !model.isUnlocked && !model.hasOpenVault, "menu bar offers a sign-in while \(label)")
                }
                model.phase = .locked
                check(!model.isSignedOut && !model.isUnlocked && !model.hasOpenVault, "menu bar offers an unlock for a locked vault")
                model.previewUnlocked = true
                model.phase = .login
                check(!model.isSignedOut && model.hasOpenVault, "an open vault is not signed out, even on the login screen")

                // AutoFill PIN unlock (persistent + session bridge).
                let pinAccount = SavedAccount(id: "autofill-pin", email: "pin@example.com", serverKind: "selfHosted",
                                              serverURL: "https://example.invalid", kdf: .pbkdf2(iterations: 600_000), protectedUserKey: "")
                for salt in [nil, "CaseSensitiveABcd1234"] as [String?] {
                    var saved = pinAccount
                    saved.passwordSalt = salt
                    saved.protectedUserKey = try MasterPasswordChange(email: saved.email, newPassword: "fixture",
                                                                      kdf: saved.kdf, userKey: key, salt: salt).protectedUserKey
                    try AccountStore.saveForLogin(saved)
                    check(AccountStore.unlock(saved.id, password: "fixture")?.combined == key.combined,
                          salt == nil ? "offline unlock with legacy email" : "offline unlock with saved server salt")
                }
                try AccountStore.saveForLogin(pinAccount)
                check(AppModel().accounts.contains { $0.id == pinAccount.id },
                      "Settings lists the signed-in account after reloading from disk")
                // Make a regular file occupy the account directory to simulate a refused write.
                var blocked = pinAccount
                blocked.id = UUID().uuidString
                let obstruction = AccountStore.metadataURL(blocked.id)
                try Data().write(to: obstruction)
                defer { try? FileManager.default.removeItem(at: obstruction) }
                do {
                    try AccountStore.saveForLogin(blocked)
                    check(false, "a failed account write must stop sign-in")
                } catch {
                    check(!AccountStore.accounts().contains { $0.id == blocked.id },
                          "a failed account write stops sign-in without a phantom account")
                }
                defer {
                    AccountStore.erase(pinAccount.id)
                    SessionPINBridge.stop()
                }
                let loginCipher: [String: Any] = [
                    "id": "pin-login-1",
                    "type": 1,
                    "name": try enc("Example Login"),
                    "login": [
                        "username": try enc("alex@example.com"),
                        "password": try enc("hunter2-secret"),
                        "uris": [["uri": try enc("https://example.com")]]
                    ]
                ]
                let pinSync = try JSONSerialization.data(withJSONObject: [
                    "profile": ["id": "pin", "email": "pin@example.com", "key": ""],
                    "ciphers": [loginCipher]
                ])
                AccountStore.saveCache(pinSync, pinAccount.id)

                // 1) Persistent PIN in AutoFillState: wrong PIN counts down, right PIN unlocks and fills.
                try AccountStore.enablePIN("2468", userKey: key, persistent: true, pinAccount.id)
                let autoFill = AutoFillState()
                var filled: (String, String)?
                autoFill.completePassword = { filled = ($0, $1) }
                autoFill.begin(mode: .password,
                               services: [ASCredentialServiceIdentifier(identifier: "example.com", type: .domain)],
                               preselect: "pin-login-1")
                autoFill.selectedAccountID = pinAccount.id
                check(autoFill.pinEnabled && !autoFill.unlocked, "AutoFill detects persistent PIN for the selected account")
                await autoFill.unlockWithPIN("1111")
                check(!autoFill.unlocked && (autoFill.error?.contains("4") == true),
                      "AutoFill wrong PIN reports remaining tries")
                await autoFill.unlockWithPIN("2468")
                check(autoFill.unlocked && autoFill.verifiedThisRequest && filled?.0 == "alex@example.com" && filled?.1 == "hunter2-secret",
                      "AutoFill right PIN unlocks the vault and fills the preselected login")

                // 2) Five wrong PINs in AutoFill erase the PIN and disable PIN mode.
                autoFill.begin(mode: .password,
                               services: [ASCredentialServiceIdentifier(identifier: "example.com", type: .domain)],
                               preselect: nil)
                autoFill.selectedAccountID = pinAccount.id
                for _ in 0..<AccountStore.pinAttempts { await autoFill.unlockWithPIN("9999") }
                check(!autoFill.unlocked && !autoFill.pinEnabled && !AccountStore.isPINEnabled(pinAccount.id),
                      "AutoFill turns PIN unlock off after five wrong tries")

                // 3) Session PIN (default, never written to disk) is served over SessionPINBridge to AutoFill.
                try AccountStore.enablePIN("1357", userKey: key, persistent: false, pinAccount.id)
                check(!AccountStore.isPINPersistent(pinAccount.id) && SessionPINBridge.isServerRunning,
                      "session PIN stays off disk and starts the local bridge")
                check(SessionPINBridge.clientHasPIN(pinAccount.id),
                      "AutoFill client sees session PIN while Triwarden is running")
                if case .wrong(let left)? = SessionPINBridge.clientUnlock(pinAccount.id, pin: "0000") {
                    check(left == 4, "session PIN bridge counts wrong tries")
                } else {
                    check(false, "session PIN bridge counts wrong tries")
                }
                if case .unlocked(let openedKey)? = SessionPINBridge.clientUnlock(pinAccount.id, pin: "1357") {
                    check(openedKey.encryptionKey == key.encryptionKey && openedKey.macKey == key.macKey,
                          "session PIN bridge unlocks the exact user key")
                } else {
                    check(false, "session PIN bridge unlocks the exact user key")
                }
                let notifiedErase = OSAllocatedUnfairLock(initialState: false)
                let prevCallback = AccountStore.onSessionPINChange
                AccountStore.onSessionPINChange = { notifiedErase.withLock { $0 = true } }
                defer { AccountStore.onSessionPINChange = prevCallback }
                for _ in 0..<AccountStore.pinAttempts { _ = SessionPINBridge.clientUnlock(pinAccount.id, pin: "0000") }
                check(!AccountStore.isPINEnabled(pinAccount.id) && !SessionPINBridge.isServerRunning && notifiedErase.withLock { $0 },
                      "five wrong session PINs over the bridge erase the PIN, stop the bridge and notify the app")

                // 4) Stopping the bridge (as on app quit) makes the session PIN unavailable.
                try AccountStore.enablePIN("7777", userKey: key, persistent: false, pinAccount.id)
                check(SessionPINBridge.clientHasPIN(pinAccount.id), "re-enabled session PIN is reachable over the bridge")
                SessionPINBridge.stop()
                check(!SessionPINBridge.clientHasPIN(pinAccount.id), "stopping the bridge makes the session PIN unavailable")
            } catch {
                check(false, "synthetic compatibility fixture: \(error)")
            }
            print("Compatibility self-test: \(failures) failure(s)")
            exit(failures == 0 ? 0 : 1)
        }
    }
}
#endif

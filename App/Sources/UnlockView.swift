import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import SwiftUI

/// Signed in, vault locked: a vault door fills the window, the master password goes in at its hub (Touch ID just
/// under it), and the account pill sits below. Works offline.
struct UnlockView: View {
    /// Where the door sits in a window of this size (shared with the gate's plates, so they match it exactly).
    static func doorLayout(_ size: CGSize) -> (radius: CGFloat, center: CGPoint) {
        let top: CGFloat = 40
        // Bottom strip: "Not you? Log out" above the account pill.
        let bottom: CGFloat = 100
        let outer = max(130, min((size.width - 32) / 2, (size.height - top - bottom) / 2))
        return (outer / DoorGeometry.frameOuter, CGPoint(x: size.width / 2, y: top + (size.height - top - bottom) / 2))
    }

    @Environment(AppModel.self) private var model
    @Environment(\.vaultDoorFrozen) private var frozen
    @State private var password = ""
    /// With a PIN set, the hub asks for it; this switches to the master password instead.
    @State private var usePassword = false
    @State private var turns = 0
    @State private var errorAt: Date?
    /// While the door assembles itself after a lock, the hub's controls wait.
    @State private var assembling = false
    /// Touch ID cannot present until this specific unlock window is active and key.
    @State private var windowIsInteractive = false
    /// Set after `onAppear` has established whether the door is still assembling.
    @State private var unlockUIReady = false
    /// Asks the password field to take the keyboard. A plain flag, because a FocusState that no view is
    /// attached to with `.focused(_:)` ignores every write, so the request never reached the field.
    @State private var focused = false
    /// The vault door: the Classic lock screen only (Transparent: the blurred desktop and the field, no door).
    @AppStorage(Pref.lockScreen) private var lockScreen = LockScreenStyle.classic.rawValue
    private var showDoor: Bool { LockScreenStyle.showsDoor(style: lockScreen) }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let (radius, center) = Self.doorLayout(size)
            let opening = model.unlockOpening || frozen?.opened != nil
            let hubHidden = opening || assembling || (frozen?.closed ?? 1) < 0.5

            ZStack {
                // A layer over the (empty, locked) vault: frosted, then the door's own room on top.
                LockBackdrop()

                if showDoor {
                    VaultDoorStage(radius: radius, center: center, typed: frozen?.typed ?? password.count, turns: turns,
                                   busy: frozen?.busy ?? model.isBusy, errorAt: errorAt, openedAt: model.unlockOpenedAt, closedAt: model.lockClosedAt)
                }

                // The hub's controls; with the door they sit at its centre (Classic), without it in the middle of the window.
                let core = DoorCore(password: $password, focused: $focused, pinMode: pinMode, hasPIN: hasPIN,
                                    accountDoor: model.accountDoor != nil,
                                    showLockIcon: showDoor,
                                    touchIDReady: unlockUIReady && !hubHidden && windowIsInteractive,
                                    switchMode: { usePassword.toggle(); password = ""; model.errorMessage = nil; focused = true },
                                    submit: submit)
                    .shake(on: errorAt)

                if showDoor {
                    core
                        .frame(width: radius * DoorGeometry.core * 2 * 0.84)
                        .position(center)
                        .opacity(hubHidden ? 0 : 1)
                        .scaleEffect(hubHidden ? 0.9 : 1)
                        .blur(radius: hubHidden ? 6 : 0)
                        .animation(.easeOut(duration: 0.25), value: assembling)
                } else {
                    // Transparent: who is unlocking above the field, centered like the macOS lock screen.
                    VStack(spacing: 16) {
                        AccountLine()
                            .padding(.horizontal, 24)
                            .opacity(opening ? 0 : 1)
                        core.frame(width: 280)
                    }
                    .position(x: size.width / 2, y: size.height / 2)
                    .opacity(hubHidden ? 0 : 1)
                }

                // An SSH signature brought the window forward: say who is waiting, and offer a way to refuse.
                if let request = model.sshAgent?.unlockRequest {
                    SSHUnlockBanner(request: request) { model.sshAgent?.cancelUnlockRequest() }
                        .frame(maxWidth: 460)
                        .padding(.horizontal, 24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, 44)
                        .opacity(opening ? 0 : 1)
                        .transition(.opacity)
                } else if let pending = model.pendingCredentialExchange {
                    HStack(spacing: 12) {
                        Image(systemName: "square.and.arrow.down.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Ready to import from \(pending.sourceName)")
                                .font(.system(size: 13, weight: .semibold))
                            Text(pending.preview.items.isEmpty
                                 ? "Unlock your vault to see why these items can't be imported."
                                 : "Unlock your vault to review \(pending.preview.items.count) items.")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button("Cancel") { model.cancelPendingCredentialExchange() }
                            .buttonStyle(.appSecondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: .rect(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                    .frame(maxWidth: 460)
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 44)
                    .opacity(opening ? 0 : 1)
                    .transition(.opacity)
                }

                if showDoor {
                    accountFooter
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 20)
                        .opacity(opening ? 0 : 1)
                } else {
                    logOutLine
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 20)
                        .opacity(opening ? 0 : 1)
                }
            }
            // The calm unlock fades the controls quickly, then the gate's plates (which don't carry them) cover the door.
            .animation(.easeIn(duration: model.unlockOpenedAt == nil ? AppModel.gateFade : 0.28), value: opening)
        }
        .ignoresSafeArea()
        .background { UnlockWindowReadinessProbe { windowIsInteractive = $0 } }
        // An account's door (other accounts open behind it): Esc goes back to all of them.
        .background {
            if model.accountDoor != nil {
                Button("") { model.accountFocus = nil }.keyboardShortcut(.cancelAction).hidden()
            }
        }
        // Switched to another locked account from the pill: start clean.
        .onChange(of: model.accountDoor) { _, door in
            guard door != nil else { return }
            password = ""; usePassword = false; focused = true
        }
        .onAppear {
            focused = true
            // Locked from the vault: the door closes over it.
            // (The gate closes first; the door's own timing comes from model.lockClosedAt, shared by every copy.)
            // Without the full door animation (no lockClosedAt), the gate's plates part onto a still door and the
            // controls fade in.
            if model.lockClosing {
                assembling = true
                let wait = model.lockClosedAt.map { max(0, $0.timeIntervalSinceNow) + 0.56 } ?? 0.06
                Task {
                    try? await Task.sleep(for: .seconds(wait))
                    assembling = false
                }
            }
            unlockUIReady = true
        }
        .onDisappear { unlockUIReady = false }
        .onChange(of: model.errorMessage) { _, message in
            // A wrong password: the light warms to red and the tumblers rewind to an empty field.
            guard message != nil else { return }
            errorAt = .now
            password = ""
            // Next turn: clearing the field in the same frame steals focus again.
            Task { @MainActor in focused = true }
        }
        .onChange(of: model.isBusy) { _, busy in
            // Key derivation disables the field and drops first responder. Return it once that ends in failure.
            guard !busy, model.errorMessage != nil else { return }
            Task { @MainActor in focused = true }
        }
        .onChange(of: password.count) { old, new in
            guard showDoor else { return }
            // The pins repeat every 12 notches, so a paste (or a clear) only needs the shortest turn to the same place;
            // one character at a time clicks a single notch.
            var delta = (new - old) % 12
            if delta > 6 { delta -= 12 } else if delta < -6 { delta += 12 }
            let paste = abs(new - old) > 1
            withAnimation(paste ? .easeInOut(duration: 0.7) : .spring(duration: 0.5, bounce: 0.1)) { turns += delta }
        }
        .onChange(of: password) { _, typed in if !typed.isEmpty, model.errorMessage != nil { model.errorMessage = nil } }
        .onChange(of: password.count) { _, count in if showDoor { model.doorDial.typed = count } }
        .onChange(of: turns) { _, turns in if showDoor { model.doorDial.turns = turns } }
    }

    /// "Not you? Log out" (all accounts only) above the account pill.
    private var accountFooter: some View {
        VStack(spacing: 10) {
            logOutLine
            // Account pill.
            AccountLine()
                .padding(.horizontal, 24)
        }
    }

    @ViewBuilder
    private var logOutLine: some View {
        if model.accountDoor == nil {
            HStack(spacing: 4) {
                Text("Not you?").foregroundStyle(.secondary)
                Button("Log out") { model.confirmLogOut(model.unlockTarget?.id) }
                    .buttonStyle(.plain).foregroundStyle(.primary).underline()
            }
            .font(.system(size: 11))
        }
    }

    private var hasPIN: Bool { model.unlockTarget.map { model.isPINEnabled($0.id) } ?? false }
    private var pinMode: Bool { hasPIN && !usePassword }

    private func submit() {
        guard !password.isEmpty, !model.isBusy, !model.unlockOpening else { return }
        let typed = password
        Task { if pinMode { await model.unlockWithPIN(typed) } else { await model.unlock(password: typed) } }
    }
}

/// What sits in the door's hub: the master password and what's happening.
private struct DoorCore: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Binding var password: String
    var focused: Binding<Bool>
    /// Asking for the PIN rather than the master password.
    var pinMode = false
    var hasPIN = false
    /// One account's door over the open vault: the way out is back to all accounts, not logging out.
    var accountDoor = false
    /// Drawn in the Classic door hub; Transparent anchors with the account pill above the field instead.
    var showLockIcon = true
    var touchIDReady = false
    var switchMode: () -> Void = {}
    let submit: () -> Void

    var body: some View {
        let dark = scheme == .dark
        VStack(spacing: 12) {
            if showLockIcon {
                Image(systemName: model.unlockOpening ? "lock.open.fill" : "lock.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityHidden(true)
            }

            UnlockCapsuleField(pinMode: pinMode, password: $password, focused: focused, submit: submit)

            // Touch ID just under the field: an icon that names itself on hover, or while it prompts.
            if model.touchIDEnabled { InlineTouchID(ready: touchIDReady) }

            Group {
                if let message = model.errorMessage {
                    Text(message).foregroundStyle(dark ? Color(red: 1, green: 0.55, blue: 0.55) : Color(red: 0.8, green: 0.2, blue: 0.2))
                } else if model.isBusy {
                    Text("Turning the tumblers…").foregroundStyle(.secondary)
                } else {
                    UnlockReturnHint(hasInput: !password.isEmpty)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1).minimumScaleFactor(0.8)
            .contentTransition(.opacity)
            .animation(.easeOut(duration: 0.2), value: model.errorMessage)
            .animation(.easeOut(duration: 0.2), value: model.isBusy)

            if hasPIN || accountDoor {
                HStack(spacing: 4) {
                    if hasPIN {
                        Button(pinMode ? "Use master password" : "Use PIN", action: switchMode)
                            .buttonStyle(.plain).foregroundStyle(.primary).underline()
                        if accountDoor { Text(verbatim: "·").foregroundStyle(.tertiary) }
                    }
                    if accountDoor {
                        Button("Show all accounts") { model.accountFocus = nil }
                            .buttonStyle(.plain).foregroundStyle(.primary).underline()
                            .help(Text("Back to the open accounts (Esc)"))
                    }
                }
                .font(.system(size: 11))
                .padding(.top, -4)
            }
        }
    }
}

/// "Press return to unlock", once the field has something to submit. Empty, the line stays so the door doesn't jump.
struct UnlockReturnHint: View {
    var hasInput: Bool

    var body: some View {
        Text("Press ↵ to unlock")
            .foregroundStyle(.tertiary)
            .opacity(hasInput ? 1 : 0)
            .accessibilityLabel(Text("Press Return to unlock"))
            .accessibilityHidden(!hasInput)
            .animation(.easeOut(duration: 0.2), value: hasInput)
    }
}

/// The master password (or PIN) in a capsule with its unlock arrow: the door's hub and a locked account's pane.
struct UnlockCapsuleField: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    var pinMode = false
    @Binding var password: String
    var focused: Binding<Bool>
    let submit: () -> Void

    var body: some View {
        let dark = scheme == .dark
        HStack(spacing: 4) {
            PasswordField(title: pinMode ? "PIN" : "Master password", text: $password, look: .plain,
                          prompt: pinMode ? "PIN" : "Master password",
                          isFocused: focused, onSubmit: submit, autofill: false)
                .font(.system(size: 13))
            Button(action: submit) {
                ZStack {
                    if model.isBusy {
                        ProgressView().controlSize(.mini).tint(.white)
                    } else {
                        Image(systemName: "arrow.right").font(.system(size: 11, weight: .bold))
                    }
                }
                .foregroundStyle(password.isEmpty ? Color.secondary : Color.white)
                .frame(width: 26, height: 26)
                .background(password.isEmpty ? Color.primary.opacity(0.08) : Color.brandButton, in: .circle)
                .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
            .disabled(password.isEmpty || model.isBusy)
            .help(Text("Unlock"))
            .accessibilityLabel(Text("Unlock"))
            .animation(.easeOut(duration: 0.15), value: password.isEmpty)
        }
        .padding(.leading, 14).padding(.trailing, 5)
        .frame(height: 36)
        .background(dark ? Color.black.opacity(0.35) : Color.white.opacity(0.9), in: .capsule)
        // The whole capsule takes the pointer: the unlock arrow while it's disabled (nothing typed yet) and the margins
        // around it would otherwise let a drag through to the Transparent lock's backdrop, which moves the window.
        .contentShape(.capsule)
        .overlay(Capsule().strokeBorder(focused.wrappedValue ? Color.primary.opacity(dark ? 0.35 : 0.3) : Color.primary.opacity(0.1),
                                        lineWidth: focused.wrappedValue ? 1.5 : 1))
        .animation(.easeOut(duration: 0.15), value: focused.wrappedValue)
    }
}

/// Whose vault this is, as a quiet pill that opens a menu: the other accounts on this Mac, and adding one.
private struct AccountLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Menu {
            if model.accounts.count > 1 {
                ForEach(model.accounts, id: \.id) { account in
                    Button {
                        if model.accountDoor != nil {
                            // Over the open vault: switch the focus (an open account just lifts the door).
                            model.accountFocus = account.id
                        } else {
                            model.unlockTargetID = account.id
                        }
                        model.errorMessage = nil
                    } label: {
                        if account.id == model.unlockTarget?.id {
                            Label { Text(verbatim: account.email) } icon: { Image(systemName: "checkmark") }
                        } else {
                            Text(verbatim: account.email)
                        }
                    }
                }
                Divider()
            }
            Button("Add Account…", systemImage: "person.badge.plus") {
                model.beginAddAccount(sameServerAs: model.unlockTarget)
            }
        } label: {
            label
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true)
        .help(Text(model.accounts.count > 1 ? "Switch account" : "Add another account"))
    }

    private var label: some View {
        let account = model.unlockTarget
        let dark = scheme == .dark
        return HStack(spacing: 8) {
            if let account { AccountAvatar(account: account, size: 24) }
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: account?.email ?? "").font(.system(size: 12, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                Text(verbatim: account?.serverSummary ?? "").font(.system(size: 10)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
        }
        .padding(.leading, 6).padding(.trailing, 14).padding(.vertical, 5)
        .background(dark ? Color.white.opacity(0.06) : Color.white.opacity(0.7), in: .capsule)
        .overlay(Capsule().strokeBorder(Color.primary.opacity(dark ? 0.1 : 0.08)))
        .contentShape(.capsule)
        .accessibilityElement(children: .combine)
    }
}

/// Embedded Touch ID prompt (the system's own sensor glyph) that unseals every enrolled account in place.
private struct InlineTouchID: View {
    @Environment(AppModel.self) private var model
    var ready: Bool
    @State private var context = LAContext()
    @State private var attempt = 0
    @State private var prompting = false
    @State private var autoAttempted = false
    @State private var retryWhenReady = false
    @State private var usedSoftRetry = false
    @State private var readyCycle = 0
    @State private var hovering = false
    @State private var labelWidth: CGFloat = 0

    @Environment(\.colorScheme) private var scheme

    /// Touch ID prompts inline in the sensor glyph. The Mac password (or Apple Watch) needs the system's own sheet:
    /// the embedded view can't take a password, so binding it there would wait forever.
    private var inline: Bool { model.quickUnlock == .touchID }

    var body: some View {
        let dark = scheme == .dark
        let open = hovering || prompting
        HStack(spacing: 0) {
            ZStack {
                // The system glyph only draws during a prompt; show ours otherwise.
                Image(systemName: model.quickUnlock.symbol).font(.system(size: 17)).foregroundStyle(.secondary)
                    .opacity(prompting ? 0 : 1)
                if inline { TouchIDGlyph(context: context).opacity(prompting ? 1 : 0) }
            }
            .frame(width: 24, height: 24)
            .padding(.leading, 8)

            Text("Use \(model.quickUnlock.name) to unlock").font(.system(size: 12, weight: .semibold))
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { labelWidth = $0 }
                .padding(.leading, 8).padding(.trailing, 10)
                .opacity(open ? 1 : 0)
                .frame(width: open ? labelWidth + 18 : 0, alignment: .leading)
                .clipped()
        }
        .padding(.trailing, 8)
        .frame(height: 36, alignment: .leading)
        // Closed, it's just the glyph; hovering wraps it in the pill that names it.
        .background(open ? AnyShapeStyle(dark ? Color.white.opacity(0.06) : Color.white.opacity(0.7)) : AnyShapeStyle(.clear),
                    in: .capsule)
        .overlay(Capsule().strokeBorder(open ? Color.primary.opacity(dark ? 0.1 : 0.08) : .clear))
        .clipShape(.capsule)
        .contentShape(.capsule)
        .onHover { h in withAnimation(.snappy(duration: 0.28, extraBounce: 0)) { hovering = h } }
        .onTapGesture { requestManualAttempt() }
        .help(open ? Text("Try \(model.quickUnlock.name) again") : Text("Use \(model.quickUnlock.name) to unlock"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Use \(model.quickUnlock.name) to unlock"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { requestManualAttempt() }
        .onChange(of: ready, initial: true) { _, isReady in
            guard isReady else {
                // The password sheet takes focus from this window by design; only the inline prompt is cancelled.
                if prompting, inline {
                    retryWhenReady = true
                    context.invalidate()
                }
                return
            }
            readyCycle += 1
            if !autoAttempted {
                autoAttempted = true
                // Touch ID waits quietly for a finger; a password sheet would cover the master-password field.
                if inline { requestAttempt() }
            } else {
                requestSoftRetryIfNeeded()
            }
        }
        .task(id: attempt) {
            guard attempt > 0, ready else { return }
            let startedReadyCycle = readyCycle
            guard inline else {
                withAnimation(.snappy(duration: 0.28, extraBounce: 0)) { prompting = true }
                await model.unlockWithTouchID()
                withAnimation(.snappy(duration: 0.28, extraBounce: 0)) { prompting = false }
                return
            }
            // A fresh context per attempt; the embedded view shows its prompt inline.
            let fresh = LAContext()
            context = fresh
            withAnimation(.snappy(duration: 0.28, extraBounce: 0)) { prompting = true }
            // Let the authentication view attach, become visible and bind this context before policy evaluation.
            do { try await Task.sleep(for: .milliseconds(150)) } catch {
                fresh.invalidate()
                prompting = false
                return
            }
            guard ready else {
                fresh.invalidate()
                prompting = false
                return
            }
            let result = await model.unlockWithTouchID(context: fresh)
            withAnimation(.snappy(duration: 0.28, extraBounce: 0)) { prompting = false }
            guard result == .retryWhenInteractive else { return }
            retryWhenReady = true
            // If the window left and re-entered its ready state while cancellation was unwinding, do not miss it.
            if readyCycle > startedReadyCycle { requestSoftRetryIfNeeded() }
        }
    }

    private func requestManualAttempt() {
        guard ready, !prompting else { return }
        retryWhenReady = false
        attempt += 1
    }

    private func requestAttempt() {
        guard ready, !prompting else { return }
        attempt += 1
    }

    private func requestSoftRetryIfNeeded() {
        guard ready, retryWhenReady, !usedSoftRetry, !prompting else { return }
        retryWhenReady = false
        usedSoftRetry = true
        attempt += 1
    }
}

/// Reports whether the SwiftUI unlock surface's own window can present an interactive authentication prompt.
private struct UnlockWindowReadinessProbe: NSViewRepresentable {
    var changed: (Bool) -> Void

    func makeNSView(context: Context) -> ReadinessView {
        let view = ReadinessView()
        view.changed = changed
        return view
    }

    func updateNSView(_ view: ReadinessView, context: Context) {
        view.changed = changed
        view.reportSoon()
    }

    final class ReadinessView: NSView {
        var changed: ((Bool) -> Void)?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard let window else { reportSoon(); return }
            let center = NotificationCenter.default
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                })
            }
            for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
                observers.append(center.addObserver(forName: name, object: NSApp, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                })
            }
            reportSoon()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stopObserving() }
            super.viewWillMove(toWindow: newWindow)
        }

        func reportSoon() { DispatchQueue.main.async { [weak self] in self?.report() } }

        private func report() { changed?(window?.isKeyWindow == true && NSApp.isActive) }

        private func stopObserving() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
        }
    }
}

private struct TouchIDGlyph: NSViewRepresentable {
    let context: LAContext

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        install(in: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        // LAAuthenticationView is bound to one LAContext; swap the child when it changes.
        if (container.subviews.first as? LAAuthenticationView)?.context !== self.context { install(in: container) }
    }

    private func install(in container: NSView) {
        container.subviews.forEach { $0.removeFromSuperview() }
        let glyph = LAAuthenticationView(context: self.context, controlSize: .small)
        glyph.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(glyph)
        NSLayoutConstraint.activate([
            glyph.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            glyph.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
    }
}

/// "git is waiting to sign with GitHub": why the vault window just came forward. Unlocking continues to the usual
/// approval; Cancel refuses the signature. Names only, never key material.
struct SSHUnlockBanner: View {
    let request: SSHUnlockRequest
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "key.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("“\(request.displayName)” is waiting to sign with “\(request.keyName)”")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let left = max(0, Int(request.deadline.timeIntervalSince(context.date).rounded(.up)))
                    Group {
                        if request.waiting > 1 {
                            Text("Unlock to review \(request.waiting) signatures · \(left)s")
                        } else {
                            Text("Unlock to review it · via \(request.via) · \(left)s")
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Button("Cancel", action: cancel)
                .controlSize(.small)
                .help(Text("Refuse this signature"))
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(.regularMaterial, in: .capsule)
        .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.5))
        .accessibilityElement(children: .combine)
    }
}

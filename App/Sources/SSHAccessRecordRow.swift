import SSHAgent
import SwiftUI

/// One SSH history record in Access: who asked, which key, how it ended, and how long ago (no seconds).
struct SSHAccessRecordRow: View {
    let event: SSHAccessEvent
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: event.appName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(verbatim: [event.operation?.label, String(localized: "via \(event.via) · \(event.keyName)")].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: symbol)
                        .font(.system(size: 9, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(label)
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(event.outcome == .denied ? Color.red : Color.secondary)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
                }
                .fixedSize()
                Text(verbatim: SSHAccessClock.label(since: event.date))
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .padding(.trailing, 7)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .help([event.appName, event.operation?.label ?? "", "via " + event.via, event.keyName, event.path ?? "", event.date.formatted()].filter { !$0.isEmpty }.joined(separator: "\n"))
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

    private var label: LocalizedStringKey {
        switch event.outcome {
        case .allowedOnce: "Allowed once"
        case .allowedForTenMinutes: "Allowed for 10 minutes"
        case .allowedUntilLock: "Allowed until lock"
        case .allowlisted: "Always allowed"
        case .denied: "Denied"
        case .timedOut: "Timed out"
        case .locked: "Vault locked"
        case .reusedTrust: "Reused approval"
        }
    }
}

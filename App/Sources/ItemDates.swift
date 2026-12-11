import Foundation

extension VaultItem {
    /// The last day a card works (the end of its expiry month), if it has a month and year.
    var cardExpiry: Date? {
        guard kind == .card, let m = properties["expMonth"].flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }),
              var y = properties["expYear"].flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), (1...12).contains(m) else { return nil }
        if y < 100 { y += 2000 }
        let calendar = Calendar.current
        guard let first = calendar.date(from: DateComponents(year: y, month: m, day: 1)),
              let next = calendar.date(byAdding: .month, value: 1, to: first) else { return nil }
        return next.addingTimeInterval(-1)
    }

    /// Within 60 days of the card's expiry, or past it: the detail shows a dot by the date.
    var isCardExpiringSoon: Bool {
        guard let expiry = cardExpiry else { return false }
        return expiry < Calendar.current.date(byAdding: .day, value: 60, to: .now) ?? .now
    }

    var isCardExpired: Bool { cardExpiry.map { $0 < .now } ?? false }

    /// "Expired 03/2025" or "Expires 11/2026".
    var cardExpiryText: String? {
        guard let expiry = cardExpiry else { return nil }
        let date = expiry.formatted(.dateTime.month(.twoDigits).year())
        return expiry < .now ? String(localized: "Expired \(date)") : String(localized: "Expires \(date)")
    }

    /// When the current password was set: the server's record, else when the one before it was replaced, else
    /// when the item was made.
    var passwordSince: Date? {
        guard password != nil else { return nil }
        return passwordRevised ?? passwordHistory.compactMap(\.date).max() ?? created
    }
}

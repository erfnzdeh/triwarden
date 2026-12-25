/// How a login's website is compared with the page: Bitwarden's "Match detection", stored per website as this number.
/// None stored means the default, which is `domain`.
public enum URIMatch: Int, Sendable, CaseIterable {
    case domain = 0, host, startsWith, exact, regularExpression, never

    /// Compares the whole address, so its path must not be trimmed off.
    public var usesFullAddress: Bool { [.startsWith, .exact, .regularExpression].contains(self) }
}

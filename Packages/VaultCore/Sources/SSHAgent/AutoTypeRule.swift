import Foundation

/// A window-title auto-type rule: which window it is for, and what to press there.
///
///     @{name} => password enter
///
/// Left of the arrow is text to find in the window's title: whole words, any case, `*` for anything in between, and
/// `{name}`, `{username}`, `{host}` or `{field:Name}` for the item's own values. Right of it are the keys, by name.
/// Free text can't be typed: a rule only ever types values from its own item. The format is described in
/// `docs/auto-type.md`.
public struct AutoTypeRule: Sendable, Equatable {
    /// The custom field that holds an item's own rules. Several fields with this name are several rules.
    public static let fieldName = "autotype"
    /// An item's rule that turns title matching off for it.
    public static let off = "off"
    /// The rule offered in Settings: `user@web-1` in the title finds the item named `web-1`.
    public static let suggested = "@{name} => password enter"

    /// One of the item's own values.
    public enum Value: Sendable, Hashable {
        case name, username, password, totp, host
        case field(String)
    }

    public enum Key: Sendable, Equatable {
        case value(Value)
        case tab, enter
    }

    public enum Problem: Error, Sendable, Equatable {
        case missingArrow
        /// Nothing to look for: the rule would match every window.
        case emptyWindow
        /// A rule for every item has to name the item, or it would match all of them at once.
        case windowNamesNoItem
        case unknownPlaceholder(String)
        case noKeys
        case unknownKey(String)
    }

    enum Piece: Sendable, Equatable {
        case text(String)
        case value(Value)
        case anything
    }

    let window: [Piece]
    public let keys: [Key]
    /// The keys as they were written, to show what ↵ will do.
    public let keysText: String

    public init(_ rule: String) throws(Problem) {
        guard let arrow = rule.range(of: "=>", options: .backwards) else { throw .missingArrow }
        window = try Self.parseWindow(rule[..<arrow.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines))
        let words = Self.words(rule[arrow.upperBound...])
        guard !words.isEmpty else { throw .noKeys }
        var keys: [Key] = []
        for word in words { keys.append(try Self.parseKey(word)) }
        self.keys = keys
        keysText = words.joined(separator: " ")
    }

    /// A rule used for every item without its own.
    public init(forEveryItem rule: String) throws(Problem) {
        try self.init(rule)
        guard window.contains(where: { if case .value = $0 { true } else { false } }) else { throw .windowNamesNoItem }
    }

    // MARK: Parsing

    private static func parseWindow(_ text: String) throws(Problem) -> [Piece] {
        var pieces: [Piece] = []
        var literal = ""
        func flush() {
            if !literal.isEmpty { pieces.append(.text(literal)); literal = "" }
        }
        var rest = Substring(text)
        while let c = rest.first {
            if c == "*" {
                flush()
                if pieces.last != .anything { pieces.append(.anything) }
                rest.removeFirst()
            } else if c == "{" {
                guard let close = rest.firstIndex(of: "}") else { throw .unknownPlaceholder(String(rest)) }
                let name = String(rest[rest.index(after: rest.startIndex)..<close])
                // The password and the code never belong in a window's title.
                guard let value = value(named: name), value != .password, value != .totp else {
                    throw .unknownPlaceholder("{\(name)}")
                }
                flush()
                pieces.append(.value(value))
                rest = rest[rest.index(after: close)...]
            } else {
                literal.append(c)
                rest.removeFirst()
            }
        }
        flush()
        let findsSomething = pieces.contains { piece in
            switch piece {
            case .text(let text): text.contains(where: isWordCharacter)
            case .value: true
            case .anything: false
            }
        }
        guard findsSomething else { throw .emptyWindow }
        return pieces
    }

    private static func parseKey(_ word: String) throws(Problem) -> Key {
        switch word.lowercased() {
        case "tab": return .tab
        case "enter": return .enter
        default:
            guard let value = value(named: word), value != .name, value != .host else { throw .unknownKey(word) }
            return .value(value)
        }
    }

    private static func value(named name: String) -> Value? {
        switch name.lowercased() {
        case "name": return .name
        case "username": return .username
        case "password": return .password
        case "totp": return .totp
        case "host": return .host
        default:
            guard name.lowercased().hasPrefix("field:") else { return nil }
            let field = name.dropFirst("field:".count).trimmingCharacters(in: .whitespaces)
            return field.isEmpty ? nil : .field(field)
        }
    }

    /// Splits the keys at spaces, keeping a quoted field name whole: `field:"root password"`.
    private static func words(_ text: Substring) -> [String] {
        var words: [String] = []
        var word = ""
        var quoted = false
        for c in text {
            if c == "\"" {
                quoted.toggle()
            } else if c.isWhitespace, !quoted {
                if !word.isEmpty { words.append(word); word = "" }
            } else {
                word.append(c)
            }
        }
        if !word.isEmpty { words.append(word) }
        return words
    }

    // MARK: Matching

    /// How many characters of `title` the rule accounts for, or nil when it doesn't match. The more, the better the
    /// match. `value` gives the item's values; a rule that needs one the item doesn't have (or keeps hidden) never matches.
    public func match(title: String, value: (Value) -> String?) -> Int? {
        // Runs of text and values between the `*`s. Each has to be found, in order.
        struct Run {
            var text: [Character] = []
            /// Whether the run has to start or end where a word does, so `web-1` isn't found in `web-10`.
            var startsWord = false
            var endsWord = false
        }
        var runs: [Run] = []
        var current: Run?
        for (i, piece) in window.enumerated() {
            switch piece {
            case .anything:
                if let run = current { runs.append(run) }
                current = nil
            case .text(let text):
                var run = current ?? Run(startsWord: i == 0)
                run.text += Self.folded(text)
                run.endsWord = i == window.count - 1
                current = run
            case .value(let wanted):
                guard let text = value(wanted)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
                // A value is always whole, next to a `*` too.
                var run = current ?? Run(startsWord: true)
                run.text += Self.folded(text)
                run.endsWord = true
                current = run
            }
        }
        if let run = current { runs.append(run) }

        let title = Self.folded(title)
        var from = 0
        var matched = 0
        for run in runs {
            guard let start = Self.find(run.text, in: title, from: from, startsWord: run.startsWord, endsWord: run.endsWord) else { return nil }
            from = start + run.text.count
            matched += run.text.count
        }
        return matched
    }

    private static func find(_ text: [Character], in title: [Character], from: Int, startsWord: Bool, endsWord: Bool) -> Int? {
        guard let first = text.first, let last = text.last, title.count - from >= text.count else { return nil }
        for start in from...(title.count - text.count) where title[start] == first {
            let end = start + text.count
            guard title[start..<end].elementsEqual(text) else { continue }
            if startsWord, start > 0, isWordCharacter(first), isWordCharacter(title[start - 1]) { continue }
            if endsWord, end < title.count, isWordCharacter(last), isWordCharacter(title[end]) { continue }
            return start
        }
        return nil
    }

    private static func folded(_ text: String) -> [Character] { Array(text.lowercased()) }

    /// Host names keep their dashes and underscores: `web` is not a word of `web-1`.
    private static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "-" || c == "_" }

    // MARK: Choosing

    /// An item's match for a title: the rule that matched, and how much of the title it accounts for.
    public struct Match: Sendable, Equatable {
        public let rule: AutoTypeRule
        public let length: Int
    }

    /// The best rule for `title`: the item's own when it has any, else the one for every item. A mistake in the item's
    /// own rule never falls back to the general one, which might type something else.
    public static func best(title: String, own: [String], general: AutoTypeRule?, value: (Value) -> String?) -> Match? {
        let own = own.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !own.contains(where: { $0.lowercased() == off }) else { return nil }
        let rules = own.isEmpty ? [general].compactMap { $0 } : own.compactMap { try? AutoTypeRule($0) }
        var best: Match?
        for rule in rules {
            guard let length = rule.match(title: title, value: value), length > best?.length ?? 0 else { continue }
            best = Match(rule: rule, length: length)
        }
        return best
    }

    /// The first mistake in an item's own rules.
    public static func problem(in own: [String]) -> Problem? {
        for text in own.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !text.isEmpty && text.lowercased() != off {
            do throws(Problem) { _ = try AutoTypeRule(text) } catch { return error }
        }
        return nil
    }

    // MARK: Typing

    /// What to type, or nil when the item lacks a value the rule needs, or one holds a line break or another control
    /// character: typed into a terminal, that would press Return halfway through.
    public func steps(value: (Value) -> String?) -> [AutoTypeProtocol.Request.Step]? {
        var steps: [AutoTypeProtocol.Request.Step] = []
        for key in keys {
            switch key {
            case .tab: steps.append(.tab)
            case .enter: steps.append(.enter)
            case .value(let wanted):
                guard let text = value(wanted), !text.isEmpty,
                      !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.union(.newlines).contains($0) })
                else { return nil }
                steps.append(.text(text))
            }
        }
        return steps
    }
}

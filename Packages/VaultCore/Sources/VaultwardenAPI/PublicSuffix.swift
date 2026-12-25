import Foundation

/// The part of a host that one owner registered (login.example.co.uk → example.co.uk), by the Public Suffix List with
/// its private section: alice.github.io and bob.github.io belong to different people.
public enum PublicSuffix {
    /// One rule per line, sorted bytewise. Mapped and searched in place, so it takes no memory in the AutoFill extension.
    private static let rules: Data? = Bundle.module.url(forResource: "public_suffixes", withExtension: "txt")
        .flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) }

    /// Nil for an IP address, a single name (localhost), a public suffix itself, or when the list can't be read.
    public static func baseDomain(of host: String) -> String? {
        guard let rules, !host.contains(":") else { return nil }
        let labels = host.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1, !labels.contains(where: \.isEmpty), labels.last?.allSatisfy(\.isNumber) == false else { return nil }
        // The longest rule wins. With none, the last label is the suffix.
        var suffixStart = labels.count - 1
        for i in labels.indices {
            let candidate = labels[i...].joined(separator: ".")
            if contains("!" + candidate, in: rules) { suffixStart = i + 1; break }
            if contains(candidate, in: rules)
                || (i + 1 < labels.count && contains("*." + labels[(i + 1)...].joined(separator: "."), in: rules)) {
                suffixStart = i
                break
            }
        }
        return suffixStart > 0 ? labels[(suffixStart - 1)...].joined(separator: ".") : nil
    }

    private static func contains(_ rule: String, in rules: Data) -> Bool {
        let wanted = Array(rule.utf8)
        return rules.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let newline = UInt8(ascii: "\n")
            var low = 0, high = bytes.count // always at the start of a line
            while low < high {
                var start = (low + high) / 2
                while start > low, bytes[start - 1] != newline { start -= 1 }
                var end = start
                while end < high, bytes[end] != newline { end += 1 }
                let line = bytes[start..<end]
                if line.elementsEqual(wanted) { return true }
                if line.lexicographicallyPrecedes(wanted) { low = end + 1 } else { high = start }
            }
            return false
        }
    }
}

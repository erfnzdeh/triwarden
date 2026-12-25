import Foundation
import Testing
import VaultwardenAPI

struct PublicSuffixTests {
    @Test(arguments: [
        ("example.com", "example.com"), ("Login.Example.com", "example.com"), ("a.b.example.co.uk", "example.co.uk"),
        // Private section: each customer is a site of its own.
        ("www.alice.github.io", "alice.github.io"),
        // Wildcard rule and its exception (*.ck, !www.ck).
        ("a.shop.foo.ck", "shop.foo.ck"), ("a.www.ck", "www.ck"),
        // Not on the list: the last label is the suffix.
        ("nas.home.lan", "home.lan"),
        // The first and last lines of the list are found too.
        ("a.b.aaa", "b.aaa"), ("www.example.zw", "example.zw"),
    ])
    func baseDomain(host: String, expected: String) {
        #expect(PublicSuffix.baseDomain(of: host) == expected)
    }

    @Test(arguments: ["com", "co.uk", "github.io", "foo.ck", "localhost", "192.168.1.20", "[::1]", "::1", "", "example.com."])
    func noBaseDomain(host: String) {
        #expect(PublicSuffix.baseDomain(of: host) == nil)
    }

    /// Browsers report international hosts in punycode, and so does the list.
    @Test func internationalHosts() {
        #expect(PublicSuffix.baseDomain(of: "www.xn--e1afmkfd.xn--p1ai") == "xn--e1afmkfd.xn--p1ai")
    }

    /// Every rule is reachable: the binary search relies on the file staying sorted.
    @Test func everyRuleIsFound() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/VaultwardenAPI/Resources/public_suffixes.txt")
        let rules = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(rules.count > 9_000)
        #expect(zip(rules, rules.dropFirst()).allSatisfy { $0.utf8.lexicographicallyPrecedes($1.utf8) })
        for rule in rules where !rule.hasPrefix("*") && !rule.hasPrefix("!") {
            if PublicSuffix.baseDomain(of: rule) != nil { Issue.record("\(rule) is not treated as a public suffix") }
        }
    }
}

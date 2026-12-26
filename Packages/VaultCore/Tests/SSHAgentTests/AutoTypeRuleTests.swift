import Foundation
import Testing
@testable import SSHAgent

@Suite struct AutoTypeRuleTests {
    private func values(_ name: String, username: String? = "root", password: String? = "s3cret", host: String? = nil,
                        fields: [String: String] = [:]) -> (AutoTypeRule.Value) -> String? {
        { value in
            switch value {
            case .name: name
            case .username: username
            case .password: password
            case .totp: nil
            case .host: host
            case .field(let field): fields[field]
            }
        }
    }

    private func matches(_ rule: String, _ title: String, _ name: String, host: String? = nil,
                         fields: [String: String] = [:]) throws -> Bool {
        try AutoTypeRule(rule).match(title: title, value: values(name, host: host, fields: fields)) != nil
    }

    private func problem(_ rule: String) -> AutoTypeRule.Problem? {
        do throws(AutoTypeRule.Problem) { _ = try AutoTypeRule(rule); return nil } catch { return error }
    }

    // MARK: Windows

    @Test func findsTheHostInAnSSHTitle() throws {
        #expect(try matches("@{name} => password", "ubuntu@web-1: ~", "web-1"))
        #expect(try matches("@{name} => password", "ubuntu@WEB-1", "web-1"))
        #expect(try matches("@{name} => password", "ubuntu@web-1.example.com: /etc", "web-1"))
        #expect(try !matches("@{name} => password", "ubuntu web-1", "web-1"))
        #expect(try !matches("@{name} => password", "", "web-1"))
    }

    @Test func similarHostNamesDoNotMatch() throws {
        #expect(try !matches("@{name} => password", "ubuntu@web-10: ~", "web-1"))
        #expect(try !matches("@{name} => password", "ubuntu@web-1-old", "web-1"))
        #expect(try !matches("@{name} => password", "ubuntu@web_1", "web"))
        #expect(try !matches("{host} => password", "10.0.0.12", "x", host: "10.0.0.1"))
        #expect(try !matches("{name} => password", "my-web-1", "web-1"))
        // A later whole-word match still counts.
        #expect(try matches("@{name} => password", "a@web-10 -> b@web-1", "web-1"))
    }

    @Test func starsStandForAnything() throws {
        #expect(try matches("Proxmox*{host} => password", "Proxmox VE - pve.example.com - Console", "x", host: "pve.example.com"))
        #expect(try matches("Prox*{name} => password", "Proxmox web-1", "web-1"))
        #expect(try !matches("Proxmox*{name} => password", "web-1 Proxmox", "web-1"))
        // KeePass habits work, and values stay whole next to a star.
        #expect(try matches("*@{name}* => password", "root@web-1: ~", "web-1"))
        #expect(try !matches("*@{name}* => password", "root@web-10: ~", "web-1"))
        // A star in the item's own value is just a character.
        #expect(try !matches("{name} => password", "web-1", "web*1"))
    }

    @Test func anItemWithoutTheValueNeverMatches() throws {
        #expect(try !matches("@{name} => password", "root@ somewhere", " "))
        #expect(try !matches("{host} => password", "anything", "x"))
        #expect(try matches("{field:Cluster} => password", "k8s prod-eu", "x", fields: ["Cluster": "prod-eu"]))
        #expect(try !matches("{field:Cluster} => password", "k8s prod-eu", "x"))
    }

    // MARK: Mistakes

    @Test func mistakesAreNamed() {
        #expect(problem("@{name}") == .missingArrow)
        #expect(problem(" => password") == .emptyWindow)
        #expect(problem("* => password") == .emptyWindow)
        #expect(problem("@ => password") == .emptyWindow)
        #expect(problem("@{nmae} => password") == .unknownPlaceholder("{nmae}"))
        #expect(problem("@{name => password") == .unknownPlaceholder("{name"))
        #expect(problem("{password} => enter") == .unknownPlaceholder("{password}"))
        #expect(problem("{totp} => enter") == .unknownPlaceholder("{totp}"))
        #expect(problem("@{name} => ") == .noKeys)
        #expect(problem("@{name} => password entr") == .unknownKey("entr"))
        #expect(problem("@{name} => field:") == .unknownKey("field:"))
        #expect(problem(AutoTypeRule.suggested) == nil)
    }

    @Test func aRuleForEveryItemNamesTheItem() throws {
        #expect(throws: AutoTypeRule.Problem.windowNamesNoItem) { try AutoTypeRule(forEveryItem: "VPN Login => password") }
        _ = try AutoTypeRule("VPN Login => password")
        _ = try AutoTypeRule(forEveryItem: AutoTypeRule.suggested)
    }

    // MARK: Choosing

    @Test func anItemsOwnRulesReplaceTheGeneralOne() throws {
        let general = try AutoTypeRule(forEveryItem: AutoTypeRule.suggested)
        let title = "root@web-1: ~"
        func best(_ own: [String]) -> AutoTypeRule.Match? {
            AutoTypeRule.best(title: title, own: own, general: general, value: values("web-1"))
        }
        #expect(best([])?.rule.keysText == "password enter")
        #expect(best([" "])?.rule.keysText == "password enter")
        #expect(best(["root@{name} => username tab password"])?.rule.keysText == "username tab password")
        #expect(best(["Other => password"]) == nil)
        #expect(best(["Off"]) == nil)
        #expect(best(["@{name} => password", "off"]) == nil)
        // A typo must not quietly type what the general rule says.
        #expect(best(["@{name} -> username"]) == nil)
        #expect(AutoTypeRule.problem(in: ["off", "@{name} -> username"]) == .missingArrow)
        #expect(AutoTypeRule.problem(in: ["off", "", AutoTypeRule.suggested]) == nil)
        // The one that accounts for more of the title wins, whatever the order.
        #expect(best(["@{name} => password", "root@{name} => username"])?.rule.keysText == "username")
        #expect(best(["root@{name} => username", "@{name} => password"])?.rule.keysText == "username")
    }

    @Test func longerNamesMatchMore() throws {
        let general = try AutoTypeRule(forEveryItem: AutoTypeRule.suggested)
        let title = "root@web.db.example.com"
        let short = AutoTypeRule.best(title: title, own: [], general: general, value: values("web"))
        let long = AutoTypeRule.best(title: title, own: [], general: general, value: values("web.db.example.com"))
        #expect(try #require(short).length < #require(long).length)
    }

    // MARK: Keys

    @Test func typesOnlyTheItemsValues() throws {
        let rule = try AutoTypeRule("@{name} => USERNAME tab password field:\"root pass\" enter")
        #expect(rule.steps(value: values("x", fields: ["root pass": "r00t"]))
            == [.text("root"), .tab, .text("s3cret"), .text("r00t"), .enter])
        #expect(rule.steps(value: values("x")) == nil)
        #expect(rule.steps(value: values("x", password: nil, fields: ["root pass": "r00t"])) == nil)
    }

    @Test func aLineBreakInAValueIsNotTyped() throws {
        let rule = try AutoTypeRule("@{name} => password enter")
        for bad in ["a\nb", "a\rb", "a\tb", "a\u{1b}b", "a\u{2028}b"] {
            #expect(rule.steps(value: values("x", password: bad)) == nil)
        }
        #expect(rule.steps(value: values("x", password: "pä$s wörd'\"\\")) == [.text("pä$s wörd'\"\\"), .enter])
    }

    // MARK: Protocol

    @Test func aReplyWithoutATitleStillDecodes() throws {
        let old = Data(#"{"trusted":true}"#.utf8)
        #expect(try JSONDecoder().decode(AutoTypeProtocol.Response.self, from: old).title == nil)
        let new = try JSONEncoder().encode(AutoTypeProtocol.Response(trusted: true, title: "root@web-1"))
        #expect(try JSONDecoder().decode(AutoTypeProtocol.Response.self, from: new).title == "root@web-1")
    }
}

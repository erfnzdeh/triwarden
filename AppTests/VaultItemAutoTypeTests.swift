import SSHAgent
import VaultwardenAPI
import XCTest

final class VaultItemAutoTypeTests: XCTestCase {
    private func login(_ fields: [CustomField] = []) -> VaultItem {
        var item = VaultItem(id: "1", name: "web-1", username: "root", host: "web-1.example.com", password: "secret",
                             totp: nil, notes: nil, favorite: false)
        item.customFields = fields
        return item
    }

    func testEveryAutotypeFieldIsARule() {
        let item = login([
            CustomField(name: "autotype", value: "one => password", kind: .text),
            CustomField(name: "Port", value: "22", kind: .text),
            CustomField(name: " AutoType ", value: "two => password", kind: .hidden),
            CustomField(name: "autotype", value: "true", kind: .boolean),
        ])
        XCTAssertEqual(item.autoTypeRules, ["one => password", "two => password"])
    }

    func testSecretsAreNeverLookedForInATitle() {
        let item = login([
            CustomField(name: "Alias", value: "gateway", kind: .text),
            CustomField(name: "PIN", value: "4821", kind: .hidden),
        ])
        XCTAssertEqual(item.windowTitleValue(.name), "web-1")
        XCTAssertEqual(item.windowTitleValue(.host), "web-1.example.com")
        XCTAssertEqual(item.windowTitleValue(.field("alias")), "gateway")
        XCTAssertNil(item.windowTitleValue(.field("PIN")))
        XCTAssertNil(item.windowTitleValue(.password))
        XCTAssertNil(item.windowTitleValue(.totp))
    }

    func testAWebsiteWithoutASchemeHasAHost() {
        var item = VaultItem(id: "1", name: "pve", username: nil, host: nil, password: "secret", totp: nil, notes: nil,
                             uri: "10.0.0.1:8006", favorite: false)
        XCTAssertEqual(item.windowTitleValue(.host), "10.0.0.1")
        item.uri = nil
        XCTAssertNil(item.windowTitleValue(.host))
    }

    func testAHiddenFieldCanBeTyped() {
        let item = login([CustomField(name: "PIN", value: "4821", kind: .hidden)])
        XCTAssertEqual(item.autoTypeValue(.field("pin")), "4821")
        XCTAssertEqual(item.autoTypeValue(.password), "secret")
        XCTAssertNil(item.autoTypeValue(.field("missing")))
    }

    func testTheRuleInAFieldReplacesTheGeneralOne() throws {
        let general = try AutoTypeRule(forEveryItem: AutoTypeRule.suggested)
        func keys(_ item: VaultItem, _ title: String) -> [AutoTypeProtocol.Request.Step]? {
            AutoTypeRule.best(title: title, own: item.autoTypeRules, general: general, value: item.windowTitleValue)?
                .rule.steps(value: item.autoTypeValue)
        }
        XCTAssertEqual(keys(login(), "root@web-1: ~"), [.text("secret"), .enter])
        XCTAssertNil(keys(login(), "root@web-10: ~"))
        let own = login([CustomField(name: "autotype", value: "Router => username tab password", kind: .text)])
        XCTAssertEqual(keys(own, "Router"), [.text("root"), .tab, .text("secret")])
        XCTAssertNil(keys(own, "root@web-1: ~"))
        XCTAssertNil(keys(login([CustomField(name: "autotype", value: "off", kind: .text)]), "root@web-1: ~"))
    }
}

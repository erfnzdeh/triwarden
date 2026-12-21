import XCTest

final class ForegroundDomainTests: XCTestCase {
    func testPreparedMatcherPreservesFrontTabRules() {
        let domains = EquivalentDomains(groups: [["example.com", "other.test"], ["other.test", "third.test"]])
        let matches = domains.matcher(for: "Shop.Example.com")
        XCTAssertTrue(matches("EXAMPLE.COM"))
        XCTAssertTrue(matches("login.shop.example.com"))
        XCTAssertTrue(matches("auth.OTHER.test"))
        XCTAssertFalse(matches("notexample.com"))
        XCTAssertFalse(matches("third.test"), "Overlapping groups must not chain")
        let sites = ["example.com", "child.example.com", "other.test", "third.test", "unrelated.test"]
        for site in sites {
            let prepared = domains.matcher(for: site)
            for host in sites {
                XCTAssertEqual(prepared(host), domains.matches(itemHost: host, site: site))
            }
        }
    }
}

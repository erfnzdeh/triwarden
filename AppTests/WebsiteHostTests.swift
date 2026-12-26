import VaultwardenAPI
import XCTest

final class WebsiteHostTests: XCTestCase {
    private func login(_ websites: [String], host: String? = nil) -> VaultItem {
        var item = VaultItem(id: "1", name: "web-1", username: "root", host: host, password: "secret",
                             totp: nil, notes: nil, favorite: false)
        item.uris = websites
        item.uri = websites.first
        return item
    }

    func testOnlyWebPagesAreMatchedToSites() {
        let item = login(["ssh://root@web-1.example.com", "HTTPS://Panel.example.com/login", "example.org", "androidapp://com.example"],
                         host: "web-1.example.com")
        XCTAssertEqual(item.hosts, ["panel.example.com", "example.org"])
    }

    func testAServerAloneMatchesNoSite() {
        XCTAssertEqual(login(["ssh://root@web-1.example.com"], host: "web-1.example.com").hosts, [])
    }

    func testTheOldSingleHostStillMatches() {
        XCTAssertEqual(login([], host: "Example.com").hosts, ["example.com"])
    }

    func testAServerIsTheFirstWebsite() {
        XCTAssertEqual(login(["SSH://root@web-1:2222", "https://panel.example.com"]).sshURL?.absoluteString, "ssh://root@web-1:2222")
        XCTAssertEqual(login(["ssh://web_1.example.com/path?x=1"]).sshURL?.absoluteString, "ssh://web_1.example.com")
        XCTAssertEqual(login(["ssh://root@[fe80::1]:22"]).sshURL?.absoluteString, "ssh://root@[fe80::1]:22")
        XCTAssertNil(login(["https://gitlab.example.com", "ssh://git@gitlab.example.com"]).sshURL)
        XCTAssertNil(login(["web-1"]).sshURL)
    }

    func testAnAddressSSHOrAShellCouldMisreadIsNotALink() {
        for address in ["ssh://", "ssh://-oProxyCommand=x", "ssh://-oProxyCommand=x@web-1", "ssh://%2DoProxyCommand=x@web-1",
                        "ssh://web-1%20-oProxyCommand=x", "ssh://root%20-oProxyCommand=x@web-1", "ssh://%20-oProxyCommand=x@web-1",
                        "ssh://web-1;id", "ssh://$(id)@web-1", "ssh://web-1%0Aid", "ssh://`id`@web-1"] {
            XCTAssertNil(login([address]).websiteURL, address)
        }
    }

    func testOtherLinksAreLeftAlone() {
        XCTAssertEqual(login(["example.com/a?b=c"]).websiteURL?.absoluteString, "https://example.com/a?b=c")
        XCTAssertEqual(login(["https://example.com:8443/#x"]).websiteURL?.absoluteString, "https://example.com:8443/#x")
    }
}

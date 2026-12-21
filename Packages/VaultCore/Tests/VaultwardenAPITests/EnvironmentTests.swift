import Foundation
import Testing
@testable import VaultwardenAPI

@Suite struct EnvironmentTests {
    @Test func cloudEndpoints() {
        #expect(ServerEnvironment.bitwardenUS.identityURL.absoluteString == "https://identity.bitwarden.com/")
        #expect(ServerEnvironment.bitwardenEU.apiURL.absoluteString == "https://api.bitwarden.eu/")
    }

    @Test(arguments: ["https://vault.home.arpa", "https://vault.home.arpa/", "https://example.com/vw"])
    func selfHostedEndpoints(base: String) {
        let env = ServerEnvironment.selfHosted(URL(string: base)!)
        let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
        #expect(env.apiURL.absoluteString == trimmed + "/api/")
        #expect(env.identityURL.absoluteString == trimmed + "/identity/")
    }

    @Test func customEnvironmentDerivation() {
        // Only a base: every service derives from it.
        let base = ServerEnvironment.custom(CustomURLs(base: URL(string: "https://vault.example.com/")))
        #expect(base.apiURL.absoluteString == "https://vault.example.com/api/")
        #expect(base.notificationsURL.absoluteString == "https://vault.example.com/notifications/hub")
        // Explicit overrides win; the rest still derive from the base.
        let split = ServerEnvironment.custom(CustomURLs(base: URL(string: "https://vault.example.com"),
                                                        identity: URL(string: "https://id.example.com"),
                                                        icons: URL(string: "https://icons.example.com/")))
        #expect(split.identityURL.absoluteString == "https://id.example.com/")
        #expect(split.apiURL.absoluteString == "https://vault.example.com/api/")
        #expect(split.iconsURL?.absoluteString == "https://icons.example.com/")
        // No base: derive from the web vault, like the official clients.
        let webOnly = ServerEnvironment.custom(CustomURLs(webVault: URL(string: "https://web.example.com")))
        #expect(webOnly.identityURL.absoluteString == "https://web.example.com/identity/")
        #expect(CustomURLs().isUsable == false)
    }

    @Test func messagePackFraming() {
        #expect(!LiveSync.containsChange(LiveSync.pingFrame))
        #expect(!LiveSync.containsChange(LiveSync.pingFrame + LiveSync.pingFrame))
        #expect(LiveSync.containsChange(LiveSync.pingFrame + Data([0x03, 0x93, 0x01, 0x80])))
    }

    @Test func challengeMapping() {
        let d = JSONDecoder.vaultwarden
        #expect(APIError.from(status: 400, body: Data(#"{"error":"invalid_grant","error_description":"New device verification required"}"#.utf8), decoder: d)
            == .newDeviceVerificationRequired)
        #expect(APIError.from(status: 400, body: Data(#"{"HCaptcha_SiteKey":"abc"}"#.utf8), decoder: d) == .captchaRequired)
        #expect(APIError.from(status: 400, body: Data(#"{"TwoFactorProviders":[0,1]}"#.utf8), decoder: d)
            == .twoFactorRequired(providers: ["0", "1"]))
        #expect(APIError.from(status: 400, body: Data(#"{"error":"invalid_client_version"}"#.utf8), decoder: d)
            == .invalidClientVersion)
        #expect(APIError.from(status: 400, body: Data(#"{"Error":"invalid_client_version","error_description":"Client version too old"}"#.utf8), decoder: d)
            == .invalidClientVersion)
        #expect(APIError.from(status: 400, body: Data(#"{"error":"INVALID_CLIENT_VERSION"}"#.utf8), decoder: d)
            == .invalidClientVersion)
        // A generic 400 still stays an HTTP error; do not collapse it into the version case.
        #expect(APIError.from(status: 400, body: Data(#"{"error":"invalid_grant","error_description":"invalid_username_or_password"}"#.utf8), decoder: d)
            == .http(status: 400, message: "invalid_username_or_password"))
    }
}

@Suite struct PwnedPasswordsTests {
    @Test func parsesAndIgnoresPadding() {
        let counts = PwnedPasswords.parse("0018A45C4D1DEF81644B54AB7F969B88D65:10\r\n00D4F6E8FA6EECAD2A3AA415EEC418D38EC:0\n")
        #expect(counts == ["0018A45C4D1DEF81644B54AB7F969B88D65": 10])
    }

    /// Live call to api.pwnedpasswords.com (sends only 5-char hash prefixes).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TRIWARDEN_NETWORK_TESTS"] != nil))
    func knownBreachedPassword() async throws {
        let random = UUID().uuidString + UUID().uuidString
        let result = try await PwnedPasswords.check(["password", random])
        #expect((result["password"] ?? 0) > 1000)
        #expect(result[random] == 0)
    }
}

@Test func euTokenRequestAdvertisesV2Support() async throws {
    let client = VaultClient(environment: .bitwardenEU, deviceIdentifier: "test")
    let request = try await client.request(ServerEnvironment.bitwardenEU.identityURL, "connect/token")
    #expect(request.url?.absoluteString == "https://identity.bitwarden.eu/connect/token")
    let version = try #require(request.value(forHTTPHeaderField: "Bitwarden-Client-Version"))
    #expect(version.compare("2026.10.2", options: .numeric) != .orderedAscending)
}

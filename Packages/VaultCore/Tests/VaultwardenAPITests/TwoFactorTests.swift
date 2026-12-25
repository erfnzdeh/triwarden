import Foundation
import Testing
@testable import VaultwardenAPI

/// Two-step login as each server generation answers it. Reply shapes are from Vaultwarden 1.30.5 and 1.38.0 and
/// Bitwarden's server, which put a token (and no nesting) in between.
private final class TwoFactorStub: URLProtocol, @unchecked Sendable {
    /// Requests by server name (each test uses its own), as "METHOD path" and the JSON body.
    nonisolated(unsafe) private static var log: [String: [(String, [String: Any])]] = [:]
    private static let lock = NSLock()

    static func requests(_ host: String) -> [(String, [String: Any])] { lock.withLock { log[host] ?? [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!, host = url.host!
        let call = "\(request.httpMethod!) \(url.path.replacingOccurrences(of: "/api/two-factor/", with: ""))"
        let body = (try? JSONSerialization.jsonObject(with: Self.body(of: request))) as? [String: Any] ?? [:]
        Self.lock.withLock { Self.log[host, default: []].append((call, body)) }
        let nested = host.hasPrefix("nested")
        let (status, answer): (Int, String) = switch call {
        case "POST get-authenticator" where nested:
            (200, #"{"authenticator":{"enabled":true,"key":"NEWKEY"},"userVerificationToken":"proof"}"#)
        case "POST get-authenticator" where host.hasPrefix("tokenflat"):
            (200, #"{"enabled":false,"key":"MIDKEY","userVerificationToken":"proof","object":"twoFactorAuthenticator"}"#)
        case "POST get-authenticator" where host.hasPrefix("empty"): (200, "{}")
        case "POST get-authenticator": (200, #"{"Enabled":false,"Key":"OLDKEY","Object":"twoFactorAuthenticator"}"#)
        case "POST get-email" where nested:
            (200, #"{"email":{"enabled":true,"email":"usagi@example.com"},"userVerificationToken":"proof"}"#)
        case "POST get-email": (200, #"{"Email":null,"Enabled":false,"Object":"twoFactorEmail"}"#)
        case "POST get-webauthn" where nested:
            (200, #"{"webAuthn":{"enabled":true,"keys":[]},"userVerificationToken":"proof"}"#)
        case "PUT disable" where nested: (404, #"{"error":{"code":404,"description":"The requested resource could not be found."}}"#)
        case "PUT disable" where host.hasPrefix("refused"): (400, #"{"message":"Invalid password"}"#)
        default: (200, "")
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func body(of request: URLRequest) -> Data {
        guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
        stream.open()
        defer { stream.close() }
        var body = Data(), bytes = [UInt8](repeating: 0, count: 1024)
        while case let n = stream.read(&bytes, maxLength: bytes.count), n > 0 { body.append(contentsOf: bytes.prefix(n)) }
        return body
    }
}

@Suite struct TwoFactorTests {
    private func client(_ host: String) -> VaultClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TwoFactorStub.self]
        return VaultClient(environment: .selfHosted(URL(string: "https://\(host)")!), deviceIdentifier: "test",
                           session: URLSession(configuration: configuration))
    }

    @Test(arguments: [("flat-setup.test", "OLDKEY", false, nil),
                      ("tokenflat-setup.test", "MIDKEY", false, "proof"),
                      ("nested-setup.test", "NEWKEY", true, "proof")] as [(String, String, Bool, String?)])
    func authenticatorSetup(host: String, key: String, enabled: Bool, token: String?) async throws {
        let client = client(host)
        let setup = try await client.authenticatorSetup(masterPasswordHash: "hash")
        #expect(setup.key == key && setup.enabled == enabled && setup.verificationToken == token)

        try await client.enableAuthenticator(setup, code: "123456", masterPasswordHash: "hash")
        let (call, body) = try #require(TwoFactorStub.requests(host).last)
        #expect(call == "PUT authenticator")
        var expected = ["key": key, "token": "123456", "masterPasswordHash": "hash"]
        expected["userVerificationToken"] = token
        #expect(body as? [String: String] == expected)
    }

    @Test(arguments: [("flat-email.test", nil), ("nested-email.test", "proof")] as [(String, String?)])
    func emailSetup(host: String, token: String?) async throws {
        let client = client(host)
        try await client.sendTwoFactorEmail(to: "usagi@example.com", masterPasswordHash: "hash")
        try await client.enableEmailTwoFactor(email: "usagi@example.com", code: "123456", masterPasswordHash: "hash")
        let sent = TwoFactorStub.requests(host)
        // A fresh token for each step: the first can run out while the email is on its way.
        #expect(sent.map(\.0) == ["POST get-email", "POST send-email", "POST get-email", "PUT email"])
        var expected = ["email": "usagi@example.com", "masterPasswordHash": "hash"]
        expected["userVerificationToken"] = token
        #expect(sent[1].1 as? [String: String] == expected)
        expected["token"] = "123456"
        #expect(sent[3].1 as? [String: String] == expected)
    }

    /// Never an empty setup key on screen.
    @Test func missingKeyIsAnError() async {
        let client = client("empty.test")
        await #expect(throws: APIError.self) { try await client.authenticatorSetup(masterPasswordHash: "hash") }
    }

    @Test func disableOnOlderServers() async throws {
        let client = client("flat-off.test")
        try await client.disableTwoFactor(type: 0, masterPasswordHash: "hash")
        let sent = TwoFactorStub.requests("flat-off.test")
        #expect(sent.map(\.0) == ["PUT disable"])
        #expect(sent.first?.1["type"] as? Int == 0 && sent.first?.1["masterPasswordHash"] as? String == "hash")
    }

    @Test(arguments: [(0, "authenticator", "authenticator"), (1, "email", "email"), (7, "webauthn", "webauthn/all")])
    func disableOnNewerServers(type: Int, name: String, path: String) async throws {
        let host = "nested-off\(type).test"
        let client = client(host)
        try await client.disableTwoFactor(type: type, masterPasswordHash: "hash")
        let sent = TwoFactorStub.requests(host)
        #expect(sent.map(\.0) == ["PUT disable", "POST get-\(name)", "DELETE \(path)"])
        #expect(sent.last?.1 as? [String: String] == (type == 0 ? ["userVerificationToken": "proof", "key": "NEWKEY"]
                                                                : ["userVerificationToken": "proof"]))
    }

    /// Only a missing endpoint leads to the newer one; a refusal is shown as it is.
    @Test func refusedDisableIsNotRetried() async {
        let client = client("refused.test")
        await #expect(throws: APIError.http(status: 400, message: "Invalid password")) {
            try await client.disableTwoFactor(type: 0, masterPasswordHash: "wrong")
        }
        #expect(TwoFactorStub.requests("refused.test").count == 1)
    }

    @Test func expiredVerificationIsRecognized() {
        #expect(APIError.http(status: 400, message: "Failed to decode verification token: Token has expired").isExpiredVerification)
        #expect(!APIError.http(status: 400, message: "Invalid TOTP code!").isExpiredVerification)
    }
}

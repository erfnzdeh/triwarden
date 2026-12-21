import Foundation
import Testing
import TriCrypto
@testable import VaultwardenAPI

/// No network requests. Reject the login just as the identity service does if the
/// client substitutes the normalized username for the account's opaque salt.
private final class IdentityStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let status: Int
        let response: String
        if url.host == "identity.bitwarden.com", url.path == "/accounts/prelogin/password" {
            status = 200
            response = #"{"Kdf":0,"KdfIterations":600000,"Salt":"CaseSensitiveABcd1234"}"#
        } else {
            var body = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 1024)
                while true {
                    let n = stream.read(&bytes, maxLength: bytes.count)
                    if n <= 0 { break }
                    body.append(contentsOf: bytes.prefix(n))
                }
            }
            var form = URLComponents()
            form.percentEncodedQuery = String(decoding: body, as: UTF8.self)
            let fields = form.queryItems ?? []
            // Independently generated with Python hashlib.pbkdf2_hmac.
            let hash = "PsYl0rHQFCMfhw1NfyxjgCpVD/l9jCfQCATqaQhE/BA="
            status = 400
            if url.host == "identity.bitwarden.com", url.path == "/connect/token",
               fields.contains(URLQueryItem(name: "username", value: "user+test@example.com")),
               fields.contains(URLQueryItem(name: "password", value: hash)) {
                response = #"{"TwoFactorProviders":[0]}"#
            } else {
                response = #"{"error":"invalid_grant","error_description":"invalid_username_or_password"}"#
            }
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct CloudLoginTests {
    @Test func opaqueSaltReachesSecondFactor() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [IdentityStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = VaultClient(environment: .bitwardenUS, deviceIdentifier: "fixture", session: session)
        do {
            _ = try await client.login(email: " User+Test@example.com ", password: " Páss +密碼! ")
            Issue.record("Expected a challenge")
        } catch APIError.twoFactorRequired(let providers) {
            #expect(providers == ["0"])
        }
    }

    @Test func legacyEmailAndModernSalt() throws {
        let email = " User+Test@example.com "
        let password = " Páss +密碼! "
        let legacy = try JSONDecoder.vaultwarden.decode(PreloginResponse.self, from: Data(
            #"{"kdf":0,"kdfIterations":600000}"#.utf8))
        #expect(legacy.salt == nil)
        let nullSalt = try JSONDecoder.vaultwarden.decode(PreloginResponse.self, from: Data(
            #"{"Kdf":0,"KdfIterations":600000,"Salt":null}"#.utf8))
        #expect(nullSalt.salt == nil)
        let master = try KDF.masterKey(password: password, email: email, config: legacy.config(), salt: legacy.salt)
        #expect(try KDF.masterPasswordHash(masterKey: master, password: password) == "TFXC3PaNsMu1II8ZkpHSki4vQRau84O7cCx20Fq/6Yg=")

        let modern = try JSONDecoder.vaultwarden.decode(PreloginResponse.self, from: Data(
            #"{"kdfSettings":{"kdfType":1,"iterations":3,"memory":64,"parallelism":4},"salt":"CaseSensitiveABcd1234"}"#.utf8))
        #expect(try modern.config() == .argon2id(iterations: 3, memoryMiB: 64, parallelism: 4))
        #expect(modern.salt == "CaseSensitiveABcd1234")
        #expect(throws: CryptoError.self) {
            try KDF.masterKey(password: password, email: email, config: .pbkdf2(iterations: 1), salt: modern.salt)
        }
    }

    @Test func passwordChangeKeepsAccountSalt() throws {
        let key = try SymmetricKeyPair(combined: Data((0..<64).map(UInt8.init)))
        let salt = "CaseSensitiveABcd1234"
        let change = try MasterPasswordChange(email: "User+Test@example.com", newPassword: " Páss +密碼! ",
                                              kdf: .pbkdf2(iterations: 600_000), userKey: key, salt: salt)
        let client = VaultClient(environment: .bitwardenUS, deviceIdentifier: "fixture")
        let session = VaultClient.SSOSession(email: change.email, kdf: change.kdf, salt: salt,
                                             protectedUserKey: change.protectedUserKey, refreshToken: nil)
        #expect(try client.unlockSSO(session, password: " Páss +密碼! ") == key)
        #expect(change.email == "user+test@example.com")
        #expect(change.newHash == "PsYl0rHQFCMfhw1NfyxjgCpVD/l9jCfQCATqaQhE/BA=")
        let body = change.body(currentHash: "fixture")
        for field in ["authenticationData", "unlockData"] {
            #expect((body[field] as? [String: Any])?["salt"] as? String == salt)
        }
    }
}

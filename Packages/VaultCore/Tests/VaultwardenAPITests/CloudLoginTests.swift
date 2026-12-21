import Foundation
import Testing
import TriCrypto
@testable import VaultwardenAPI

/// Check the actual token request without sending credentials to a live service.
private final class IdentityStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let body = Self.body(of: request)
        let expected = request.value(forHTTPHeaderField: "Test-Expected-Email")
        let mode = request.value(forHTTPHeaderField: "Test-Mode")
        let hosted = url.host == "vault.example.org"
        let clientName = request.value(forHTTPHeaderField: "Bitwarden-Client-Name")
        let status: Int
        let response: String
        if mode == "fallback", url.path.hasSuffix("/accounts/prelogin/password") {
            #expect(clientName == "triwarden")
            status = 404
            response = "{}"
        } else if mode == "fallback", url.path == "/accounts/prelogin" {
            #expect(clientName == "triwarden")
            status = url.host?.hasPrefix("identity.") == true ? 405 : 200
            response = #"{"kdf":0,"kdfIterations":600000}"#
        } else if url.path == "/config" {
            if mode == "sameEmail" || mode == "legacy" { Issue.record("Unnecessary config lookup") }
            status = mode == "offline" ? 503 : 200
            switch mode {
            case "enabled": response = #"{"featureStates":{"pm-27060-password-prelogin-from-sdk":true,"other":42}}"#
            case "disabled": response = #"{"featureStates":{"pm-27060-password-prelogin-from-sdk":false}}"#
            default: response = "{}"
            }
        } else if url.path == "/api/config" {
            Issue.record("Self-hosted login should not fetch cloud flags")
            status = 500
            response = "{}"
        } else if url.path.hasSuffix("/accounts/prelogin/password") {
            if hosted { #expect(clientName == "desktop") }
            let email = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]).flatMap { $0["email"] as? String }
            if let expected, email == expected {
                status = 200
                switch mode {
                case "argon":
                    // #321: HTTP 200 in both cases, but the desktop response has the wrong KDF.
                    response = clientName == "triwarden"
                        ? #"{"kdfSettings":{"kdfType":1,"iterations":6,"memory":32,"parallelism":4},"salt":"user+test@example.com"}"#
                        : #"{"kdf":0,"kdfIterations":600000}"#
                case "sameEmail": response = #"{"kdf":0,"kdfIterations":600000,"salt":" User+Test@Example.COM "}"#
                case "legacy": response = #"{"kdf":0,"kdfIterations":600000,"salt":null}"#
                default: response = #"{"Kdf":0,"KdfIterations":600000,"Salt":"CaseSensitiveABcd1234"}"#
                }
            } else {
                status = 400
                response = #"{}"#
            }
        } else {
            var form = URLComponents()
            // Real application/x-www-form-urlencoded: '+' is a space (`%2B` stays plus).
            form.percentEncodedQuery = String(decoding: body, as: UTF8.self).replacingOccurrences(of: "+", with: "%20")
            let fields = form.queryItems ?? []
            #expect(clientName == "desktop")
            #expect(fields.contains(URLQueryItem(name: "client_id", value: "desktop")))
            #expect(fields.contains(URLQueryItem(name: "deviceType", value: "7")))
            // Independently generated with Python hashlib and argon2-cffi.
            let hash = switch mode {
            case "argon": "nvDF+pgt7ds6scRJPiJqf8iYxdSGbYgZ9wQ16iZPRys="
            case "enabled": "asmDxCXTKG4UOlbA8f2t+Nburs07VqcBeA2LSJ6QLjQ="
            case "hosted": "PsYl0rHQFCMfhw1NfyxjgCpVD/l9jCfQCATqaQhE/BA="
            default: "TFXC3PaNsMu1II8ZkpHSki4vQRau84O7cCx20Fq/6Yg="
            }
            let header = request.value(forHTTPHeaderField: "Auth-Email")
            let validHeader = hosted ? header.flatMap(decodeUnpaddedAuthEmail) == expected : header == nil
            let validUsername = fields.contains(URLQueryItem(name: "username", value: expected))
            if url.path.hasSuffix("/connect/token"), validHeader, validUsername,
               fields.contains(URLQueryItem(name: "authRequest", value: "approved")) {
                status = 200
                response = #"{"access_token":"fixture","expires_in":3600,"key":"protected"}"#
            } else if url.path.hasSuffix("/connect/token"), validHeader, validUsername,
                      fields.contains(URLQueryItem(name: "password", value: hash)) {
                status = 400
                response = #"{"TwoFactorProviders":[0]}"#
            } else {
                status = 400
                response = #"{"error":"invalid_grant","error_description":"invalid_username_or_password"}"#
            }
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    static func body(of request: URLRequest) -> Data {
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
        return body
    }
}

/// Restore padding independently of the production decoder.
private func decodeUnpaddedAuthEmail(_ value: String) -> String? {
    var b = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    b += String(repeating: "=", count: (4 - b.count % 4) % 4)
    guard let data = Data(base64Encoded: b) else { return nil }
    return String(decoding: data, as: UTF8.self)
}

@Suite struct CloudLoginTests {
    @Test(arguments: [
        " User+Test@example.com ",
        " User+Test1@example.com ",
        " User+Test12@example.com ",
    ])
    func selfHostedEmailEncoding(email: String) async throws {
        try await checkLogin(email: email, mode: "hosted", environment: .selfHosted(URL(string: "https://vault.example.org")!))
    }

    @Test(arguments: ["enabled", "disabled", "missing", "offline", "sameEmail", "legacy", "argon", "fallback"],
          [ServerEnvironment.bitwardenUS, .bitwardenEU])
    func cloudPrelogin(mode: String, environment: ServerEnvironment) async throws {
        try await checkLogin(email: " User+Test@example.com ", mode: mode, environment: environment)
    }

    @Test func customKeepsSelfHostedLogin() async throws {
        let urls = CustomURLs(base: URL(string: "https://vault.example.org"))
        try await checkLogin(email: " User+Test@example.com ", mode: "hosted", environment: .custom(urls))
    }

    private func checkLogin(email: String, mode: String, environment: ServerEnvironment) async throws {
        let expected = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [IdentityStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = VaultClient(environment: environment, deviceIdentifier: "fixture",
                                 extraHeaders: ["Test-Expected-Email": expected, "Test-Mode": mode], session: session)
        do {
            _ = try await client.login(email: email, password: " Páss +密碼! ")
            Issue.record("Expected a challenge")
        } catch APIError.twoFactorRequired(let providers) {
            #expect(providers == ["0"])
        }
        let approved = try await client.loginWithApprovedRequest(email: email, requestId: "approved", accessCode: "fixture")
        if mode == "argon" {
            #expect(approved.kdf == .argon2id(iterations: 6, memoryMiB: 32, parallelism: 4))
        }
        switch mode {
        case "hosted": #expect(approved.salt == "CaseSensitiveABcd1234")
        case "enabled": #expect(approved.salt == "casesensitiveabcd1234")
        default: #expect(approved.salt == nil)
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

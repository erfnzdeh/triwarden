import Foundation
import Testing
@testable import TriCrypto

// Official Bitwarden sdk-internal test vectors (GPL-3.0-only):
// - crates/bitwarden-crypto/src/safe/data_envelope.rs
// - crates/bitwarden-vault/src/cipher/blob/sealed.rs
// - crates/bitwarden-vault/src/cipher/blob/v1.rs
@Suite struct DataEnvelopeTests {
    @Test func unsealsOfficialAesGcmVector() throws {
        let cekData = try #require(Data(base64Encoded: "pQEEAlDLIx+izSLk9h9sVjHFzpKoAwMEgQQgWCDWM3iwTX2/LHTIaXS0cPIKCYFZethtKyD6Pucdt4fkGQQEBAQ="))
        let cek = try ContentEncryptionKey(encoded: cekData)
        #expect(cek.algorithm == .aes256Gcm)
        let envelope = "g1hHpQEDA3gjYXBwbGljYXRpb24veC5iaXR3YXJkZW4uY2Jvci1wYWRkZWQEUMsjH6LNIuT2H2xWMcXOkqg6AAE4gQI6AAE4gCChBUyoF/oGEm+lJYrjjgdYUGIH5LnQjqFMWo2BJORVPYH2+hEWkxIn3tRgAMHNwIr0nTXMVD1EyVGZOsHSDMPqn2HaYrDeR5s+Rg0ezZ2WLh8n2FbdC44A/ExOms4IHcyT"
        let value = try DataEnvelope.unseal(envelope, cek: cek, expectedContentNamespace: -1)
        #expect(value["version"]?.stringValue == "1")
        #expect(value["content"]?["field"]?.intValue == 123)
    }

    @Test func unsealsOfficialLegacyXChaCha20Vector() throws {
        let cekData = try #require(Data(base64Encoded: "pQEEAlB5RTKA0xXdA7C4iQE4QfVUAzoAARFvBIEEIFggQYqnsrAfeFFTaXGXB54YrksB6eQcctMpnaZ8rG6rMJ0B"))
        let cek = try ContentEncryptionKey(encoded: cekData)
        #expect(cek.algorithm == .xchacha20Poly1305)
        let envelope = "g1hLpQE6AAERbwN4I2FwcGxpY2F0aW9uL3guYml0d2FyZGVuLmNib3ItcGFkZGVkBFB5RTKA0xXdA7C4iQE4QfVUOgABOIECOgABOIAgoQVYGLfQrYHVWxRxO6A8m/yp5DPbBIn3h8nijlhQj4jFwDLWfFz7le1Oy8dTls5vdEFg/FjjsPvXicI2bdb5KDdJCz/YkEu0kqjpQwdCcALpJLVJwgQQeKIeU2klBHEPZjnlLpRRXeCUp5c5BYQ="
        let value = try DataEnvelope.unseal(envelope, cek: cek, expectedContentNamespace: -1)
        #expect(value["version"]?.stringValue == "1")
        #expect(value["content"]?["field"]?.intValue == 123)
    }

    @Test func rejectsWrongNamespace() throws {
        let cekData = try #require(Data(base64Encoded: "pQEEAlDLIx+izSLk9h9sVjHFzpKoAwMEgQQgWCDWM3iwTX2/LHTIaXS0cPIKCYFZethtKyD6Pucdt4fkGQQEBAQ="))
        let cek = try ContentEncryptionKey(encoded: cekData)
        let envelope = "g1hHpQEDA3gjYXBwbGljYXRpb24veC5iaXR3YXJkZW4uY2Jvci1wYWRkZWQEUMsjH6LNIuT2H2xWMcXOkqg6AAE4gQI6AAE4gCChBUyoF/oGEm+lJYrjjgdYUGIH5LnQjqFMWo2BJORVPYH2+hEWkxIn3tRgAMHNwIr0nTXMVD1EyVGZOsHSDMPqn2HaYrDeR5s+Rg0ezZ2WLh8n2FbdC44A/ExOms4IHcyT"
        #expect(throws: CryptoError.malformedEncString) {
            _ = try DataEnvelope.unseal(envelope, cek: cek, expectedContentNamespace: DataEnvelope.vaultItemNamespace)
        }
    }

    @Test func unsealsOfficialSealedCipherBlobVector() throws {
        let keyRaw = try #require(Data(base64Encoded: "ytx2yTeNHMbFXIV0Et+PdH12TP6Od/SSJPryvQPqh3xacJI6Z1f3fyRjvNa5mhq/jncIN6KRkv+2j3EaS2D9cA=="))
        let wrappingKey = try SymmetricKeyPair(combined: keyRaw)
        let blobJSON = #"{"format_version":1,"wrapped_cek":"2.lWM2PaWJINJGmKz4FMN8ew==|bZ5qtkbxjniS1098TVzm63IKQOUgffznGkPP9LqvT5i7Y9wLjlhpxAB2h3icZvgGGtlMBWv5I21GnlcNjG830EBFyC+VaaeJtJoslu0+zpo=|jy4zv45oVDgbBV9N+E38I1KKHgMbZ+agJvGgHH+82Ls=","envelope":"g1hHpQEDA3gjYXBwbGljYXRpb24veC5iaXR3YXJkZW4uY2Jvci1wYWRkZWQEUOsIztihvsPzeLfnHjp76pY6AAE4gQI6AAE4gAGhBUzhTmCubZnEmR36ZJtYcUPFbv7gfSbFKNpQVoO/LB0Rc+xusns6bnK5oX972HnKQ6JRX4lYGrHoXxQFU15WJFqEVFR9QJf3wb3UjdVQ9d0aIGZuPr3H+TGr8rNk0UrEDcPsPrLEoEMkPgXqCwpd9aevAJM/6UqnzsqEK4NSBBTT"}"#
        let value = try DataEnvelope.unsealBlob(blobJSON, wrappingKey: wrappingKey)
        #expect(value["version"]?.stringValue == "1")
        let content = try #require(value["content"])
        #expect(content["name"]?.stringValue == "Test Cipher")
        #expect(content["notes"]?.stringValue == "Some notes")
        #expect(content["typeData"]?["type"]?.stringValue == "secureNote")
        #expect(content["typeData"]?["secureNoteType"]?.intValue == 0)
    }

    @Test func unsealsOfficialLoginVector() throws {
        let cekData = try #require(Data(base64Encoded: "pQEEAlAPiJuk0g1gP+wJaLiQu5I8AwMEgQQgWCAj4jncSOTYNONjGNiV6dS5cI0dHd2CT+WZd+U4Ico24wQEBAQ="))
        let cek = try ContentEncryptionKey(encoded: cekData)
        let envelope = "g1hHpQEDA3gjYXBwbGljYXRpb24veC5iaXR3YXJkZW4uY2Jvci1wYWRkZWQEUA+Im6TSDWA/7AlouJC7kjw6AAE4gQI6AAE4gAGhBUz9wJ+LiuSbPq/KWCdZAvXL/naP/T1Nwq6W5PifCb3wLwRX9GG3+q1E6LyKy4CXFUPTqo6H8zprGTa37Zi+Jim3/B2VUSwU2TWx/tks4w5uSD8kMlGFst3FDp6Z5kIYJqhdU/QTZ+7a7AqSPknMjCqvyQ5uOP+MfXm2K8atZrrudZExbprYD028P0zaJlSZYyshziyZvZ0PRNu3JI/4gAd+HmCL9/xCiraq+d43CSo8JLhcD5OY+2BB3wrjwLGGcmPrSMfMN4/OvYWZhm03bJUli3tLhJ9Q8GWydCyukg2pw7DuQu0BAAM6tMAOOfuRXw/X2cKoH9TWBlstsb8l9ILKJBqWQzn9dIWlphyCq/7bBsUyk9W828e6B7uYJIpkdTXRqmmyWdvgtZXFoDDYnoVBskngsefHtkI4G0CFSnNPO6T69aJHSSDAxwHGZpkoXXA8AYl5WmDcLmj9luODqEnc9GcqPvwHIPG5g8pkWZvO171yJKtj4tiSgjwOYa5b52XePsP6HZvu92Tx2Ttz50ic+NXvvLIhzRb9dGdUaiJtqK+apBl4DYyyU/2BMcDN5YTqCh3C3/dy8LXua52uMy6A8OkGpB/3vWtdIUYgkj7+AJ6iVTTW5fcveG7xk56icr0iBMf66W1EnHXov2/ElzumXoTWJSOl0+kr0FnxLv3JlhJ3cm3k5qQSIpYX19cUyMh+yGAvQ7bmemailRXEeXUbFSFQF78oWciqVOrLtIREaOMK27lM+jcWm9btjsIRxLuyFD5EJBoTgOlA+kZMn4pFWz2AEywVloyeXTBzNSnuUF7CiXorG5V3XGm9sPubbibQkqjMt4y0oFtngqHXKnKfvSUZ5+o6lhYOGYNK2TiBIJgAXMB8Sfo1J/45zWtKSKWsa2mdKGQ9tm8Kr+O/8I0zegdrWyUS7kYwDzKJj1TGxRQLVLwgzNYCK+oXvmpkC2KIQ/lPg+/zMVW7w9WpycDiC5EacgEedlXdSA5dtiA2RlHnBrK764JJ1PPAGFtUn3lwbsae"
        let value = try DataEnvelope.unseal(envelope, cek: cek)
        let content = try #require(value["content"])
        #expect(content["name"]?.stringValue == "Test Login")
        let typeData = try #require(content["typeData"])
        #expect(typeData["type"]?.stringValue == "login")
        #expect(typeData["username"]?.stringValue == "testuser@example.com")
        #expect(typeData["password"]?.stringValue == "p@ssw0rd123")
        #expect(typeData["passwordRevisionDate"]?.stringValue == "2024-01-15T12:00:00Z")
        #expect(typeData["uris"]?.arrayValue?.first?["uri"]?.stringValue == "https://example.com/login")
        #expect(typeData["uris"]?.arrayValue?.first?["match"]?.intValue == 0)
        #expect(typeData["fido2Credentials"]?.arrayValue?.first?["counter"]?.intValue == 42)
        #expect(typeData["fido2Credentials"]?.arrayValue?.first?["discoverable"]?.boolValue == true)
        #expect(content["fields"]?.arrayValue?.first?["type"]?.intValue == 3)
        #expect(content["fields"]?.arrayValue?.first?["linkedId"]?.intValue == 100)
        #expect(content["passwordHistory"]?.arrayValue?.first?["password"]?.stringValue == "old-password-1")
    }

    @Test func sealAndUnsealBlobRoundTrip() throws {
        let key = try SymmetricKeyPair(combined: Data((0..<64).map(UInt8.init)))
        let payload = CBORValue.map([
            (.text("version"), .text("1")),
            (.text("content"), .map([
                (.text("name"), .text("Round Trip")),
                (.text("notes"), .null),
            ])),
        ])
        let sealed = try DataEnvelope.sealBlob(payload, wrappingKey: key)
        let unsealed = try DataEnvelope.unsealBlob(sealed, wrappingKey: key)
        #expect(unsealed == payload)
    }
}

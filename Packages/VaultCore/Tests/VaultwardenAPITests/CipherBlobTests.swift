import Foundation
import Testing
import TriCrypto
@testable import VaultwardenAPI

// Official Bitwarden sdk-internal test vectors (GPL-3.0-only):
// - crates/bitwarden-vault/src/cipher/blob/v1.rs
// - test-vectors/users/v2-argon2id-blob.json
@Suite struct CipherBlobTests {
    private func unsealVector(cek: String, envelope: String) throws -> CipherBlob {
        let cekData = try #require(Data(base64Encoded: cek))
        let parsedCek = try ContentEncryptionKey(encoded: cekData)
        let cbor = try DataEnvelope.unseal(envelope, cek: parsedCek)
        return try CipherBlob(cbor: cbor)
    }

    @Test func decodesAllEightOfficialCipherBlobV1Vectors() throws {
        // Login
        let loginBlob = try unsealVector(
            cek: "pQEEAlAPiJuk0g1gP+wJaLiQu5I8AwMEgQQgWCAj4jncSOTYNONjGNiV6dS5cI0dHd2CT+WZd+U4Ico24wQEBAQ=",
            envelope: "g1hHpQEDA3gjYXBwbGljYXRpb24veC5iaXR3YXJkZW4uY2Jvci1wYWRkZWQEUA+Im6TSDWA/7AlouJC7kjw6AAE4gQI6AAE4gAGhBUz9wJ+LiuSbPq/KWCdZAvXL/naP/T1Nwq6W5PifCb3wLwRX9GG3+q1E6LyKy4CXFUPTqo6H8zprGTa37Zi+Jim3/B2VUSwU2TWx/tks4w5uSD8kMlGFst3FDp6Z5kIYJqhdU/QTZ+7a7AqSPknMjCqvyQ5uOP+MfXm2K8atZrrudZExbprYD028P0zaJlSZYyshziyZvZ0PRNu3JI/4gAd+HmCL9/xCiraq+d43CSo8JLhcD5OY+2BB3wrjwLGGcmPrSMfMN4/OvYWZhm03bJUli3tLhJ9Q8GWydCyukg2pw7DuQu0BAAM6tMAOOfuRXw/X2cKoH9TWBlstsb8l9ILKJBqWQzn9dIWlphyCq/7bBsUyk9W828e6B7uYJIpkdTXRqmmyWdvgtZXFoDDYnoVBskngsefHtkI4G0CFSnNPO6T69aJHSSDAxwHGZpkoXXA8AYl5WmDcLmj9luODqEnc9GcqPvwHIPG5g8pkWZvO171yJKtj4tiSgjwOYa5b52XePsP6HZvu92Tx2Ttz50ic+NXvvLIhzRb9dGdUaiJtqK+apBl4DYyyU/2BMcDN5YTqCh3C3/dy8LXua52uMy6A8OkGpB/3vWtdIUYgkj7+AJ6iVTTW5fcveG7xk56icr0iBMf66W1EnHXov2/ElzumXoTWJSOl0+kr0FnxLv3JlhJ3cm3k5qQSIpYX19cUyMh+yGAvQ7bmemailRXEeXUbFSFQF78oWciqVOrLtIREaOMK27lM+jcWm9btjsIRxLuyFD5EJBoTgOlA+kZMn4pFWz2AEywVloyeXTBzNSnuUF7CiXorG5V3XGm9sPubbibQkqjMt4y0oFtngqHXKnKfvSUZ5+o6lhYOGYNK2TiBIJgAXMB8Sfo1J/45zWtKSKWsa2mdKGQ9tm8Kr+O/8I0zegdrWyUS7kYwDzKJj1TGxRQLVLwgzNYCK+oXvmpkC2KIQ/lPg+/zMVW7w9WpycDiC5EacgEedlXdSA5dtiA2RlHnBrK764JJ1PPAGFtUn3lwbsae"
        )
        #expect(loginBlob.kind == .login)
        #expect(loginBlob.name == "Test Login")
        #expect(loginBlob.notes == "Login notes")
        let login = try #require(loginBlob.login)
        #expect(login.username == "testuser@example.com")
        #expect(login.password == "p@ssw0rd123")
        #expect(login.uris == ["https://example.com/login"])
        #expect(login.totp == "otpauth://totp/test?secret=JBSWY3DPEHPK3PXP")
        #expect(login.passkeys.count == 1)
        #expect(login.passkeys[0].rpId == "example.com")
        #expect(login.passkeys[0].counter == 42)
        #expect(loginBlob.fields.count == 1)
        #expect(loginBlob.fields[0].type == CustomField.Kind.linked.rawValue)
        #expect(loginBlob.passwordHistory.first?.password == "old-password-1")

        // SecureNote
        let noteBlob = try unsealVector(
            cek: "pQEEAlCaokgVSxN9/91ldE8dxO6XAwMEgQQgWCDewhgXk6Aa3zs1Z/sEWOamUZNd6gUAnw1LLv5Y9zfewAQEBAQ=",
            envelope: "g1hHpQEDA3gjYXBwbGljYXRpb24veC5iaXR3YXJkZW4uY2Jvci1wYWRkZWQEUJqiSBVLE33/3WV0Tx3E7pc6AAE4gQI6AAE4gAGhBUz7JektkAWXSeN3039YdmbFif4KFhV4rp2Y+bo965vKZ5hf7DP7BYUGJsygeRN0e30k0JYiYcrQoLusbdqV/mM4KYvxvmsaHUoxTOkjcIvIWHZDsrZTiykwPKDuwhM/0YOv1j5hodQAN1l3s47clSMoRZj7o1y9133O3ew3R4gJPUivgZU="
        )
        #expect(noteBlob.kind == .secureNote)
        #expect(noteBlob.name == "Test Secure Note")
        #expect(noteBlob.notes == "Some notes")

        // Card
        let cardBlob = try unsealVector(
            cek: "pQEEAlCOneAvUpRs1bkY1G9d0HxpAwMEgQQgWCD9DYLYWqJdpI8czBpGAOv6kXC9q1se0Er1YsR/1QGADgQEBAQ=",
            envelope: "g1hHpQEDA3gjYXBwbGljYXRpb24veC5iaXR3YXJkZW4uY2Jvci1wYWRkZWQEUI6d4C9SlGzVuRjUb13QfGk6AAE4gQI6AAE4gAGhBUwA8OpzwwkmV3h49A5YtnbGJfwOcro4wPy7oz94jSe3lOzZ8HWApuTBdb+bbMWgE41aFA4dIOpK75sJ6tyOfSjne2hXbaFodCiV0NQTFaySxTmlvGy5jkM1V4QNRb3oqZpjHS3OQKofYPMPF9Ej/5ZiDLtMbg3dr2fDGv6lp88/eWbVk99axYsu5ha2tBnAF7/oOMH7kL13ZeQKTQDhDs3eD/4WQmO0QkhSjqzYY+/YOQYqhlU5kXkgEC5fyEXC2T99lcTZ"
        )
        #expect(cardBlob.kind == .card)
        #expect(cardBlob.stringProperties["number"] == "4111111111111111")
        #expect(cardBlob.stringProperties["brand"] == "Visa")

        // Identity
        let identityBlob = try unsealVector(
            cek: "pQEEAlAMZd6ap8zi/tpJkrHNH8XYAwMEgQQgWCBkTwn0OLhmIkJo1OOX5oASqjxdJHJyKkgVvq04Kmm4/QQEBAQ=",
            envelope: "g1hHpQEDA3gjYXBwbGljYXRpb24veC5iaXR3YXJkZW4uY2Jvci1wYWRkZWQEUAxl3pqnzOL+2kmSsc0fxdg6AAE4gQI6AAE4gAGhBUx20m3PMk2HXJqRp8RZAZcwDPowg8xsr9fSA6TTgc/GQeOtPQDxRAoBPySS2ynlUIiXSn61JiwwVmPhx14jxXcSEm9CFkv2iAvc67ucwBWfv8hCG0j+piB1rYEuJe10V8Vb4U3x55HKSN/xI+Psqx5WL9iJNOLmTe+WxrHQLKMoapAdoEZ8lTGAX6x9zIY3niJ7Ct77yL5JycFkpdrXPcCxsBdw6zxxQwsx4RKz33CmCl9GKOMm8MiefWWOfyy1PD0U2M2+rnCDxcQ5Dk4rR8A+xQbHC5fAVkLtuYxYE0fdHwW+WQh6rMtOTAFz/0Gi66mb3RHhXgsj8UkA/reu+frAAPDsV+zNkcQg2Ff07iQPYRMbZH/mAaIUE00IwhhacaiRlyrRzcR/lXdx0rABOBdR36XgowFQql9cHRgRJC7FpGgRr0vyh81DHLC4q3mtHMykGCkeSi1Gn7c5kAKiss8gAdPlULVQf2l8GpDwtZK4y813h87DQasND/3XlDMLiZlf39B3f22VdEU9VGYKYXguDQxThPUvCBQ2NWC9FnVvjGZ39aR6Gw=="
        )
        #expect(identityBlob.kind == .identity)
        #expect(identityBlob.stringProperties["email"] == "john.doe@example.com")

        // SSH Key (maps `fingerprint` -> `keyFingerprint`)
        let sshBlob = try unsealVector(
            cek: "pQEEAlBqlZpO8adnuQ/yGgGMfkzFAwMEgQQgWCD55+AbYHk2ymJGpP0aMwzUVGg2Yt6ZJuPA5o4aLWexrAQEBAQ=",
            envelope: "g1hHpQEDA3gjYXBwbGljYXRpb24veC5iaXR3YXJkZW4uY2Jvci1wYWRkZWQEUGqVmk7xp2e5D/IaAYx+TMU6AAE4gQI6AAE4gAGhBUwJ4TzekCspCMVPjshZAUtpSZuvn2qgDLC1A0ZWiO4cxKJ/I1Xo1dMeqXpMPwBtXmV/wiOe9korAocRWsDM52BwEHJEXQa1hOi70IlD6y4awMjUgjoNNtRqgr4MHRjcs/muGA7OL6GDiZZJMBM7coRY21jtIDu8Iedcf0ExsrSAWJ0KcNAZCRzs99fAY9F2bBBZfxdKulRL9sfVp+ClgWjXTpPHyX1Rj22G+IiA4a+mL6H8Ofv898HTUH8ia7jyoloT/1ZiQZk5Ma1OLz/viy8HIgbF5G66bJTCDoggDZyW27x8Uz1NKAsxXh0XbwRCGXTZqTyE6O4jP6lEaDj/K9kVxsYXAY4GzlfIiL3Ui3WzPDHxNhJ0vBZne1lL8/XMeDM1PDWrnx8iqSW7W/Nj54QZ5aBeTehoOLziNH7gkNH3VUp1gsGyFwmwTq399GqeP5uFEfv8I3LXP4wW"
        )
        #expect(sshBlob.kind == .sshKey)
        #expect(sshBlob.stringProperties["keyFingerprint"] == "SHA256:abcdefghijklmnopqrstuvwxyz012345678901234567")

        // Bank Account
        let bankBlob = try unsealVector(
            cek: "pQEEAlBRIdXqvrNOfkzeLHxjudmcAwMEgQQgWCDIEqq6E9Dq35sIu0/PTsgNL2eeXWx8bpYKF0/vwkCrnAQEBAQ=",
            envelope: "g1hHpQEDA3gjYXBwbGljYXRpb24veC5iaXR3YXJkZW4uY2Jvci1wYWRkZWQEUFEh1eq+s05+TN4sfGO52Zw6AAE4gQI6AAE4gAGhBUw1W01pp8/7T74igmFZAUPOFKq8Oa0lA6sBTD+HzsbHfCs34ObvbS2wdRKTE/byFr0XUUe52I2K5woob2a88V3uo+Z5RUGoMAoMDa112jTE9G0STkHW/a2NQcf+MymjDYJpXcvk1apUWGHoaP3zMEwpn66TruyhygeNKi+/9NEzAcGw4aFdihsuFkwnv/BcHu1taA3QrmApluvlm0Nz5HFA/AZ+7Xsji1cavU1z5SwFE4oYhr5WNWrd1iq6Jobse+stYIPqvglAlbBxVMviFtF69I8KjUAzlrncirxlPTYpdnjlACcKYNKpUQKDd2HR7/V1/LLN+loyd7Zf5RYnmxjhhYITRPC29mzWKmclKR8gqMA0owUi3JZUV3AAXOEeHuvwLQDyq5LAltWYg5rL7Qnh9UrvUAmIKQw03UTI/GAsW4CZ8QjotHnu/YnKP0n9npUCPw=="
        )
        #expect(bankBlob.kind == .bankAccount)
        #expect(bankBlob.stringProperties["iban"] == "US12345678901234567890")

        // Passport
        let passportBlob = try unsealVector(
            cek: "pQEEAlAdd8yJ1rFEAWuksaEb7KB9AwMEgQQgWCC4bMyBmuJbMrswZCSjLRdwkadM2KpUPyuxV4BAWi0RkAQEBAQ=",
            envelope: "g1hHpQEDA3gjYXBwbGljYXRpb24veC5iaXR3YXJkZW4uY2Jvci1wYWRkZWQEUB13zInWsUQBa6SxoRvsoH06AAE4gQI6AAE4gAGhBUyuATHGH/+PUzxQ1PBZAX7OOV2WTlm8knramEjS2jv3JtN0XcvlWEODa69gMimmlHN/ar3BRiMsa1aE5Fgp7utumJAWmgoSry5hhuxC6s3XuBcjmnJp1cVDvDT641b/JXGXKrLCMg6Bam9J4g1q+cvhVJwI7I6ysHBWlBp0Ej/iX8ePx1zgiADvswvdy6zDPTODk6qAJ+3mZyWdKs7OzNexPUz7TJtrBgCuPxduCsfLiTHAQARV9KEF9Z/KHflEYN3Kmvp6iFqbNFp5DhC/9auESP03Hsdnmf6lYBJWIA5Hzmntmw3YUvQzvCImT8vXDqpI1KeWK+1L1kuZhIWSq8/iCssAtn2S+WIS0frIKXlkblbHv7BDDfcz88dZH4Ev5sr3kAQuoeV3ec352g4ewhRLOD+1fXaCsQtyPF/SvqOLjZYxWfW0qcBJ5MK2XeuMoVGLYguvZ+S9Xr++vG7hjGMbu/Ztia+56NoaCDNkBE/E+Uv0t8C/3f0biGgDOH+WZZvw3+KiTRNwjcPL28qc"
        )
        #expect(passportBlob.kind == .passport)
        #expect(passportBlob.stringProperties["passportNumber"] == "P12345678")

        // Driver's License
        let dlBlob = try unsealVector(
            cek: "pQEEAlAh7X5+MDiYrWLAVtBecSZDAwMEgQQgWCAFjJ1GLG3Vc0lzbpWcZfPTG9/ukLIAet+2fHkMr8MvAAQEBAQ=",
            envelope: "g1hHpQEDA3gjYXBwbGljYXRpb24veC5iaXR3YXJkZW4uY2Jvci1wYWRkZWQEUCHtfn4wOJitYsBW0F5xJkM6AAE4gQI6AAE4gAGhBUzpEmg3TfBSO0qSElFZAVFcHN2SAyu3qBqVEwtz7oYZEfhB34ZWFkZEbgXSwDqsoAXsEiSRi3BCJhZlLppI9UMFkRFQ1OtGCA4rjFsE6wdxjXDhJYbX+PMuP878Y42mZlvJBUfEPd06Loi5ZUos4XdZ3NKdmBSJTyvsPE4GvA+pes5d0iN6SK5vRd/t42wHEriEvPpcAPsbFPV6p94B+278sGk4KGv6tEz5pnCx1D3wjTmwMCfQXdhqyaQI+K6Sm3W+3PT3HR4OwgBuxrr1snpDOpPcrd+jwowlyvYV+Jug2ajl31gYWPq2IGF9MMikVly7e34d5U6RIGUI3QtVOcjp3B8T4IcifctbSA4kSaqRFxi6q7QKxN5HOFu6wcGe4e+c+VQIbbUWV4i6c5AE4l3zYZJARpWO3sHoVxcecKlVQe62TZ96avZGyWhr+ieIedrglPId8aiky9pUfcUSHqdx"
        )
        #expect(dlBlob.kind == .driversLicense)
        #expect(dlBlob.stringProperties["licenseNumber"] == "DL-987654")
    }

    @Test func unsealsEditAndExportOnV2Argon2idBlobAccountVector() throws {
        // From bitwarden/sdk-internal test-vectors/users/v2-argon2id-blob.json
        let userKey = try SymmetricKeyPair(combined: #require(Data(base64Encoded: "pQEEAlBcLO74Lj6v02+vjmsx1IAPAzoAARF5BIQDBAUGIFggeDlEntPLFFRHT/PS5U+YWWkRRFZEyYCDvBc2+o25PMAB")))
        let cipherKeyWrapped = "7.g1g+owE6AAEReQN4ImFwcGxpY2F0aW9uL3guYml0d2FyZGVuLmxlZ2FjeS1rZXkEUFws7vguPq/Tb6+OazHUgA+hBVgYJWjHNUkTqmryOruVTi5nlKq+Q182I3MoWFDw5m+RnQ/HtXlFOpLmO73AUSw2pxN5cy4F/d9hh8hoxOvnhmkWdVZvCcrz36LuhHIQ1/CstbUmwYUp4ToP3hRytkGHc5BYp9blhAfgzAr5Tg=="
        let sealedData = #"{"format_version":1,"wrapped_cek":"2.8YXq5HtxoT/FrFlIS8KHXQ==|EG2S7vYD5RPKIAWjJaGWR9H8+Dzjo2saiuiDucwfQL9g8I45KQ8M3xrqW4ni2sTfkIi5Ry5zJYegY9AMXDX/0HUkr2iHMR3lm7tFGbTyn6o=|aU26UHtdmNnOZkFuWiuhQlDflfJ/odaI8fIIHY3AGWE=","envelope":"g1hHpQEDA3gjYXBwbGljYXRpb24veC5iaXR3YXJkZW4uY2Jvci1wYWRkZWQEUH81AkTPpwFiJLUZVtvCRWU6AAE4gQI6AAE4gAGhBUyJPVd1LLjDXwrXc5RY25O68B9oOzDu1pqeBAByglnmdukvicoJ50TWB5DIv6+VYd5fnmP+HoWHJJwUqrs7FnYrGo3s5cDpqcaNmHNYParQetLz6G8AlMqJ7RV47E0KAXq/1tP/STW0sQcia2/mSM09e0hLfMnw4BnYmkXGf+FyH4AxsYyaDSrNVqkhHpt5L3d6g0oPB1Sn5ty/IRcLmHuUHZAo5Ig0OeEJB/KD6tqsK2SpQZtERx5C3p+QmmOC/lKmvcGgQWzttvKjT8hka2pI8eq2sVjJo6xXiAcFvO5LuMJCTniej+dbfg=="}"#

        let syncJSON: [String: Any] = [
            "profile": ["id": "bc010600-0000-4000-8000-000000000000", "email": "v2-argon2id-blob@test.bitwarden.com", "key": ""],
            "ciphers": [[
                "id": "bc020600-0000-4000-8000-000000000000",
                "type": 1,
                "name": NSNull(),
                "data": sealedData,
                "key": cipherKeyWrapped,
                "favorite": false,
                "reprompt": 0,
                "revisionDate": "2024-06-15T12:30:00Z",
                "creationDate": "2024-01-08T00:00:00Z",
            ] as [String: Any]],
        ]
        let syncData = try JSONSerialization.data(withJSONObject: syncJSON)
        let sync = try SyncResponse.decode(syncData)
        let cipher = try #require(sync.ciphers.first)
        #expect(cipher.isSealedBlob)
        #expect(cipher.hasFieldData)

        let keyring = Keyring(userKey: userKey, profile: sync.profile)
        let cipherKey = try #require(keyring.key(for: cipher))
        let blob = try CipherBlob.unseal(try #require(cipher.data), key: cipherKey)
        #expect(blob.name == "Keyed Login")
        #expect(blob.notes == "Encrypted under a per-item cipher key")
        #expect(blob.login?.username == "keyed@example.com")
        #expect(blob.login?.password == "keyed-password")

        // Edit the sealed-blob cipher: re-seals `data`, keeps `name` null, pushes old password to history.
        let raw = try #require(CipherEditor.rawCiphers(fromSync: syncData)[cipher.id])
        var edit = CipherEdit(name: "Keyed Login (edited)", password: "new-password", favorite: true)
        edit.uris = ["https://example.com", "https://www.example.com"]
        edit.uriMatches = ["https://example.com": .exact]
        let updatedBody = try CipherEditor.updatedCipher(raw: raw, edit: edit, key: cipherKey)
        let updatedObj = try #require(JSONSerialization.jsonObject(with: updatedBody) as? [String: Any])
        #expect(updatedObj["name"] is NSNull)
        #expect(updatedObj["favorite"] as? Bool == true)
        #expect(updatedObj["lastKnownRevisionDate"] as? String == "2024-06-15T12:30:00Z")
        let updatedData = try #require(updatedObj["data"] as? String)
        let reopened = try CipherBlob.unseal(updatedData, key: cipherKey)
        #expect(reopened.name == "Keyed Login (edited)")
        #expect(reopened.notes == "Encrypted under a per-item cipher key")
        #expect(reopened.login?.username == "keyed@example.com")
        #expect(reopened.login?.password == "new-password")
        #expect(reopened.login?.uris == ["https://example.com", "https://www.example.com"])
        #expect(reopened.login?.uriMatches == [3, nil])
        #expect(reopened.passwordHistory.first?.password == "keyed-password")

        // Sharing a sealed-blob cipher to an organization converts cleanly to org-encrypted legacy fields.
        let orgKey = try SymmetricKeyPair(combined: Data((0..<64).map(UInt8.init)))
        let shared = try CipherEditor.sharedCipher(raw: raw, key: cipherKey, organizationKey: orgKey, organizationId: "org-1")
        #expect(shared["organizationId"] as? String == "org-1")
        #expect(try EncString(try #require(shared["name"] as? String)).decryptString(with: orgKey) == "Keyed Login")
        let sharedLogin = try #require(shared["login"] as? [String: Any])
        #expect(try EncString(try #require(sharedLogin["password"] as? String)).decryptString(with: orgKey) == "keyed-password")
    }

    @Test func rejectsIncompleteOrUnsupportedBlobFormats() {
        #expect(!CipherBlob.isSealedBlob(nil))
        #expect(!CipherBlob.isSealedBlob("not json"))
        #expect(!CipherBlob.isSealedBlob(#"{"format_version":1}"#))
        #expect(!CipherBlob.isSealedBlob(#"{"format_version":2,"wrapped_cek":"x","envelope":"y"}"#))
        #expect(CipherBlob.isSealedBlob(#"{"format_version":1,"wrapped_cek":"x","envelope":"y"}"#))
    }

    @Test func legacyDictionaryDataFieldStillDecodes() throws {
        // Vaultwarden 1.30.5 sends `data` as a JSON object mirroring the legacy fields.
        let syncJSON: [String: Any] = [
            "profile": ["id": "u1", "email": "u@example.com", "key": ""],
            "ciphers": [[
                "id": "c1",
                "type": 1,
                "name": "2.iv|ct|mac",
                "data": ["Name": "2.iv|ct|mac"],
            ] as [String: Any]],
        ]
        let sync = try SyncResponse.decode(JSONSerialization.data(withJSONObject: syncJSON))
        let cipher = try #require(sync.ciphers.first)
        #expect(cipher.data == nil)
        #expect(!cipher.isSealedBlob)
        #expect(cipher.hasFieldData)
    }

    @Test func importsAccountEncryptedJSONWithSealedBlobItems() throws {
        let userKey = try SymmetricKeyPair(combined: #require(Data(base64Encoded: "pQEEAlBcLO74Lj6v02+vjmsx1IAPAzoAARF5BIQDBAUGIFggeDlEntPLFFRHT/PS5U+YWWkRRFZEyYCDvBc2+o25PMAB")))
        let cipherKeyWrapped = "7.g1g+owE6AAEReQN4ImFwcGxpY2F0aW9uL3guYml0d2FyZGVuLmxlZ2FjeS1rZXkEUFws7vguPq/Tb6+OazHUgA+hBVgYJWjHNUkTqmryOruVTi5nlKq+Q182I3MoWFDw5m+RnQ/HtXlFOpLmO73AUSw2pxN5cy4F/d9hh8hoxOvnhmkWdVZvCcrz36LuhHIQ1/CstbUmwYUp4ToP3hRytkGHc5BYp9blhAfgzAr5Tg=="
        let sealedData = #"{"format_version":1,"wrapped_cek":"2.8YXq5HtxoT/FrFlIS8KHXQ==|EG2S7vYD5RPKIAWjJaGWR9H8+Dzjo2saiuiDucwfQL9g8I45KQ8M3xrqW4ni2sTfkIi5Ry5zJYegY9AMXDX/0HUkr2iHMR3lm7tFGbTyn6o=|aU26UHtdmNnOZkFuWiuhQlDflfJ/odaI8fIIHY3AGWE=","envelope":"g1hHpQEDA3gjYXBwbGljYXRpb24veC5iaXR3YXJkZW4uY2Jvci1wYWRkZWQEUH81AkTPpwFiJLUZVtvCRWU6AAE4gQI6AAE4gAGhBUyJPVd1LLjDXwrXc5RY25O68B9oOzDu1pqeBAByglnmdukvicoJ50TWB5DIv6+VYd5fnmP+HoWHJJwUqrs7FnYrGo3s5cDpqcaNmHNYParQetLz6G8AlMqJ7RV47E0KAXq/1tP/STW0sQcia2/mSM09e0hLfMnw4BnYmkXGf+FyH4AxsYyaDSrNVqkhHpt5L3d6g0oPB1Sn5ty/IRcLmHuUHZAo5Ig0OeEJB/KD6tqsK2SpQZtERx5C3p+QmmOC/lKmvcGgQWzttvKjT8hka2pI8eq2sVjJo6xXiAcFvO5LuMJCTniej+dbfg=="}"#
        let check = try EncString.encrypt(Data("validation".utf8), with: userKey).description
        let exportJSON: [String: Any] = [
            "encrypted": true,
            "encKeyValidation_DO_NOT_EDIT": check,
            "folders": [] as [Any],
            "items": [[
                "id": "bc020600-0000-4000-8000-000000000000",
                "type": 1,
                "name": NSNull(),
                "key": cipherKeyWrapped,
                "data": sealedData,
                "favorite": true,
            ] as [String: Any]],
        ]
        let preview = try VaultImport.preview(JSONSerialization.data(withJSONObject: exportJSON), accountKey: userKey)
        #expect(preview.format == .bitwardenAccountEncrypted)
        #expect(preview.items.count == 1)
        let item = try #require(preview.items.first?.json)
        #expect(item["name"] as? String == "Keyed Login")
        #expect((item["login"] as? [String: Any])?["username"] as? String == "keyed@example.com")
        #expect((item["login"] as? [String: Any])?["password"] as? String == "keyed-password")
    }

    @Test func newCipherUsesSealedBlobForV2AndLegacyForV1() throws {
        let v2Key = try SymmetricKeyPair(combined: #require(Data(base64Encoded: "pQEEAlBcLO74Lj6v02+vjmsx1IAPAzoAARF5BIQDBAUGIFggeDlEntPLFFRHT/PS5U+YWWkRRFZEyYCDvBc2+o25PMAB")))
        let v1Key = try SymmetricKeyPair(combined: Data((0..<64).map(UInt8.init)))
        let edit = CipherEdit(name: "New V2 Login", notes: "hello", username: "alice", password: "pw1", uri: "https://example.com", favorite: true)

        let v2Body = try CipherEditor.newCipher(kind: .login, edit: edit, key: v2Key)
        let v2Obj = try #require(JSONSerialization.jsonObject(with: v2Body) as? [String: Any])
        #expect(v2Obj["name"] == nil)
        #expect(v2Obj["login"] == nil)
        #expect(v2Obj["favorite"] as? Bool == true)
        let wrappedKey = try #require(v2Obj["key"] as? String)
        let itemKey = try SymmetricKeyPair(combined: EncString(wrappedKey).decrypt(with: v2Key))
        let blob = try CipherBlob.unseal(try #require(v2Obj["data"] as? String), key: itemKey)
        #expect(blob.name == "New V2 Login")
        #expect(blob.login?.username == "alice")
        #expect(blob.login?.password == "pw1")
        #expect(blob.login?.uris == ["https://example.com"])

        let v1Body = try CipherEditor.newCipher(kind: .login, edit: edit, key: v1Key)
        let v1Obj = try #require(JSONSerialization.jsonObject(with: v1Body) as? [String: Any])
        #expect(v1Obj["data"] == nil)
        #expect(try EncString(try #require(v1Obj["name"] as? String)).decryptString(with: v1Key) == "New V2 Login")
    }

    @Test func decodesItemSendSealedBlob() throws {
        let material = try SendCrypto.newKeyMaterial()
        let sendKey = try SendCrypto.key(from: material)
        let blob = CipherBlob(kind: .login, edit: CipherEdit(name: "Shared Login", username: "bob", password: "secret"))
        let sealed = try blob.seal(key: sendKey)
        let sendJSON: [String: Any] = [
            "id": "send-1",
            "accessId": "acc-1",
            "type": 2,
            "name": try EncString.encrypt(Data("Shared Login".utf8), with: sendKey).description,
            "data": ["encryptionVersion": 1, "data": sealed],
        ]
        let response = try JSONDecoder.vaultwarden.decode(SendResponse.self, from: JSONSerialization.data(withJSONObject: sendJSON))
        #expect(response.type == 2)
        let unsealed = try CipherBlob.unseal(try #require(response.data?.data), key: sendKey)
        #expect(unsealed.name == "Shared Login")
        #expect(unsealed.login?.username == "bob")
        #expect(unsealed.login?.password == "secret")
    }
}

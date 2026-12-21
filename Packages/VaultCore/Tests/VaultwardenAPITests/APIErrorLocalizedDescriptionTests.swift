import Foundation
import Testing
import TriCrypto
@testable import VaultwardenAPI

/// Outside the app there is no string catalog, so these see the English source text.
@Suite struct APIErrorLocalizedDescriptionTests {
    /// What the AutoFill sheet puts after "Couldn't save the passkey: ".
    private func shown(_ error: APIError) -> String {
        "Couldn't save the passkey: \((error as any Error).localizedDescription)"
    }

    private static let all: [APIError] = [
        .invalidServerURL,
        .http(status: 401, message: nil),
        .http(status: -1, message: nil),
        .twoFactorRequired(providers: ["0"]),
        .newDeviceVerificationRequired,
        .captchaRequired,
        .invalidClientVersion,
        .accountVerificationFailed,
        .unsupportedKDF(7),
        .missingUserKey,
        .crypto(.macMismatch),
    ]

    @Test func httpWithServerMessageShowsStatusAndMessage() {
        let text = shown(.http(status: 400, message: "Invalid refresh token"))
        #expect(text == "Couldn't save the passkey: Server error (400): Invalid refresh token")
    }

    @Test func httpWithoutServerMessageShowsStatus() {
        #expect(shown(.http(status: 502, message: nil)) == "Couldn't save the passkey: Server error (502).")
        #expect(shown(.http(status: 502, message: "  ")) == "Couldn't save the passkey: Server error (502).")
    }

    /// -1 means no answer at all: show the system's reason, not a made-up server status.
    @Test func networkFailureShowsTheSystemReason() {
        let offline = "The Internet connection appears to be offline."
        #expect(shown(.http(status: -1, message: offline)) == "Couldn't save the passkey: \(offline)")
        #expect(shown(.http(status: -1, message: nil)) == "Couldn't save the passkey: Couldn't reach the server.")
    }

    @Test(arguments: all)
    func noCaseFallsBackToTheOpaqueNSErrorText(error: APIError) {
        let text = (error as any Error).localizedDescription
        #expect(!text.contains("APIError error"))
        #expect(!text.contains("operation couldn"))
    }

    /// Readers see sentences, not the enum's case names.
    @Test(arguments: all)
    func noInternalCaseNames(error: APIError) {
        let text = (error as any Error).localizedDescription
        for name in ["invalidServerURL", "twoFactorRequired", "newDeviceVerificationRequired", "captchaRequired",
                     "invalidClientVersion", "unsupportedKDF", "missingUserKey", "http "] {
            #expect(!text.contains(name), "\(text)")
        }
    }

    @Test func diagnosticDetailsAreIncluded() {
        #expect(shown(.unsupportedKDF(7)).contains("(7)"))
        #expect(shown(.crypto(.macMismatch)).contains("macMismatch"))
    }

    /// Outside the app, readers get English that says why sign-in stopped and what to do.
    @Test func invalidClientVersionExplainsNewerEncryptionNeedsUpdatedSupport() {
        let text = (APIError.invalidClientVersion as any Error).localizedDescription
        #expect(text.contains("newer encryption"))
        #expect(text.contains("Update Triwarden"))
        #expect(!text.contains("invalid_client_version"))
    }
}

import Foundation
import Testing
@testable import VaultwardenAPI

@Suite struct ServerDateTests {
    @Test func readsWhatTheServersSend() {
        let expected = Date(timeIntervalSince1970: 1_709_642_096)   // 2024-03-05 12:34:56 UTC
        #expect(ServerDate.parse("2024-03-05T12:34:56Z") == expected)
        #expect(ServerDate.parse("2024-03-05T12:34:56.123456Z") == expected, "Vaultwarden: six digits")
        #expect(ServerDate.parse("2024-03-05T12:34:56.1234567Z") == expected, "Bitwarden: seven digits")
        #expect(ServerDate.parse("2024-03-05T12:34:56") == expected, "no zone means UTC")
        #expect(ServerDate.parse("2024-03-05T13:34:56+01:00") == expected)
        #expect(ServerDate.parse("2024-03-05T13:34:56.123+01:00") == expected)
        #expect(ServerDate.parse("1970-01-01T00:00:00Z") == Date(timeIntervalSince1970: 0))
        #expect(ServerDate.parse("2000-02-29T23:59:59Z") == Date(timeIntervalSince1970: 951_868_799))
        #expect(ServerDate.parse("") == nil)
        #expect(ServerDate.parse("yesterday") == nil)
        #expect(ServerDate.parse("2024-02-30T00:00:00Z") == ServerDate.general("2024-02-30T00:00:00Z"))
    }

    /// The fixed-layout reader is a shortcut for Foundation's parser, never a second opinion: on every string, in
    /// its layout or not, the answer is the one the general parser gives.
    @Test func fixedLayoutAgreesWithTheGeneralParser() {
        var seed: UInt64 = 0xDA7E
        func next(_ range: ClosedRange<Int>) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return range.lowerBound + Int((seed >> 33) % UInt64(range.count))
        }
        func stamp(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int) -> String {
            String(format: "%04d-%02d-%02dT%02d:%02d:%02d", y, mo, d, h, mi, s)
        }
        var corpus: [String] = []
        // Month ends, leap days and the days around them, in ordinary, century and 400-year years.
        for year in [1583, 1600, 1700, 1899, 1900, 1969, 1970, 1999, 2000, 2023, 2024, 2038, 2100, 2400, 9999] {
            for month in 1...12 {
                for day in [1, 28, 29, 30, 31] { corpus.append(stamp(year, month, day, 0, 0, 0) + "Z") }
            }
            corpus.append(stamp(year, 12, 31, 23, 59, 59) + ".999999Z")
        }
        let tails = ["", "Z", ".0Z", ".123Z", ".123456Z", ".1234567Z", ".Z", ".123", "z", "+00:00", "-05:00", ".5+02:00", " ", "ZZ", ".12a4Z", ".123456"]
        for _ in 0..<3_000 {
            // Fields run past their limits on purpose: hour 24, minute and second 60, day 0 and 32, month 0 and 13.
            let base = stamp(next(1500...2600), next(0...13), next(0...32), next(0...24), next(0...60), next(0...60))
            corpus.append(base + tails[next(0...(tails.count - 1))])
        }
        // One character changed, dropped or added anywhere in a valid stamp.
        let replacements: [Character] = ["0", "9", "-", ":", "T", "t", "Z", ".", " ", "+", "x", "٣", "é"]
        for _ in 0..<3_000 {
            var characters = Array(stamp(next(1970...2100), next(1...12), next(1...28), next(0...23), next(0...59), next(0...59)) + ".123456Z")
            let at = next(0...(characters.count - 1))
            switch next(0...2) {
            case 0: characters[at] = replacements[next(0...(replacements.count - 1))]
            case 1: characters.remove(at: at)
            default: characters.insert(replacements[next(0...(replacements.count - 1))], at: at)
            }
            corpus.append(String(characters))
        }
        corpus += corpus.prefix(200).map { NSString(string: $0) as String }

        var parsed = 0
        for string in corpus {
            let expected = ServerDate.general(string)
            #expect(ServerDate.parse(string) == expected, "\(string.debugDescription)")
            if expected != nil { parsed += 1 }
        }
        #expect(parsed > 1_000 && parsed < corpus.count - 1_000)   // both outcomes, in number
    }
}

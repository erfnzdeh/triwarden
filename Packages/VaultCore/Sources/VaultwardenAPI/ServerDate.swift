import Foundation

/// Timestamps as the servers write them: ISO 8601 with or without fractional seconds (Vaultwarden sends six digits,
/// Bitwarden seven), to the second.
public enum ServerDate {
    public static func parse(_ string: String) -> Date? {
        // A sync carries several timestamps per item, nearly all of them UTC in one fixed layout. Reading that layout
        // directly avoids building a new String and running the general parser for each one.
        if let date = string.utf8.withContiguousStorageIfAvailable(utc) ?? nil { return date }
        return general(string)
    }

    /// `YYYY-MM-DDTHH:MM:SS`, then nothing, `Z`, or a fraction and `Z`. Anything else, including a value out of
    /// range, is left to `general`.
    private static func utc(_ bytes: UnsafeBufferPointer<UInt8>) -> Date? {
        func number(at start: Int, digits: Int) -> Int? {
            var value = 0
            for byte in bytes[start..<(start + digits)] {
                guard byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") else { return nil }
                value = value * 10 + Int(byte - UInt8(ascii: "0"))
            }
            return value
        }
        guard bytes.count >= 19,
              bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-"), bytes[10] == UInt8(ascii: "T"),
              bytes[13] == UInt8(ascii: ":"), bytes[16] == UInt8(ascii: ":"),
              let year = number(at: 0, digits: 4), let month = number(at: 5, digits: 2), let day = number(at: 8, digits: 2),
              let hour = number(at: 11, digits: 2), let minute = number(at: 14, digits: 2), let second = number(at: 17, digits: 2),
              year >= 1583, (1...12).contains(month), hour < 24, minute < 60, second < 60
        else { return nil }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard day >= 1, day <= days[month - 1] else { return nil }

        var end = 19
        if end < bytes.count, bytes[end] == UInt8(ascii: ".") {
            end += 1
            while end < bytes.count, bytes[end] >= UInt8(ascii: "0"), bytes[end] <= UInt8(ascii: "9") { end += 1 }
            guard end == bytes.count - 1, bytes[end] == UInt8(ascii: "Z") else { return nil }
        } else if end < bytes.count {
            guard end == bytes.count - 1, bytes[end] == UInt8(ascii: "Z") else { return nil }
        }

        // Days since 1970-01-01 in the Gregorian calendar, counting years from March so the leap day comes last.
        let y = month <= 2 ? year - 1 : year
        let era = y / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let daysSince1970 = era * 146_097 + dayOfEra - 719_468
        return Date(timeIntervalSince1970: TimeInterval(daysSince1970 * 86_400 + hour * 3_600 + minute * 60 + second))
    }

    /// Every other shape: offsets, a missing zone, and whatever else Foundation's ISO 8601 parser accepts.
    static func general(_ string: String) -> Date? {
        var s = string
        if let dot = s.firstIndex(of: "."), let end = s[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            s.removeSubrange(dot..<end)
        }
        if !s.hasSuffix("Z") && !s.contains("+") && s.count == 19 { s += "Z" }
        return try? Date(s, strategy: .iso8601)
    }
}

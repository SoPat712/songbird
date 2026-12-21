// SubsonicDate.swift — SwiftSonic (Internal)
//
// Reads the dates of a Subsonic response. A page of 500 songs carries over a thousand of them, and building an
// ISO8601DateFormatter for each cost more than the rest of the decoding; this reads the digits directly.

import Foundation

enum SubsonicDate {
    /// Reads an ISO 8601 date with any number of fractional digits. A date without a time zone, which some servers
    /// send, is taken as UTC; one without a time is midnight. Anything else is nil.
    static func parse(_ string: String) -> Date? {
        var string = string
        return string.withUTF8 { text in
            var reader = Reader(text: text)
            return reader.date()
        }
    }

    private struct Reader {
        let text: UnsafeBufferPointer<UInt8>
        var index = 0

        var isAtEnd: Bool { index >= text.count }

        mutating func date() -> Date? {
            guard let year = number(4), skip("-"), let month = number(2), skip("-"), let day = number(2),
                (1...12).contains(month), (1...31).contains(day)
            else { return nil }
            let midnight = SubsonicDate.days(year: year, month: month, day: day) * 86_400
            guard !isAtEnd else { return Date(timeIntervalSince1970: TimeInterval(midnight)) }
            guard skip("T") || skip("t") || skip(" "), let hour = number(2), skip(":"), let minute = number(2),
                hour <= 24, minute <= 59
            else { return nil }
            var second = 0
            if skip(":") {
                guard let value = number(2), value <= 60 else { return nil }
                second = value
            }
            guard let fraction = fraction(), let offset = zoneOffset(), isAtEnd else { return nil }
            let seconds = midnight + hour * 3_600 + minute * 60 + second - offset
            return Date(timeIntervalSince1970: TimeInterval(seconds) + fraction)
        }

        private mutating func number(_ digits: Int) -> Int? {
            guard index + digits <= text.count else { return nil }
            var value = 0
            for byte in text[index..<index + digits] {
                guard byte >= 48, byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            index += digits
            return value
        }

        private mutating func skip(_ character: Unicode.Scalar) -> Bool {
            guard !isAtEnd, text[index] == UInt8(ascii: character) else { return false }
            index += 1
            return true
        }

        /// The digits after a decimal mark, zero when there are none, or nil for a mark with no digit after it.
        private mutating func fraction() -> Double? {
            guard skip(".") || skip(",") else { return 0 }
            let start = index
            var value = 0.0
            var scale = 0.1
            while !isAtEnd, text[index] >= 48, text[index] <= 57 {
                value += Double(text[index] - 48) * scale
                scale /= 10
                index += 1
            }
            return index > start ? value : nil
        }

        /// Seconds east of UTC.
        private mutating func zoneOffset() -> Int? {
            if isAtEnd || skip("Z") || skip("z") { return 0 }
            let sign: Int
            if skip("+") { sign = 1 } else if skip("-") { sign = -1 } else { return nil }
            guard let hours = number(2), hours <= 23 else { return nil }
            _ = skip(":")
            guard let minutes = isAtEnd ? 0 : number(2), minutes <= 59 else { return nil }
            return sign * (hours * 3_600 + minutes * 60)
        }
    }

    /// Days from 1 January 1970 to a Gregorian date.
    private static func days(year: Int, month: Int, day: Int) -> Int {
        // Counting years from March puts the leap day at the end of the year.
        let shifted = month <= 2 ? year - 1 : year
        let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
        return shifted * 365 + shifted / 4 - shifted / 100 + shifted / 400 + dayOfYear - 719_468
    }
}

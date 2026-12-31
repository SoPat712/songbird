import Foundation
import OpenAPIRuntime

/// Reads the ISO 8601 dates Jellyfin and allstarr actually send: up to seven fractional digits
/// ("2026-11-03T10:22:33.1234567Z"), or none, and sometimes no time zone (treated as UTC).
/// The generated clients' default transcoder accepts only whole seconds with a time zone.
public struct ServerDateTranscoder: DateTranscoder {
    public init() {}

    public func encode(_ date: Date) throws -> String {
        Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date)
    }

    public func decode(_ string: String) throws -> Date {
        // Regex isn't Sendable, so it can't be a stored static.
        let pattern =
            /(?<day>\d{4}-\d{2}-\d{2})(?<time>T\d{2}:\d{2}:\d{2})?(?:\.(?<fraction>\d+))?(?<zone>Z|[+-]\d{2}:?\d{2})?/
        guard let match = string.wholeMatch(of: pattern) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Expected an ISO 8601 date."))
        }
        // The format style reads exactly three fractional digits, so pad or cut to milliseconds.
        let fraction = String((match.fraction.map(String.init) ?? "").prefix(3))
        let milliseconds = fraction.padding(toLength: 3, withPad: "0", startingAt: 0)
        let time = match.time.map(String.init) ?? "T00:00:00"
        let zone = match.zone.map(String.init) ?? "Z"
        let normalized = "\(match.day)\(time).\(milliseconds)\(zone)"
        return try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(normalized)
    }

    /// The client configuration every generated client in ServerKit uses.
    public static var configuration: Configuration { Configuration(dateTranscoder: ServerDateTranscoder()) }
}

extension Date {
    /// The date, or nil for the year 1 that servers written in C# and Go send when they have none: Jellyfin does for a
    /// playlist it has just renamed.
    var known: Date? {
        // The first century: a time zone can move year 1 by a day either way. Zero seconds is the other way to say none,
        // and stood on a playlist as "Updated Dec 31, 1969".
        timeIntervalSince1970 > -60_000_000_000 && abs(timeIntervalSince1970) > 86_400 ? self : nil
    }
}

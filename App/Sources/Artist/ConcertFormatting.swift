import Foundation
import ServerKit
import SwiftUI

/// How a concert's date, place and ticket state read.
enum ConcertFormatting {
    /// `date` is the venue's own day; it is read and shown in one fixed zone so no time zone moves it.
    static let venueTimeZone = TimeZone(identifier: "UTC")!

    static func day(_ concert: AllstarrConcert) -> Date? {
        guard let date = concert.date else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = venueTimeZone
        let parts = date.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    /// "Sat, Mar 14", in the venue's own day.
    static func dayLine(_ concert: AllstarrConcert) -> String? {
        guard let day = day(concert) else { return nil }
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day()
        style.timeZone = venueTimeZone
        return day.formatted(style)
    }

    /// The venue's clock time, "8:00 PM" or "20:00" as the listener's region writes it.
    static func timeLine(_ concert: AllstarrConcert) -> String? {
        guard let time = concert.time else { return nil }
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2, let day = day(concert) ?? day(AllstarrConcert(id: "", name: "", date: "2000-01-01")) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = venueTimeZone
        guard let moment = calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: day) else { return nil }
        var style = Date.FormatStyle.dateTime.hour().minute()
        style.timeZone = venueTimeZone
        return moment.formatted(style)
    }

    static func city(_ concert: AllstarrConcert) -> String? {
        let parts = [concert.city, concert.region].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    static func distance(_ concert: AllstarrConcert) -> String? {
        guard let km = concert.distanceKm else { return nil }
        return Measurement(value: km, unit: UnitLength.kilometers)
            .formatted(.measurement(width: .abbreviated, usage: .road, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    /// "Brooklyn, NY · Sat, Mar 14"
    static func headline(_ concert: AllstarrConcert) -> String {
        [city(concert) ?? concert.venue, dayLine(concert) ?? String(localized: "Date to be announced")]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// "Kings Theatre · 12 mi away"
    static func venueLine(_ concert: AllstarrConcert) -> String {
        [concert.venue, distance(concert).map { String(localized: "\($0) away") }].compactMap { $0 }.joined(separator: " · ")
    }

    /// "Brooklyn, NY · Sat, Mar 14, 8:00 PM · 12 mi"
    static func placeLine(_ concert: AllstarrConcert) -> String {
        let when = [dayLine(concert), timeLine(concert)].compactMap { $0 }.joined(separator: ", ")
        return [city(concert), when.isEmpty ? nil : when, distance(concert)].compactMap { $0 }.joined(separator: " · ")
    }

    static func status(_ concert: AllstarrConcert) -> (text: String, color: Color)? {
        switch concert.status {
        case .onSale: (String(localized: "On sale"), .green)
        case .notYetOnSale:
            if let start = concert.onSaleAt {
                (String(localized: "Sale starts \(start.formatted(.dateTime.month(.abbreviated).day()))"), .orange)
            } else {
                (String(localized: "Not on sale yet"), .orange)
            }
        case .cancelled: (String(localized: "Cancelled"), .red)
        case .postponed: (String(localized: "Postponed"), .orange)
        case .rescheduled: (String(localized: "Rescheduled"), .orange)
        case .offSale: (String(localized: "Off sale"), .secondary)
        case .unknown: nil
        }
    }
}

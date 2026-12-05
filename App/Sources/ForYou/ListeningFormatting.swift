import SongbirdModels
import Foundation

/// Features with a section on For You, shared by its launch and live capability gates.
enum ForYouAvailability {
    static func supports(_ capabilities: AllstarrCapabilities?) -> Bool {
        let features: [AllstarrCapabilities.Feature] = [.mixes, .releases, .stats, .taste]
        return features.contains { capabilities?.supports($0) == true }
    }
}

/// Words and numbers for the listening pages.
enum ListeningFormatting {
    /// The period picker's labels.
    static func title(_ period: ListeningPeriod) -> String {
        switch period {
        case .week: String(localized: "7 days", comment: "Listening stats period picker.")
        case .month: String(localized: "30 days", comment: "Listening stats period picker.")
        case .year: String(localized: "This year", comment: "Listening stats period picker.")
        case .all: String(localized: "All time", comment: "Listening stats period picker.")
        }
    }

    /// The period as a phrase under a heading.
    static func phrase(_ period: ListeningPeriod) -> String {
        switch period {
        case .week: String(localized: "Last 7 days", comment: "Listening stats period.")
        case .month: String(localized: "Last 30 days", comment: "Listening stats period.")
        case .year: String(localized: "This year", comment: "Listening stats period.")
        case .all: String(localized: "All time", comment: "Listening stats period.")
        }
    }

    /// A count for a tile: exact up to 9,999, then short (12K).
    static func count(_ value: Int) -> String {
        value < 10_000 ? value.formatted() : value.formatted(.number.notation(.compactName))
    }

    static func plays(_ count: Int) -> String {
        String(AttributedString(localized: "^[\(count) play](inflect: true)").characters)
    }

    static func songs(_ count: Int) -> String {
        String(AttributedString(localized: "^[\(count) song](inflect: true)").characters)
    }

    static func artists(_ count: Int) -> String {
        String(AttributedString(localized: "^[\(count) artist](inflect: true)").characters)
    }

    static func days(_ count: Int) -> String {
        String(AttributedString(localized: "^[\(count) day](inflect: true)").characters)
    }

    /// Listening time in its largest whole unit: "212 hr" or "45 min".
    static func time(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1e12 else { return "—" }
        let allowed: Set<Duration.UnitsFormatStyle.Unit> = seconds >= 3_600 ? [.hours] : [.minutes]
        return Duration.seconds(Int64(seconds.rounded())).formatted(
            .units(allowed: allowed, width: .abbreviated, maximumUnitCount: 1, zeroValueUnits: .show(length: 1))
        )
    }

    /// Whole minutes, for the Recap's headline.
    static func wholeMinutes(_ seconds: TimeInterval) -> Int {
        guard seconds.isFinite, seconds > 0, seconds < 1e12 else { return 0 }
        return Int(seconds / 60)
    }

    /// "Sat, Oct 12".
    static func day(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    /// "October", or "October 2025" when `withYear`.
    static func month(_ date: Date, withYear: Bool = false) -> String {
        withYear ? date.formatted(.dateTime.month(.wide).year()) : date.formatted(.dateTime.month(.wide))
    }

    /// "Oct 12, 2025".
    static func date(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    /// An hour of the day in the listener's clock style: "6 PM" or "18".
    static func hour(_ hour: Int, calendar: Calendar = .current, referenceDate: Date? = nil) -> String {
        // Set a wall-clock hour on a winter day, so a clock change can't repeat or skip a label.
        var reference = Calendar(identifier: .gregorian)
        reference.timeZone = calendar.timeZone
        guard let day = referenceDate ?? reference.date(from: DateComponents(year: 2001, month: 1, day: 15)),
              let date = reference.date(bySettingHour: hour, minute: 0, second: 0, of: day) else { return String(hour) }
        return date.formatted(Date.FormatStyle(date: .omitted, time: .omitted, calendar: calendar, timeZone: calendar.timeZone).hour())
    }

    /// A broad part of the day for the peak hour.
    static func partOfDay(_ hour: Int) -> String {
        switch hour {
        case 5..<12: String(localized: "in the morning", comment: "When the listener plays the most music.")
        case 12..<17: String(localized: "in the afternoon", comment: "When the listener plays the most music.")
        case 17..<22: String(localized: "in the evening", comment: "When the listener plays the most music.")
        default: String(localized: "late at night", comment: "When the listener plays the most music.")
        }
    }

    /// The part of the day on its own, as a tile's caption.
    static func partOfDayName(_ hour: Int) -> String {
        switch hour {
        case 5..<12: String(localized: "Morning", comment: "The part of the day the listener plays the most music.")
        case 12..<17: String(localized: "Afternoon", comment: "The part of the day the listener plays the most music.")
        case 17..<22: String(localized: "Evening", comment: "The part of the day the listener plays the most music.")
        default: String(localized: "Late night", comment: "The part of the day the listener plays the most music.")
        }
    }

    /// The change from `previous` to `current` as a signed percentage, or nil when there's nothing to compare.
    static func change(from previous: Double?, to current: Double?) -> Double? {
        guard let previous, let current, previous > 0, previous.isFinite, current.isFinite else { return nil }
        return (current - previous) / previous
    }

    /// "+18%" or "−12%".
    static func percentChange(_ change: Double) -> String {
        change.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always()))
    }

    /// A share from 0 to 1 as "35%".
    static func percent(_ share: Double) -> String {
        share.formatted(.percent.precision(.fractionLength(0)))
    }

    /// Beats per minute, rounded: "122 BPM".
    static func tempo(_ bpm: Double) -> String {
        String(localized: "\(Int(min(max(bpm, 0), 999).rounded())) BPM", comment: "A song tempo in beats per minute.")
    }

    /// The Recap year that fits best now: last year through January, while this year has barely started.
    static func defaultRecapYear(now: Date = .now, calendar: Calendar = .current) -> Int {
        let year = calendar.component(.year, from: now)
        return calendar.component(.month, from: now) == 1 ? year - 1 : year
    }

    /// Years with plays to look back on, newest first: from the earliest counted play to this year, at most ten.
    static func recapYears(_ stats: some Sequence<ListeningStats>, now: Date = .now, calendar: Calendar = .current) -> [Int] {
        let current = calendar.component(.year, from: now)
        let earliest = stats.flatMap { [$0.firstPlayAt, $0.observedSince] }.compactMap { $0 }.min()
        let first = earliest.map { calendar.component(.year, from: $0) } ?? current - 1
        let start = min(current, max(first, current - 9))
        return Array((start...current).reversed())
    }

    /// A tag or genre with its first letter capitalized, the rest as sent: "indie pop" reads "Indie pop", "R&B" stays.
    static func tagName(_ name: String) -> String {
        guard let first = name.first else { return name }
        return first.uppercased() + String(name.dropFirst())
    }

    /// The localized name of one of allstarr's sound traits; names it doesn't know stay as sent.
    static func traitName(_ name: String) -> String {
        switch name.lowercased() {
        case "energetic": String(localized: "Energetic", comment: "A sound trait of the listener's music.")
        case "danceable": String(localized: "Danceable", comment: "A sound trait of the listener's music.")
        case "happy": String(localized: "Happy", comment: "A sound trait of the listener's music.")
        case "relaxed": String(localized: "Relaxed", comment: "A sound trait of the listener's music.")
        case "festive": String(localized: "Festive", comment: "A sound trait of the listener's music.")
        case "intense": String(localized: "Intense", comment: "A sound trait of the listener's music.")
        case "melancholy": String(localized: "Melancholy", comment: "A sound trait of the listener's music.")
        default: name.capitalized
        }
    }

    static func traitSymbol(_ name: String) -> String {
        switch name.lowercased() {
        case "energetic": "bolt.fill"
        case "danceable": "figure.dance"
        case "happy": "sun.max.fill"
        case "relaxed": "leaf.fill"
        case "festive": "party.popper.fill"
        case "intense": "flame.fill"
        case "melancholy": "cloud.rain.fill"
        default: "waveform"
        }
    }

    /// How a trait leans next to the library.
    static func lean(_ lean: ListeningSound.Lean) -> String {
        switch lean {
        case .above: String(localized: "More than your library", comment: "How a sound trait compares with the library.")
        case .below: String(localized: "Less than your library", comment: "How a sound trait compares with the library.")
        case .even: String(localized: "About the same as your library", comment: "How a sound trait compares with the library.")
        }
    }

    /// A tempo comparison, or nil without both tempos.
    static func tempoComparison(_ tempo: Double?, library: Double?) -> String? {
        guard let tempo, let library, library > 0 else { return nil }
        let difference = tempo - library
        if abs(difference) < 3 { return String(localized: "About the same pace as your library") }
        return difference > 0
            ? String(localized: "A little faster than your library")
            : String(localized: "A little slower than your library")
    }
}

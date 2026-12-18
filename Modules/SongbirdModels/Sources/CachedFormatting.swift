import Foundation
import Synchronization

/// Date formatters and inflected counts reused across rows; making either costs more than a row's
/// whole layout, and rows ask for the same few on every redraw.
public enum CachedFormatting {
    private struct FormatterKey: Hashable {
        let locale: Locale
        let calendar: Calendar?
        let timeZone: TimeZone
        let template: String?
        let format: String?
        let dateStyle: UInt?
    }

    private struct CountKey: Hashable {
        let noun: String
        let count: Int
        let locale: Locale
    }

    private static let formatters = Mutex<[FormatterKey: DateFormatter]>([:])
    private static let counts = Mutex<[CountKey: String]>([:])

    /// Formats `date` with a localized template such as "MMM d".
    public static func string(
        from date: Date, template: String, locale: Locale, calendar: Calendar? = nil, timeZone: TimeZone? = nil
    ) -> String {
        let key = FormatterKey(
            locale: locale, calendar: calendar, timeZone: timeZone ?? .current,
            template: template, format: nil, dateStyle: nil
        )
        return withFormatter(key) { $0.string(from: date) }
    }

    /// Formats `date` with a date style and no time.
    public static func string(
        from date: Date, dateStyle: DateFormatter.Style, locale: Locale, calendar: Calendar? = nil,
        timeZone: TimeZone? = nil
    ) -> String {
        let key = FormatterKey(
            locale: locale, calendar: calendar, timeZone: timeZone ?? .current,
            template: nil, format: nil, dateStyle: dateStyle.rawValue
        )
        return withFormatter(key) { $0.string(from: date) }
    }

    /// Parses `string` in a fixed format.
    public static func date(from string: String, format: String, locale: Locale, timeZone: TimeZone) -> Date? {
        let key = FormatterKey(
            locale: locale, calendar: nil, timeZone: timeZone, template: nil, format: format, dateStyle: nil
        )
        return withFormatter(key) { $0.date(from: string) }
    }

    /// An inflected count such as "1 song" or "12 songs". `noun` names the phrase `make` builds,
    /// which keeps its localized literal at the call site.
    public static func count(_ count: Int, noun: String, locale: Locale = .current, make: (Int) -> String) -> String {
        let key = CountKey(noun: noun, count: count, locale: locale)
        if let cached = counts.withLock({ $0[key] }) { return cached }
        let value = make(count)
        counts.withLock { cache in
            if cache.count >= 512 { cache.removeAll() }
            cache[key] = value
        }
        return value
    }

    // Formatting happens inside the lock: a formatter is shared, and isn't Sendable.
    private static func withFormatter<Result: Sendable>(
        _ key: FormatterKey, _ body: (DateFormatter) -> Result
    ) -> Result {
        formatters.withLock { cache in
            if let formatter = cache[key] { return body(formatter) }
            let formatter = DateFormatter()
            formatter.locale = key.locale
            if let calendar = key.calendar { formatter.calendar = calendar }
            formatter.timeZone = key.timeZone
            if let template = key.template { formatter.setLocalizedDateFormatFromTemplate(template) }
            if let format = key.format { formatter.dateFormat = format }
            if let style = key.dateStyle.flatMap(DateFormatter.Style.init(rawValue:)) {
                formatter.dateStyle = style
                formatter.timeStyle = .none
            }
            if cache.count >= 64 { cache.removeAll() }
            cache[key] = formatter
            return body(formatter)
        }
    }
}

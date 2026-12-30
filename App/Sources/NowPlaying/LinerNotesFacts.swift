import Foundation
import LyricsKit
import SongbirdModels

/// The song metadata printed on the reverse side of the cover.
struct LinerNotesFacts: Sendable {
    let album: String?
    let sleeveLine: String?
    let items: [Item]
    let credits: [CreditLine]

    struct Item: Identifiable, Sendable {
        enum Kind: Hashable, Sendable {
            case length, genre, released, yourPlays, lastPlayed, added, sound, loudness, lyrics
        }

        let id: Kind
        let label: String
        let value: String
    }

    /// One line of the short table a song without lyrics has in their place.
    struct Fact: Hashable, Sendable {
        let label: String
        let value: String
    }

    struct CreditLine: Sendable {
        let role: String
        let names: String
    }

    /// - Parameter awaitsPlays: The listener's plays haven't arrived yet; a dash keeps their places.
    init(
        detail: SongDetail, track: PlayableTrack, now: Date, calendar: Calendar, locale: Locale, lyrics: Lyrics? = nil,
        awaitsPlays: Bool = false
    ) {
        album = (detail.albumTitle ?? track.album).flatMap(Self.nonEmpty)

        // Release dates are days kept as midnight UTC.
        var releaseCalendar = calendar
        releaseCalendar.timeZone = .gmt
        let year = detail.year ?? detail.releaseDate.map { releaseCalendar.component(.year, from: $0) }
        let yearText = year.map { $0.formatted(.number.grouping(.never).locale(locale)) }
        var parts: [String] = []
        if let number = detail.trackNumber ?? track.trackNumber {
            if let count = detail.trackCount {
                parts.append(String(localized: "Track \(number) of \(count)", locale: locale))
            } else {
                parts.append(String(localized: "Track \(number)", locale: locale))
            }
        }
        if let label = AlbumFormatting.realLabels(detail.labels).first { parts.append(label) }
        if let yearText { parts.append(yearText) }
        sleeveLine = parts.isEmpty ? nil : parts.joined(separator: " · ")

        let dateStyle = Date.FormatStyle(
            date: .abbreviated, time: .omitted,
            locale: locale, calendar: calendar, timeZone: calendar.timeZone
        )
        let releaseStyle = Date.FormatStyle(
            date: .abbreviated, time: .omitted, locale: locale, calendar: releaseCalendar, timeZone: .gmt
        )
        var items: [Item] = []
        if let duration = detail.duration ?? track.duration,
            let length = Self.length(duration, locale: locale)
        {
            items.append(Item(id: .length, label: String(localized: "Length", locale: locale), value: length))
        }
        let genres = detail.genres.compactMap(MediaTitleFormatting.shownGenre).joined(separator: " · ")
        if !genres.isEmpty {
            items.append(Item(id: .genre, label: String(localized: "Genre", locale: locale), value: genres))
        }
        if let released = detail.releaseDate.map({ $0.formatted(releaseStyle) }) ?? yearText {
            items.append(Item(id: .released, label: String(localized: "Released", locale: locale), value: released))
        }
        items.append(
            Item(
                id: .yourPlays, label: String(localized: "Your plays", locale: locale),
                value: awaitsPlays ? "—" : detail.song.playCount.formatted(.number.locale(locale))
            ))
        let lastPlayed: String?
        if awaitsPlays {
            lastPlayed = "—"
        } else if let date = detail.lastPlayed {
            let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .month(.abbreviated).day()
            lastPlayed = date.formatted(
                calendar.isDate(date, equalTo: now, toGranularity: .year) ? style : style.year())
        } else {
            // Some Subsonic servers count plays without saying when the last one was.
            lastPlayed = detail.song.playCount > 0 ? nil : String(localized: "Not yet", locale: locale)
        }
        if let lastPlayed {
            items.append(
                Item(id: .lastPlayed, label: String(localized: "Last played", locale: locale), value: lastPlayed))
        }
        if let added = detail.dateAdded {
            items.append(
                Item(id: .added, label: String(localized: "Added", locale: locale), value: added.formatted(dateStyle)))
        }
        if let sound = Self.sound(detail.quality, bitrate: detail.bitrate, locale: locale) {
            items.append(Item(id: .sound, label: String(localized: "Sound", locale: locale), value: sound))
        }
        if let loudness = detail.loudness.flatMap({ Self.loudness($0, locale: locale) }) {
            items.append(Item(id: .loudness, label: String(localized: "Loudness", locale: locale), value: loudness))
        }
        if let lyrics,
            lyrics.lines.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        {
            let timing =
                switch lyrics.timing {
                case .word: String(localized: "Word-timed", locale: locale)
                case .line: String(localized: "Line-timed", locale: locale)
                case .plain: String(localized: "Plain", locale: locale)
                }
            // As Song Details writes it. The lyrics' own line says "from your server"; here the name starts a phrase.
            let source = lyrics.sourceName.flatMap(Self.nonEmpty).map {
                $0 == "your server" ? String(localized: "Your server", locale: locale) : $0
            }
            let value = source.map { "\(timing) · \($0)" } ?? timing
            items.append(Item(id: .lyrics, label: String(localized: "Lyrics", locale: locale), value: value))
        }
        self.items = items
        // Readable roles, without the artists the header already shows (Jellyfin sends "AlbumArtist").
        credits = detail.groupedCredits.compactMap { credit in
            let names = credit.names.compactMap(Self.nonEmpty).joined(separator: ", ")
            return names.isEmpty ? nil : CreditLine(role: credit.role, names: names)
        }
    }

    /// The few that say most about a song, the most telling first: its album and release, who made it, and its genre.
    func mainFacts(locale: Locale) -> [Fact] {
        var facts: [Fact] = []
        if let album {
            facts.append(
                Fact(label: String(localized: "Album", locale: locale), value: MediaTitleFormatting.album(album)))
        }
        func add(_ kind: Item.Kind) {
            guard let item = items.first(where: { $0.id == kind }) else { return }
            facts.append(Fact(label: item.label, value: item.value))
        }
        add(.released)
        facts += credits.prefix(3).map { Fact(label: $0.role, value: $0.names) }
        add(.genre)
        return facts
    }

    private static func nonEmpty(_ value: String) -> String? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// "FLAC 24/44.1" for lossless audio with known depth and rate, "AAC 256 kbps" for lossy.
    private static func sound(_ quality: AudioQuality, bitrate: Int?, locale: Locale) -> String? {
        guard let codec = quality.codec.flatMap(nonEmpty)?.uppercased() else { return nil }
        if quality.isLossless, let depth = quality.bitDepth, let rate = quality.sampleRate, depth > 0, rate > 0 {
            let kilohertz = (Double(rate) / 1_000).formatted(
                .number.precision(.fractionLength(0...1)).grouping(.never).locale(locale))
            return "\(codec) \(depth.formatted(.number.grouping(.never).locale(locale)))/\(kilohertz)"
        }
        if let bitrate = quality.bitrate ?? bitrate, bitrate > 0 {
            let kilobits = (bitrate / 1_000).formatted(.number.locale(locale))
            return String(localized: "\(codec) \(kilobits) kbps", locale: locale)
        }
        return codec
    }

    private static func loudness(_ loudness: SongDetail.Loudness, locale: Locale) -> String? {
        switch loudness {
        case .lufs(let value):
            guard value.isFinite else { return nil }
            let number = Double(value).formatted(.number.precision(.fractionLength(1)).locale(locale))
            return String(localized: "\(number) LUFS", locale: locale)
        case .gain(let value):
            guard value.isFinite else { return nil }
            let number = Double(value).formatted(
                .number.precision(.fractionLength(1)).sign(strategy: .always()).locale(locale))
            return String(localized: "\(number) dB", locale: locale)
        }
    }

    private static func length(_ duration: TimeInterval, locale: Locale) -> String? {
        guard duration.isFinite, duration >= 0, duration < TimeInterval(Int.max) else { return nil }
        let seconds = Int(duration)
        let padded = IntegerFormatStyle<Int>.number.precision(.integerLength(2)).grouping(.never).locale(locale)
        let remainder = (seconds % 60).formatted(padded)
        if seconds >= 3_600 {
            let hours = (seconds / 3_600).formatted(.number.grouping(.never).locale(locale))
            let minutes = (seconds / 60 % 60).formatted(padded)
            return "\(hours):\(minutes):\(remainder)"
        }
        let minutes = (seconds / 60).formatted(.number.grouping(.never).locale(locale))
        return "\(minutes):\(remainder)"
    }
}

import Foundation
import Observation
import ServerKit
import SongbirdModels

/// A day's plays on Recently played's own page.
struct RecentPlaysDay: Identifiable, Equatable {
    /// The day's first moment.
    let date: Date
    var plays: [RecentPlaysEntry]
    var id: Date { date }

    /// After the ones that are there; the same song again counts with the last one.
    fileprivate mutating func add(_ entry: RecentPlaysEntry) {
        if let last = plays.indices.last, plays[last].play.song.id == entry.play.song.id {
            plays[last].count += entry.count
        } else {
            plays.append(entry)
        }
    }
}

/// A song that was played, and how often in a row. Started again and again it filled the page with one name; played
/// once more after another song it is listed again.
struct RecentPlaysEntry: Identifiable, Equatable {
    struct ID: Hashable {
        let song: String
        let playedAt: Date
    }

    /// The newest of them.
    let play: RecentPlay
    var count = 1
    var id: ID { ID(song: play.song.id, playedAt: play.playedAt) }
}

/// Everything the listener has played, newest first, read a page at a time.
@MainActor
@Observable
final class RecentPlaysModel {
    typealias Reader = @MainActor (RecentPlaysCursor?) async throws -> RecentPlaysPage

    /// Newest first, each play once; nil until something is known. Only the page puts them under days, each time it
    /// draws: after a flight a day starts at another moment.
    private(set) var plays: [RecentPlay]?
    private(set) var hasError = false
    private(set) var moreFailed = false
    private(set) var next: RecentPlaysCursor?
    /// Rises whenever the end of the list has to ask for more again: with every answer, and when its request was
    /// stopped.
    private(set) var answers = 0
    /// Which list the plays are from; nil until the server has answered.
    @ObservationIgnored private var kind: RecentPlaysPage.Kind?
    @ObservationIgnored private var loadID = UUID()
    /// The request for older plays whose answer is still wanted.
    @ObservationIgnored private var moreID: UUID?

    var isLoadingMore: Bool { moreID != nil }
    var songIDs: [String] { plays?.map(\.id) ?? [] }
    /// The first page's plays, to show at once the next time.
    @ObservationIgnored private(set) var firstPage: [RecentPlay] = []

    /// Shows kept plays until the server's arrive.
    func show(kept: [RecentPlay]) {
        guard plays == nil else { return }
        set(kept)
    }

    /// Reads the newest plays again. Pages read before stay when the new ones reach back to them, so a list that
    /// catches up behind the listener keeps its place.
    func load(_ read: Reader) async {
        let request = UUID()
        loadID = request
        hasError = false
        do {
            let page = try await read(nil)
            guard loadID == request, !Task.isCancelled else { return }
            start(with: page)
        } catch {
            guard loadID == request, !Task.isCancelled else { return }
            hasError = plays == nil
        }
    }

    /// Puts a first page on top of what was read before, or in its place.
    private func start(with page: RecentPlaysPage) {
        // Older plays asked for until now would follow the list as it was. Only an answer ends that request: a
        // refresh that fails or is stopped leaves it to arrive.
        moreID = nil
        moreFailed = false
        answers += 1
        firstPage = page.plays
        let older = olderPlays(than: page)
        kind = page.kind
        guard !older.isEmpty else {
            next = page.next
            return set(page.plays)
        }
        set(page.plays + older)
        // A list that is counted rather than marked has moved by the songs that came on top.
        if case .songs? = next { next = .songs(songIDs.count) }
    }

    /// What was read before and lies past a new first page; empty when the page doesn't reach it, or is from the
    /// other kind of list.
    private func olderPlays(than page: RecentPlaysPage) -> [RecentPlay] {
        guard page.kind == kind, let plays, let oldest = page.plays.last?.playedAt, page.next != nil,
            plays.contains(where: { $0.playedAt >= oldest })
        else { return [] }
        let older = plays.filter { $0.playedAt < oldest }
        // Without a history each song is listed once, by its last play.
        guard page.kind == .songs else { return older }
        let songs = Set(page.plays.map(\.id))
        return older.filter { !songs.contains($0.id) }
    }

    func loadMore(_ read: Reader) async {
        guard let cursor = next, !isLoadingMore else { return }
        let request = UUID()
        moreID = request
        moreFailed = false
        do {
            let page = try await read(cursor)
            guard moreID == request else { return }
            // The server turned out to keep a history, or no longer does: this is that list's first page.
            guard page.kind == kind else { return start(with: page) }
            moreID = nil
            answers += 1
            next = page.next == cursor ? nil : page.next
            set((plays ?? []) + page.plays)
        } catch {
            guard moreID == request else { return }
            moreID = nil
            // Stopped because the end left the screen. If it is back already, it was turned away while this ran.
            if Task.isCancelled { answers += 1 } else { moreFailed = true }
        }
    }

    /// Each play once: a page can start with what the last one ended with.
    private func set(_ new: [RecentPlay]) {
        var seen: Set<RecentPlaysEntry.ID> = []
        let unique = new.filter { seen.insert(RecentPlaysEntry(play: $0).id).inserted }
        if plays != unique { plays = unique }
    }

    /// Plays by the day they were on, newest first.
    static func days(_ plays: [RecentPlay], calendar: Calendar) -> [RecentPlaysDay] {
        var days: [RecentPlaysDay] = []
        for entry in plays.map({ RecentPlaysEntry(play: $0) }) {
            // Most plays are on the day of the one before. Asking the calendar about each took 7 ms for 2,000.
            if let day = days.indices.last, let before = days[day].plays.last?.play.playedAt,
                (days[day].date...before).contains(entry.play.playedAt)
            {
                days[day].add(entry)
                continue
            }
            let date = calendar.startOfDay(for: entry.play.playedAt)
            if days.last?.date == date {
                days[days.count - 1].add(entry)
            } else if let index = days.firstIndex(where: { $0.date <= date }) {
                // The server's order is by time; one out of place still goes to its own day.
                if days[index].date == date {
                    days[index].add(entry)
                } else {
                    days.insert(RecentPlaysDay(date: date, plays: [entry]), at: index)
                }
            } else {
                days.append(RecentPlaysDay(date: date, plays: [entry]))
            }
        }
        return days
    }
}

enum RecentPlaysFormatting {
    /// "Today", "Yesterday", "Monday, December 21", with the year for another year's. `calendar` is the one the days
    /// were made with.
    static func title(_ day: Date, now: Date, locale: Locale, calendar: Calendar) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return String(localized: "Today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(day, inSameDayAs: yesterday)
        {
            return String(localized: "Yesterday")
        }
        let isThisYear = calendar.isDate(day, equalTo: now, toGranularity: .year)
        return CachedFormatting.string(
            from: day, template: isThisYear ? "EEEEMMMMd" : "EEEEMMMMdyyyy", locale: locale, calendar: calendar,
            timeZone: calendar.timeZone)
    }

    /// "12:41 PM", and for a song played over and over "12:41 PM · 3 times".
    static func time(_ entry: RecentPlaysEntry, locale: Locale, calendar: Calendar) -> String {
        let time = time(entry.play.playedAt, locale: locale, calendar: calendar)
        return entry.count > 1 ? String(localized: "\(time) · \(entry.count) times") : time
    }

    /// "12:41 PM", or as the listener's region writes it.
    static func time(_ date: Date, locale: Locale, calendar: Calendar) -> String {
        CachedFormatting.string(
            from: date, template: "jmm", locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }
}

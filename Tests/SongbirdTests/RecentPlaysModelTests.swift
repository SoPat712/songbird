import Foundation
import ServerKit
import SongbirdModels
import Testing

@MainActor
struct RecentPlaysModelTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
        return calendar
    }()
    private let locale = Locale(identifier: "en_US")
    /// Friday, November 6, 2026, 3:00 PM in New York.
    private let now = Date(timeIntervalSince1970: 1_793_995_200)

    private func play(_ id: String, hoursAgo: Double) -> RecentPlay {
        RecentPlay(
            song: LibraryTrack(track: PlayableTrack(id: id, title: id, artist: "Artist", duration: 180)),
            playedAt: now.addingTimeInterval(-hoursAgo * 3_600))
    }

    private func ids(_ model: RecentPlaysModel) -> [[String]]? { model.days?.map { $0.plays.map(\.play.id) } }

    @Test func playsStandUnderTheListenersOwnDay() {
        // 20 hours before 3 PM is 7 PM the day before; the same moment is already today in UTC.
        let days = RecentPlaysModel.days(
            [play("a", hoursAgo: 0), play("b", hoursAgo: 14), play("c", hoursAgo: 20), play("d", hoursAgo: 80)],
            calendar: calendar)

        #expect(days.map { $0.plays.map(\.play.id) } == [["a", "b"], ["c"], ["d"]])
        let titles = days.map {
            RecentPlaysFormatting.title(
                $0.date, now: now, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        }
        #expect(titles == ["Today", "Yesterday", "Tuesday, November 3"])
    }

    @Test func aDayInAnotherYearSaysItsYear() {
        let title = RecentPlaysFormatting.title(
            now.addingTimeInterval(-400 * 86_400), now: now, locale: locale, calendar: calendar,
            timeZone: calendar.timeZone)
        #expect(title == "Thursday, October 2, 2025")
    }

    @Test func aSongPlayedTwiceIsListedTwiceAndTheSamePlayOnce() {
        let days = RecentPlaysModel.days(
            [play("a", hoursAgo: 1), play("a", hoursAgo: 2), play("a", hoursAgo: 2)], calendar: calendar)
        #expect(days.first?.plays.count == 2)
    }

    @Test func aPlayOutOfOrderGoesToItsOwnDay() {
        let days = RecentPlaysModel.days(
            [play("a", hoursAgo: 1), play("old", hoursAgo: 80), play("b", hoursAgo: 2), play("c", hoursAgo: 20)],
            calendar: calendar)
        #expect(days.map { $0.plays.map(\.play.id) } == [["a", "b"], ["c"], ["old"]])
    }

    @Test func olderPlaysAreReadUntilTheEnd() async {
        let model = RecentPlaysModel()
        let read: RecentPlaysModel.Reader = { [self] cursor in
            // A page can begin with the play the last one ended with.
            cursor == .history("one")
                ? .init(plays: [play("b", hoursAgo: 20), play("c", hoursAgo: 21)], next: nil)
                : .init(plays: [play("a", hoursAgo: 1), play("b", hoursAgo: 20)], next: .history("one"))
        }

        await model.load(calendar: calendar, read)
        #expect(ids(model) == [["a"], ["b"]] && model.next == .history("one"))
        await model.loadMore(calendar: calendar, read)
        #expect(ids(model) == [["a"], ["b", "c"]] && model.next == nil)
        await model.loadMore(calendar: calendar) { _ in
            Issue.record("Nothing is left to read")
            return .init(plays: [], next: nil)
        }
    }

    /// A list that has been read far down keeps its place when a new play comes on top.
    @Test func aRefreshKeepsTheOlderPagesItReaches() async {
        let model = RecentPlaysModel()
        let first = [play("a", hoursAgo: 1), play("b", hoursAgo: 2)]
        await model.load(calendar: calendar) { _ in .init(plays: first, next: .history("one")) }
        await model.loadMore(calendar: calendar) { [self] _ in
            .init(plays: [play("c", hoursAgo: 3)], next: .history("two"))
        }
        await model.load(calendar: calendar) { [self] _ in
            .init(plays: [play("new", hoursAgo: 0), play("a", hoursAgo: 1)], next: .history("newer"))
        }
        #expect(ids(model) == [["new", "a", "b", "c"]] && model.next == .history("two"))
    }

    /// Everything had been read; a new play on top doesn't make the end of the list unknown again.
    @Test func aRefreshAfterTheLastPageKeepsTheWholeList() async {
        let model = RecentPlaysModel()
        await model.load(calendar: calendar) { [self] _ in
            .init(plays: [play("a", hoursAgo: 1), play("b", hoursAgo: 2)], next: .history("one"))
        }
        await model.loadMore(calendar: calendar) { [self] _ in .init(plays: [play("c", hoursAgo: 3)], next: nil) }
        await model.load(calendar: calendar) { [self] _ in
            .init(plays: [play("new", hoursAgo: 0), play("a", hoursAgo: 1)], next: .history("newer"))
        }
        #expect(ids(model) == [["new", "a", "b", "c"]] && model.next == nil)
    }

    /// Without a history a song played again moves to the top; its earlier play is no longer known.
    @Test func aSongPlayedAgainMovesUpWhereEachSongIsListedOnce() async {
        let model = RecentPlaysModel()
        await model.load(calendar: calendar) { [self] _ in
            .init(plays: [play("a", hoursAgo: 1), play("b", hoursAgo: 2)], next: .songs(2))
        }
        await model.loadMore(calendar: calendar) { [self] _ in
            .init(plays: [play("c", hoursAgo: 3), play("d", hoursAgo: 4)], next: .songs(4))
        }
        await model.load(calendar: calendar) { [self] _ in
            .init(plays: [play("c", hoursAgo: 0), play("a", hoursAgo: 1)], next: .songs(2))
        }
        #expect(ids(model) == [["c", "a", "b", "d"]] && model.next == .songs(4))
    }

    /// The end of the list waits for an answer; a refresh that comes in between must let it ask again.
    @Test func aRefreshWhileOlderPlaysLoadLetsTheEndAskAgain() async {
        let model = RecentPlaysModel()
        await model.load(calendar: calendar) { [self] _ in
            .init(plays: [play("a", hoursAgo: 1)], next: .history("one"))
        }
        let before = model.answers
        await model.loadMore(calendar: calendar) { [self] _ in
            await model.load(calendar: calendar) { [self] _ in
                .init(plays: [play("a", hoursAgo: 1)], next: .history("one"))
            }
            return .init(plays: [play("late", hoursAgo: 9)], next: nil)
        }
        #expect(ids(model) == [["a"]] && !model.isLoadingMore && model.next == .history("one"))
        #expect(model.answers == before + 1)
    }

    @Test func aRefreshThatDoesNotReachThemStartsOver() async {
        let model = RecentPlaysModel()
        await model.load(calendar: calendar) { [self] _ in
            .init(plays: [play("old", hoursAgo: 9)], next: .history("one"))
        }
        await model.load(calendar: calendar) { [self] _ in
            .init(plays: [play("new", hoursAgo: 0)], next: .history("newer"))
        }
        #expect(ids(model) == [["new"]] && model.next == .history("newer"))
    }

    @Test func aFailureIsSaidOnlyWhenNothingShows() async {
        let model = RecentPlaysModel()
        await model.load(calendar: calendar) { _ in throw URLError(.timedOut) }
        #expect(model.hasError && model.days == nil)

        await model.load(calendar: calendar) { [self] _ in
            .init(plays: [play("a", hoursAgo: 1)], next: .history("one"))
        }
        #expect(!model.hasError)
        await model.load(calendar: calendar) { _ in throw URLError(.timedOut) }
        #expect(!model.hasError && ids(model) == [["a"]])

        await model.loadMore(calendar: calendar) { _ in throw URLError(.timedOut) }
        #expect(model.moreFailed && !model.isLoadingMore && model.next == .history("one"))
        await model.loadMore(calendar: calendar) { [self] _ in .init(plays: [play("b", hoursAgo: 2)], next: nil) }
        #expect(!model.moreFailed && ids(model) == [["a", "b"]])
    }

    @Test func keptPlaysShowUntilTheServerAnswers() async {
        let model = RecentPlaysModel()
        model.show(kept: [play("kept", hoursAgo: 5)], calendar: calendar)
        #expect(ids(model) == [["kept"]])
        await model.load(calendar: calendar) { [self] _ in .init(plays: [play("a", hoursAgo: 1)], next: nil) }
        #expect(ids(model) == [["a"]])
        // What was kept never replaces the server's answer.
        model.show(kept: [play("kept", hoursAgo: 5)], calendar: calendar)
        #expect(ids(model) == [["a"]])
    }
}

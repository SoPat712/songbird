import Foundation
import SongbirdModels
import Testing

@MainActor
struct PlaylistMarksTests {
    private let roadTrip = PlaylistSummary(id: "road", name: "Road Trip", songCount: 3, duration: 600)
    private let dinner = PlaylistSummary(id: "dinner", name: "Dinner", songCount: 3, duration: 600)
    private let rain = PlaylistSummary(id: "rain", name: "Rain", songCount: 3, duration: 600)

    private func marked(_ playlists: PlaylistSummary...) -> PlaylistMarks {
        let marks = PlaylistMarks()
        for playlist in playlists { marks.toggle(playlist) }
        return marks
    }

    @Test func aSecondTapTakesTheMarkBack() {
        let marks = marked(roadTrip, dinner)
        marks.toggle(roadTrip)
        #expect(marks.marked == [dinner] && !marks.isMarked("road"))
    }

    @Test func oneThatFailsLeavesTheOthersAndStaysMarked() async {
        let marks = marked(roadTrip, dinner, rain)
        await marks.addToAll { $0.id == "dinner" ? .failed : .added }
        #expect(marks.added == [roadTrip, rain])
        #expect(marks.failed == [dinner] && marks.marked == [dinner])
        #expect(PlaylistMarks.failure(for: marks.failed)?.contains("Dinner") == true)

        await marks.addToAll { _ in .added }
        #expect(marks.added == [roadTrip, rain, dinner])
        #expect(marks.failed.isEmpty && marks.isEmpty)
    }

    /// The slowest is asked beside the others, not after them, and the order stays that of the taps.
    @Test func allAreAskedAtOnce() async {
        let marks = marked(roadTrip, dinner, rain)
        var running = 0
        var mostAtOnce = 0
        await marks.addToAll { playlist in
            running += 1
            mostAtOnce = max(mostAtOnce, running)
            try? await Task.sleep(for: .milliseconds(playlist.id == "road" ? 40 : 15))
            running -= 1
            return .added
        }
        #expect(mostAtOnce == 3)
        #expect(marks.added == [roadTrip, dinner, rain])
    }

    @Test func aPlaylistThatHasTheSongsAlreadyIsNotCountedAsAdded() async {
        let marks = marked(roadTrip, dinner)
        await marks.addToAll { $0.id == "road" ? .nothingToAdd : .added }
        #expect(marks.added == [dinner] && marks.isEmpty)
    }

    @Test func theNoticeNamesOnePlaylistAndCountsSeveral() {
        #expect(PlaylistMarks.notice(for: []) == nil)
        #expect(PlaylistMarks.notice(for: [roadTrip]) == "Added to Road Trip")
        #expect(PlaylistMarks.notice(for: [roadTrip, dinner, rain]) == "Added to 3 playlists")
        #expect(PlaylistMarks.failure(for: []) == nil)
    }
}

import Foundation
import SongbirdModels
import Testing

/// Home puts the playing song on top of Recently played half a minute in. The server counts the play a little
/// later, and a list read in between must not take the song off the top again.
@MainActor
struct HomeNotedPlayTests {
    private func play(_ id: String, _ title: String, minutesAgo: Double, from now: Date) -> RecentPlay {
        RecentPlay(
            song: LibraryTrack(track: PlayableTrack(id: id, title: title, artist: "Someone")),
            playedAt: now.addingTimeInterval(-minutesAgo * 60)
        )
    }

    @Test func aNotedPlayStaysOnTopUntilTheServerListsIt() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let noted = play("ext-1", "Glown Up", minutesAgo: 0.5, from: now)
        let server = [
            play("a", "what now?", minutesAgo: 20, from: now), play("b", "Suckerpunch", minutesAgo: 23, from: now),
            play("ext-1", "Glown Up", minutesAgo: 1_000, from: now),
        ]

        let kept = HomeModel.keeping(noted: noted, in: server, now: now)

        #expect(kept.plays.map(\.id) == ["ext-1", "a", "b"])
        #expect(kept.plays.first?.playedAt == noted.playedAt)
        #expect(kept.noted == noted)
    }

    @Test func theServersOwnRowReplacesTheNote() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let noted = play("ext-1", "Glown Up", minutesAgo: 0.5, from: now)
        // Listed under the time the song started, and under the id the library gave it since.
        let server = [
            play("lib-9", "glown up", minutesAgo: 1, from: now), play("a", "what now?", minutesAgo: 20, from: now),
        ]

        let kept = HomeModel.keeping(noted: noted, in: server, now: now)

        #expect(kept.plays == server)
        #expect(kept.noted == nil)
    }

    @Test func anOldNoteIsDropped() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let noted = play("ext-1", "Glown Up", minutesAgo: 11, from: now)
        let server = [play("a", "what now?", minutesAgo: 20, from: now)]

        let kept = HomeModel.keeping(noted: noted, in: server, now: now)

        #expect(kept.plays == server)
        #expect(kept.noted == nil)
    }
}

import Foundation
import Testing

@testable import ServerKit

/// Jellyfin undoes a heart given while its song plays when the song stops; the app sends it again then.
struct JellyfinPlayingFavoritesTests {
    private func key(_ item: String = "song") -> JellyfinPlayingFavorites.Key {
        .init(server: URL(string: "https://music.example")!, userId: "listener", itemId: item)
    }

    @Test func aHeartGivenWhileTheSongPlaysIsSentAgainWhenItStops() async {
        let favorites = JellyfinPlayingFavorites()
        await favorites.started(key())
        await favorites.favoriteChanged(true, for: key())

        let first = await favorites.stopped(key())
        #expect(first == true)
        // Once is enough: the song's next play starts from the saved heart.
        await favorites.started(key())
        let second = await favorites.stopped(key())
        #expect(second == nil)
    }

    @Test func aHeartGivenWhileTheSongIsNotPlayingNeedsNothing() async {
        let favorites = JellyfinPlayingFavorites()
        await favorites.favoriteChanged(true, for: key())
        await favorites.started(key())
        let before = await favorites.stopped(key())
        #expect(before == nil)

        // Another song playing doesn't make this one's heart a change during playback.
        await favorites.started(key("other"))
        await favorites.favoriteChanged(true, for: key())
        let other = await favorites.stopped(key("other"))
        let this = await favorites.stopped(key())
        #expect(other == nil)
        #expect(this == nil)
    }

    @Test func theLastChangeDuringThePlayIsTheOneSent() async {
        let favorites = JellyfinPlayingFavorites()
        await favorites.started(key())
        await favorites.favoriteChanged(true, for: key())
        await favorites.favoriteChanged(false, for: key())

        let sent = await favorites.stopped(key())
        #expect(sent == false)
    }

    @Test func aSongPlayingTwiceAtOnceSendsItsChangeAfterEachStop() async {
        let favorites = JellyfinPlayingFavorites()
        await favorites.started(key())
        await favorites.started(key())
        await favorites.favoriteChanged(true, for: key())

        let first = await favorites.stopped(key())
        let last = await favorites.stopped(key())
        let after = await favorites.stopped(key())
        #expect(first == true)
        #expect(last == true)
        #expect(after == nil)
    }

    @Test func accountsAndServersAreKeptApart() async {
        let favorites = JellyfinPlayingFavorites()
        let elsewhere = JellyfinPlayingFavorites.Key(
            server: URL(string: "https://other.example")!, userId: "listener", itemId: "song"
        )
        await favorites.started(key())
        await favorites.favoriteChanged(true, for: elsewhere)

        let sent = await favorites.stopped(key())
        #expect(sent == nil)
    }
}

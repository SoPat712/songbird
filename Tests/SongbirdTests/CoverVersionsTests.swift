import Foundation
import SongbirdModels
import Testing
import os

@testable import PlaybackEngine

/// A cover changed on the server shows everywhere at once.
struct CoverVersionsTests {
    private func address(_ item: String, tag: String? = nil, width: Int = 600) -> URL {
        var text = "https://music.example/Items/\(item)/Images/Primary?fillWidth=\(width)&quality=90"
        if let tag { text += "&tag=\(tag)" }
        return URL(string: text)!
    }

    @Test func aNewerTagReplacesTheOneAPageStillHolds() {
        let covers = CoverVersions()
        covers.note(itemId: "album", tag: "one", url: address("album", tag: "one"))
        #expect(covers.current(address("album", tag: "one")) == address("album", tag: "one"))
        let before = covers.revision
        covers.note(itemId: "album", tag: "two", url: address("album", tag: "two"))
        #expect(covers.revision == before + 1)
        #expect(covers.current(address("album", tag: "one")) == address("album", tag: "two"))
        // Another size of the old version gets the new tag and keeps its size.
        #expect(covers.current(address("album", tag: "one", width: 300)) == address("album", tag: "two", width: 300))
        // An answer kept in memory names the old tag again: it stays replaced.
        covers.note(itemId: "album", tag: "one", url: address("album", tag: "one"))
        #expect(covers.current(address("album", tag: "one")) == address("album", tag: "two"))
        #expect(covers.revision == before + 1)
    }

    @Test func anAddressWithoutATagGetsTheTagOnceOneIsKnown() {
        let covers = CoverVersions()
        let plain = address("album")
        // Nothing known yet: as given, and the cover is waited for.
        #expect(covers.current(plain) == plain)
        covers.note(itemId: "album", tag: "one", url: address("album", tag: "one"))
        #expect(covers.revision == 1)
        #expect(covers.current(plain) == address("album", tag: "one"))
    }

    @Test func anItemWithoutACoverGetsOneWhenTheServerNamesIt() {
        let covers = CoverVersions()
        #expect(covers.current(nil, itemId: "album") == nil)
        covers.note(itemId: "album", tag: "one", url: address("album", tag: "one"))
        #expect(covers.revision == 1)
        #expect(covers.current(nil, itemId: "album") == address("album", tag: "one"))
        #expect(covers.current(nil, itemId: nil) == nil)
    }

    @Test func aSongLoadedWithoutACoverFindsItsAlbums() {
        let covers = CoverVersions()
        // The player holds the song with no cover and no album: nothing is known, and it waits.
        #expect(covers.current(nil, itemId: "song") == nil)
        let before = covers.revision
        // A fresh answer about the song gives it its album's cover.
        covers.note(itemId: "album", tag: "one", url: address("album", tag: "one"))
        covers.note(song: "song", shows: address("album", tag: "one"))
        #expect(covers.revision == before + 1)
        #expect(covers.current(nil, itemId: "song") == address("album", tag: "one"))
        // The same answer again changes nothing.
        covers.note(song: "song", shows: address("album", tag: "one"))
        #expect(covers.revision == before + 1)
        // The album's cover changes: the song follows it.
        covers.note(itemId: "album", tag: "two", url: address("album", tag: "two"))
        #expect(covers.current(nil, itemId: "song") == address("album", tag: "two"))
        // A song's own cover is not another item's.
        covers.note(song: "single", shows: address("single", tag: "own"))
        #expect(covers.current(nil, itemId: "single") == nil)
    }

    @Test func aSongsOwnAnswerDecidesItsCoverOverTheAddressACopyHolds() {
        let covers = CoverVersions()
        // The queue holds the song with the picture it had as a streamed item; nothing says otherwise yet.
        #expect(covers.cover(shownBy: "song") == nil)
        let before = covers.revision
        // The song, now in the library, is read again: it shows its album's cover.
        covers.note(itemId: "album", tag: "one", url: address("album", tag: "one"))
        covers.note(song: "song", shows: address("album", tag: "one"))
        #expect(covers.revision == before + 1)
        #expect(covers.cover(shownBy: "song") == address("album", tag: "one"))
        #expect(CoverVersions.item(in: address("ext-song", tag: "art")) == "ext-song")
        #expect(CoverVersions.item(in: URL(string: "https://music.example/allstarr/v1/artwork/abc")!) == nil)
    }

    @Test func anAddressTheServerNoLongerHasGivesWayToTheSongsAnswer() {
        let covers = CoverVersions()
        // A saved queue still names the picture its song had as a streamed item.
        let old = address("ext-song", tag: "art")
        #expect(covers.current(old, itemId: "ext-album") == old)
        let before = covers.revision
        covers.noteGone(old)
        covers.noteGone(old)
        #expect(covers.revision == before + 1)
        // Nothing else is known yet: none, and the song's own id is waited for.
        #expect(covers.current(old, itemId: "ext-album") == nil)
        #expect(covers.current(nil, itemId: "song") == nil)
        // The song's fresh answer gives its album's cover.
        covers.note(itemId: "album", tag: "one", url: address("album", tag: "one"))
        covers.note(song: "song", shows: address("album", tag: "one"))
        #expect(covers.revision == before + 2)
        #expect(covers.current(nil, itemId: "song") == address("album", tag: "one"))
        // An answer that names the old address again says it is back.
        covers.note(itemId: "ext-song", tag: "art", url: old)
        #expect(covers.current(old, itemId: "ext-album") == old)
    }

    @Test func aFirstSightingNobodyWaitedForChangesNothing() {
        let covers = CoverVersions()
        covers.note(itemId: "album", tag: "one", url: address("album", tag: "one"))
        #expect(covers.revision == 0)
        // The same tag met in an address first, then named by an answer: still nothing to do.
        _ = covers.current(address("other", tag: "one"))
        covers.note(itemId: "other", tag: "one", url: address("other", tag: "one"))
        #expect(covers.revision == 0)
    }

    @Test func aTagMetBeforeTheAnswerIsOlderThanTheAnswers() {
        let covers = CoverVersions()
        // A page restored from disk shows yesterday's version; then the server's answer names today's.
        _ = covers.current(address("album", tag: "old"))
        covers.note(itemId: "album", tag: "new", url: address("album", tag: "new"))
        #expect(covers.revision == 1)
        #expect(covers.current(address("album", tag: "old")) == address("album", tag: "new"))
        // A tag first met after the answer may be newer than it: left alone.
        #expect(covers.current(address("album", tag: "later")) == address("album", tag: "later"))
    }

    /// Only the server's own picture changing is a replacement; a version becoming known for an address that
    /// carried none is not, and pages aren't loaded again for it.
    @Test func aCoverThatAppearsOrReplacesAnotherIsAReplacement() async {
        let covers = CoverVersions()
        func isReplacement(_ note: () -> Void) async -> Bool? {
            let seen = OSAllocatedUnfairLock<Bool?>(initialState: nil)
            let token = NotificationCenter.default.addObserver(
                forName: CoverVersions.didChange, object: covers, queue: nil
            ) { note in
                let value = note.userInfo?[CoverVersions.isReplacementKey] as? Bool
                seen.withLock { $0 = value }
            }
            note()
            NotificationCenter.default.removeObserver(token)
            return seen.withLock { $0 }
        }
        // An address without a tag gets its version: told, but nothing changed on the server.
        _ = covers.current(address("plain"))
        #expect(
            await isReplacement { covers.note(itemId: "plain", tag: "one", url: address("plain", tag: "one")) } == false
        )
        // The server said the album had no cover, and now names one.
        covers.noteMissing(itemId: "album")
        #expect(
            await isReplacement { covers.note(itemId: "album", tag: "one", url: address("album", tag: "one")) } == true)
        // A newer picture.
        #expect(
            await isReplacement { covers.note(itemId: "album", tag: "two", url: address("album", tag: "two")) } == true)
        // An answer without image tags, after the cover is known, takes nothing away.
        covers.noteMissing(itemId: "album")
        #expect(covers.current(address("album")) == address("album", tag: "two"))
        #expect(
            await isReplacement { covers.note(itemId: "album", tag: "two", url: address("album", tag: "two")) } == nil)
        // The queue waits for the answer of each of its songs, which have their pictures: told, but nothing changed.
        _ = covers.cover(shownBy: "queued")
        #expect(await isReplacement { covers.note(song: "queued", shows: address("album", tag: "two")) } == false)
        // The song moved to another album.
        #expect(await isReplacement { covers.note(song: "queued", shows: address("other", tag: "one")) } == true)
        // A song shown without a picture gets one.
        _ = covers.current(nil, itemId: "bare")
        #expect(await isReplacement { covers.note(song: "bare", shows: address("album", tag: "two")) } == true)
    }

    @Test func otherAddressesAreLeftAlone() {
        let covers = CoverVersions()
        covers.note(itemId: "album", tag: "one", url: address("album", tag: "one"))
        let subsonic = URL(string: "https://music.example/rest/getCoverArt.view?id=album&size=600")!
        let service = URL(string: "https://cdn.example/covers/album/600x600.jpg")!
        #expect(covers.current(subsonic) == subsonic && covers.current(service) == service)
        #expect(CoverVersions.isSameCover(address("album", tag: "one"), address("album", tag: "two", width: 300)))
        #expect(!CoverVersions.isSameCover(address("album", tag: "one"), address("other", tag: "one")))
        #expect(!CoverVersions.isSameCover(subsonic, subsonic) && !CoverVersions.isSameCover(nil, address("album")))
    }

    @Test func aChangeIsAnnounced() async {
        let covers = CoverVersions()
        covers.note(itemId: "album", tag: "one", url: address("album", tag: "one"))
        await confirmation { changed in
            let token = NotificationCenter.default.addObserver(
                forName: CoverVersions.didChange, object: covers, queue: nil
            ) { _ in changed() }
            covers.note(itemId: "album", tag: "two", url: address("album", tag: "two"))
            NotificationCenter.default.removeObserver(token)
        }
    }

    /// The queue's songs follow, the playing one and those already played included.
    @Test func everySongInTheQueueGetsItsNewestCover() {
        let old = address("album", tag: "one")
        let new = address("album", tag: "two")
        var queue = PlayQueue()
        queue.start(
            ["a", "b", "c"].map {
                PlayableTrack(
                    id: $0, title: $0, artist: "Juno Reyes", albumId: "album", artworkURL: $0 == "c" ? nil : old)
            },
            at: 0
        )
        queue.advance()
        let entries = queue.history.map(\.id) + [queue.current?.id].compactMap { $0 } + queue.continuePlaying.map(\.id)

        queue.replaceArtwork { _ in new }

        #expect(queue.history.map(\.track.artworkURL) == [new])
        #expect(queue.current?.track.artworkURL == new)
        #expect(queue.continuePlaying.map(\.track.artworkURL) == [new])
        // Every occurrence keeps its place and identity.
        #expect(
            queue.history.map(\.id) + [queue.current?.id].compactMap { $0 } + queue.continuePlaying.map(\.id) == entries
        )
    }
}

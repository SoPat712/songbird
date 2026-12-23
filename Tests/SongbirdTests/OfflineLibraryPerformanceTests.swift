import Foundation
import SongbirdModels
import Testing

@testable import Player

@Suite(.patientLimit)
struct OfflineLibraryPerformanceTests {
    @Test func largePlaylistIntersectionsUseCompletedMembership() {
        let items = (0..<30_000).map { index in
            item(
                PlayableTrack(
                    id: "downloaded-\(index)", title: "Song", artist: "Artist", albumId: "album-\(index / 10)"))
        }
        let unfinished = (0..<5_000).map { PlayableTrack(id: "unfinished-\($0)", title: "Song", artist: "Artist") }
        let library = OfflineHomeLibrary(items: items)
        let empty = collection(unfinished)
        let partial = collection(unfinished + [items[29_999].track])

        #expect(library.downloadedIds.count == 30_000)
        #expect(!library.containsDownloadedItem(in: empty))
        #expect(library.containsDownloadedItem(in: partial))
        #expect(library.albums.count == 3_000)
    }

    @Test func offlineAlbumsKeepTitleDiscAndTrackOrdering() {
        let tracks = [
            PlayableTrack(
                id: "disc-2", title: "First", artist: "Artist", album: "Zulu", albumId: "z", discNumber: 2,
                trackNumber: 1),
            PlayableTrack(
                id: "track-2", title: "Second", artist: "Artist", album: "Zulu", albumId: "z", discNumber: 1,
                trackNumber: 2),
            PlayableTrack(id: "track-1", title: "First", artist: "Artist", album: "Zulu", albumId: "z", trackNumber: 1),
            PlayableTrack(id: "alpha", title: "Alpha", artist: "Artist", album: "Alpha", albumId: "a"),
            PlayableTrack(id: "fallback", title: "Fallback", artist: "Other", album: "Zulu"),
        ]
        let library = OfflineHomeLibrary(items: tracks.map(item))

        #expect(library.albums.first?.map(\.id) == ["alpha"])
        #expect(library.albums.first { $0.first?.albumId == "z" }?.map(\.id) == ["track-1", "track-2", "disc-2"])
        #expect(library.albums.contains { $0.map(\.id) == ["fallback"] })
    }

    @Test func songsKeptFromListeningMakeAlbumsToo() {
        let kept = [
            PlayableTrack(id: "two", title: "Two", artist: "Artist", album: "Kept", albumId: "k", trackNumber: 2),
            PlayableTrack(id: "one", title: "One", artist: "Artist", album: "Kept", albumId: "k", trackNumber: 1),
        ]
        let library = OfflineHomeLibrary(tracks: kept)

        #expect(library.albums.map { $0.map(\.id) } == [["one", "two"]])
        #expect(library.downloadedIds == ["one", "two"])
        #expect(library.containsDownloadedItem(in: collection([kept[0]])))
    }

    @Test func collectionMembershipResolvesCanonicalMetadataAndIsAccountScoped() {
        let accountId = UUID()
        let otherAccountId = UUID()
        let store = DownloadTrackStore()
        let track = PlayableTrack(id: "shared", title: "Original", artist: "Artist")
        let key = DownloadTrackKey(accountId: accountId, itemId: track.id)
        store[key] = track
        store[DownloadTrackKey(accountId: otherAccountId, itemId: track.id)] = PlayableTrack(
            id: track.id, title: "Other account", artist: "Other")
        let snapshot = DownloadCollection(
            itemId: "playlist", kind: .playlist, title: "Playlist", subtitle: "Playlist", artworkURL: nil,
            itemIds: [track.id], bytes: 0, accountId: accountId, trackStore: store
        )
        var updated = track
        updated.title = "Updated"
        store[key] = updated

        #expect(snapshot.itemIds == [track.id])
        #expect(snapshot.tracks == [updated])
        let refreshed = DownloadCollection(
            itemId: "playlist", kind: .playlist, title: "Playlist", subtitle: "Playlist", artworkURL: nil,
            itemIds: [track.id], bytes: 0, accountId: accountId, trackStore: store
        )
        #expect(snapshot != refreshed)
        store[key] = nil
        #expect(snapshot.tracks.isEmpty)
        #expect(store[DownloadTrackKey(accountId: otherAccountId, itemId: track.id)]?.title == "Other account")
    }

    @Test func artistSectionsFoldNamesSortNaturallyAndKeepTheNonletterBucketLast() {
        let artists = [
            ArtistSummary(id: "b10", name: "Band 10"),
            ArtistSummary(id: "e", name: " Élan"),
            ArtistSummary(id: "b2", name: "band 2"),
            ArtistSummary(id: "number", name: "123"),
            ArtistSummary(id: "empty", name: ""),
        ]
        let sections = ArtistLetterSection.group(artists)

        #expect(sections.map(\.id) == ["B", "E", "#"])
        #expect(sections.first?.artists.map(\.id) == ["b2", "b10"])
        #expect(Set(sections.last?.artists.map(\.id) ?? []) == ["number", "empty"])
        #expect(ArtistLetterSection.group([]).isEmpty)
    }

    private func item(_ track: PlayableTrack) -> DownloadItem {
        DownloadItem(track: track, state: .downloaded(bytes: 100), quality: .original, addedAt: .distantPast)
    }

    private func collection(_ tracks: [PlayableTrack]) -> DownloadCollection {
        DownloadCollection(
            itemId: "playlist", kind: .playlist, title: "Playlist", subtitle: "Playlist", artworkURL: nil,
            tracks: tracks, bytes: 0)
    }
}

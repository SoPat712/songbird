import Foundation
import SongbirdModels
import Testing

struct OnPhoneIndexTests {
    private let downloaded = PlayableTrack(
        id: "two-moons", title: "Two Moons Over Ohio", artist: "Juno Reyes", artistId: "juno",
        album: "Paper Moons", albumId: "paper-moons"
    )
    /// A song kept from listening, whose artist the server named without an id.
    private let kept = PlayableTrack(
        id: "kindling", title: "Kindling", artist: "The Lantern Choir", albumId: "ember-season")

    private var index: OnPhoneIndex {
        OnPhoneIndex(
            tracks: [downloaded, kept],
            collections: [
                OnPhoneCollection(kind: .playlist, id: "night-drives", songIDs: ["two-moons", "not-here"]),
                // Downloading it never finished a song: nothing of it is on the phone.
                OnPhoneCollection(kind: .playlist, id: "queued-only", songIDs: ["not-here"]),
                OnPhoneCollection(kind: .album, id: "collection-album", songIDs: ["kindling"]),
            ])
    }

    @Test func nothingIsOnAnEmptyPhone() {
        let empty = OnPhoneIndex()
        #expect(empty.isEmpty)
        #expect(!empty.holds(song: "two-moons"))
        #expect(!empty.holds(album: AlbumSummary(id: "paper-moons", title: "Paper Moons", artist: "Juno Reyes")))
        #expect(!empty.holds(playlistID: "night-drives"))
        #expect(empty.playable([downloaded]).isEmpty)
    }

    @Test func anArtistsSongsAreFoundByIDOrByName() {
        let juno = OnPhoneIndex.songs(by: ArtistSummary(id: "juno", name: "Someone Renamed"), in: [downloaded, kept])
        #expect(juno.map(\.id) == ["two-moons"])
        let choir = OnPhoneIndex.songs(
            by: ArtistSummary(id: "lantern", name: "the lantern choir"), in: [downloaded, kept])
        #expect(choir.map(\.id) == ["kindling"])
        #expect(
            OnPhoneIndex.songs(by: ArtistSummary(id: "tidelines", name: "The Tidelines"), in: [downloaded, kept])
                .isEmpty)
    }

    @Test func aSongStoredUnderTwoIDsIsListedOnce() {
        func song(
            _ id: String, _ title: String = "Aurora", album: String? = "Night Maps", duration: TimeInterval? = 213,
            number: Int? = nil
        ) -> PlayableTrack {
            PlayableTrack(
                id: id, title: title, artist: "Juno Reyes", album: album, trackNumber: number, duration: duration)
        }
        // The copy played last comes first and stays; capitals and half a second don't make another song.
        let copies = [song("library"), song("service", "aurora", album: "Night maps", duration: 213.4)]
        #expect(ListedSongs.oneOfEach(downloads: [], kept: copies).map(\.id) == ["library"])
        // A download stays before a kept copy, and two downloads both stay: each was asked for.
        #expect(ListedSongs.oneOfEach(downloads: [copies[1]], kept: [copies[0]]).map(\.id) == ["service"])
        #expect(ListedSongs.oneOfEach(downloads: copies, kept: []).count == 2)
        // Other recordings: another length, album or number, or a length nobody knows.
        let others = [
            song("one", number: 1), song("live", duration: 260), song("single", album: "Aurora"),
            song("reprise", number: 9), song("unknown", duration: nil), song("unknown too", duration: nil),
        ]
        #expect(ListedSongs.oneOfEach(downloads: [], kept: others).count == others.count)
    }

    @Test func aJumpBackInTileOpensItsOwnPage() {
        let album = AlbumSummary(id: "paper-moons", title: "Paper Moons", artist: "Juno Reyes")
        let artist = ArtistSummary(id: "juno", name: "Juno Reyes")
        #expect(JumpBackInItem.album(album, playedAt: .distantPast).page == AnyHashable(album))
        #expect(JumpBackInItem.artist(artist, playedAt: .distantPast).page == AnyHashable(artist))
    }

    @Test func aSongIsHeldByItsID() {
        #expect(!index.isEmpty)
        #expect(index.holds(song: "two-moons"))
        #expect(index.holds(song: "kindling"))
        #expect(!index.holds(song: "not-here"))
    }

    @Test func anAlbumIsInFullColorOnceOneOfItsSongsIsOnThePhone() {
        #expect(index.holds(album: AlbumSummary(id: "paper-moons", title: "Paper Moons", artist: "Juno Reyes")))
        #expect(
            index.holds(album: AlbumSummary(id: "ember-season", title: "Ember Season", artist: "The Lantern Choir")))
        #expect(index.holds(album: AlbumSummary(id: "collection-album", title: "Fields", artist: "Low Hum")))
        #expect(!index.holds(album: AlbumSummary(id: "half-moon-bay", title: "Half Moon Bay", artist: "The Tidelines")))
    }

    @Test func anArtistIsFoundByIDOrByName() {
        #expect(index.holds(artist: ArtistSummary(id: "juno", name: "Someone Renamed")))
        // No id on the song: the name decides, whatever its case and accents.
        #expect(index.holds(artist: ArtistSummary(id: "lantern", name: "the lantern choir")))
        #expect(!index.holds(artist: ArtistSummary(id: "tidelines", name: "The Tidelines")))
    }

    @Test func aPlaylistCountsOnlyWhenItWasDownloadedAndASongOfItIsHere() {
        #expect(index.holds(playlistID: "night-drives"))
        #expect(!index.holds(playlistID: "queued-only"))
        #expect(!index.holds(playlistID: "never-downloaded"))
        #expect(!index.holds(playlistID: nil))
    }

    @Test func aMixCountsWhenOneOfItsSongsIsHere() {
        let stranger = PlayableTrack(id: "not-here", title: "Fieldwork", artist: "Low Hum")
        let mix = Mix(
            id: "rotation", title: "Heavy Rotation", reason: "", tracks: [stranger, downloaded], coverURLs: [])
        let none = Mix(id: "lost", title: "Long Lost", reason: "", tracks: [stranger], coverURLs: [])

        #expect(index.holds(mix: mix))
        #expect(!index.holds(mix: none))
        #expect(index.holds(anyOf: ["not-here", "kindling"]))
        #expect(!index.holds(anyOf: ["not-here"]))
        #expect(!index.holds(anyOf: []))
        #expect(index.playable(mix.tracks) == [downloaded])
    }

    @Test func offlinePlaybackStartsAtTheTappedCopyOfARepeatedSong() throws {
        let stranger = PlayableTrack(id: "not-here", title: "Fieldwork", artist: "Low Hum")
        let playlist = [downloaded, stranger, kept, downloaded]

        // The second copy of "Two Moons" was tapped: it is the third song still here, not the first.
        let second = try #require(index.playable(playlist, startingAt: 3))
        #expect(second.tracks == [downloaded, kept, downloaded])
        #expect(second.start == 2)
        #expect(index.playable(playlist, startingAt: 0)?.start == 0)
        #expect(index.playable(playlist, startingAt: 2)?.start == 1)
        // A song that isn't here doesn't hand its turn to another; no tapped row plays them from the top.
        #expect(index.playable(playlist, startingAt: 1) == nil)
        #expect(index.playable(playlist, startingAt: nil)?.start == nil)
        #expect(index.playable(playlist, startingAt: 9)?.tracks == [downloaded, kept, downloaded])
        #expect(index.playable([stranger], startingAt: 0) == nil)
    }

    @Test func aJumpBackInTileFollowsWhatItOpens() {
        let played = Date(timeIntervalSince1970: 1_793_635_200)
        #expect(
            index.holds(
                .album(AlbumSummary(id: "paper-moons", title: "Paper Moons", artist: "Juno Reyes"), playedAt: played)))
        #expect(index.holds(.artist(ArtistSummary(id: "juno", name: "Juno Reyes"), playedAt: played)))
        #expect(
            index.holds(
                .playlist(
                    PlaylistSummary(id: "night-drives", name: "Night Drives", songCount: 2, duration: 0),
                    playedAt: played)))
        #expect(
            !index.holds(
                .playlist(PlaylistSummary(id: "gym", name: "Gym", songCount: 2, duration: 0), playedAt: played)))
        #expect(
            !index.holds(
                .album(
                    AlbumSummary(id: "half-moon-bay", title: "Half Moon Bay", artist: "The Tidelines"), playedAt: played
                )))
    }
}

@MainActor
struct OfflineModeMemoryTests {
    @Test func theSwitchIsRememberedPerAccountAcrossLaunches() throws {
        let suite = "offline-mode-memory-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let offlineAccount = UUID()
        let onlineAccount = UUID()

        let memory = OfflineModeMemory(defaults: defaults)
        #expect(!memory.isOn(for: offlineAccount))
        #expect(!memory.isOn(for: nil))
        memory.remember(true, for: offlineAccount)
        memory.remember(false, for: onlineAccount)

        // The next launch knows before any setting has been read.
        let relaunched = OfflineModeMemory(defaults: defaults)
        #expect(relaunched.isOn(for: offlineAccount))
        #expect(!relaunched.isOn(for: onlineAccount))
        #expect(!relaunched.isConfirmed(for: offlineAccount))

        relaunched.remember(false, for: offlineAccount)
        #expect(!relaunched.isOn(for: offlineAccount))
        #expect(!OfflineModeMemory(defaults: defaults).isOn(for: offlineAccount))
    }

    @Test func onlyTheAccountWhoseSwitchWasJustReadIsConfirmed() throws {
        let suite = "offline-mode-memory-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = UUID()
        let second = UUID()
        let memory = OfflineModeMemory(defaults: defaults)

        #expect(!memory.isConfirmed(for: first))
        #expect(!memory.isConfirmed(for: nil))
        memory.remember(true, for: first)
        #expect(memory.isConfirmed(for: first))
        // Changing to another account leaves the first to be read again when the app comes back to it.
        memory.remember(false, for: second)
        #expect(memory.isConfirmed(for: second))
        #expect(!memory.isConfirmed(for: first))
        #expect(memory.isOn(for: first))
    }
}

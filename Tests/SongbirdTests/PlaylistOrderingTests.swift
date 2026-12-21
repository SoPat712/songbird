import Foundation
import Persistence
import ServerKit
import SongbirdModels
import Testing

struct PlaylistOrderingTests {
    @Test func playlistOrderKeepsOccurrencesAndCanReverseThem() {
        let entries = [
            entry("first", trackID: "repeat"),
            entry("middle"),
            entry("last", trackID: "repeat"),
        ]

        #expect(PlaylistSortPreference().orderedEntries(entries).map(\.id) == ["first", "middle", "last"])
        #expect(
            PlaylistSortPreference(option: .playlistOrder, isReversed: true)
                .orderedEntries(entries).map(\.id) == ["last", "middle", "first"])
    }

    @Test func textFieldsUseNumericOrderingInBothDirections() {
        let entries = [
            entry("ten", title: "Song 10", artist: "Artist 10", album: "Album 10"),
            entry("two", title: "Song 2", artist: "Artist 2", album: "Album 2"),
            entry("one", title: "Song 1", artist: "Artist 1", album: "Album 1"),
        ]

        for option in [PlaylistSortOption.title, .artist, .album] {
            #expect(
                PlaylistSortPreference(option: option).orderedEntries(entries).map(\.id)
                    == ["one", "two", "ten"])
            #expect(
                PlaylistSortPreference(option: option, isReversed: true).orderedEntries(entries).map(\.id)
                    == ["ten", "two", "one"])
        }
    }

    @Test func albumSortPlacesMissingValuesBeforeKnownValues() {
        let entries = [
            entry("known", album: "Album"),
            entry("missing-first"),
            entry("missing-second"),
            entry("empty", album: ""),
        ]

        #expect(
            PlaylistSortPreference(option: .album).orderedEntries(entries).map(\.id)
                == ["missing-first", "missing-second", "empty", "known"])
        #expect(
            PlaylistSortPreference(option: .album, isReversed: true).orderedEntries(entries).map(\.id)
                == ["known", "empty", "missing-first", "missing-second"])
    }

    @Test func datesUseOccurrenceIDsAndOrderMissingValuesStably() {
        let entries = [
            entry("newer", trackID: "repeat"),
            entry("missing-first"),
            entry("older", trackID: "repeat"),
            entry("missing-second"),
        ]
        let dates = ["older": Date(timeIntervalSince1970: 100), "newer": Date(timeIntervalSince1970: 200)]

        #expect(
            PlaylistSortPreference(option: .dateAdded).orderedEntries(entries, dateAddedByEntryID: dates)
                .map(\.id) == ["missing-first", "missing-second", "older", "newer"])
        #expect(
            PlaylistSortPreference(option: .dateAdded, isReversed: true)
                .orderedEntries(entries, dateAddedByEntryID: dates).map(\.id)
                == ["newer", "older", "missing-second", "missing-first"])
    }

    @Test func songsAddedTheSameSecondFollowThePlaylistInTheDirectionOfTheSort() {
        // A playlist grows at its end, and files of one import share their date: "Doomsday" was added after
        // "Rhymes Like Dimes" and is the newer of the two.
        let entries = [entry("older-day"), entry("rhymes-like-dimes"), entry("doomsday"), entry("newest-day")]
        let imported = Date(timeIntervalSince1970: 500)
        let dates = [
            "older-day": Date(timeIntervalSince1970: 100), "rhymes-like-dimes": imported, "doomsday": imported,
            "newest-day": Date(timeIntervalSince1970: 900),
        ]

        #expect(
            PlaylistSortPreference(option: .dateAdded).orderedEntries(entries, dateAddedByEntryID: dates)
                .map(\.id) == ["older-day", "rhymes-like-dimes", "doomsday", "newest-day"])
        #expect(
            PlaylistSortPreference(option: .dateAdded, isReversed: true)
                .orderedEntries(entries, dateAddedByEntryID: dates).map(\.id)
                == ["newest-day", "doomsday", "rhymes-like-dimes", "older-day"])
        // Other fields keep the playlist's order among equals in both directions.
        #expect(
            PlaylistSortPreference(option: .title, isReversed: true).orderedEntries(entries).map(\.id)
                == ["older-day", "rhymes-like-dimes", "doomsday", "newest-day"])
    }

    @Test func durationSortTreatsNonfiniteValuesAsMissing() {
        let entries = [
            entry("long", duration: 200),
            entry("missing"),
            entry("not-a-number", duration: .nan),
            entry("short", duration: 100),
            entry("positive-infinity", duration: .infinity),
            entry("negative-infinity", duration: -.infinity),
            entry("zero", duration: 0),
        ]

        #expect(
            PlaylistSortPreference(option: .duration).orderedEntries(entries).map(\.id)
                == ["missing", "not-a-number", "positive-infinity", "negative-infinity", "zero", "short", "long"])
        #expect(
            PlaylistSortPreference(option: .duration, isReversed: true).orderedEntries(entries).map(\.id)
                == ["long", "short", "zero", "missing", "not-a-number", "positive-infinity", "negative-infinity"])
    }

    @Test func equalFieldValuesKeepTheirOriginalOrderWhenReversedExceptByDate() {
        let entries = [
            entry("second-occurrence", trackID: "repeat", title: "Same", artist: "Same", album: "Same", duration: 100),
            entry("first-occurrence", trackID: "repeat", title: "Same", artist: "Same", album: "Same", duration: 100),
            entry("another", title: "Same", artist: "Same", album: "Same", duration: 100),
        ]
        let dates = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, Date(timeIntervalSince1970: 100)) })

        for option in [PlaylistSortOption.title, .artist, .album, .duration] {
            for isReversed in [false, true] {
                #expect(
                    PlaylistSortPreference(option: option, isReversed: isReversed)
                        .orderedEntries(entries, dateAddedByEntryID: dates).map(\.id) == entries.map(\.id))
            }
        }
        // By date added, equals follow the playlist in the direction of the sort: a playlist grows at its end.
        #expect(
            PlaylistSortPreference(option: .dateAdded)
                .orderedEntries(entries, dateAddedByEntryID: dates).map(\.id) == entries.map(\.id))
        #expect(
            PlaylistSortPreference(option: .dateAdded, isReversed: true)
                .orderedEntries(entries, dateAddedByEntryID: dates).map(\.id) == entries.reversed().map(\.id))
    }

    @Test func emptyCollectionsStayEmptyAndMissingDatesFollowThePlaylist() {
        let entries = [entry("second"), entry("first")]
        for option in PlaylistSortOption.allCases {
            for isReversed in [false, true] {
                #expect(PlaylistSortPreference(option: option, isReversed: isReversed).orderedEntries([]).isEmpty)
            }
        }
        #expect(PlaylistSortPreference(option: .dateAdded).orderedEntries(entries).map(\.id) == ["second", "first"])
        // With no dates at all, newest first is the playlist from its end.
        #expect(
            PlaylistSortPreference(option: .dateAdded, isReversed: true).orderedEntries(entries).map(\.id)
                == ["first", "second"])
    }

    @Test func preferencesPersistIndependentlyForEachAccountAndPlaylist() throws {
        let database = try AppDatabase.makeInMemory()
        let firstAccount = UUID()
        let secondAccount = UUID()
        let firstKey = PlaylistSortPreference.settingKey(accountID: firstAccount, playlistID: "first")
        let otherPlaylistKey = PlaylistSortPreference.settingKey(accountID: firstAccount, playlistID: "second")
        let otherAccountKey = PlaylistSortPreference.settingKey(accountID: secondAccount, playlistID: "first")
        let original = PlaylistSortPreference(option: .duration, isReversed: true)
        let otherPlaylist = PlaylistSortPreference(option: .artist)
        let otherAccount = PlaylistSortPreference(option: .dateAdded, isReversed: true)

        try database.setSetting(original, forKey: firstKey)
        try database.setSetting(otherPlaylist, forKey: otherPlaylistKey)
        try database.setSetting(otherAccount, forKey: otherAccountKey)

        #expect(firstKey == "playlistSort.\(firstAccount.uuidString).first")
        #expect(try database.setting(PlaylistSortPreference.self, forKey: firstKey) == original)
        #expect(try database.setting(PlaylistSortPreference.self, forKey: otherPlaylistKey) == otherPlaylist)
        #expect(try database.setting(PlaylistSortPreference.self, forKey: otherAccountKey) == otherAccount)

        try database.setSetting(Optional<PlaylistSortPreference>.none, forKey: firstKey)

        #expect(try database.setting(PlaylistSortPreference.self, forKey: firstKey) == nil)
        #expect(try database.setting(PlaylistSortPreference.self, forKey: otherPlaylistKey) == otherPlaylist)
        #expect(try database.setting(PlaylistSortPreference.self, forKey: otherAccountKey) == otherAccount)
    }

    @Test func defaultPreferenceAndAllOptionsRoundTrip() throws {
        #expect(PlaylistSortPreference().isDefault)
        #expect(!PlaylistSortPreference(option: .playlistOrder, isReversed: true).isDefault)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for option in PlaylistSortOption.allCases {
            for isReversed in [false, true] {
                let preference = PlaylistSortPreference(option: option, isReversed: isReversed)
                let encoded = try encoder.encode(preference)
                #expect(try decoder.decode(PlaylistSortPreference.self, from: encoded) == preference)
                #expect(preference.isDefault == (option == .playlistOrder && !isReversed))
            }
        }
    }

    @Test func overlappingAndReplayedPagesPreserveFirstSeenOccurrences() {
        let first = entry("first", trackID: "repeat", title: "Original")
        let second = entry("second")
        let third = entry("third", trackID: "repeat")
        let fourth = entry("fourth")
        let changedFirst = entry("first", trackID: "replacement", title: "Changed")
        var collection = PlaylistEntryCollection(entries: [first, second, changedFirst])

        collection.append(contentsOf: [second, third, third, fourth])
        collection.append(contentsOf: [changedFirst, second, third, fourth])

        #expect(collection.entries.map(\.id) == ["first", "second", "third", "fourth"])
        #expect(collection.entries.map(\.song.id) == ["repeat", "song-second", "repeat", "song-fourth"])
        #expect(collection.entries.first?.song.track.title == "Original")
    }

    @Test func pageDatesRetainKnownValuesAndFillMissingValuesForRetainedEntries() {
        let first = entry("first")
        let second = entry("second")
        let third = entry("third")
        let firstDate = Date(timeIntervalSince1970: 100)
        let secondDate = Date(timeIntervalSince1970: 200)
        let thirdDate = Date(timeIntervalSince1970: 300)
        var collection = PlaylistEntryCollection(
            entries: [first, second, first],
            dateAddedByEntryID: ["first": firstDate, "unrelated": thirdDate]
        )

        collection.append(
            contentsOf: [second, first, third],
            dateAddedByEntryID: ["first": thirdDate, "second": secondDate, "third": thirdDate, "unrelated": firstDate]
        )
        collection.append(contentsOf: [], dateAddedByEntryID: ["unrelated": firstDate])

        #expect(collection.entries.map(\.id) == ["first", "second", "third"])
        #expect(collection.dateAddedByEntryID == ["first": firstDate, "second": secondDate, "third": thirdDate])
    }

    @Test func emptyCollectionCanAppendItsFirstPage() {
        var collection = PlaylistEntryCollection()
        #expect(collection.entries.isEmpty)
        #expect(collection.dateAddedByEntryID.isEmpty)

        collection.append(contentsOf: [entry("first"), entry("first"), entry("second")])

        #expect(collection.entries.map(\.id) == ["first", "second"])
    }

    private func entry(
        _ id: String,
        trackID: String? = nil,
        title: String = "Song",
        artist: String = "Artist",
        album: String? = nil,
        duration: TimeInterval? = nil
    ) -> PlaylistDetail.Entry {
        PlaylistDetail.Entry(
            id: id,
            song: LibraryTrack(
                track: PlayableTrack(
                    id: trackID ?? "song-\(id)", title: title, artist: artist, album: album, duration: duration
                ))
        )
    }
}

import Foundation
import SongbirdModels
import Testing

/// Search with no server looks through the songs on the phone.
struct OnPhoneSearchTests {
    private let tracks = [
        PlayableTrack(
            id: "1", title: "Call Me", artist: "FLO", artistId: "flo", album: "Therapy at the Club", albumId: "tatc"),
        PlayableTrack(
            id: "2", title: "Cry Ugly", artist: "FLO", artistId: "flo", album: "Therapy at the Club", albumId: "tatc"),
        PlayableTrack(
            id: "3", title: "Good Girl", artist: "ILIYA", artistId: "iliya", album: "GOOD GIRL", albumId: "gg"),
        PlayableTrack(
            id: "4", title: "Don\u{2019}t Call", artist: "Beyonc\u{e9}", artistId: "b", album: "Flow", albumId: "fl"),
    ]

    @Test func aSongIsFoundByItsTitleWhateverTheCase() {
        let results = OnPhoneSearch.results(for: "call", in: tracks)
        #expect(results.merged.map(\.id) == ["song-1", "song-4"])
        #expect(results.top?.id == "song-1")
    }

    @Test func anArtistsNameBringsTheArtistThenTheirSongs() {
        let results = OnPhoneSearch.results(for: "flo", in: tracks)
        // The artist and the album that begin with it, then FLO's songs and the song from "Flow".
        #expect(results.merged.map(\.id) == ["artist-flo", "album-fl", "song-1", "song-2", "song-4"])
    }

    @Test func accentsAndWordOrderDontMatter() {
        #expect(OnPhoneSearch.results(for: "beyonce", in: tracks).merged.map(\.id) == ["artist-b", "song-4"])
        #expect(
            OnPhoneSearch.results(for: "club therapy", in: tracks).merged.map(\.id) == [
                "song-1", "song-2", "album-tatc",
            ])
    }

    @Test func artistAndTitleTogetherFindTheSong() {
        #expect(OnPhoneSearch.results(for: "flo cry", in: tracks).merged.map(\.id) == ["song-2"])
        #expect(OnPhoneSearch.results(for: "good iliya", in: tracks).merged.map(\.id) == ["song-3"])
        #expect(OnPhoneSearch.results(for: "flo nothing", in: tracks).merged.isEmpty)
    }

    @Test(arguments: ["don't", "don\u{2019}t", "dont"])
    func anyApostropheFindsTheSong(query: String) {
        #expect(OnPhoneSearch.results(for: query, in: tracks).merged.map(\.id) == ["song-4"])
    }

    @Test func nothingTypedOrNothingFoundGivesNoResults() {
        #expect(OnPhoneSearch.results(for: "  ", in: tracks).merged.isEmpty)
        #expect(OnPhoneSearch.results(for: "zzz", in: tracks).merged.isEmpty)
        #expect(OnPhoneSearch.results(for: "zzz", in: tracks).top == nil)
    }
}

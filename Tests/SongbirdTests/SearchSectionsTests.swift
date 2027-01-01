import Foundation
import ServerKit
import SongbirdModels
import Testing

struct SearchSectionsTests {
    @Test func allPreviewUsesTheSameCanonicalArtistOrderAsTheArtistsTab() {
        let first = artist("first")
        let second = artist("second")
        let third = artist("third")
        let results = SearchResults(top: nil, merged: [first])
        let display = searchDisplayHits(
            results: results, sections: RankedSearchSections(artists: [second, first, third, second])
        )

        #expect(display == [second, first, third])
        #expect(
            searchAllSections(top: nil, hits: display) == [
                SearchSection(kind: .artists, hits: [second, first, third])
            ])
    }

    @Test func missingCategoriesFallBackWithoutReplacingCanonicalCategoryOrder() {
        let song = song("song")
        let album = album("album")
        let globalArtist = artist("global")
        let categoryArtist = artist("canonical")
        let results = SearchResults(top: song, merged: [globalArtist, song, album])

        #expect(searchDisplayHits(results: results, sections: nil) == results.merged)
        #expect(
            searchDisplayHits(results: results, sections: RankedSearchSections(artists: [categoryArtist])) == [
                song, album, categoryArtist,
            ])
    }

    @Test func anExactTitleSongDisplacesAnAlbumAndKeepsTheSongCategoryOrder() {
        let album = SearchHit.album(AlbumSummary(id: "album", title: "Housewife", artist: "Artist"))
        let first = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "first", title: "Housewife", artist: "Artist")))
        let second = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "second", title: "Housewife", artist: "Other")))
        let results = SearchResults(top: album, merged: [album])
        let display = searchDisplayHits(results: results, sections: RankedSearchSections(songs: [second, first]))

        #expect(searchTopResult(query: "Housewife", proposed: album, hits: display) == second)
        #expect(searchAllSections(top: second, hits: display).first?.hits == [first])
    }

    @Test func aLaterExactSongCanReplaceTheFirstStreamedAlbum() {
        let album = SearchHit.album(AlbumSummary(id: "album", title: "Housewife", artist: "Artist"))
        let song = SearchHit.song(LibraryTrack(track: PlayableTrack(id: "song", title: "Housewife", artist: "Artist")))
        #expect(searchTopResult(query: "Housewife", proposed: album, hits: [album]) == album)
        #expect(searchTopResult(query: "Housewife", proposed: album, hits: [album, song]) == song)
    }

    /// "Smooth Criminal" put an unrelated album on top instead of the song.
    @Test func aSongWithOnlyAVersionNoteDisplacesAnAlbumThatIsNotTitledAsTyped() {
        let unrelated = SearchHit.album(AlbumSummary(id: "album", title: "Greatest Hits", artist: "Artist"))
        let titled = SearchHit.album(AlbumSummary(id: "titled", title: "Smooth Criminal", artist: "Artist"))
        let remaster = SearchHit.song(
            LibraryTrack(
                track: PlayableTrack(id: "remaster", title: "Smooth Criminal - 2012 Remaster", artist: "Artist")))
        let edit = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "edit", title: "Smooth Criminal (Radio Edit)", artist: "Artist")))
        let exact = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "exact", title: "smooth criminal", artist: "Artist")))
        let longer = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "longer", title: "Smooth Criminal Minds", artist: "Artist")))

        #expect(
            searchTopResult(query: "Smooth Criminal", proposed: unrelated, hits: [longer, remaster, edit]) == remaster)
        #expect(searchTopResult(query: "Smooth Criminal", proposed: unrelated, hits: [edit, exact]) == exact)
        // Nothing is titled as typed, and the album proposed has none of the words: no top result at all.
        #expect(searchTopResult(query: "Smooth Criminal", proposed: unrelated, hits: [longer]) == nil)
        // An album titled exactly as typed gives way only to a song titled exactly so.
        #expect(searchTopResult(query: "Smooth Criminal", proposed: titled, hits: [remaster]) == titled)
        #expect(searchBaseTitle("Song [Mono] - Live") == "Song")
        #expect(searchBaseTitle("- Intro") == "- Intro")
    }

    @Test func exactSongMatchingNormalizesCaseAccentsQuotesAndWhitespace() {
        let album = album("album")
        let song = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "song", title: "Hé's   Home", artist: "Artist")))
        #expect(searchTopResult(query: "  HE’S home \n", proposed: album, hits: [song]) == song)
    }

    @Test func artistIntentAndAlbumSearchesWithoutAnExactSongKeepTheirTopResult() {
        let album = SearchHit.album(AlbumSummary(id: "album", title: "Housewife", artist: "Artist"))
        let artist = SearchHit.artist(ArtistSummary(id: "artist", name: "Housewife"))
        let exactSong = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "exact", title: "Housewife", artist: "Other")))
        let partialSong = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "partial", title: "Housewife Blues", artist: "Other")))
        #expect(searchTopResult(query: "Housewife", proposed: artist, hits: [exactSong]) == artist)
        #expect(searchTopResult(query: "Housewife", proposed: album, hits: [partialSong]) == album)
        #expect(searchTopResult(query: "Housewife", proposed: exactSong, hits: [partialSong]) == exactSong)
        #expect(searchTopResult(query: "  ", proposed: album, hits: [exactSong]) == album)
        #expect(searchTopResult(query: "Housewife", proposed: nil, hits: [exactSong]) == nil)
    }

    /// The server knew what "smoth criminal" means; none of the words here would.
    @Test func aRankedTopStandsAsItIs() {
        let song = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "song", title: "Smooth Criminal", artist: "Juno Reyes")))
        #expect(searchTopResult(query: "smoth criminal", proposed: song, hits: [song]) == nil)
        #expect(searchTopResult(query: "smoth criminal", proposed: song, isRanked: true, hits: [song]) == song)
        #expect(searchTopResult(query: "Smooth Criminal", proposed: nil, isRanked: true, hits: [song]) == nil)
    }

    /// Without a sure match there is no top result.
    @Test func aTopResultNeedsEveryTypedWordInItsNames() {
        let song = SearchHit.song(
            LibraryTrack(
                track: PlayableTrack(
                    id: "walk", title: "Walk", artist: "Griff", album: "One Foot in Front of the Other")))
        let artist = SearchHit.artist(ArtistSummary(id: "charli", name: "Charli xcx"))
        let duo = SearchHit.artist(ArtistSummary(id: "duo", name: "AC/DC"))
        let album = SearchHit.album(AlbumSummary(id: "album", title: "Her Loss", artist: "Drake & 21 Savage"))
        #expect(searchIsSureMatch(song, for: "walk"))
        #expect(searchIsSureMatch(song, for: "Walk by Griff"))
        #expect(searchIsSureMatch(song, for: "griff one foot"))
        // A word still being typed counts by its start.
        #expect(searchIsSureMatch(artist, for: "charl"))
        #expect(searchIsSureMatch(artist, for: "CHARLI  XCX"))
        #expect(searchIsSureMatch(duo, for: "acdc"))
        // A sign that stands for a letter reads as the letter.
        #expect(searchIsSureMatch(.artist(ArtistSummary(id: "pink", name: "P!nk")), for: "pink"))
        #expect(searchIsSureMatch(.artist(ArtistSummary(id: "asap", name: "A$AP Rocky")), for: "asap rocky"))
        #expect(searchIsSureMatch(.artist(ArtistSummary(id: "wham", name: "Wham!")), for: "wham"))
        #expect(searchIsSureMatch(album, for: "her loss drake and 21 savage"))
        // A word that is in none of its names: not a sure match.
        #expect(!searchIsSureMatch(song, for: "walk away"))
        #expect(!searchIsSureMatch(artist, for: "charli brat"))
        // Letters in the middle of a word are no match, and neither are the end of one and the start of the next.
        let remix = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "remix", title: "1999 (Alphalove remix)", artist: "Artist")))
        #expect(!searchIsSureMatch(remix, for: "halo"))
        #expect(!searchIsSureMatch(remix, for: "lover"))
        #expect(searchIsSureMatch(remix, for: "alphaloveremix"))
        // Japanese has no spaces between words, so any part of a title counts.
        let japanese = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "night", title: "夜に駆ける", artist: "YOASOBI")))
        #expect(searchIsSureMatch(japanese, for: "駆ける"))
        // A name without a letter in it.
        let signs = SearchHit.artist(ArtistSummary(id: "signs", name: "!!!"))
        #expect(!searchIsSureMatch(signs, for: "駆ける"))
        #expect(!searchIsSureMatch(signs, for: "halo"))
        // A line of lyrics brings up whatever shares a word with it.
        let housewife = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "housewife", title: "Housewife", artist: "Artist")))
        let line = "I just wanna make a lot of money be my own housewife"
        #expect(!searchIsSureMatch(housewife, for: line))
        #expect(searchTopResult(query: line, proposed: housewife, hits: [housewife]) == nil)
        // Only small joining words typed: they are the name.
        let the = SearchHit.artist(ArtistSummary(id: "the", name: "The The"))
        #expect(searchIsSureMatch(the, for: "the the"))
        #expect(searchIsSureMatch(song, for: "  "))
    }

    /// A line from a song's lyrics brought up a stranger's single titled with that very line.
    @Test func aTypedLineLeadsWithTheSongThatHoldsIt() {
        let line = "I just wanna make a lot of money be my own housewife"
        let titled = SearchHit.song(
            LibraryTrack(
                track: PlayableTrack(
                    id: "ext-deezer-song-1", title: "I Just Wanna Make a Lot of Money Be My Own Housewife",
                    artist: "Stranger")))
        let lyric = LyricSearchHit(
            itemId: "ext-deezer-song-2", title: "Housewife", artist: "Singer", album: nil, albumId: nil,
            isExternal: true,
            text: "I just wanna make a lot of money, be my own housewife", startMs: 61_000, endMs: nil, before: nil,
            after: nil, highlights: [], score: 1, source: .init(id: "lrclib", name: "LRCLIB")
        )
        #expect(searchIsSureMatch(titled, for: line))
        // The lyric answer is on its way: a long line shows no song from a service at the top yet.
        #expect(searchLead(query: line, top: titled, lyrics: [], awaitsLyrics: true) == nil)
        // It came: the song that holds the line leads, and the other stays among the songs.
        #expect(searchLead(query: line, top: titled, lyrics: [lyric], awaitsLyrics: false) == .lyric(lyric))
        // Many artists sing a song of that title: it is a name, whoever else has the words in a chorus.
        #expect(
            searchLead(query: line, top: titled, titleIsKnown: true, lyrics: [lyric], awaitsLyrics: false)
                == .result(titled))
        #expect(
            searchLead(query: line, top: titled, titleIsKnown: true, lyrics: [], awaitsLyrics: true) == .result(titled))
        // No song holds it: the name match stands.
        #expect(searchLead(query: line, top: titled, lyrics: [], awaitsLyrics: false) == .result(titled))
        // No sure name at all: the line's song leads, or nothing.
        #expect(searchLead(query: line, top: nil, lyrics: [lyric], awaitsLyrics: false) == .lyric(lyric))
        #expect(searchLead(query: line, top: nil, lyrics: [], awaitsLyrics: true) == nil)

        // The song named and the song that holds the line are one song: its own card stays.
        let same = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "ext-apple-song-9", title: "Housewife (Live)", artist: "singer")))
        #expect(
            searchLead(query: "be my own housewife", top: same, lyrics: [lyric], awaitsLyrics: false) == .result(same))
        // A song of the library, an artist or an album is shown at once and stays.
        let own = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "library-song", title: "Be My Own Housewife", artist: "Other")))
        let artist = SearchHit.artist(ArtistSummary(id: "artist", name: "Be My Own Housewife"))
        #expect(
            searchLead(query: "be my own housewife", top: own, lyrics: [lyric], awaitsLyrics: false) == .result(own))
        #expect(searchLead(query: line, top: artist, lyrics: [lyric], awaitsLyrics: true) == .result(artist))
        // A short search doesn't wait for the lyric answer.
        let short = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "ext-deezer-song-3", title: "Cruel Summer", artist: "Taylor Swift")))
        #expect(
            searchLead(query: "taylor swift cruel summer", top: short, lyrics: [], awaitsLyrics: true) == .result(short)
        )
    }

    private func match(
        _ title: String, by artist: String, id: String = "ext-upload-song-1", isExternal: Bool = true
    ) -> LyricSearchHit {
        LyricSearchHit(
            itemId: id, title: title, artist: artist, album: nil, albumId: nil, isExternal: isExternal,
            text: "And then we take the long way home", startMs: 67_000, endMs: nil, before: nil, after: nil,
            highlights: [], score: 1, source: .init(id: "lrclib", name: "LRCLIB"))
    }

    private func streamed(_ title: String, by artist: String, id: String) -> SearchHit {
        .song(LibraryTrack(track: PlayableTrack(id: id, title: title, artist: artist)))
    }

    /// The lyric answer can come before the server names its top result, and its card stood in that place for a
    /// second: a tap meant for the song searched for played another upload of it.
    @Test func aNameSearchKeepsItsTopFreeUntilTheServerNamesIt() {
        let query = "take the long way"
        let titled = match("Take the Long Way (feat. Guest)", by: "Singer")
        let released = streamed("Take the Long Way", by: "Singer, Guest", id: "ext-deezer-song-1")
        func lead(
            _ line: LyricSearchHit, top: SearchHit? = nil, known: Bool = false, hits: [SearchHit] = [],
            awaitsTop: Bool = true
        ) -> SearchLead? {
            searchLead(
                query: query, top: top, titleIsKnown: known, lyrics: [line], awaitsLyrics: false, hits: hits,
                awaitsTop: awaitsTop)
        }
        #expect(lead(titled, hits: [released]) == nil)
        // Named: the same song, whether its guest stands in the title or beside the artist.
        #expect(lead(titled, top: released, awaitsTop: false) == .result(released))
        // The search ended without a top result: the match is the answer.
        #expect(lead(titled, hits: [released], awaitsTop: false) == .lyric(titled))

        // A line out of a song called something else shows at once, as nothing will take its place. A single named
        // after the line changes nothing.
        let other = match("Home", by: "Singer")
        let single = SearchHit.album(AlbumSummary(id: "ext-deezer-album-1", title: "Take The Long Way", artist: "X"))
        #expect(lead(other) == .lyric(other))
        #expect(lead(other, hits: [streamed("Take the Long Way", by: "X", id: "ext-1"), single]) == .lyric(other))
        // An album, an artist or a song of the library called that, or a title many sing, may still come up.
        #expect(lead(other, hits: [single]) == nil)
        #expect(lead(other, hits: [.artist(ArtistSummary(id: "artist", name: "Take the Long Way"))]) == nil)
        #expect(lead(other, hits: [streamed("Take the Long Way", by: "X", id: "library")]) == nil)
        #expect(lead(other, known: true) == nil)
    }

    /// A streamed song's lyrics are kept with the copy that was played, which can be anybody's upload.
    @Test func aLyricMatchPlaysTheVersionTheSearchFound() {
        let line = match("Take the Long Way (feat. Guest)", by: "Singer")
        let released = streamed("Take the Long Way", by: "Singer, Guest", id: "ext-deezer-song-1")
        let live = streamed("Take the Long Way (Live)", by: "Singer", id: "ext-deezer-song-2")
        let cover = streamed("Take the Long Way", by: "Somebody Else", id: "ext-deezer-song-3")
        #expect(searchVersion(of: line, top: released, hits: [cover])?.id == "ext-deezer-song-1")
        #expect(searchVersion(of: line, top: nil, hits: [cover, live, released])?.id == "ext-deezer-song-1")
        // Another artist's song or a live version isn't this one.
        #expect(searchVersion(of: line, top: cover, hits: [live]) == nil)
        #expect(
            searchVersion(of: match("Take the Long Way feat. Guest (Live)", by: "Singer"), top: released, hits: [live])?
                .id == "ext-deezer-song-2")
        // The match is what the search puts first, or the listener's own file: it plays itself.
        let first = streamed("Take the Long Way", by: "Singer", id: line.itemId)
        #expect(searchVersion(of: line, top: nil, hits: [first, released]) == nil)
        let own = match("Take the Long Way", by: "Singer", id: "library", isExternal: false)
        #expect(searchVersion(of: own, top: released, hits: []) == nil)
    }

    @Test func aTitleManyArtistsSingIsKnown() {
        func songs(_ count: Int, by artist: (Int) -> String) -> [SearchHit] {
            (0..<count).map { index in
                let title = index.isMultiple(of: 2) ? "Take the Lead" : "Take the Lead (Acoustic)"
                return .song(
                    LibraryTrack(track: PlayableTrack(id: "ext-\(index)", title: title, artist: artist(index))))
            }
        }
        let covers = songs(12) { "Singer \($0)" }
        #expect(searchTitleIsKnown(query: "take the lead", hits: covers))
        #expect(!searchTitleIsKnown(query: "take the lead", hits: Array(covers.prefix(5))))
        #expect(!searchTitleIsKnown(query: "take the lead now", hits: covers))
        // One artist's many versions say nothing.
        #expect(!searchTitleIsKnown(query: "take the lead", hits: songs(12) { _ in "Singer" }))
    }

    @Test func sectionsUseFixedOrderAndKeepRankedOrderWithinEachKind() {
        let songFirst = song("song-first")
        let songSecond = song("song-second")
        let albumFirst = album("album-first")
        let albumSecond = album("album-second")
        let artistFirst = artist("artist-first")
        let artistSecond = artist("artist-second")

        let sections = searchAllSections(
            top: nil,
            hits: [
                artistFirst, albumFirst, songFirst, artistSecond, songSecond, albumSecond,
            ])

        #expect(
            sections == [
                SearchSection(kind: .songs, hits: [songFirst, songSecond]),
                SearchSection(kind: .albums, hits: [albumFirst, albumSecond]),
                SearchSection(kind: .artists, hits: [artistFirst, artistSecond]),
            ])
    }

    @Test func emptySectionsAreOmittedAndPlaylistsAreIgnored() {
        let playlist = SearchHit.playlist(
            PlaylistSummary(id: "playlist", name: "Playlist", songCount: 1, duration: 180))
        let onlyAlbum = album("album")

        #expect(searchAllSections(top: nil, hits: []).isEmpty)
        #expect(searchAllSections(top: nil, hits: [playlist]).isEmpty)
        #expect(
            searchAllSections(top: nil, hits: [playlist, onlyAlbum]) == [
                SearchSection(kind: .albums, hits: [onlyAlbum])
            ])
    }

    @Test func topSongIsExcludedByIDWithoutRemovingOtherKindsWithTheSameRawID() {
        let matchedSong = song("shared")
        let sameIDAlbum = album("shared")
        let sameIDArtist = artist("shared")
        let top = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "shared", title: "Updated title", artist: "Artist")))

        #expect(
            searchAllSections(top: top, hits: [matchedSong, sameIDAlbum, sameIDArtist]) == [
                SearchSection(kind: .albums, hits: [sameIDAlbum]),
                SearchSection(kind: .artists, hits: [sameIDArtist]),
            ])
    }

    @Test func topAlbumIsExcludedByID() {
        let matchedAlbum = album("album")
        let otherAlbum = album("other-album")
        let top = SearchHit.album(AlbumSummary(id: "album", title: "Updated title", artist: "Artist"))

        #expect(
            searchAllSections(top: top, hits: [matchedAlbum, otherAlbum, matchedAlbum]) == [
                SearchSection(kind: .albums, hits: [otherAlbum])
            ])
    }

    @Test func topArtistIsExcludedByID() {
        let matchedArtist = artist("artist")
        let otherArtist = artist("other-artist")
        let top = SearchHit.artist(ArtistSummary(id: "artist", name: "Updated name"))

        #expect(
            searchAllSections(top: top, hits: [matchedArtist, otherArtist, matchedArtist]) == [
                SearchSection(kind: .artists, hits: [otherArtist])
            ])
    }

    @Test func songsAreLimitedToFourAfterExcludingTheTopResult() {
        let songs = (0..<7).map { song("song-\($0)") }

        #expect(
            searchAllSections(top: songs[0], hits: songs) == [
                SearchSection(kind: .songs, hits: Array(songs[1...4]))
            ])
        #expect(
            searchAllSections(top: nil, hits: songs) == [
                SearchSection(kind: .songs, hits: Array(songs.prefix(4)))
            ])
    }

    private func song(_ id: String) -> SearchHit {
        .song(LibraryTrack(track: PlayableTrack(id: id, title: id, artist: "Artist")))
    }

    private func album(_ id: String) -> SearchHit {
        .album(AlbumSummary(id: id, title: id, artist: "Artist"))
    }

    private func artist(_ id: String) -> SearchHit {
        .artist(ArtistSummary(id: id, name: id))
    }
}

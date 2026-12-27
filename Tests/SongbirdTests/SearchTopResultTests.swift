import SongbirdModels
import Testing

@testable import Songbird

struct SearchTopResultTests {
    @Test func aStrangerNamedLikeASongGivesWayToTheSong() {
        // The server proposes any artist called what was typed; none of the songs found are theirs.
        let stranger = artist("Paper Lanterns", id: "ext-stranger")
        let song = song("Paper Lanterns", by: "The Tin Orchard", id: "ext-song")
        let hits = [song, self.song("Paper Lanterns", by: "Cover Club", id: "ext-cover"), stranger]
        #expect(top("paper lanterns", stranger, hits, on: [stranger: 8, song: 3]) == song)
    }

    @Test func anArtistMostOfTheSongsAreByStays() {
        let known = artist("Paper Lanterns", id: "ext-known")
        let songs = (0..<6).map { song("Song \($0)", by: "Paper Lanterns", id: "ext-\($0)") }
        let titled = song("Paper Lanterns", by: "Somebody", id: "ext-titled")
        #expect(top("paper lanterns", known, songs + [titled, known]) == known)
        // Also when the server proposed something else.
        let partial = artist("Queen Paper Lanterns", id: "own")
        #expect(top("paper lanterns", partial, songs + [titled, partial, known]) == known)
    }

    @Test func theListenersOwnComesFirst() {
        let ownArtist = artist("Harbor", id: "own-artist")
        let ownSong = song("Harbor", by: "Somebody", id: "own-song")
        let ownAlbum = album("Harbor", by: "The Tin Orchard", id: "own-album", songs: 12)
        let other = song("Harbor", by: "Elsewhere", id: "ext-song")
        let stranger = artist("Harbor", id: "ext-stranger")
        #expect(top("harbor", stranger, [other, ownSong, ownAlbum, stranger, ownArtist]) == ownArtist)
        #expect(top("harbor", stranger, [other, ownSong, ownAlbum, stranger]) == ownSong)
        #expect(top("harbor", stranger, [other, ownAlbum, stranger]) == ownAlbum)
        // An artist whose name isn't typed to its end yet.
        let typing = artist("Harbor Lights", id: "own-typing")
        #expect(top("harbor li", typing, [song("Harbor Li", by: "Elsewhere", id: "ext-li"), typing]) == typing)
    }

    @Test func theListenersCopyStandsForTheServices() {
        let own = album("Blue Rooms", by: "The Tin Orchard", id: "own", songs: 2)
        let service = album("Blue Rooms (Explicit)", by: "The Tin Orchard", id: "ext-album", songs: 14)
        #expect(top("blue rooms tin orchard", service, [service, own], on: [service: 8]) == own)
        let live = album("Blue Rooms (Live)", by: "The Tin Orchard", id: "own-live", songs: 14)
        #expect(top("blue rooms tin orchard", service, [service, live], on: [service: 8]) == service)
        let others = album("Blue Rooms", by: "Somebody", id: "own-other", songs: 10)
        #expect(top("blue rooms tin orchard", service, [service, others], on: [service: 8]) == service)
    }

    @Test func ownPartialTitleGivesWayToTheExactTitle() {
        let partial = song("Heavenly Harbor", by: "Somebody", id: "own")
        let exact = song("Heaven", by: "The Tin Orchard", id: "ext-exact")
        #expect(top("heaven", partial, [exact, partial], on: [exact: 2]) == exact)
        #expect(top("heaven", partial, [partial]) == partial)
    }

    @Test func aKnownAlbumWinsOverASongThatSharesItsTitle() {
        let song = song("Blue Rooms", by: "Somebody", id: "ext-song")
        let known = album("Blue Rooms", by: "The Tin Orchard", id: "ext-album", songs: 12)
        let deluxe = album("Blue Rooms (Deluxe)", by: "The Tin Orchard", id: "ext-deluxe", songs: 18)
        #expect(top("blue rooms", nil, [song, known, deluxe], on: [song: 3, known: 6]) == known)
        // One album by an artist who is nowhere else in the answer is as unknown as the song's.
        #expect(top("blue rooms", nil, [song, known], on: [song: 3, known: 6]) == song)
        // A single is named after its song.
        let single = album("Blue Rooms", by: "The Tin Orchard", id: "ext-single", songs: 1)
        #expect(top("blue rooms", nil, [song, single, deluxe], on: [song: 3, single: 6]) == song)
        // The song's own artist has the album too: the song is what was typed.
        let theirs = album("Blue Rooms", by: "Somebody", id: "ext-theirs", songs: 10)
        #expect(top("blue rooms", nil, [song, theirs, known, deluxe], on: [song: 3, known: 6]) == song)
    }

    @Test func anArticleDoesNotHideAnArtist() {
        let band = artist("The Tin Orchards", id: "own")
        let selfTitled = album("The Tin Orchards", by: "The Tin Orchards", id: "own-album", songs: 12)
        #expect(top("tin orchards", selfTitled, [selfTitled, band]) == band)
    }

    @Test func anArticleDoesNotHideAnAlbum() {
        let known = album("The Far Side of the Hill (Remastered)", by: "The Tin Orchard", id: "ext-album", songs: 10)
        let other = song("Money Trees", by: "The Tin Orchard", id: "ext-other")
        let song = song("Far Side of the Hill", by: "Somebody", id: "ext-song")
        #expect(top("far side of the hill", nil, [song, other, known], on: [song: 2, known: 5]) == known)
    }

    @Test func titleAndArtistTypedTogetherKeepTheServersSong() {
        let meant = song("Thunderclap", by: "AB/CD", id: "ext-meant")
        let junk = song("Thunderclap ABCD", by: "Uploader", id: "ext-junk")
        #expect(top("abcd thunderclap", meant, [junk, meant], on: [junk: 2, meant: 2]) == meant)
        #expect(top("thunderclap abcd", meant, [junk, meant], on: [junk: 2, meant: 2]) == meant)
    }

    @Test func aLeakOrAnImitationDoesNotStandForTheSong() {
        let leak = song("Peaches [V1] [OG File]", by: "Daniel Ray", id: "ext-leak")
        let meant = song("Peaches", by: "Justin Vale, Daniel Ray", id: "ext-meant")
        let karaoke = song("Peaches (In the Style of Daniel Ray)", by: "Party Band", id: "ext-karaoke")
        #expect(
            top("peaches daniel ray", leak, [leak, karaoke, meant], on: [karaoke: 8, meant: 5]) == meant)
        // The whole album rather than somebody's leak of it.
        let early = song("Peaches [Early Version]", by: "Daniel Ray", id: "ext-early")
        let whole = album("Peaches (Explicit)", by: "Daniel Ray", id: "ext-whole", songs: 14)
        #expect(top("peaches daniel ray", early, [early, whole], on: [whole: 8]) == whole)
    }

    @Test func aGuestOrAVersionTypedBesideTheTitleFindsIt() {
        let guest = song("Bad Weather (with Justin Vale)", by: "Billie Dane", id: "ext-guest")
        let plain = song("Bad Weather", by: "Billie Dane", id: "ext-plain")
        let live = song("Bad Weather (Live)", by: "Billie Dane", id: "ext-live")
        let hits = [live, plain, guest]
        let services = [live: 4, plain: 8, guest: 6]
        #expect(top("bad weather justin vale", nil, hits, on: services) == guest)
        #expect(top("bad weather billie dane", nil, hits, on: services) == plain)
        #expect(top("bad weather live billie dane", nil, hits, on: services) == live)
        // A single is named after its song.
        let single = album("Bad Weather", by: "Billie Dane", id: "ext-single", songs: 1)
        #expect(top("bad weather billie dane", nil, hits + [single], on: [plain: 5, single: 9]) == plain)
    }

    @Test func aNameSpelledNearlyAsTypedLeads() {
        let meant = artist("Olive Rodriguez", id: "ext-meant")
        let songs = (0..<4).map { song("Song \($0)", by: "Olive Rodriguez", id: "ext-\($0)") }
        #expect(top("olive rodrgiuez", nil, songs + [meant]) == meant)
        #expect(top("someone else entirely", nil, songs + [meant]) == nil)
        // An upload titled with the same slip doesn't lead over an artist who is everywhere.
        let upload = song("Olive Rodrgiuez", by: "Uploader", id: "ext-upload")
        #expect(top("olive rodrgiuez", upload, [upload, meant], on: [meant: 6]) == meant)
        // Nor does somebody who took the misspelled name, on far fewer services.
        let lookalike = artist("Olive Rodrgiuez", id: "ext-lookalike")
        #expect(top("olive rodrgiuez", lookalike, [upload, lookalike, meant], on: [meant: 9, lookalike: 4]) == meant)
        // Unless most of the songs found are theirs: then it is their name.
        let theirs = (0..<4).map { song("Tune \($0)", by: "Olive Rodrgiuez", id: "ext-theirs-\($0)") }
        #expect(top("olive rodrgiuez", lookalike, theirs + [lookalike, meant], on: [meant: 9]) == lookalike)
        // An album named after them with a number is the album.
        let numbered = album("Olive Rodriguez IV", by: "Olive Rodriguez", id: "ext-iv", songs: 8)
        #expect(top("olive rodriguez iv", nil, [numbered, meant], on: [meant: 9, numbered: 5]) == numbered)
        // Short names are too close to each other.
        #expect(top("muse", nil, [artist("Mute", id: "ext-mute")], on: [:]) == nil)
    }

    @Test func aMisspelledWordStillFindsTheSong() {
        let meant = song("Take Me to Church", by: "Hollis", id: "ext-meant")
        #expect(top("hollis take me to chruch", meant, [meant]) == meant)
        #expect(top("hollis take me to dinner", meant, [meant]) == nil)
    }

    @Test func aProposedNameThatIsOnlyAPartOfWhatWasTypedGivesWay() {
        let part = artist("Sig", id: "ext-part")
        let meant = song("Hoppla", by: "Sigrun Rosa", id: "ext-meant")
        #expect(top("sigrun rosa hoppla", part, [meant, part]) == meant)
    }

    @Test func anotherVersionStandsBehindTheSongItself() {
        let live = song("Harbor (Live)", by: "Somebody", id: "ext-live")
        let laterEdition = song("Harbor (2013 Remaster)", by: "Somebody", id: "ext-later")
        let cover = song("Harbor", by: "Cover Club", id: "ext-cover")
        #expect(top("harbor", nil, [live, cover], on: [live: 3, cover: 3]) == cover)
        #expect(top("harbor", nil, [laterEdition, cover], on: [laterEdition: 3, cover: 3]) == laterEdition)
    }

    @Test func aTitleManyArtistsSingIsKnown() {
        let covers = (0..<12).map { song("Take the Lead", by: "Singer \($0)", id: "ext-\($0)") }
        #expect(searchTitleIsKnown(query: "take the lead", hits: covers))
        #expect(!searchTitleIsKnown(query: "take the lead", hits: Array(covers.prefix(5))))
        #expect(!searchTitleIsKnown(query: "take the", hits: covers))
        // One artist's many versions say nothing.
        let versions = (0..<12).map { song("Take the Lead", by: "Singer", id: "ext-\($0)") }
        #expect(!searchTitleIsKnown(query: "take the lead", hits: versions))
    }

    private func top(
        _ query: String, _ proposed: SearchHit?, _ hits: [SearchHit], on services: [SearchHit: Int] = [:]
    ) -> SearchHit? {
        let sources = Dictionary(
            uniqueKeysWithValues: services.map { hit, count in
                (
                    hit.id,
                    SearchResultSource(id: "one", alsoOn: (1..<count).map { SearchResultSource(id: "other-\($0)") })
                )
            })
        return searchTopResult(query: query, proposed: proposed, hits: hits, sources: sources)
    }

    private func song(_ title: String, by artist: String, id: String) -> SearchHit {
        .song(LibraryTrack(track: PlayableTrack(id: id, title: title, artist: artist)))
    }

    private func album(_ title: String, by artist: String, id: String, songs: Int) -> SearchHit {
        .album(AlbumSummary(id: id, title: title, artist: artist, songCount: songs))
    }

    private func artist(_ name: String, id: String) -> SearchHit {
        .artist(ArtistSummary(id: id, name: name))
    }
}

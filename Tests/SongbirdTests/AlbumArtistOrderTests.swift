import Foundation
import SongbirdModels
import Testing

struct AlbumArtistOrderTests {
    /// Jellyfin files an album with two album artists under one the row doesn't name: Her Loss shows Drake and came
    /// back beside 21 Savage. Ordered by the artist shown, it sits with Drake's, and each artist's albums keep the
    /// order the server gave them.
    @Test func anAlbumSitsWithTheArtistItShows() {
        let server = [
            album("1", "Issa Album", "21 Savage"),
            album("2", "Her Loss", "Drake"),
            album("3", "Savage Mode II", "21 Savage"),
            album("4", "After Hours", "The Weeknd"),
            album("5", "Views", "Drake"),
            album("6", "Brat", "charli xcx"),
            album("7", "Take Care", "Drake"),
            album("8", "Carte Blanche", "Élodie"),
        ]

        let ordered = AlbumArtistOrder.sorted(server)

        #expect(
            ordered.map(\.title) == [
                "Issa Album", "Savage Mode II", "Brat", "Her Loss", "Views", "Take Care", "Carte Blanche",
                "After Hours",
            ])
        #expect(AlbumArtistOrder.sorted([]).isEmpty)
    }

    private func album(_ id: String, _ title: String, _ artist: String) -> AlbumSummary {
        AlbumSummary(id: id, title: title, artist: artist)
    }
}

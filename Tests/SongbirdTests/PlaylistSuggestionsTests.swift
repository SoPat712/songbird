import SongbirdModels
import Foundation
import ServerKit
import Testing

struct PlaylistSuggestionsTests {
    @Test func renamedPlaylistUsesFreshNameAndKeepsCachedPosition() {
        let cached = [playlist("second", "Old name"), playlist("first", "First")]
        let available = [playlist("first", "First"), playlist("second", "Night drives"), playlist("third", "Third")]
        let suggestions = PlaylistSuggestions.ordered(available, cachedIDs: cached.map(\.id))

        #expect(suggestions.map(\.id) == ["second", "first", "third"])
        #expect(suggestions.filter { $0.name.localizedStandardContains("Night") }.map(\.id) == ["second"])
        #expect(!suggestions.contains { $0.name == "Old name" })
    }

    @Test func deletedAndDuplicateCachedPlaylistsAreRemoved() {
        let suggestions = PlaylistSuggestions.ordered(
            [playlist("first", "First"), playlist("second", "Second")],
            cachedIDs: ["deleted", "second", "second"]
        )
        #expect(suggestions.map(\.id) == ["second", "first"])
    }

    private func playlist(_ id: String, _ name: String) -> PlaylistSummary {
        PlaylistSummary(id: id, name: name, songCount: 1, duration: 60)
    }
}

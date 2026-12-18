import Foundation
import SongbirdModels
import Testing

struct StoredMixSnapshotTests {
    @Test(arguments: ["", #", "section":null, "source":null, "sourcePlaylistId":null"#])
    func olderMixSnapshotsRestoreWithoutServiceFields(fields: String) throws {
        let json = #"""
            {"id":"discover", "kind":"discover-weekly", "name":"Discover Weekly", "description":"Fresh finds",
             "state":"ready", "itemCount":30, "duration":7200, "inApps":true\#(fields)}
            """#
        let snapshot = try JSONDecoder().decode(CachedStoredMixSummary.self, from: Data(json.utf8))
        let restored = AllstarrMix(snapshot: snapshot)

        #expect(restored.id == "discover")
        #expect(restored.state == .ready)
        #expect(restored.itemCount == 30)
        #expect(restored.duration == 7_200)
        #expect(restored.inApps)
        #expect(restored.section == nil)
        #expect(restored.source == nil)
        #expect(restored.sourcePlaylistId == nil)
        #expect(!ForYouStoredMix(summary: restored, coverURL: nil).isFromYourServices)
    }

    @Test func serviceFeedSnapshotPreservesItsSectionAndSource() throws {
        let summary = AllstarrMix(
            id: "chart", kind: "external", name: "Top 50", description: "", state: .ready,
            itemCount: 0, duration: 0, updatedAt: nil, coverURL: nil, inApps: true, playlistId: "synced-chart",
            section: "yourServices", source: "spotify", sourcePlaylistId: "chart-50"
        )
        let data = try JSONEncoder().encode(summary.snapshot)
        let snapshot = try JSONDecoder().decode(CachedStoredMixSummary.self, from: data)

        #expect(AllstarrMix(snapshot: snapshot) == summary)
    }
}

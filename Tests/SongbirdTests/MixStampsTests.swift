import Foundation
import SongbirdModels
import Testing

struct MixStampsTests {
    private let cover = URL(string: "https://music.example/allstarr/v1/mixes/mix-1/cover?v=3")!
    private let now = Date(timeIntervalSince1970: 1_795_000_000)

    @Test func aMixIsReadAgainWhenItsTimeOrItsCoverChanges() {
        let saved = MixStamps.stamp(mix(updatedAt: now, coverURL: cover), now: now)
        #expect(saved == MixStamps.stamp(mix(updatedAt: now, coverURL: cover), now: now.addingTimeInterval(200_000)))
        #expect(saved != MixStamps.stamp(mix(updatedAt: now.addingTimeInterval(3_600), coverURL: cover), now: now))
        let newCover = URL(string: "https://music.example/allstarr/v1/mixes/mix-1/cover?v=4")!
        #expect(saved != MixStamps.stamp(mix(updatedAt: now, coverURL: newCover), now: now))
    }

    @Test func aMixWithNoTimeAndNoCoverIsReadAgainEachDay() {
        let bare = mix(updatedAt: nil, coverURL: nil)
        #expect(MixStamps.stamp(bare, now: now) == MixStamps.stamp(bare, now: now.addingTimeInterval(60)))
        #expect(MixStamps.stamp(bare, now: now) != MixStamps.stamp(bare, now: now.addingTimeInterval(90_000)))
    }

    @Test func onlyReadyMixesOfAllstarrsOwnThatChangedAreDue() {
        let saved = mix(id: "saved", updatedAt: now, coverURL: cover)
        let changed = mix(id: "changed", updatedAt: now, coverURL: cover)
        let fresh = mix(id: "fresh", updatedAt: now, coverURL: cover)
        let building = mix(id: "building", state: .building, updatedAt: now, coverURL: cover)
        let feed = mix(id: "feed", section: "yourServices", updatedAt: now, coverURL: cover)
        let stamps = [
            "saved": MixStamps.stamp(saved, now: now),
            "changed": MixStamps.stamp(
                mix(id: "changed", updatedAt: now.addingTimeInterval(-86_400), coverURL: cover), now: now),
        ]
        let due = MixStamps.due([saved, changed, fresh, building, feed], stamps: stamps, now: now)
        #expect(due.map(\.id) == ["changed", "fresh"])
    }

    private func mix(
        id: String = "mix-1", state: AllstarrMix.State = .ready, section: String? = "madeForYou",
        updatedAt: Date?, coverURL: URL?
    ) -> ForYouStoredMix {
        ForYouStoredMix(
            summary: AllstarrMix(
                id: id, kind: "daily-1", name: "Daily Mix 1", description: "", state: state, itemCount: 30,
                duration: 6_000, updatedAt: updatedAt, coverURL: coverURL, inApps: true, playlistId: nil,
                section: section
            ),
            coverURL: coverURL
        )
    }
}

import Foundation
import Testing

struct HomeArrangementTests {
    private let all = Set(HomeLoadingSection.allCases)

    @Test func anUnarrangedHomeHasTheNormalOrder() {
        #expect(HomeArrangement.normal.shown(of: all) == HomeLoadingSection.allCases)
    }

    @Test func aSectionFromALaterVersionStandsAfterTheOneItNormallyFollows() {
        // Saved before Play now and New releases were there, with Recently played moved to the top.
        let saved = HomeArrangement(
            order: ["recentlyPlayed", "mixes", "jumpBackIn", "recentlyAdded", "mostPlayed"], hidden: [])
        #expect(
            saved.shown(of: all) == [
                .recentlyPlayed, .releases, .mixes, .playNow, .jumpBackIn, .recentlyAdded, .mostPlayed,
            ])
    }

    @Test func aNewFirstSectionGoesToTheTop() {
        let saved = HomeArrangement(
            order: ["mostPlayed", "playNow", "jumpBackIn", "recentlyPlayed", "releases", "recentlyAdded"], hidden: [])
        #expect(saved.shown(of: all).first == .mixes)
    }

    @Test func aSectionThisVersionDoesntKnowKeepsItsPlaceUnseen() throws {
        var saved = HomeArrangement(order: ["podcasts", "playNow", "mixes"], hidden: ["podcasts"])
        #expect(!saved.sections(of: all).map(\.rawValue).contains("podcasts"))

        saved.move(of: all, from: IndexSet(integer: 0), to: 2)
        let reloaded = try JSONDecoder().decode(HomeArrangement.self, from: JSONEncoder().encode(saved))
        #expect(reloaded == saved)
        #expect(reloaded.order.first == "podcasts")
        #expect(reloaded.hidden == ["podcasts"])
    }

    @Test func sectionsTheServerDoesntHaveAreNotListedAndStayWhereTheyAre() {
        let plain = all.subtracting([.mixes, .releases])
        var arrangement = HomeArrangement.normal
        #expect(
            arrangement.sections(of: plain) == [.playNow, .jumpBackIn, .recentlyPlayed, .recentlyAdded, .mostPlayed])

        // Most played to the top of the five that are listed.
        arrangement.move(of: plain, from: IndexSet(integer: 4), to: 0)
        #expect(arrangement.sections(of: plain).first == .mostPlayed)
        #expect(
            arrangement.sections(of: all) == [
                .mixes, .mostPlayed, .playNow, .jumpBackIn, .releases, .recentlyPlayed, .recentlyAdded,
            ])
    }

    @Test func aHiddenSectionStaysInTheListAndComesBackInItsPlace() {
        var arrangement = HomeArrangement.normal
        arrangement.setShown(.jumpBackIn, false)
        #expect(!arrangement.shown(of: all).contains(.jumpBackIn))
        #expect(arrangement.sections(of: all) == HomeLoadingSection.allCases)
        arrangement.setShown(.jumpBackIn, true)
        #expect(arrangement == .normal)
    }

    @Test func aNameSavedTwiceCountsOnce() {
        let saved = HomeArrangement(order: ["playNow", "mixes", "playNow"], hidden: [])
        #expect(saved.sections(of: all).filter { $0 == .playNow }.count == 1)
    }

    @MainActor
    @Test func eachAccountKeepsItsOwnAndResetLeavesNothingSaved() throws {
        let suite = "home-arrangement-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (first, second) = (UUID(), UUID())
        var arrangement = HomeArrangement.normal
        arrangement.setShown(.mostPlayed, false)

        HomeArrangements(defaults: defaults).save(arrangement, for: first)

        let reopened = HomeArrangements(defaults: defaults)
        #expect(reopened.arrangement(for: first) == arrangement)
        #expect(reopened.arrangement(for: second) == .normal)
        reopened.save(.normal, for: first)
        #expect(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
    }
}

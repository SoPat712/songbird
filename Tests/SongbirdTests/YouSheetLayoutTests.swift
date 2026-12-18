import Foundation
import SongbirdModels
import Testing

struct YouSheetLayoutTests {
    @Test func statusFollowsTheServerCheck() {
        #expect(AccountConnectionStatus(offlineMode: false, reachability: .reachable) == .online)
        #expect(AccountConnectionStatus(offlineMode: false, reachability: .unreachable) == .unreachable)
        #expect(AccountConnectionStatus(offlineMode: false, reachability: .unknown) == .checking)
        #expect(AccountConnectionStatus(offlineMode: false, reachability: .checking) == .checking)
    }

    @Test func offlineModeWinsOverAnyServerCheck() {
        for phase in [ServerReachability.unknown, .checking, .reachable, .unreachable] {
            #expect(AccountConnectionStatus(offlineMode: true, reachability: phase) == .offlineMode)
        }
    }

    @Test func recheckKeepsTheLastResult() {
        #expect(AccountConnectionStatus.shownReachability(.checking, previous: .reachable) == .reachable)
        #expect(AccountConnectionStatus.shownReachability(.checking, previous: .unreachable) == .unreachable)
        #expect(AccountConnectionStatus.shownReachability(.checking, previous: .unknown) == .unknown)
        #expect(AccountConnectionStatus.shownReachability(.unreachable, previous: .reachable) == .unreachable)
        // A new connection starts over instead of showing the previous account's result.
        #expect(AccountConnectionStatus.shownReachability(.unknown, previous: .reachable) == .unknown)
    }

    @Test func statusTitles() {
        #expect(AccountConnectionStatus.online.title == "Online")
        #expect(AccountConnectionStatus.offlineMode.title == "Offline mode")
        #expect(AccountConnectionStatus.unreachable.title == "Can't reach server")
        #expect(AccountConnectionStatus.checking.title == "Checking…")
    }

    @Test func allstarrGetsYourMusicAndPlainJellyfinScrobblesUnderPlayback() {
        let allstarr = YouSheetSections(isAllstarr: true, supportsReleases: true)
        #expect(allstarr.showsYourMusic)
        #expect(allstarr.showsFollowing)
        #expect(!allstarr.showsScrobblingInPlayback)

        let plain = YouSheetSections(isAllstarr: false, supportsReleases: false)
        #expect(!plain.showsYourMusic)
        #expect(!plain.showsFollowing)
        #expect(plain.showsScrobblingInPlayback)
    }

    @Test func followingNeedsReleasesFromAllstarr() {
        #expect(!YouSheetSections(isAllstarr: true, supportsReleases: false).showsFollowing)
        #expect(YouSheetSections(isAllstarr: true, supportsReleases: false).showsYourMusic)
        // A stale capability on a plain server never shows allstarr's rows.
        #expect(!YouSheetSections(isAllstarr: false, supportsReleases: true).showsFollowing)
    }

    @Test func libraryRequestsNeedLibraryAdditionsFromAllstarr() {
        #expect(
            YouSheetSections(isAllstarr: true, supportsReleases: false, supportsLibraryAdditions: true)
                .showsLibraryRequests)
        #expect(!YouSheetSections(isAllstarr: true, supportsReleases: true).showsLibraryRequests)
        #expect(
            !YouSheetSections(isAllstarr: false, supportsReleases: false, supportsLibraryAdditions: true)
                .showsLibraryRequests)
    }

    @Test func listeningRowsNeedAllstarrAndTheirFeature() {
        let both = YouSheetSections(isAllstarr: true, supportsReleases: false, supportsStats: true, supportsTaste: true)
        #expect(both.showsListening)
        #expect(both.showsTaste)
        let statsOnly = YouSheetSections(isAllstarr: true, supportsReleases: true, supportsStats: true)
        #expect(statsOnly.showsListening)
        #expect(!statsOnly.showsTaste)
        #expect(!YouSheetSections(isAllstarr: true, supportsReleases: true).showsListening)
        let plain = YouSheetSections(
            isAllstarr: false, supportsReleases: false, supportsStats: true, supportsTaste: true)
        #expect(!plain.showsListening)
        #expect(!plain.showsTaste)
    }
}

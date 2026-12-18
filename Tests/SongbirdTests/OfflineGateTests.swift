import Foundation
import Testing

@testable import SongbirdModels

/// The rule the app's network gate goes by, on a value of its own: the gate itself is one for the whole process,
/// and closing it here would refuse the requests of every test running beside this one. That a closed gate sends
/// nothing is measured in the simulator, through a relay that counts the bytes.
struct OfflineGateTests {
    @Test func theGateClosesOnlyForTheCurrentAccountInOfflineMode() {
        let mine = UUID()
        let other = UUID()
        var state = OfflineGate.State()
        #expect(!state.isClosed)

        let turnedOn = state.setOfflineMode(true, for: mine)
        #expect(turnedOn)
        // Signed out, nothing is refused.
        #expect(!state.isClosed)

        state.account = other
        #expect(!state.isClosed)

        state.account = mine
        #expect(state.isClosed)
        // Saying the same again changes nothing worth saving.
        let saidAgain = state.setOfflineMode(true, for: mine)
        #expect(!saidAgain)

        let turnedOff = state.setOfflineMode(false, for: mine)
        #expect(turnedOff)
        #expect(!state.isClosed)
    }

    @Test func aSignInScreenOpensTheGateWhileItShows() {
        let mine = UUID()
        var state = OfflineGate.State(account: mine, offlineAccounts: [mine])
        #expect(state.isClosed)

        state.signIns += 1
        #expect(!state.isClosed)

        state.signIns -= 1
        #expect(state.isClosed)
    }

    @Test func aGatedSessionAsksTheGateFirstAndKeepsItsOtherProtocols() throws {
        let configuration = URLSessionConfiguration.ephemeral
        let before = configuration.protocolClasses?.count ?? 0
        let gated = configuration.gatedByOfflineMode()
        let first = try #require(gated.protocolClasses?.first)

        #expect(ObjectIdentifier(first) == ObjectIdentifier(OfflineGateProtocol.self))
        #expect(gated.protocolClasses?.count == before + 1)
        // The configuration it was made from is left as it was, and gating twice adds the gate once.
        #expect((configuration.protocolClasses?.count ?? 0) == before)
        #expect(gated.gatedByOfflineMode().protocolClasses?.count == before + 1)
    }

    @Test func theGateLeavesEverythingButWebRequestsAlone() throws {
        let file = try #require(URL(string: "file:///tmp/song.flac"))
        #expect(!OfflineGateProtocol.canInit(with: URLRequest(url: file)))
    }
}

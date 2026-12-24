import Foundation
import ServerKit
import SongbirdModels
import Testing

@testable import Player

@Suite(.patientLimit)
struct ScrobblingSignOutTests {
    private let folder = URL.temporaryDirectory.appending(path: "scrobbling-\(UUID().uuidString)")
    private var queueURL: URL { folder.appending(path: "pending.json") }
    private let tokens = InMemoryTokenStore()

    private func delivery() -> ScrobblingDelivery {
        ScrobblingDelivery(queueURL: queueURL, store: { [tokens] _ in tokens })
    }

    private func signIn(_ accountID: UUID) throws {
        let credential = #"{"id":"\#(UUID().uuidString)","username":"listener","token":"example"}"#
        try tokens.setToken(credential, for: accountID)
    }

    private func listen(_ title: String) -> ScrobblingListen {
        ScrobblingListen(
            id: UUID(), track: PlayableTrack(id: title, title: title, artist: "Artist", duration: 180), startedAt: .now)
    }

    @Test func signingOutTakesTheSignInAndTheUnsentListens() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let leaving = UUID()
        let staying = UUID()
        try signIn(leaving)
        try signIn(staying)
        let delivery = delivery()
        // No account is active, so nothing is sent.
        try await delivery.enqueue(listen("Leaves"), accountID: leaving, services: [.listenBrainz])
        try await delivery.enqueue(listen("Stays"), accountID: staying, services: [.listenBrainz])

        try await delivery.disconnect(.listenBrainz, accountID: leaving)
        #expect(try tokens.token(for: leaving) == nil)
        #expect(try await delivery.usernames(accountID: staying) == [.listenBrainz: "listener"])
        let saved = try String(contentsOf: queueURL, encoding: .utf8)
        #expect(!saved.contains("Leaves"))
        #expect(saved.contains("Stays"))
    }

    @Test func anUnreadableQueueHoldsNothingUp() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let accountID = UUID()
        try signIn(accountID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"[{"service":"gone"}]"#.utf8).write(to: queueURL)

        let delivery = delivery()
        try await delivery.enqueue(listen("New"), accountID: accountID, services: [.listenBrainz])
        #expect(try String(contentsOf: queueURL, encoding: .utf8).contains("New"))
        try await delivery.disconnect(.listenBrainz, accountID: accountID)
        #expect(try tokens.token(for: accountID) == nil)
    }
}

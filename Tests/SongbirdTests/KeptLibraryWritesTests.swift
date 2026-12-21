import Foundation
import SongbirdModels
import SubsonicAPI
import Testing

@testable import ServerKit

@MainActor
struct KeptLibraryWritesTests {
    private func savedPagesDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "Kept Writes \(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func store(_ directory: URL) -> KeptLibraryWrites {
        KeptLibraryWrites(store: SavedPageStore(directory: directory))
    }

    @Test func aHeartKeptWithNoServerIsThereAfterTheAppReopens() async {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let account = UUID()
        await store(directory).keep(.song, itemId: "song", isOn: true, accountId: account)

        let reopened = store(directory)
        #expect(await reopened.kept(.song, itemId: "song", accountId: account) == true)
        #expect(await reopened.kept(.album, itemId: "song", accountId: account) == nil)
        #expect(await reopened.kept(.song, itemId: "song", accountId: UUID()) == nil)
    }

    @Test func theNewestWriteForAThingIsTheOneSent() async {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let account = UUID()
        let kept = store(directory)
        await kept.keep(.song, itemId: "song", isOn: true, accountId: account)
        await kept.keep(.follow, itemId: "artist", isOn: true, accountId: account)
        await kept.keep(.song, itemId: "song", isOn: false, accountId: account)

        var sent: [String] = []
        let givenUp = await kept.send(accountId: account) { write in
            sent.append("\(write.kind.rawValue) \(write.itemId) \(write.isOn)")
            return .sent
        }
        #expect(sent == ["follow artist true", "song song false"])
        #expect(givenUp.isEmpty)
        #expect(await store(directory).writes(for: account).isEmpty)
    }

    @Test func aServerThatCannotBeAskedKeepsEverythingForNextTime() async {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let account = UUID()
        let kept = store(directory)
        await kept.keep(.song, itemId: "first", isOn: true, accountId: account)
        await kept.keep(.song, itemId: "second", isOn: true, accountId: account)

        var asked = 0
        await kept.send(accountId: account) { _ in
            asked += 1
            return .kept
        }
        #expect(asked == 1)
        #expect(await store(directory).writes(for: account).map(\.itemId) == ["first", "second"])
    }

    @Test func aWriteTheServerKeepsRefusingIsGivenUpAfterThreeTriesAndTheRestStillGoes() async {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let account = UUID()
        let kept = store(directory)
        await kept.keep(.song, itemId: "gone", isOn: true, accountId: account)
        await kept.keep(.album, itemId: "album", isOn: true, accountId: account)

        var givenUp: [[String]] = []
        for _ in 0..<3 {
            givenUp.append(await kept.send(accountId: account) { $0.itemId == "gone" ? .refused : .sent }.map(\.itemId))
        }
        #expect(givenUp == [[], [], ["gone"]])
        #expect(await store(directory).writes(for: account).isEmpty)
    }

    @Test func aHeartMadeWhileItsOlderOneIsOnItsWayIsNotLost() async {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let account = UUID()
        let kept = store(directory)
        await kept.keep(.song, itemId: "song", isOn: true, accountId: account)

        await kept.send(accountId: account) { _ in
            await kept.keep(.song, itemId: "song", isOn: false, accountId: account)
            return .sent
        }
        #expect(await kept.kept(.song, itemId: "song", accountId: account) == false)
    }

    @Test func aWriteTheServerJustTookForgetsTheKeptOne() async {
        let directory = savedPagesDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let account = UUID()
        let kept = store(directory)
        await kept.keep(.follow, itemId: "artist", isOn: true, accountId: account)
        await kept.forget(.follow, itemId: "artist", accountId: account)
        #expect(await store(directory).writes(for: account).isEmpty)
    }

    @Test func aSubsonicServerThatCouldNotBeAskedKeepsTheWrite() {
        let kept: [SwiftSonicError] = [
            .network(URLError(.networkConnectionLost)), .network(URLError(.cancelled)),
            .httpError(statusCode: 503, endpoint: "star", serverHost: nil),
            .rateLimited(retryAfter: nil, endpoint: "star", serverHost: nil),
        ]
        for error in kept {
            if case .kept = KeptLibraryWrites.outcome(of: error) {} else { Issue.record("\(error) keeps the write") }
        }
        let refused = SwiftSonicError.httpError(statusCode: 404, endpoint: "star", serverHost: nil)
        if case .refused = KeptLibraryWrites.outcome(of: refused) {} else { Issue.record("a 404 is a refusal") }
    }

    @Test func aJellyfinServerThatIsBusyOrSignedTheListenerOutKeepsTheWrite() {
        for status in [401, 429, 502, 503, 504] {
            guard let error = ServerNotReady(status: status) else {
                Issue.record("\(status) says the server isn't ready")
                continue
            }
            if case .kept = KeptLibraryWrites.outcome(of: error) {} else { Issue.record("\(status) keeps the write") }
        }
        for status in [400, 403, 404, 500] { #expect(ServerNotReady(status: status) == nil) }
    }

    @Test func onlyAServerThatCouldNotBeAskedCountsAsUnreachable() {
        #expect(KeptLibraryWrites.isUnreachable(URLError(.notConnectedToInternet)))
        #expect(KeptLibraryWrites.isUnreachable(URLError(.timedOut)))
        #expect(KeptLibraryWrites.isUnreachable(URLError(.cannotConnectToHost)))
        #expect(!KeptLibraryWrites.isUnreachable(URLError(.badServerResponse)))
        #expect(!KeptLibraryWrites.isUnreachable(URLError(.userAuthenticationRequired)))
        #expect(!KeptLibraryWrites.isUnreachable(CancellationError()))
        if case .kept = KeptLibraryWrites.outcome(of: URLError(.networkConnectionLost)) {
        } else {
            Issue.record("a lost line keeps the write")
        }
        if case .kept = KeptLibraryWrites.outcome(of: CancellationError()) {
        } else {
            Issue.record("a cancelled send keeps the write")
        }
        if case .refused = KeptLibraryWrites.outcome(of: URLError(.badServerResponse)) {
        } else {
            Issue.record("an answer with an error is a refusal")
        }
        if case .sent = KeptLibraryWrites.outcome(of: nil) {} else { Issue.record("no error is sent") }
    }
}

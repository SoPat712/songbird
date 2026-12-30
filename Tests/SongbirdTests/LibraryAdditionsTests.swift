import Foundation
import HTTPTypes
import Observation
import OpenAPIRuntime
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

struct AllstarrLibraryActionTests {
    private let direct = AllstarrCapabilities.LibraryAdditions(canAddDirectly: true, requiresApproval: false)
    private let approval = AllstarrCapabilities.LibraryAdditions(canAddDirectly: false, requiresApproval: true)

    @Test func theServersRuleChoosesUntilTheItemSaysOtherwise() {
        #expect(AllstarrLibraryState.action(for: nil, rules: direct) == .add)
        #expect(AllstarrLibraryState.action(for: nil, rules: approval) == .request)
        // Adding directly wins when a server allows both.
        let both = AllstarrCapabilities.LibraryAdditions(canAddDirectly: true, requiresApproval: true)
        #expect(AllstarrLibraryState.action(for: nil, rules: both) == .add)
        let neither = AllstarrCapabilities.LibraryAdditions(canAddDirectly: false, requiresApproval: false)
        #expect(AllstarrLibraryState.action(for: nil, rules: neither) == nil)
        // With the feature on but no rule sent, it's a request; the server decides either way.
        #expect(AllstarrLibraryState.action(for: nil, rules: nil) == .request)

        #expect(
            AllstarrLibraryState.action(for: AllstarrLibraryState(state: .notAdded, allowed: .request), rules: direct)
                == .request)
        #expect(
            AllstarrLibraryState.action(for: AllstarrLibraryState(state: .notAdded, allowed: .add), rules: approval)
                == .add)
        let refused = AllstarrLibraryState(state: .notAdded, allowed: .notAllowed, reason: "noSource")
        #expect(AllstarrLibraryState.action(for: refused, rules: direct) == nil)
    }

    @Test func onlyAnUnaskedOrFailedItemOffersAnAction() {
        for state: AllstarrLibraryState.State in [.inLibrary, .requested, .declined, .adding, .needsLook, .added] {
            #expect(AllstarrLibraryState.action(for: AllstarrLibraryState(state: state), rules: direct) == nil)
        }
        #expect(AllstarrLibraryState.action(for: AllstarrLibraryState(state: .failed), rules: direct) == .add)
        #expect(AllstarrLibraryState.action(for: AllstarrLibraryState(state: .notAdded), rules: approval) == .request)
    }

    @Test func allstarrsNoneIsAStateAndAPermission() {
        #expect(AllstarrLibraryState.State(rawValue: "none") == .notAdded)
        #expect(AllstarrLibraryState.Allowed(rawValue: "none") == .notAllowed)
        #expect(AllstarrLibraryState.State(rawValue: "needsLook") == .needsLook)
    }

    @Test func aReceiptWithoutAStateSaysWhereTheItemIsByItsKind() {
        #expect(AllstarrLibraryAdditionReceipt(id: "r", kind: .request, state: nil).resultingState == .requested)
        #expect(AllstarrLibraryAdditionReceipt(id: "a", kind: .addition, state: nil).resultingState == .adding)
        #expect(AllstarrLibraryAdditionReceipt(id: "a", kind: .addition, state: .added).resultingState == .added)
        #expect(AllstarrLibraryAdditionReceipt(id: nil, kind: nil, state: nil).resultingState == nil)
    }
}

struct AllstarrLibraryAdditionsDecodingTests {
    @Test(arguments: ["adding", "waitingForApproval", "needsLook", "done", "declined", "cancelled"])
    func shippedStatesReadFromTheBareListAndBothActionAnswers(rawState: String) throws {
        let states: [String: AllstarrLibraryState.State] = [
            "adding": .adding, "waitingForApproval": .requested, "needsLook": .needsLook,
            "done": .added, "declined": .declined, "cancelled": .notAdded,
        ]
        let json =
            #"{"id":"entry","itemId":"ext-allstarr-song-canonical","unit":"album","state":"\#(rawState)","reason":"Reviewer's note"}"#
        let additions = try AllstarrLibraryAdditions.additions(from: Data("[\(json)]".utf8))
        let addition = try #require(additions.first)
        #expect(addition.state == states[rawState])
        #expect(addition.unit == .album)
        #expect(addition.reason == "Reviewer's note")
        #expect(addition.progress == nil && addition.libraryItemId == nil && addition.requestedItemId == nil)
        let receipt = try AllstarrLibraryAdditions.receipt(from: Data(json.utf8))
        #expect(receipt.id == addition.id && receipt.itemId == addition.itemId && receipt.unit == .album)
        #expect(receipt.resultingState == addition.state)
        #expect(receipt.reason == addition.reason)
        #expect(receipt.progress == nil && receipt.libraryItemId == nil && receipt.requestedItemId == nil)
        #expect(addition.kind == (rawState == "waitingForApproval" || rawState == "declined" ? .request : .addition))
    }

    @Test func optionalFieldsAndAnApprovedRequestIdAreKept() throws {
        let json = #"""
            {"id":"request-1","requestId":"request-1","itemId":"ext-allstarr-song-canonical",
             "requestedItemId":"ext-album-tapped","unit":"album","state":"done",
             "progress":1,"libraryItemId":"library-copy","reason":"Placed; scan queued"}
            """#
        let additions = try AllstarrLibraryAdditions.additions(from: Data("[\(json)]".utf8))
        let addition = try #require(additions.first)
        #expect(addition.kind == .request && addition.state == .added)
        #expect(addition.requestedItemId == "ext-album-tapped")
        #expect(addition.progress == 1 && addition.libraryItemId == "library-copy")
        let receipt = try AllstarrLibraryAdditions.receipt(from: Data(json.utf8))
        #expect(receipt.kind == .request && receipt.resultingState == .added)
        #expect(receipt.requestedItemId == addition.requestedItemId)
        #expect(receipt.progress == 1 && receipt.libraryItemId == "library-copy")
    }

    @Test func aFutureStateDoesNotGuessThatAnActionIsInProgress() throws {
        let json = #"{"id":"future","kind":"request","itemId":"ext-song","state":"aFutureState"}"#
        let additions = try AllstarrLibraryAdditions.additions(from: Data("[\(json)]".utf8))
        #expect(additions.isEmpty)
        let receipt = try AllstarrLibraryAdditions.receipt(from: Data(json.utf8))
        #expect(receipt.kind == .request)
        #expect(receipt.state == nil && receipt.resultingState == nil)
    }

    @Test func listReadsLenientlyAndLeavesOutRowsItCantRead() throws {
        let json = #"""
            {"additions":[
              {"id":"a1","kind":"addition","itemId":"ext-album","unit":"album","state":"needsLook","title":"Paper Moons",
               "artist":"Juno Reyes","createdAt":"2026-11-08T10:22:33.1234567Z",
               "songs":[{"itemId":"ext-1","state":"added","libraryItemId":"jf-1"},
                        {"itemId":"ext-2","state":"needsLook","reason":"unmatched"},{"state":"added"}]},
              {"id":"r1","itemId":"ext-song","state":"requested","note":"For the road","progress":"soon"},
              {"id":"x","itemId":"ext-new","state":"somethingNew"},
              {"itemId":"ext-no-id","state":"added"},
              "not a row"
            ]}
            """#
        let additions = try AllstarrLibraryAdditions.additions(from: Data(json.utf8))
        #expect(additions.map(\.id) == ["a1", "r1"])
        let album = try #require(additions.first)
        #expect(album.kind == .addition && album.unit == .album && album.state == .needsLook)
        #expect(album.title == "Paper Moons" && album.artist == "Juno Reyes")
        #expect(album.createdAt != nil)
        #expect(album.songs.map(\.itemId) == ["ext-1", "ext-2"])
        #expect(album.songs.first?.libraryItemId == "jf-1")
        #expect(album.songsNeedingLook == 1)
        // No kind: a waiting row is a request. No unit: a song. A progress that isn't a number is unknown.
        let request = additions[1]
        #expect(request.kind == .request && request.unit == .song && request.note == "For the road")
        #expect(request.progress == nil && request.isOpen)
    }

    @Test func listAcceptsAnItemsEnvelopeOrABareArray() throws {
        let row = #"{"id":"a1","itemId":"ext-song","state":"adding","progress":0.25}"#
        for json in [#"{"items":[\#(row)]}"#, "[\(row)]"] {
            let additions = try AllstarrLibraryAdditions.additions(from: Data(json.utf8))
            #expect(additions.map(\.progress) == [0.25])
        }
        #expect(try AllstarrLibraryAdditions.additions(from: Data("{}".utf8)).isEmpty)
    }

    @Test func receiptsReadTheirKindFromTheStateWhenItsMissing() throws {
        let request = try AllstarrLibraryAdditions.receipt(from: Data(#"{"id":"r1","state":"requested"}"#.utf8))
        #expect(request == AllstarrLibraryAdditionReceipt(id: "r1", kind: .request, state: .requested))
        let addition = try AllstarrLibraryAdditions.receipt(
            from: Data(#"{"id":42,"kind":"addition","state":"adding"}"#.utf8))
        #expect(addition == AllstarrLibraryAdditionReceipt(id: "42", kind: .addition, state: .adding))
        let bare = try AllstarrLibraryAdditions.receipt(from: Data(#"{"kind":"request"}"#.utf8))
        #expect(bare.id == nil && bare.resultingState == .requested)
        let unknown = try AllstarrLibraryAdditions.receipt(from: Data("{}".utf8))
        #expect(unknown == AllstarrLibraryAdditionReceipt(id: nil, kind: nil, state: nil))
    }
}

struct AllstarrLibraryAdditionsRouteTests {
    @Test func cancelReadsTheSameAdditionShapeWithoutSendingABody() async throws {
        let server = ServerTestSession { request in
            #expect(request.httpMethod == "DELETE")
            #expect(request.url?.path(percentEncoded: false) == "/allstarr/v1/library/additions/entry")
            #expect(request.httpBody == nil && request.httpBodyStream == nil)
            return try libraryResponse(
                request,
                body: #"""
                    {"id":"entry","itemId":"ext-allstarr-song-canonical","unit":"song","state":"cancelled","reason":null}
                    """#)
        }
        defer { withExtendedLifetime(server) {} }
        let routes = AllstarrLibraryAdditions(connection: libraryTestConnection(server), session: server.session)
        let receipt = try await routes.cancel(id: "entry")
        #expect(receipt.id == "entry" && receipt.itemId == "ext-allstarr-song-canonical")
        #expect(receipt.unit == .song && receipt.state == .notAdded)
    }

    /// The server lists, adds and cancels on its own routes; a cancellation is a DELETE of the add, with no body.
    @Test func theServerListsAddsAndCancelsOnItsOwnRoutes() async throws {
        let seen = Mutex<[String]>([])
        let row = #"""
            {"id":"0b0e4a3e-7f0e-4a51-9d0c-3f1c8f1f6a10","itemId":"trk_sZXh0LXNvbmc","requestedItemId":"alb_ZXh0LWFsYnVt","unit":"album",
             "state":"adding","reason":"","aliases":["ext-album","ext-song"]}
            """#
        let server = ServerTestSession { request in
            let path = request.url?.path(percentEncoded: false) ?? ""
            seen.withLock { $0.append("\(request.httpMethod ?? "") \(path)") }
            switch request.httpMethod {
            case "GET": return try libraryResponse(request, body: "[\(row)]")
            case "POST":
                let sent = try JSONDecoder().decode(LibraryAddRequest.self, from: libraryRequestBody(request))
                #expect(sent.itemId == "ext-album" && sent.unit == "album")
                #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == "key-1")
                // The server may look names up before it accepts; the add waits that out.
                #expect(request.timeoutInterval == 30)
                return try libraryResponse(request, body: row, status: 202)
            default:
                #expect(request.httpBody == nil && request.httpBodyStream == nil)
                return try libraryResponse(request, body: row.replacingOccurrences(of: "adding", with: "cancelled"))
            }
        }
        defer { withExtendedLifetime(server) {} }
        let routes = AllstarrLibraryAdditions(connection: libraryTestConnection(server), session: server.session)

        let listed = try #require(try await routes.list().first)
        #expect(listed.itemId == "trk_sZXh0LXNvbmc" && listed.requestedItemId == "alb_ZXh0LWFsYnVt")
        #expect(listed.aliases == ["ext-album", "ext-song"] && listed.unit == .album && listed.state == .adding)
        #expect(Set(listed.itemIds) == ["trk_sZXh0LXNvbmc", "alb_ZXh0LWFsYnVt", "ext-album", "ext-song"])
        let added = try await routes.add(itemId: "ext-album", unit: .album, idempotencyKey: "key-1")
        #expect(added.id == listed.id && added.state == .adding && added.aliases == ["ext-album", "ext-song"])
        let cancelled = try await routes.cancel(id: listed.id)
        #expect(cancelled.state == .notAdded && cancelled.aliases == ["ext-album", "ext-song"])
        #expect(
            seen.withLock { $0 } == [
                "GET /allstarr/v1/library/additions", "POST /allstarr/v1/library/additions",
                "DELETE /allstarr/v1/library/additions/0b0e4a3e-7f0e-4a51-9d0c-3f1c8f1f6a10",
            ])
    }

    @Test(arguments: [400, 409])
    func setupErrorsKeepTheServersExplanation(status: Int) async {
        let server = ServerTestSession { request in
            try libraryResponse(
                request, body: #"{"code":"setupRequired","error":"Configure the library destination first."}"#,
                status: status)
        }
        defer { withExtendedLifetime(server) {} }
        let routes = AllstarrLibraryAdditions(connection: libraryTestConnection(server), session: server.session)
        let error = AllstarrServiceError.server(
            statusCode: status, code: "setupRequired", message: "Configure the library destination first.")
        await #expect(throws: error) {
            try await routes.add(itemId: "ext-song", unit: .song, idempotencyKey: "same-key")
        }
        await #expect(throws: error) { try await routes.cancel(id: "entry") }
    }

    /// A refusal at any status keeps the server's sentence: an add that failed for a reason of the server's own
    /// used to tell the listener to check the connection.
    @Test(arguments: [422, 500, 502, 503])
    func aRefusalKeepsWhatTheServerSaid(status: Int) async {
        let server = ServerTestSession { request in
            try libraryResponse(
                request, body: #"{"code":"conflict","error":"The release's details could not be read."}"#,
                status: status)
        }
        defer { withExtendedLifetime(server) {} }
        let routes = AllstarrLibraryAdditions(connection: libraryTestConnection(server), session: server.session)
        let error = AllstarrServiceError.server(
            statusCode: status, code: "conflict", message: "The release's details could not be read.")
        await #expect(throws: error) { try await routes.add(itemId: "ext-song", unit: .album, idempotencyKey: "key") }
    }

    @Test func cancellationOfASharedRunStaysAConflict() async {
        let server = ServerTestSession { request in
            try libraryResponse(
                request, body: #"{"code":"sharedRun","error":"Another listener started this addition."}"#, status: 409)
        }
        defer { withExtendedLifetime(server) {} }
        let routes = AllstarrLibraryAdditions(connection: libraryTestConnection(server), session: server.session)
        await #expect(throws: AllstarrServiceError.conflict) { try await routes.cancel(id: "entry") }
    }
}

@MainActor
struct ItemFactsLibraryAdditionsTests {
    @Test(arguments: [AllstarrLibraryAddition.Kind.addition, .request])
    func everyLibraryEventRefreshesAKnownEntryOnce(kind: AllstarrLibraryAddition.Kind) async {
        let started = LibraryAdditionsGate()
        let reads = Mutex(0)
        let server = ServerTestSession { request in
            reads.withLock { $0 += 1 }
            await started.open()
            return try libraryResponse(request, body: "[]")
        }
        defer { withExtendedLifetime(server) {} }
        let store = ItemFactsStore(service: libraryService(connection: libraryTestConnection(server)))
        store.librarySession = server.session
        store.applyLibraryAdditions([
            AllstarrLibraryAddition(id: "entry", kind: kind, itemId: "ext-song", unit: .song, state: .adding)
        ])
        for _ in 0..<2 {
            if kind == .request {
                await store.receive(.libraryRequestUpdated(id: "entry", itemId: "ext-song", state: .declined))
            } else {
                await store.receive(
                    .libraryAdditionUpdated(
                        id: "entry", itemId: "ext-song", state: .needsLook, reason: "Check the match"))
            }
        }
        #expect(store.libraryAdditions?.first?.state == (kind == .request ? .declined : .needsLook))
        await started.wait()
        #expect(reads.withLock { $0 } == 1)
        store.use(accountId: nil, connection: nil, capabilities: nil)
    }

    /// A row names its item in allstarr's spelling; the page holds an older id, which the row lists as an alias. The
    /// state reaches that id, an event naming it moves the same row on, and a list still on its way keeps the event.
    @Test func aRowsStateReachesTheIdsAPageHolds() async throws {
        let store = ItemFactsStore(service: libraryService())
        let listed = try AllstarrLibraryAdditions.additions(
            from: Data(
                #"""
                [{"id":"entry","itemId":"trk_sZXh0LXNvbmc","requestedItemId":"trk_sZXh0LXRhcHBlZA","unit":"song","state":"adding",
                  "reason":"","aliases":["ext-tapped","ext-song"]}]
                """#.utf8))
        store.applyLibraryAdditions(listed)
        for id in ["ext-tapped", "ext-song", "trk_sZXh0LXNvbmc"] {
            #expect(store.libraryState(for: id)?.state == .adding)
            #expect(store.libraryState(for: id)?.additionId == "entry")
        }

        // The event still names the id the add was asked with.
        await store.receive(
            .libraryAdditionUpdated(id: "entry", itemId: "ext-tapped", state: .added, libraryItemId: "library-copy"))
        #expect(store.libraryAdditions?.count == 1)
        #expect(store.libraryAdditions?.first?.state == .added && store.libraryAdditions?.first?.songs.isEmpty == true)
        for id in ["ext-tapped", "ext-song", "trk_sZXh0LXNvbmc"] {
            #expect(store.libraryState(for: id)?.state == .added)
            #expect(store.libraryItemIds[id] == "library-copy")
        }

        // A list that left before the event still says "adding": the row keeps what the event said.
        store.applyLibraryAdditions(listed, preserving: ["ext-tapped": "entry"])
        #expect(store.libraryAdditions?.first?.state == .added)
        #expect(store.libraryState(for: "ext-song")?.state == .added)
        store.use(accountId: nil, connection: nil, capabilities: nil)
    }

    /// Two adds that end before the screen draws again are both told, and each keeps only its latest word.
    @Test func everyAddKeepsItsOwnLatestWord() async {
        let store = ItemFactsStore(service: libraryService())
        for (id, state) in [("first", AllstarrLibraryState.State.adding), ("second", .added), ("first", .added)] {
            await store.receive(
                .libraryAdditionUpdated(
                    id: id, itemId: "ext-\(id)", state: state, steps: AllstarrAdditionSteps(title: id)))
        }
        #expect(store.additionUpdates.map(\.id) == ["second", "first"])
        #expect(store.additionUpdates.allSatisfy { $0.state == .added })
        store.use(accountId: nil, connection: nil, capabilities: nil)
        #expect(store.additionUpdates.isEmpty)
    }

    /// The event that ends an add can be lost while the phone is away: the list then tells it, and one that is gone from
    /// the list takes its notice along.
    @Test func whatIsToldOfAnAddFollowsTheList() async throws {
        let store = ItemFactsStore(service: libraryService())
        for id in ["done", "scanning", "running", "gone"] {
            await store.receive(
                .libraryAdditionUpdated(
                    id: id, itemId: "ext-\(id)", state: .adding,
                    steps: AllstarrAdditionSteps(title: id, step: .fetching, unit: .song)))
        }
        func row(
            _ id: String, _ state: AllstarrLibraryState.State, _ libraryItemId: String? = nil
        )
            -> AllstarrLibraryAddition
        {
            AllstarrLibraryAddition(
                id: id, kind: .addition, itemId: "ext-\(id)", unit: .song, state: state, libraryItemId: libraryItemId)
        }
        store.applyLibraryAdditions([row("done", .added, "own"), row("scanning", .added), row("running", .adding)])

        let told = Dictionary(uniqueKeysWithValues: store.additionUpdates.map { ($0.id, $0) })
        #expect(told["done"]?.state == .added && told["done"]?.libraryItemId == "own")
        #expect(told["done"]?.isOnItsWay == false && told["done"]?.steps.title == "done")
        #expect(told["scanning"]?.isOnItsWay == true && told["scanning"]?.steps.step == .scanning)
        #expect(told["running"]?.steps.step == .fetching)
        #expect(told["gone"]?.state == .notAdded)
        store.use(accountId: nil, connection: nil, capabilities: nil)
    }

    /// With the session's `libraryAdditions`, the store adds and cancels on the server's routes.
    @Test func theStoreTakesTheRoutesWhereTheServerAnnouncesThem() async throws {
        let seen = Mutex<[String]>([])
        let server = ServerTestSession { request in
            let path = request.url?.path(percentEncoded: false) ?? ""
            seen.withLock { $0.append("\(request.httpMethod ?? "") \(path)") }
            // The list the store reloads after each write stays out of this: what the receipts said is what's checked.
            if request.httpMethod == "GET" { throw URLError(.notConnectedToInternet) }
            let state = request.httpMethod == "POST" ? "adding" : "cancelled"
            return try libraryResponse(
                request,
                body: #"""
                    {"id":"entry","itemId":"trk_sZXh0LXNvbmc","unit":"song","state":"\#(state)","reason":"","aliases":["ext-song"]}
                    """#, status: request.httpMethod == "POST" ? 202 : 200)
        }
        defer { withExtendedLifetime(server) {} }
        let service = AllstarrService(
            connection: libraryTestConnection(server), capabilities: libraryCapabilities(),
            transport: NoRequestsTransport()
        )
        let store = ItemFactsStore(service: service)
        store.librarySession = server.session

        let receipt = try await store.addToLibrary("ext-tapped", unit: .song, title: "Northbound")
        #expect(receipt?.state == .adding)
        // The notice at the top starts from the receipt, before any step event arrives.
        #expect(store.additionUpdates.map(\.id) == ["entry"])
        #expect(store.additionUpdates.first?.state == .adding)
        #expect(store.additionUpdates.first?.steps.title == "Northbound")
        #expect(store.additionUpdates.first?.steps.unit == .song)
        for id in ["ext-tapped", "ext-song", "trk_sZXh0LXNvbmc"] {
            #expect(store.libraryState(for: id)?.state == .adding)
        }
        let addition = AllstarrLibraryAddition(
            id: "entry", kind: .addition, itemId: "trk_sZXh0LXNvbmc", unit: .song, state: .adding, aliases: ["ext-song"]
        )
        try await store.cancelLibraryAddition(addition)
        #expect(store.libraryState(for: "ext-tapped")?.state == .notAdded)

        let writes = seen.withLock { $0.filter { !$0.hasPrefix("GET") } }
        #expect(writes == ["POST /allstarr/v1/library/additions", "DELETE /allstarr/v1/library/additions/entry"])
        store.use(accountId: nil, connection: nil, capabilities: nil)
    }

    /// Adds go only to a server whose session announces them: one that turns them off is sent nothing, and adding is
    /// unavailable as on a plain server.
    @Test func aServerWithoutAddsIsSentNothing() async throws {
        let server = ServerTestSession { request in
            Issue.record("sent \(request.httpMethod ?? "") \(request.url?.path ?? "")")
            return try libraryResponse(request, body: "[]")
        }
        defer { withExtendedLifetime(server) {} }
        let store = ItemFactsStore(
            service: AllstarrService(
                connection: libraryTestConnection(server),
                capabilities: AllstarrCapabilities(
                    serverVersion: "2", apiVersion: 2, features: ["libraryAdditions": false]),
                transport: NoRequestsTransport()
            ))
        store.librarySession = server.session

        #expect(try await store.addToLibrary("ext-tapped", unit: .song) == nil)
        #expect(store.libraryState(for: "ext-tapped") == nil)
        store.use(accountId: nil, connection: nil, capabilities: nil)
    }

    /// While the server says adding isn't set up, an add is refused on the phone with the server's sentence and
    /// nothing is sent: every add would come back refused.
    @Test func anUnfinishedSetupRefusesTheAddWithoutSendingIt() async throws {
        let server = ServerTestSession { request in
            Issue.record("sent \(request.httpMethod ?? "") \(request.url?.path ?? "")")
            return try libraryResponse(request, body: "[]")
        }
        defer { withExtendedLifetime(server) {} }
        let sentence = "Choose and confirm a naming pattern in library settings before adding songs."
        let capabilities = try JSONDecoder().decode(
            AllstarrCapabilities.self,
            from: Data(
                #"""
                {"serverVersion":"2","apiVersion":2,"features":{"libraryAdditions":true},
                 "libraryAdditions":{"canAddDirectly":true,"requiresApproval":false,"defaultUnit":"album","setupNeeded":"\#(sentence)"}}
                """#.utf8))
        #expect(capabilities.libraryAdditions?.setupNeeded == sentence)
        let store = ItemFactsStore(
            service: AllstarrService(
                connection: libraryTestConnection(server), capabilities: capabilities, transport: NoRequestsTransport()
            ))
        store.librarySession = server.session

        let refusal = AllstarrServiceError.server(
            statusCode: 409, code: ItemFactsStore.setupNeededCode, message: sentence)
        await #expect(throws: refusal) { try await store.addToLibrary("ext-song", unit: .album) }
        #expect(store.libraryState(for: "ext-song") == nil)
        // A server that says nothing of it adds as before.
        let ready = try JSONDecoder().decode(
            AllstarrCapabilities.LibraryAdditions.self,
            from: Data(
                #"{"canAddDirectly":true,"requiresApproval":false,"defaultUnit":"song"}"#.utf8
            ))
        #expect(ready.setupNeeded == nil)
        store.use(accountId: nil, connection: nil, capabilities: nil)
    }

    @Test func aMissingCancellationRefreshesTheList() async {
        let reads = Mutex(0)
        let server = ServerTestSession { request in
            if request.httpMethod == "GET" {
                reads.withLock { $0 += 1 }
                return try libraryResponse(request, body: "[]")
            }
            return try libraryResponse(request, body: "{}", status: 404)
        }
        defer { withExtendedLifetime(server) {} }
        let store = ItemFactsStore(service: libraryService(connection: libraryTestConnection(server)))
        store.librarySession = server.session
        let addition = AllstarrLibraryAddition(
            id: "entry", kind: .request, itemId: "ext-song", unit: .song, state: .requested)
        store.applyLibraryAdditions([addition])
        await #expect(throws: AllstarrServiceError.notFound) { try await store.cancelLibraryAddition(addition) }
        #expect(reads.withLock { $0 } == 1)
        #expect(store.libraryAdditions?.isEmpty == true)
        #expect(store.libraryState(for: "ext-song") == nil)
    }

    @Test(arguments: [AllstarrLibraryUnit.song, .album])
    func tappedAndRequestedIdsFollowTheCanonicalIdAcrossRelaunch(unit: AllstarrLibraryUnit) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "Library state \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ResponseCache(directory: directory)
        let accountId = UUID()
        let canonicalId = "ext-allstarr-song-canonical"
        let server = ServerTestSession { request in
            if request.httpMethod == "GET" { throw URLError(.notConnectedToInternet) }
            let body = try libraryRequestBody(request)
            let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(Set(fields.keys) == ["itemId", "unit"])
            let sent = try JSONDecoder().decode(LibraryAddRequest.self, from: body)
            #expect(sent.itemId == "ext-tapped" && sent.unit == unit.rawValue)
            #expect(request.value(forHTTPHeaderField: "Idempotency-Key")?.isEmpty == false)
            return try libraryResponse(
                request,
                body: #"""
                    {"id":"request-1","itemId":"ext-allstarr-song-canonical","requestedItemId":"ext-original",
                     "unit":"\#(unit.rawValue)","state":"waitingForApproval","reason":null}
                    """#, status: 202)
        }
        defer { withExtendedLifetime(server) {} }
        let service = libraryService(connection: libraryTestConnection(server))
        let store = ItemFactsStore(service: service, accountId: accountId, libraryCache: cache)
        store.librarySession = server.session
        let receipt = try await store.addToLibrary("ext-tapped", unit: unit)
        #expect(receipt?.state == .requested)
        for id in ["ext-tapped", "ext-original", canonicalId] {
            #expect(store.libraryState(for: id)?.requestId == "request-1")
            #expect(store.libraryState(for: id)?.state == .requested)
        }
        await store.finishPersistence()
        store.use(accountId: nil, connection: nil, capabilities: nil)

        let restored = ItemFactsStore(service: service, accountId: accountId, libraryCache: cache)
        restored.librarySession = server.session
        await restored.finishLibraryRestoration()
        #expect(restored.libraryState(for: "ext-tapped")?.state == .requested)
        let approved = try AllstarrLibraryAdditions.additions(
            from: Data(
                #"""
                [{"id":"request-1","itemId":"ext-allstarr-song-canonical","unit":"\#(unit.rawValue)","state":"adding"}]
                """#.utf8))
        restored.applyLibraryAdditions(approved)
        #expect(restored.libraryAdditions?.first?.kind == .request)
        for id in ["ext-tapped", "ext-original", canonicalId] {
            #expect(restored.libraryState(for: id)?.state == .adding)
            #expect(restored.libraryState(for: id)?.progress == nil)
            #expect(restored.libraryState(for: id)?.requestId == "request-1")
        }
        await restored.receive(
            .libraryAdditionUpdated(id: "request-1", itemId: canonicalId, state: .added, libraryItemId: "library-copy"))
        #expect(restored.libraryAdditions?.first?.kind == .request)
        #expect(restored.libraryState(for: "ext-tapped")?.state == .added)
        #expect(restored.libraryItemIds["ext-tapped"] == "library-copy")
        await restored.finishPersistence()
        restored.use(accountId: nil, connection: nil, capabilities: nil)
    }

    @Test func anAddPastTheAllowanceIsKeptAsWaitingAndCanBeCancelled() throws {
        let rows = try AllstarrLibraryAdditions.additions(
            from: Data(
                #"""
                [{"id":"add-9","itemId":"trk_waiting","requestedItemId":"ext-waiting","unit":"song","state":"waitingForAllowance",
                  "reason":"Your allowance frees up on Thursday."}]
                """#.utf8))
        let addition = try #require(rows.first)
        #expect(addition.state == .waitingForAllowance && addition.kind == .addition && addition.isOpen)
        let store = ItemFactsStore(service: libraryService())
        store.applyLibraryAdditions(rows)
        let state = try #require(store.libraryState(for: "ext-waiting"))
        #expect(state.state == .waitingForAllowance)
        // Already on its way: the menu doesn't offer Add again.
        #expect(AllstarrLibraryState.action(for: state, rules: nil) == nil)
    }

    @Test func requestedItemIdFromAListAndCancellationRestoreTheMenuAction() throws {
        let store = ItemFactsStore(service: libraryService())
        let waiting = try AllstarrLibraryAdditions.additions(
            from: Data(
                #"""
                [{"id":"request-1","itemId":"ext-allstarr-song-canonical","requestedItemId":"ext-tapped",
                  "unit":"album","state":"waitingForApproval"}]
                """#.utf8))
        store.applyLibraryAdditions(waiting)
        #expect(store.libraryState(for: "ext-tapped")?.state == .requested)
        let cancelled = try AllstarrLibraryAdditions.additions(
            from: Data(
                #"""
                [{"id":"request-1","itemId":"ext-allstarr-song-canonical","unit":"album","state":"cancelled"}]
                """#.utf8))
        store.applyLibraryAdditions(cancelled)
        for id in ["ext-tapped", "ext-allstarr-song-canonical"] {
            let state = store.libraryState(for: id)
            #expect(state?.state == .notAdded)
            #expect(state?.additionId == nil && state?.requestId == nil)
            #expect(AllstarrLibraryState.action(for: state, rules: nil) == .request)
            let direct = AllstarrCapabilities.LibraryAdditions(canAddDirectly: true, requiresApproval: false)
            #expect(AllstarrLibraryState.action(for: state, rules: direct) == .add)
        }
    }

    @Test func eventsMoveAnItemOnAndRedrawOnlyItsReaders() async {
        let store = ItemFactsStore(service: libraryService())
        let otherChanged = Mutex(false)
        _ = withObservationTracking {
            store.libraryState(for: "ext-other")
        } onChange: {
            otherChanged.withLock { $0 = true }
        }
        let changed = Mutex(false)
        _ = withObservationTracking {
            store.libraryState(for: "ext-song")
        } onChange: {
            changed.withLock { $0 = true }
        }

        await store.receive(.libraryAdditionUpdated(id: "add-1", itemId: "ext-song", state: .adding, progress: 0.4))
        #expect(changed.withLock { $0 })
        #expect(!otherChanged.withLock { $0 })
        #expect(
            store.libraryState(for: "ext-song")
                == AllstarrLibraryState(state: .adding, progress: 0.4, additionId: "add-1"))

        // Without current progress, the menu says Adding without a percentage.
        await store.receive(.libraryAdditionUpdated(id: "add-1", itemId: "ext-song", state: .adding))
        #expect(store.libraryState(for: "ext-song")?.progress == nil)

        await store.receive(
            .libraryAdditionUpdated(id: "add-1", itemId: "ext-song", state: .added, libraryItemId: "jf-song"))
        #expect(store.libraryState(for: "ext-song")?.state == .added)
        #expect(store.libraryState(for: "ext-song")?.progress == nil)
        #expect(store.libraryState(for: "ext-song")?.libraryItemId == "jf-song")
        #expect(store.libraryItemIds == ["ext-song": "jf-song"])

        await store.receive(.libraryRequestUpdated(id: "req-1", itemId: "ext-album", state: .declined))
        #expect(store.libraryState(for: "ext-album")?.state == .declined)
        #expect(store.libraryState(for: "ext-album")?.requestId == "req-1")
    }

    @Test func aListSetsEveryItemAndTheNewestRowForAnItemWins() {
        let store = ItemFactsStore(service: libraryService())
        let older = Date(timeIntervalSince1970: 1_000)
        let newer = Date(timeIntervalSince1970: 2_000)
        store.applyLibraryAdditions([
            AllstarrLibraryAddition(
                id: "r-old", kind: .request, itemId: "ext-song", unit: .song, state: .declined, createdAt: older),
            AllstarrLibraryAddition(
                id: "a-album", kind: .addition, itemId: "ext-album", unit: .album, state: .adding, progress: 0.5,
                createdAt: older, songs: [.init(itemId: "ext-track", state: .added, libraryItemId: "jf-track")]
            ),
            AllstarrLibraryAddition(
                id: "r-new", kind: .request, itemId: "ext-song", unit: .song, state: .requested, createdAt: newer),
        ])

        #expect(store.libraryAdditions?.map(\.id) == ["r-new", "r-old", "a-album"])
        #expect(store.libraryState(for: "ext-song")?.state == .requested)
        #expect(store.libraryState(for: "ext-song")?.requestId == "r-new")
        #expect(
            store.libraryState(for: "ext-album")
                == AllstarrLibraryState(state: .adding, progress: 0.5, additionId: "a-album"))
        #expect(store.libraryState(for: "ext-track")?.state == .added)
        #expect(store.libraryItemIds["ext-track"] == "jf-track")
        #expect(!store.libraryAdditionsFailed)

        // A later list without the request (cancelled on another device) clears it; what's in the library stays.
        store.applyLibraryAdditions([
            AllstarrLibraryAddition(
                id: "a-album", kind: .addition, itemId: "ext-album", unit: .album, state: .added,
                libraryItemId: "jf-album"
            )
        ])
        #expect(store.libraryState(for: "ext-song") == nil)
        #expect(store.libraryState(for: "ext-track")?.state == .added)
        #expect(store.libraryState(for: "ext-album")?.state == .added)
        #expect(store.libraryState(for: "ext-album")?.progress == nil)
        #expect(store.libraryItemIds["ext-album"] == "jf-album")
    }

    @Test func eventsKeepTheLoadedListInStep() async {
        let store = ItemFactsStore(service: libraryService())
        store.applyLibraryAdditions([
            AllstarrLibraryAddition(
                id: "a1", kind: .addition, itemId: "ext-album", unit: .album, state: .adding, progress: 0.1)
        ])

        await store.receive(.libraryAdditionUpdated(id: "a1", itemId: "ext-album", state: .adding, progress: 0.6))
        #expect(store.libraryAdditions?.first?.progress == 0.6)

        // One of the album's songs the list didn't name joins its row.
        await store.receive(
            .libraryAdditionUpdated(id: "a1", itemId: "ext-track", state: .needsLook, reason: "unmatched"))
        let track = AllstarrLibraryAddition.Song(itemId: "ext-track", state: .needsLook, reason: "unmatched")
        #expect(store.libraryAdditions?.first?.songs == [track])
        #expect(store.libraryState(for: "ext-track")?.state == .needsLook)
        #expect(store.libraryAdditions?.count == 1)
    }

    @Test func pendingKeysSurviveConnectionAndCapabilityChangesUntilTheAccountChanges() async throws {
        let keys = Mutex<[String]>([])
        let server = ServerTestSession { request in
            let key = try #require(request.value(forHTTPHeaderField: "Idempotency-Key"))
            keys.withLock { $0.append(key) }
            throw URLError(.networkConnectionLost)
        }
        defer { withExtendedLifetime(server) {} }
        let account = UUID()
        let connection = libraryTestConnection(server)
        let store = ItemFactsStore(service: libraryService(connection: connection), accountId: account)
        store.librarySession = server.session

        await #expect(throws: (any Error).self) { try await store.addToLibrary("ext-song", unit: .song) }
        let renewed = libraryTestConnection(server, authorization: "renewed-token")
        store.use(accountId: account, connection: renewed, capabilities: libraryCapabilities())
        await #expect(throws: (any Error).self) { try await store.addToLibrary("ext-song", unit: .song) }
        store.use(accountId: account, connection: renewed, capabilities: nil)
        store.use(accountId: account, connection: renewed, capabilities: libraryCapabilities(version: "2"))
        await #expect(throws: (any Error).self) { try await store.addToLibrary("ext-song", unit: .song) }
        store.use(accountId: UUID(), connection: renewed, capabilities: libraryCapabilities(version: "2"))
        await #expect(throws: (any Error).self) { try await store.addToLibrary("ext-song", unit: .song) }

        let sent = keys.withLock { $0 }
        #expect(sent.count == 4)
        #expect(Set(sent.prefix(3)).count == 1)
        #expect(sent.last != sent.first)
    }

    @Test(arguments: [false, true])
    func anInFlightAddStaysSingleAndReleasesAfterTheSameAccountChanges(succeeds: Bool) async throws {
        let started = LibraryAdditionsGate()
        let release = LibraryAdditionsGate()
        defer { Task { await release.open() } }
        let keys = Mutex<[String]>([])
        let server = ServerTestSession { request in
            let key = try #require(request.value(forHTTPHeaderField: "Idempotency-Key"))
            let first = keys.withLock { keys in
                keys.append(key)
                return keys.count == 1
            }
            if first {
                await started.open()
                await release.wait()
                if succeeds { return try libraryResponse(request, body: #"{"id":"r1","state":"requested"}"#) }
            }
            throw URLError(.networkConnectionLost)
        }
        defer { withExtendedLifetime(server) {} }
        let account = UUID()
        let connection = libraryTestConnection(server)
        let store = ItemFactsStore(service: libraryService(connection: connection), accountId: account)
        store.librarySession = server.session
        let adding = Task { try await store.addToLibrary("ext-song", unit: .song) }
        await started.wait()

        store.use(accountId: account, connection: connection, capabilities: libraryCapabilities(version: "2"))
        #expect(try await store.addToLibrary("ext-song", unit: .song) == nil)
        #expect(keys.withLock { $0.count } == 1)
        await release.open()
        if succeeds {
            #expect(try await adding.value == nil)
        } else {
            await #expect(throws: (any Error).self) { try await adding.value }
        }
        #expect(store.libraryState(for: "ext-song") == nil)
        await #expect(throws: (any Error).self) { try await store.addToLibrary("ext-song", unit: .song) }
        let sent = keys.withLock { $0 }
        #expect(sent.count == 2)
        #expect((sent.first == sent.last) == !succeeds)
    }

    @Test func anOldAccountsCompletionDoesNotReleaseTheNewAccountsAdd() async throws {
        let oldStarted = LibraryAdditionsGate()
        let oldRelease = LibraryAdditionsGate()
        let newStarted = LibraryAdditionsGate()
        let newRelease = LibraryAdditionsGate()
        defer {
            Task {
                await oldRelease.open()
                await newRelease.open()
            }
        }
        let keys = Mutex<[String]>([])
        let server = ServerTestSession { request in
            let key = try #require(request.value(forHTTPHeaderField: "Idempotency-Key"))
            let number = keys.withLock { keys in
                keys.append(key)
                return keys.count
            }
            if number == 1 {
                await oldStarted.open()
                await oldRelease.wait()
                return try libraryResponse(request, body: #"{"id":"r-old","state":"requested"}"#)
            }
            if number == 2 {
                await newStarted.open()
                await newRelease.wait()
            }
            throw URLError(.networkConnectionLost)
        }
        defer { withExtendedLifetime(server) {} }
        let connection = libraryTestConnection(server)
        let store = ItemFactsStore(service: libraryService(connection: connection), accountId: UUID())
        store.librarySession = server.session
        let old = Task { try await store.addToLibrary("ext-song", unit: .song) }
        await oldStarted.wait()
        store.use(accountId: UUID(), connection: connection, capabilities: libraryCapabilities())
        let current = Task { try await store.addToLibrary("ext-song", unit: .song) }
        await newStarted.wait()

        await oldRelease.open()
        #expect(try await old.value == nil)
        #expect(try await store.addToLibrary("ext-song", unit: .song) == nil)
        #expect(store.libraryState(for: "ext-song") == nil)
        await newRelease.open()
        await #expect(throws: (any Error).self) { try await current.value }
        await #expect(throws: (any Error).self) { try await store.addToLibrary("ext-song", unit: .song) }
        let sent = keys.withLock { $0 }
        #expect(sent.count == 3)
        #expect(sent.first != sent.last)
        #expect(Set(sent.suffix(2)).count == 1)
    }

    @Test func aSlowerListKeepsEventChangesAndAcceptsOtherItemsFreshStates() async throws {
        let started = LibraryAdditionsGate()
        let release = LibraryAdditionsGate()
        defer { Task { await release.open() } }
        let server = ServerTestSession { request in
            await started.open()
            await release.wait()
            return try libraryResponse(
                request,
                body: #"""
                    {"additions":[
                      {"id":"a1","itemId":"ext-album","unit":"album","state":"adding","progress":0.2,
                       "songs":[{"itemId":"ext-track","state":"adding"},
                                {"itemId":"ext-other","state":"added","libraryItemId":"jf-other"}]},
                      {"id":"r2","itemId":"ext-new","state":"requested"}
                    ]}
                    """#)
        }
        defer { withExtendedLifetime(server) {} }
        let store = ItemFactsStore(service: libraryService(connection: libraryTestConnection(server)))
        store.librarySession = server.session
        store.applyLibraryAdditions([
            AllstarrLibraryAddition(
                id: "a1", kind: .addition, itemId: "ext-album", unit: .album, state: .adding, progress: 0.1,
                songs: [.init(itemId: "ext-track", state: .adding), .init(itemId: "ext-other", state: .adding)]
            )
        ])
        let loading = Task { await store.refreshLibraryAdditions() }
        await started.wait()
        await store.receive(.libraryAdditionUpdated(id: "a1", itemId: "ext-album", state: .adding, progress: 0.8))
        await store.receive(
            .libraryAdditionUpdated(id: "a1", itemId: "ext-track", state: .added, libraryItemId: "jf-track"))
        await release.open()
        await loading.value

        #expect(store.libraryState(for: "ext-album")?.progress == 0.8)
        #expect(store.libraryState(for: "ext-track")?.state == .added)
        #expect(store.libraryState(for: "ext-track")?.libraryItemId == "jf-track")
        #expect(store.libraryItemIds["ext-track"] == "jf-track")
        #expect(store.libraryState(for: "ext-other")?.state == .added)
        #expect(store.libraryState(for: "ext-new")?.state == .requested)
        let album = try #require(store.libraryAdditions?.first { $0.id == "a1" })
        #expect(album.progress == 0.8)
        #expect(album.songs.first { $0.itemId == "ext-track" }?.state == .added)
        #expect(album.songs.first { $0.itemId == "ext-track" }?.libraryItemId == "jf-track")
        #expect(album.songs.first { $0.itemId == "ext-other" }?.state == .added)
    }

    @Test func aSlowerEmptyListKeepsAnEventUntilTheNextListCanReconcileIt() async {
        let started = LibraryAdditionsGate()
        let release = LibraryAdditionsGate()
        defer { Task { await release.open() } }
        let server = ServerTestSession { request in
            await started.open()
            await release.wait()
            return try libraryResponse(request, body: "[]")
        }
        defer { withExtendedLifetime(server) {} }
        let store = ItemFactsStore(service: libraryService(connection: libraryTestConnection(server)))
        store.librarySession = server.session
        store.applyLibraryAdditions([
            AllstarrLibraryAddition(id: "r1", kind: .request, itemId: "ext-song", unit: .song, state: .requested)
        ])
        let loading = Task { await store.refreshLibraryAdditions() }
        await started.wait()
        await store.receive(.libraryRequestUpdated(id: "r1", itemId: "ext-song", state: .declined))
        await release.open()
        await loading.value
        #expect(store.libraryState(for: "ext-song")?.state == .declined)
        #expect(store.libraryAdditions?.first?.state == .declined)

        await store.refreshLibraryAdditions()
        #expect(store.libraryState(for: "ext-song") == nil)
        #expect(store.libraryAdditions?.isEmpty == true)
    }

    @Test func theFirstListUsesTheEventsJobRatherThanAnOlderRetainedId() async {
        let started = LibraryAdditionsGate()
        let release = LibraryAdditionsGate()
        defer { Task { await release.open() } }
        let server = ServerTestSession { request in
            await started.open()
            await release.wait()
            return try libraryResponse(
                request,
                body: #"""
                    [{"id":"a-old","itemId":"ext-song","state":"failed"},
                     {"id":"r-new","itemId":"ext-song","state":"declined"}]
                    """#)
        }
        defer { withExtendedLifetime(server) {} }
        let store = ItemFactsStore(service: libraryService(connection: libraryTestConnection(server)))
        store.librarySession = server.session
        await store.receive(.libraryAdditionUpdated(id: "a-old", itemId: "ext-song", state: .failed))
        let loading = Task { await store.refreshLibraryAdditions() }
        await started.wait()
        await store.receive(.libraryRequestUpdated(id: "r-new", itemId: "ext-song", state: .requested))
        await release.open()
        await loading.value

        #expect(store.libraryState(for: "ext-song")?.state == .requested)
        #expect(store.libraryAdditions?.map(\.id) == ["r-new"])
        #expect(store.libraryAdditions?.first?.state == .requested)
        store.use(accountId: nil, connection: nil, capabilities: nil)
    }

    @Test func anUnknownJobLeavesAnOlderJobAloneAndRefreshesTheListOnce() async {
        let started = LibraryAdditionsGate()
        let requests = Mutex(0)
        let server = ServerTestSession { request in
            requests.withLock { $0 += 1 }
            await started.open()
            return try libraryResponse(request, body: "[]")
        }
        defer { withExtendedLifetime(server) {} }
        let store = ItemFactsStore(service: libraryService(connection: libraryTestConnection(server)))
        store.librarySession = server.session
        let old = AllstarrLibraryAddition(
            id: "r-old", kind: .request, itemId: "ext-song", unit: .song, state: .declined)
        store.applyLibraryAdditions([old])

        await store.receive(.libraryRequestUpdated(id: "r-new", itemId: "ext-song", state: .requested))
        await store.receive(.libraryRequestUpdated(id: "r-new", itemId: "ext-song", state: .requested))
        #expect(store.libraryState(for: "ext-song")?.requestId == "r-new")
        #expect(store.libraryState(for: "ext-song")?.state == .requested)
        #expect(store.libraryAdditions == [old])
        await started.wait()
        #expect(requests.withLock { $0 } == 1)
        store.use(accountId: nil, connection: nil, capabilities: nil)
    }

    @Test(arguments: [AllstarrLibraryState.State.requested, .adding, .declined, .failed])
    func anEventBeforeTheFirstListParticipatesInMissingItemReconciliation(state: AllstarrLibraryState.State) async {
        let server = ServerTestSession { try libraryResponse($0, body: "[]") }
        defer { withExtendedLifetime(server) {} }
        let store = ItemFactsStore(service: libraryService(connection: libraryTestConnection(server)))
        store.librarySession = server.session
        if state == .requested || state == .declined {
            await store.receive(.libraryRequestUpdated(id: "r1", itemId: "ext-song", state: state))
        } else {
            await store.receive(.libraryAdditionUpdated(id: "a1", itemId: "ext-song", state: state))
        }
        #expect(store.libraryState(for: "ext-song")?.state == state)
        #expect(store.libraryAdditions == nil)

        await store.refreshLibraryAdditions()

        #expect(store.libraryState(for: "ext-song") == nil)
        #expect(store.libraryAdditions?.isEmpty == true)
        store.use(accountId: nil, connection: nil, capabilities: nil)
    }

    @Test func anotherAccountStartsWithNoLibraryState() async {
        let store = ItemFactsStore(service: libraryService())
        await store.receive(.libraryRequestUpdated(id: "r1", itemId: "ext-song", state: .requested))
        store.applyLibraryAdditions([
            AllstarrLibraryAddition(id: "r1", kind: .request, itemId: "ext-song", unit: .song, state: .requested)
        ])
        let changed = Mutex(false)
        _ = withObservationTracking {
            store.libraryState(for: "ext-song")
        } onChange: {
            changed.withLock { $0 = true }
        }

        store.use(accountId: UUID(), connection: libraryConnection, capabilities: nil)

        #expect(changed.withLock { $0 })
        #expect(store.libraryState(for: "ext-song") == nil)
        #expect(store.libraryAdditions == nil)
        #expect(store.libraryItemIds.isEmpty)
    }

    @Test func plainJellyfinHasNoLibraryAdditions() async throws {
        let store = ItemFactsStore()
        await store.refreshLibraryAdditions()
        #expect(try await store.addToLibrary("ext-song", unit: .song) == nil)
        #expect(store.libraryAdditions == nil)
        #expect(!store.isLoadingLibraryAdditions)
    }
}

private let libraryConnection = JellyfinConnection(
    baseURL: URL(string: "https://library.example/jellyfin")!,
    authorization: #"MediaBrowser Client="Songbird", DeviceId="library-device", Token="library-token""#,
    deviceId: "library-device", userId: "library-listener", isAllstarr: true
)

private func libraryService(connection: JellyfinConnection = libraryConnection) -> AllstarrService {
    AllstarrService(
        connection: connection,
        capabilities: libraryCapabilities(),
        transport: NoRequestsTransport()
    )
}

private func libraryCapabilities(version: String = "1") -> AllstarrCapabilities {
    AllstarrCapabilities(
        serverVersion: version, apiVersion: 2, features: ["libraryAdditions": true],
        libraryAdditions: AllstarrCapabilities.LibraryAdditions(canAddDirectly: false, requiresApproval: true)
    )
}

private func libraryTestConnection(
    _ server: ServerTestSession, authorization: String = "library-token"
) -> JellyfinConnection {
    JellyfinConnection(
        baseURL: server.address, authorization: authorization,
        deviceId: libraryConnection.deviceId, userId: libraryConnection.userId, isAllstarr: true
    )
}

private func libraryResponse(_ request: URLRequest, body: String, status: Int = 200) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    let response = try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
        ))
    return (response, Data(body.utf8))
}

private struct LibraryAddRequest: Decodable {
    let itemId: String
    let unit: String
}

private func libraryRequestBody(_ request: URLRequest) throws -> Data {
    if let body = request.httpBody { return body }
    let stream = try #require(request.httpBodyStream)
    stream.open()
    defer { stream.close() }
    var body = Data()
    let capacity = 1_024
    var buffer = [UInt8](repeating: 0, count: capacity)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: capacity)
        guard count >= 0 else { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
        guard count > 0 else { break }
        body.append(contentsOf: buffer.prefix(count))
    }
    return body
}

private actor LibraryAdditionsGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

/// Library state comes from events and lists here; nothing should reach the generated client.
private struct NoRequestsTransport: ClientTransport {
    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        Issue.record("Unexpected request: \(operationID)")
        throw URLError(.badServerResponse)
    }
}

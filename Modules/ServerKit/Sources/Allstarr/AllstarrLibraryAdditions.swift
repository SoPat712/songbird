import SongbirdModels
import Foundation

/// allstarr's library additions routes: add a streaming song or album to the listener's library or ask
/// for it, list the listener's adds and requests, and cancel one. The server decides whether an add goes
/// straight in or waits for an admin, who approves it in allstarr's web dashboard, not in Songbird.
/// Answers are read leniently: missing fields stay unknown, and a row that can't be read is left out instead
/// of failing the list.
///
/// v2's routes run the same adds: its rows spell `itemId` and `requestedItemId` as v2 ids and carry the older ids
/// as `aliases`, and a cancellation is `DELETE /{id}` where v1's is `POST /{id}/cancel`.
public struct AllstarrLibraryAdditions: Sendable {
    static let path = "allstarr/v1/library/additions"
    static let v2Path = "allstarr/v2/library/additions"
    private let client: AllstarrJSONClient
    private let session: URLSession
    private let usesV2: Bool
    private var path: String { usesV2 ? Self.v2Path : Self.path }

    /// Calls allstarr with the connection's authorization and transport security.
    public init(connection: JellyfinConnection, usesV2: Bool = false, session: URLSession = .api) {
        client = AllstarrJSONClient(connection: connection, session: session)
        self.session = session
        self.usesV2 = usesV2
    }

    /// Adds `itemId` to the library or asks for it, and returns allstarr's receipt. A retry with the same
    /// idempotency key counts once, so an add whose answer was lost isn't made twice.
    public func add(
        itemId: String, unit: AllstarrLibraryUnit, note: String? = nil, idempotencyKey: String
    ) async throws -> AllstarrLibraryAdditionReceipt {
        let body = AddBody(itemId: itemId, unit: unit.rawValue)
        return try await sendReceipt(path, body: JSONEncoder().encode(body), idempotencyKey: idempotencyKey)
    }

    /// The listener's adds and requests, optionally only those in `state`, in the server's order.
    public func list(state: AllstarrLibraryState.State? = nil) async throws -> [AllstarrLibraryAddition] {
        let additions = try await client.get(path, as: ListBody.self).additions
        return state.map { state in additions.filter { $0.state == state } } ?? additions
    }

    /// Cancels an add on its way or a request still waiting for approval, returning its resulting state.
    @discardableResult
    public func cancel(id: String) async throws -> AllstarrLibraryAdditionReceipt {
        usesV2
            ? try await sendReceipt("\(path)/\(id)", method: "DELETE", isCancellation: true)
            : try await sendReceipt("\(path)/\(id)/cancel", isCancellation: true)
    }

    /// Reads a list answer the way `list` does, so tests can check the lenient reading without a server.
    static func additions(from data: Data) throws -> [AllstarrLibraryAddition] {
        try JSONDecoder().decode(ListBody.self, from: data).additions
    }

    /// Reads an add's answer the way `add` does.
    static func receipt(from data: Data) throws -> AllstarrLibraryAdditionReceipt {
        try JSONDecoder().decode(ReceiptBody.self, from: data).receipt
    }

    /// Reads one listed or event-provided add, leaving an incomplete or unknown-state row out.
    static func addition(from data: Data) throws -> AllstarrLibraryAddition? {
        try JSONDecoder().decode(AdditionBody.self, from: data).addition
    }

    private func sendReceipt(
        _ path: String, method: String = "POST", body: Data? = nil, idempotencyKey: String? = nil,
        isCancellation: Bool = false
    ) async throws -> AllstarrLibraryAdditionReceipt {
        let connection = client.connection
        let base = connection.baseURL.appendingPathComponent("", isDirectory: true)
        guard let components = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false),
              let url = components.url else {
            throw AllstarrServiceError.invalidRequest("Bad allstarr path \(path)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        // Accepting an add can wait on the server's lookup of the album's names: 2-4 s as a rule and up to about
        // 15 s at worst (Allstarr d4b713cc, 2026-11-19). Giving up at 20 s left that no room.
        request.timeoutInterval = 30
        connection.customHeaders.apply(to: &request)
        request.setValue(connection.authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        if let idempotencyKey { request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key") }
        try Task.checkCancellation()
        // An add or a cancellation is sent once, through the same transport security policy as the shared JSON client.
        let (data, response) = try await connection.securityPolicy.data(for: request, session: session)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw AllstarrServiceError.unavailable }
        guard (200..<300).contains(http.statusCode) else {
            let error = try? JSONDecoder().decode(LibraryErrorBody.self, from: data)
            // Whatever the server says about a refusal is kept, at any status, so the listener is told that and
            // not to check a connection that is fine. Two answers keep their own meaning: a 404 (the add or the
            // item is gone) and a cancellation's conflict over a run another listener shares.
            let isSharedRun = isCancellation && http.statusCode == 409 && error?.isSetupError != true
            if let message = error?.message, http.statusCode != 404, !isSharedRun {
                throw AllstarrServiceError.server(statusCode: http.statusCode, code: error?.code, message: message)
            }
            throw AllstarrServiceError.response(status: http.statusCode, data: data)
        }
        // A successful action with an unreadable answer is reconciled by the next list.
        return (try? Self.receipt(from: data)) ?? AllstarrLibraryAdditionReceipt(id: nil, kind: nil, state: nil)
    }
}

// MARK: - Wire format

private struct AddBody: Encodable, Sendable {
    let itemId: String
    let unit: String
}

/// An add's 202 or cancellation's 200 answer. A missing kind is read from the state or request id.
private struct ReceiptBody: Decodable, Sendable {
    let receipt: AllstarrLibraryAdditionReceipt

    private enum Key: String, CodingKey {
        case id, kind, itemId, requestedItemId, unit, state, progress, libraryItemId, reason, additionId, requestId
        case aliases
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        let state = libraryText(container, .state).flatMap(AllstarrLibraryState.State.init(serverValue:))
        let hasState = container.contains(.state) && (try? container.decodeNil(forKey: .state)) != true
        let requestId = libraryText(container, .requestId)
        let kind: AllstarrLibraryAddition.Kind? = libraryText(container, .kind).flatMap(AllstarrLibraryAddition.Kind.init(rawValue:))
            ?? (requestId != nil ? .request : state.map { $0 == .requested || $0 == .declined ? .request : .addition })
        let id = libraryText(container, .id) ?? libraryText(container, .additionId) ?? requestId
        receipt = AllstarrLibraryAdditionReceipt(
            id: id, kind: kind, state: state,
            itemId: libraryText(container, .itemId),
            requestedItemId: libraryText(container, .requestedItemId),
            unit: libraryText(container, .unit).flatMap(AllstarrLibraryUnit.init(rawValue:)),
            progress: try? container.decodeIfPresent(Double.self, forKey: .progress),
            libraryItemId: libraryText(container, .libraryItemId),
            reason: libraryText(container, .reason),
            aliases: libraryAliases(container, .aliases),
            allowsStateInference: !hasState || state != nil
        )
    }
}

/// Keeps actionable setup messages while leaving a cancellation's shared-run conflict distinct.
private struct LibraryErrorBody: Decodable {
    let code: String?
    let message: String?

    private enum Key: String, CodingKey {
        case code, message, error
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        code = libraryText(container, .code)
        message = [libraryText(container, .message), libraryText(container, .error)]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    var isSetupError: Bool {
        let code = code?.lowercased().filter { $0.isLetter || $0.isNumber } ?? ""
        if ["setup", "configur", "librarypath", "downloadpath", "destination"].contains(where: code.contains) {
            return true
        }
        let message = message?.lowercased() ?? ""
        return ["setup", "set up", "configur", "library path", "library folder", "download path", "destination"]
            .contains(where: message.contains)
    }
}

/// A bare array; legacy `additions` and `items` envelopes read the same.
private struct ListBody: Decodable, Sendable {
    let additions: [AllstarrLibraryAddition]

    private enum Key: String, CodingKey {
        case additions, items
    }

    init(from decoder: any Decoder) throws {
        let rows: [Lenient<AdditionBody>]
        if let container = try? decoder.container(keyedBy: Key.self) {
            let additions = try container.decodeIfPresent([Lenient<AdditionBody>].self, forKey: .additions)
            let items = try container.decodeIfPresent([Lenient<AdditionBody>].self, forKey: .items)
            rows = additions ?? items ?? []
        } else {
            rows = try decoder.singleValueContainer().decode([Lenient<AdditionBody>].self)
        }
        additions = rows.compactMap { $0.value?.addition }
    }
}

/// One listed add or request. Only its id, item and state are needed; a row without them is left out.
private struct AdditionBody: Decodable {
    let addition: AllstarrLibraryAddition?

    private enum Key: String, CodingKey {
        case id, kind, itemId, requestedItemId, unit, state, progress, libraryItemId, reason, note, title, artist, createdAt, songs
        case additionId, requestId, aliases
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        let requestId = libraryText(container, .requestId)
        guard let id = libraryText(container, .id) ?? libraryText(container, .additionId) ?? requestId,
              let itemId = libraryText(container, .itemId),
              let state = libraryText(container, .state).flatMap(AllstarrLibraryState.State.init(serverValue:)) else {
            addition = nil
            return
        }
        let kind: AllstarrLibraryAddition.Kind = libraryText(container, .kind).flatMap(AllstarrLibraryAddition.Kind.init(rawValue:))
            ?? (state == .requested || state == .declined || requestId != nil ? .request : .addition)
        let songs = (try? container.decodeIfPresent([Lenient<SongBody>].self, forKey: .songs)) ?? []
        let createdAt = libraryText(container, .createdAt).flatMap { try? ServerDateTranscoder().decode($0) }
        addition = AllstarrLibraryAddition(
            id: id, kind: kind, itemId: itemId,
            unit: libraryText(container, .unit).flatMap(AllstarrLibraryUnit.init(rawValue:)) ?? .song,
            state: state,
            requestedItemId: libraryText(container, .requestedItemId),
            progress: try? container.decodeIfPresent(Double.self, forKey: .progress),
            libraryItemId: libraryText(container, .libraryItemId),
            reason: libraryText(container, .reason),
            note: libraryText(container, .note),
            title: libraryText(container, .title),
            artist: libraryText(container, .artist),
            createdAt: createdAt,
            songs: songs.compactMap { $0.value?.song },
            aliases: libraryAliases(container, .aliases)
        )
    }
}

private struct SongBody: Decodable {
    let song: AllstarrLibraryAddition.Song?

    private enum Key: String, CodingKey {
        case itemId, state, libraryItemId, reason
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        guard let itemId = libraryText(container, .itemId),
              let state = libraryText(container, .state).flatMap(AllstarrLibraryState.State.init(serverValue:)) else {
            song = nil
            return
        }
        song = AllstarrLibraryAddition.Song(
            itemId: itemId, state: state,
            libraryItemId: libraryText(container, .libraryItemId), reason: libraryText(container, .reason)
        )
    }
}

/// Decodes an element without letting a bad one fail the whole array.
private struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}

/// v2's older ids of a row's item, or none where the server sent no list.
private func libraryAliases<Key: CodingKey>(_ container: KeyedDecodingContainer<Key>, _ key: Key) -> [String] {
    ((try? container.decodeIfPresent([Lenient<String>].self, forKey: key)) ?? nil)?
        .compactMap(\.value).filter { !$0.isEmpty } ?? []
}

/// A field as text: a string as sent, a whole number written out, anything else (or nothing) nil.
private func libraryText<Key: CodingKey>(_ container: KeyedDecodingContainer<Key>, _ key: Key) -> String? {
    if let text = try? container.decodeIfPresent(String.self, forKey: key) { return text }
    if let number = try? container.decodeIfPresent(Int64.self, forKey: key) { return String(number) }
    return nil
}

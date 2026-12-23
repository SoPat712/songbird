import Foundation
import Network
import Persistence
import ServerKit
import Synchronization
import Testing

@testable import Player

/// Jellyfin adds a play with every start it is told of, so a start whose answer was lost isn't sent a second time.
@Suite(.patientLimit)
struct LostReplyTests {
    @Test func aStartThatWentOutIsNotSentAgainWhenItsAnswerIsLost() async throws {
        let server = try await SilentServer.start()
        defer { server.stop() }
        try await URLSessionReportTransport().send(report("started"), connection: connection(server.port))
        #expect(server.requests == ["/Sessions/Playing"])
    }

    @Test func otherReportsAreSentAgain() async throws {
        let server = try await SilentServer.start()
        defer { server.stop() }
        for kind in ["progress", "stopped"] {
            await #expect(throws: URLError.self) {
                try await URLSessionReportTransport().send(report(kind), connection: connection(server.port))
            }
        }
        // allstarr knows a play by its session, so a start it already has does no harm.
        await #expect(throws: URLError.self) {
            try await URLSessionReportTransport()
                .send(report("started"), connection: connection(server.port, isAllstarr: true))
        }
    }

    @Test func aStartThatNeverWentOutIsKept() async throws {
        let server = try await SilentServer.start()
        let port = server.port
        server.stop()
        await #expect(throws: URLError.self) {
            try await URLSessionReportTransport().send(report("started"), connection: connection(port))
        }
    }

    private func report(_ kind: String) -> PendingReportRecord {
        PendingReportRecord(
            accountId: UUID(), sessionId: "session", itemId: "song", kind: kind, position: 0, isPaused: false,
            method: "DirectPlay")
    }

    private func connection(_ port: UInt16, isAllstarr: Bool = false) throws -> JellyfinConnection {
        JellyfinConnection(
            baseURL: try #require(URL(string: "http://127.0.0.1:\(port)")), authorization: "test-authorization",
            deviceId: "device", userId: "user", isAllstarr: isAllstarr)
    }
}

/// Reads each request to its end and hangs up without an answer.
private final class SilentServer: Sendable {
    private let listener: NWListener
    private let received = Mutex<[String]>([])
    let port: UInt16

    var requests: [String] { received.withLock { $0 } }

    static func start() async throws -> SilentServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let connections = AsyncStream<NWConnection>.makeStream()
        listener.newConnectionHandler = { connections.continuation.yield($0) }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let waiting = Mutex<CheckedContinuation<UInt16, any Error>?>(continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    waiting.withLock {
                        $0?.resume(returning: listener.port?.rawValue ?? 0)
                        $0 = nil
                    }
                case .failed(let error):
                    waiting.withLock {
                        $0?.resume(throwing: error)
                        $0 = nil
                    }
                default: break
                }
            }
            listener.start(queue: .global())
        }
        let server = SilentServer(listener: listener, port: port)
        Task { for await connection in connections.stream { server.take(connection) } }
        return server
    }

    private init(listener: NWListener, port: UInt16) {
        self.listener = listener
        self.port = port
    }

    func stop() { listener.cancel() }

    private func take(_ connection: NWConnection) {
        connection.start(queue: .global())
        read(connection, so: Data())
    }

    private func read(_ connection: NWConnection, so far: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            let all = far + (data ?? Data())
            let text = String(bytes: all, encoding: .utf8) ?? ""
            let parts = text.components(separatedBy: "\r\n\r\n")
            let length = parts[0].split(separator: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) }
            if parts.count > 1, let length, parts[1].utf8.count >= length {
                self.received.withLock { $0.append(String(text.split(separator: " ")[1])) }
                // Long enough for the phone to note that its request went out.
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { connection.cancel() }
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                self.read(connection, so: all)
            }
        }
    }
}

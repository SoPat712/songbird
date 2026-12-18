import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

@MainActor
struct AllstarrEventDeliveryTests {
    @Test func delayedSubscriberReceivesResyncAfterOverflow() async throws {
        let events = eventDeliverySource()
        let stream = events.events()
        for index in 0..<200 {
            events.publish(.lyricsUpdated(itemId: "song-\(index)", revision: .init(personal: nil, household: nil)))
        }
        // A final marker bounds iteration without relying on timers or a network stream.
        let marker = AllstarrEvent.playbackUpdated(itemId: "end")
        events.publish(marker)
        var received: [AllstarrEvent] = []
        for await event in stream {
            received.append(event)
            if event == marker { break }
        }
        #expect(received.contains(.resync))
        #expect(received.count <= 64)
        #expect(received.contains(.lyricsUpdated(itemId: "song-199", revision: .init(personal: nil, household: nil))))
    }

    /// The event stream: a dropped connection resumes from the last frame it read and is sent what it missed, so
    /// nothing is reloaded; a cursor too old to replay from is answered with "resync", which reloads.
    @Test func aStreamResumesFromItsCursorInsteadOfReloading() async throws {
        let cursors = Mutex<[String?]>([])
        let server = ServerTestSession.streaming { request in
            let connection = cursors.withLock { asked -> Int in
                asked.append(request.value(forHTTPHeaderField: "Last-Event-ID"))
                return asked.count
            }
            let url = try #require(request.url)
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream"]
                ))
            let frames: String
            switch connection {
            case 1:
                frames =
                    "id: 7\nevent: ready\ndata: {}\n\n"
                    + "id: 8\nevent: match.updated\ndata: {\"trackId\":\"trk_1\",\"aliases\":[\"song\"],\"state\":\"matched\"}\n\n"
            case 2:
                // What was missed while the connection was down, then the frame that says it is live again.
                frames =
                    "id: 9\nevent: keep.updated\ndata: {\"trackId\":\"trk_1\",\"aliases\":[],\"state\":\"kept\"}\n\n"
                    + "id: 10\nevent: ready\ndata: {}\n\n"
            default:
                frames = "id: 11\nevent: resync\ndata: {}\n\nid: 12\nevent: ready\ndata: {}\n\n"
            }
            return (
                response,
                AsyncThrowingStream { continuation in
                    continuation.yield(Data(frames.utf8))
                    continuation.finish()
                }
            )
        }
        defer { withExtendedLifetime(server) {} }
        let events = AllstarrEvents(
            service: AllstarrService(
                connection: JellyfinConnection(
                    baseURL: server.address, authorization: "test-token", deviceId: "device", userId: "listener",
                    isAllstarr: true
                ),
                capabilities: AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["events": true])
            ), session: server.session)
        let stream = events.events()
        events.start()
        defer { events.stop() }

        var received: [AllstarrEvent] = []
        for await event in stream {
            received.append(event)
            if event == .resync { break }
        }

        // The song is told by each of its ids; the first two connections reload nothing.
        #expect(
            received == [
                .matchUpdated(itemId: "trk_1", state: "matched"), .matchUpdated(itemId: "song", state: "matched"),
                .keepUpdated(itemId: "trk_1", state: .kept, progress: nil),
                .resync,
            ])
        let asked = cursors.withLock { $0 }
        #expect(asked.prefix(3) == [nil, "8", "10"])
    }

    /// A stream the server refuses for a moment (seen live: a 401 to the app's own authorization) is asked for again
    /// on the same route after a pause; allstarr has no other stream to turn to.
    @Test func aRefusedStreamIsAskedForAgainOnItsOwnRoute() async throws {
        let paths = Mutex<[String]>([])
        let server = ServerTestSession.streaming { request in
            let url = try #require(request.url)
            let refused = paths.withLock { paths in
                paths.append(url.path())
                return paths.count == 1
            }
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: refused ? 401 : 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": refused ? "application/json" : "text/event-stream"]
                ))
            let body =
                refused
                ? #"{"code":"unauthorized","error":"A valid Jellyfin user token is required."}"#
                : "event: ready\ndata: {}\n\nevent: playback.updated\ndata: {\"itemId\":\"song\"}\n\n"
            return (
                response,
                AsyncThrowingStream { continuation in
                    continuation.yield(Data(body.utf8))
                    continuation.finish()
                }
            )
        }
        defer { withExtendedLifetime(server) {} }
        let events = AllstarrEvents(
            service: AllstarrService(
                connection: JellyfinConnection(
                    baseURL: server.address, authorization: "test-token", deviceId: "device", userId: "listener",
                    isAllstarr: true
                ),
                capabilities: AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["events": true])
            ), session: server.session)
        let stream = events.events()
        events.start()
        defer { events.stop() }

        var received: [AllstarrEvent] = []
        for await event in stream {
            received.append(event)
            break
        }

        #expect(received == [.playbackUpdated(itemId: "song")])
        #expect(paths.withLock { Array($0.prefix(2)) } == ["/allstarr/v1/events", "/allstarr/v1/events"])
    }

    @Test func subscribersRetainIndependentInvalidationsAndReadyFrames() async {
        let events = eventDeliverySource()
        let first = events.events()
        let second = events.events()
        let hints: [AllstarrEvent] = [
            .resync,
            .matchUpdated(itemId: "one", state: "matched"),
            .mixUpdated(mixId: "daily"),
            .releasesUpdated(count: 1),
        ]
        for hint in hints { events.publish(hint) }
        for stream in [first, second] {
            var received: [AllstarrEvent] = []
            for await event in stream {
                received.append(event)
                if received.count == hints.count { break }
            }
            #expect(received == hints)
        }
        #expect(events.resyncCount == 1)
    }
}

@MainActor
private func eventDeliverySource() -> AllstarrEvents {
    AllstarrEvents(
        service: AllstarrService(
            connection: JellyfinConnection(
                baseURL: URL(string: "https://music.example")!, authorization: "test-token",
                deviceId: "device", userId: "listener", isAllstarr: true
            ),
            capabilities: AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["events": true])
        ))
}

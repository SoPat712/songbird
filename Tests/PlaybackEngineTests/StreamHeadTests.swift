import Foundation
import Synchronization
import Testing

@testable import PlaybackEngine

/// The first seconds of upcoming songs fetched ahead, and streams that share one session.
@Suite(.patientLimit)
struct StreamHeadTests {
    private static func body(_ count: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: ($0 * 31) ^ ($0 >> 8)) })
    }

    @Test func aHeadIsTheFilesFirstBytesAndItsLength() async throws {
        let data = Self.body(300 * 1024)
        let path = "/head-\(UUID().uuidString)"
        let url = RangeServer.register(data, path: path)
        let sessions = StreamSessions(configuration: RangeServer.configuration)
        defer { sessions.finish() }

        let head = try await StreamHeads.fetch(
            url: url, headers: [:], count: 64 * 1024, validate: { _ in }, sessions: sessions)

        #expect(head.bytes == data.prefix(64 * 1024))
        #expect(head.length == Int64(data.count))
        #expect(RangeServer.requestedRanges(path) == ["bytes=0-65535"])
        #expect(RangeServer.cancellations(path) == 0)
    }

    @Test func aFileNoLongerThanTheHeadGivesNone() async throws {
        let data = Self.body(16 * 1024)
        let url = RangeServer.register(data, path: "/short-\(UUID().uuidString)")
        let sessions = StreamSessions(configuration: RangeServer.configuration)
        defer { sessions.finish() }

        await #expect(throws: (any Error).self) {
            try await StreamHeads.fetch(
                url: url, headers: [:], count: 64 * 1024, validate: { _ in }, sessions: sessions)
        }
    }

    @Test func aHeadRefusesAnAddressTheAccountDoesNotAllow() async throws {
        let url = RangeServer.register(Self.body(128 * 1024), path: "/refused-\(UUID().uuidString)")
        let sessions = StreamSessions(configuration: RangeServer.configuration)
        defer { sessions.finish() }

        await #expect(throws: URLError.self) {
            try await StreamHeads.fetch(
                url: url, headers: [:], count: 1024,
                validate: { _ in throw URLError(.appTransportSecurityRequiresSecureConnection) },
                sessions: sessions
            )
        }
        #expect(RangeServer.requestedRanges(url.path()).isEmpty)
    }

    @Test func aStreamStartedFromAHeadReadsItAtOnceAndAsksOnlyForTheRest() async throws {
        let data = Self.body(400 * 1024)
        let path = "/rest-\(UUID().uuidString)"
        let url = RangeServer.register(data, path: path)
        let head = StreamHead(bytes: data.prefix(64 * 1024), length: Int64(data.count))
        let cache = try StreamCache.withHead(head) {
            try StreamCache(url: url, configuration: RangeServer.configuration)
        }
        defer { cache.cancel() }

        // The head reads before any request.
        #expect(cache.knownLength == Int64(data.count))
        #expect(try cache.lengthFromResponse() == Int64(data.count))
        #expect(try read(cache, at: 1_000, count: 4_096) == data.subdata(in: 1_000..<5_096))
        #expect(cache.requestsMade == 0)

        cache.start()
        try #require(await waitFor { cache.isCached(0..<Int64(data.count)) })
        #expect(RangeServer.requestedRanges(path) == ["bytes=65536-"])
        #expect(try read(cache, at: data.count - 2_048, count: 2_048) == data.suffix(2_048))
    }

    @Test func aStreamStartedFromAHeadReportsTheWholeFileOnceTheRestArrives() async throws {
        let data = Self.body(256 * 1024)
        let url = RangeServer.register(data, path: "/whole-\(UUID().uuidString)")
        let head = StreamHead(bytes: data.prefix(32 * 1024), length: Int64(data.count))
        let finished = Mutex<Data?>(nil)
        let cache = try StreamCache.withCompletion({ file in
            finished.withLock { $0 = file.flatMap { try? Data(contentsOf: $0) } }
        }) {
            try StreamCache.withHead(head) { try StreamCache(url: url, configuration: RangeServer.configuration) }
        }
        defer { cache.cancel() }

        cache.start()
        try #require(await waitFor { finished.withLock { $0 } != nil })
        #expect(finished.withLock { $0 } == data)
    }

    @Test func aFileThatChangedSinceItsHeadFailsTheStream() async throws {
        let data = Self.body(200 * 1024)
        let url = RangeServer.register(data, path: "/changed-\(UUID().uuidString)")
        let head = StreamHead(bytes: data.prefix(32 * 1024), length: Int64(data.count) + 1)
        let cache = try StreamCache.withHead(head) {
            try StreamCache(url: url, configuration: RangeServer.configuration)
        }
        defer { cache.cancel() }

        cache.start()
        #expect(throws: StreamCache.Failure.headMismatch) {
            try read(cache, at: 64 * 1024, count: 1_024)
        }
    }

    /// Without its own copy of a song, Allstarr may take a later range from another service, whose bytes differ.
    @Test func theRestMustComeFromTheServiceTheHeadCameFrom() async throws {
        let data = Self.body(200 * 1024)
        let path = "/provider-\(UUID().uuidString)"
        let url = RangeServer.register(data, path: path, provider: "qobuz")
        let sessions = StreamSessions(configuration: RangeServer.configuration)
        defer { sessions.finish() }
        let head = try await StreamHeads.fetch(
            url: url, headers: [:], count: 32 * 1024, validate: { _ in }, sessions: sessions)
        #expect(head.provider == "qobuz")

        let same = try StreamCache.withHead(head) {
            try StreamCache(url: url, configuration: RangeServer.configuration)
        }
        defer { same.cancel() }
        same.start()
        try #require(await waitFor { same.isCached(0..<Int64(data.count)) })

        let other = StreamHead(bytes: head.bytes, length: head.length, provider: "deezer")
        let changed = try StreamCache.withHead(other) {
            try StreamCache(url: url, configuration: RangeServer.configuration)
        }
        defer { changed.cancel() }
        changed.start()
        #expect(throws: StreamCache.Failure.headMismatch) {
            try read(changed, at: 64 * 1024, count: 1_024)
        }
    }

    /// A song whose later part comes from another service, or another file, starts again instead of playing noise.
    @Test(arguments: [true, false])
    func aLaterRangeOfAnotherFileFailsTheStream(anotherService: Bool) async throws {
        let data = Self.body(3 * 1024 * 1024)
        let path = "/later-\(UUID().uuidString)"
        let url = RangeServer.register(data, path: path, stallAfter: 64 * 1024, provider: "qobuz")
        let cache = try StreamCache(url: url, configuration: RangeServer.configuration)
        defer { cache.cancel() }
        cache.start()
        try #require(await waitFor { cache.isCached(0..<(64 * 1024)) })

        _ = RangeServer.register(
            anotherService ? data : data + Data([0]), path: path, provider: anotherService ? "deezer" : "qobuz")
        #expect(throws: StreamCache.Failure.headMismatch) {
            try read(cache, at: 2 * 1024 * 1024, count: 1_024)
        }
    }

    @Test func streamsSharingASessionEachGetTheirOwnBytesAndCancellingOneLeavesTheSession() async throws {
        let sessions = StreamSessions(configuration: RangeServer.configuration, isShared: true)
        let first = Self.body(300 * 1024)
        let second = Data(Self.body(200 * 1024).reversed())
        let firstURL = RangeServer.register(first, path: "/shared-a-\(UUID().uuidString)")
        let secondURL = RangeServer.register(second, path: "/shared-b-\(UUID().uuidString)")
        let one = try StreamCache(
            url: firstURL, configuration: RangeServer.configuration, sessions: sessions,
            reconnectPolicy: StreamReconnectPolicy()
        )
        let two = try StreamCache(
            url: secondURL, configuration: RangeServer.configuration, sessions: sessions,
            reconnectPolicy: StreamReconnectPolicy()
        )
        one.start()
        two.start()
        try #require(await waitFor { one.isCached(0..<Int64(first.count)) && two.isCached(0..<Int64(second.count)) })
        #expect(try read(one, at: 0, count: first.count) == first)
        #expect(try read(two, at: 0, count: second.count) == second)
        one.cancel()
        two.cancel()
        try #require(await waitFor { sessions.runningRequests == 0 })

        // The shared session outlives the streams that used it.
        let third = Self.body(64 * 1024)
        let thirdURL = RangeServer.register(third, path: "/shared-c-\(UUID().uuidString)")
        let three = try StreamCache(
            url: thirdURL, configuration: RangeServer.configuration, sessions: sessions,
            reconnectPolicy: StreamReconnectPolicy()
        )
        defer { three.cancel() }
        three.start()
        try #require(await waitFor { three.isCached(0..<Int64(third.count)) })
        #expect(try read(three, at: 0, count: third.count) == third)
    }

    private func read(_ cache: StreamCache, at offset: Int, count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let read = try bytes.withUnsafeMutableBytes {
            try cache.read(into: $0.baseAddress!, offset: Int64(offset), count: count)
        }
        return Data(bytes.prefix(read))
    }

    private func waitFor(_ predicate: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while !predicate(), ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(5)) } catch { return false }
        }
        return predicate()
    }
}

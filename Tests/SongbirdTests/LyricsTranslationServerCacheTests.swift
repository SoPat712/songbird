import Foundation
import Synchronization
import Testing

struct LyricsTranslationServerCacheTests {
    @Test func cachedServerResultsAreReturnedWithoutAConnection() async throws {
        let directory = URL.temporaryDirectory.appending(
            path: "Offline server translation \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en", accountID: UUID())
        let lines = ["Uno"]
        let server = [0: "One"]
        let cache = LyricsTranslationCache(directory: directory)
        try await cache.storeServerTranslations(server, for: key, lines: lines)

        let reopened = LyricsTranslationCache(directory: directory)
        let prepared = await reopened.preparation(for: key, lines: lines)
        let result = try await reopened.serverTranslations(for: key, lines: lines, load: nil)

        #expect(!prepared.isAvailable)
        #expect(prepared.serverTranslations == server)
        #expect(result == server)
    }

    @Test func anOfflineCacheMissStillAllowsALaterServerRequest() async throws {
        let directory = URL.temporaryDirectory.appending(
            path: "Uncached offline translation \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en")
        let lines = ["평온한 오후"]
        let cache = LyricsTranslationCache(directory: directory)

        let offline = try await cache.serverTranslations(for: key, lines: lines, load: nil)
        let prepared = await cache.preparation(for: key, lines: lines)
        let online = try await cache.serverTranslations(for: key, lines: lines) { [0: "A peaceful afternoon"] }

        #expect(offline.isEmpty)
        #expect(prepared.serverTranslations == nil)
        #expect(online == [0: "A peaceful afternoon"])
    }

    @Test(arguments: [true, false])
    func serverAndDeviceResultsSurviveEitherWriteOrderAndReopening(serverFirst: Bool) async throws {
        let directory = URL.temporaryDirectory.appending(
            path: "Translation sources \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en")
        let lines = ["평온한 오후", "별빛이 우리를 기다려", "평온한 오후"]
        let cache = LyricsTranslationCache(directory: directory)
        let server = [0: "Server afternoon", 1: "Server starlight"]
        let device = [0: "A peaceful afternoon", 1: "The starlight waits for us"]
        if serverFirst {
            try await cache.storeServerTranslations(server, for: key, lines: lines)
            try await cache.store(device, for: key, lines: lines)
        } else {
            try await cache.store(device, for: key, lines: lines)
            try await cache.storeServerTranslations(server, for: key, lines: lines)
        }

        let reopened = LyricsTranslationCache(directory: directory)
        let prepared = await reopened.preparation(for: key, lines: lines)

        #expect(prepared.serverTranslations == server)
        #expect(
            prepared.translations == [
                0: "A peaceful afternoon", 1: "The starlight waits for us", 2: "A peaceful afternoon",
            ])
    }

    @Test func serverResultsNeedNoDeviceDetectionButMustSaySomethingNew() async throws {
        let directory = URL.temporaryDirectory.appending(
            path: "Server translation selection \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en")
        let lines = ["Baby give it to me", "Uno", "(La la la la)"]
        let server = [0: "Baby give it to me now", 1: "Uno", 2: "(La la la la la)"]
        let cache = LyricsTranslationCache(directory: directory)
        let first = try await cache.serverTranslations(for: key, lines: lines) { server }

        let reopened = LyricsTranslationCache(directory: directory)
        let prepared = await reopened.preparation(for: key, lines: lines)
        let changed = await reopened.preparation(for: key, lines: ["A different lyrics version"])

        #expect(first == [0: "Baby give it to me now"])
        #expect(prepared.serverTranslations == first)
        #expect(prepared.translations == nil)
        #expect(changed.serverTranslations == nil)
    }

    @Test func existingDeviceCacheWithoutServerFieldStillLoads() async throws {
        struct DeviceEntry: Encodable {
            let key: LyricsTranslationCacheKey
            let sourceLines: [String]
            let plan: LyricsTranslationPlan
            let translations: [Int: String]
        }
        let directory = URL.temporaryDirectory.appending(
            path: "Earlier translation cache \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en")
        let lines = ["평온한 오후"]
        let entry = DeviceEntry(
            key: key, sourceLines: lines,
            plan: LyricsTranslationPlan(
                targetLanguage: "en", lines: [.init(index: 0, text: lines[0], sourceLanguage: "ko")]),
            translations: [0: "A peaceful afternoon"]
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(entry).write(to: directory.appendingPathComponent(key.fileName))

        let cache = LyricsTranslationCache(directory: directory)
        let prepared = await cache.preparation(for: key, lines: lines)

        #expect(prepared.translations == entry.translations)
        #expect(prepared.serverTranslations == nil)
    }

    @Test func concurrentAndRepeatedServerReadsUseOneLoad() async throws {
        let directory = URL.temporaryDirectory.appending(
            path: "Shared translation request \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = LyricsTranslationCache(directory: directory)
        let key = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en")
        let lines = ["평온한 오후"]
        let calls = Mutex(0)
        let load: @Sendable () async throws -> [Int: String] = {
            calls.withLock { $0 += 1 }
            await Task.yield()
            return [0: "A peaceful afternoon"]
        }

        async let first = cache.serverTranslations(for: key, lines: lines, load: load)
        async let second = cache.serverTranslations(for: key, lines: lines, load: load)
        let (firstResult, secondResult) = try await (first, second)
        let repeated = try await cache.serverTranslations(for: key, lines: lines, load: load)
        let callCount = calls.withLock { $0 }

        #expect(firstResult == [0: "A peaceful afternoon"])
        #expect(secondResult == firstResult)
        #expect(repeated == firstResult)
        #expect(callCount == 1)
    }

    @Test func failedServerReadsRetryOnTheNextPreparation() async throws {
        let directory = URL.temporaryDirectory.appending(
            path: "Failed translation request \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = LyricsTranslationCache(directory: directory)
        let key = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en")
        let lines = ["평온한 오후"]
        let calls = Mutex(0)
        let load: @Sendable () async throws -> [Int: String] = {
            let attempt = calls.withLock {
                $0 += 1
                return $0
            }
            guard attempt > 1 else { throw TranslationLoadError.unavailable }
            return [0: "A peaceful afternoon"]
        }

        await #expect(throws: TranslationLoadError.unavailable) {
            try await cache.serverTranslations(for: key, lines: lines, load: load)
        }
        let prepared = await cache.preparation(for: key, lines: lines)

        #expect(prepared.serverTranslations == nil)
        #expect(prepared.isAvailable)
        let retried = try await cache.serverTranslations(for: key, lines: lines, load: load)
        let cached = await cache.preparation(for: key, lines: lines)
        let repeated = try await cache.serverTranslations(for: key, lines: lines, load: load)
        let callCount = calls.withLock { $0 }

        #expect(callCount == 2)
        #expect(retried == [0: "A peaceful afternoon"])
        #expect(cached.serverTranslations == retried)
        #expect(repeated == retried)
    }

    @Test func emptyServerResultsStaySeparateFromDeviceAvailability() async throws {
        let directory = URL.temporaryDirectory.appending(
            path: "Empty server translation \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en")
        let lines = ["평온한 오후"]
        let cache = LyricsTranslationCache(directory: directory)
        try await cache.storeServerTranslations([:], for: key, lines: lines)

        let reopened = LyricsTranslationCache(directory: directory)
        let result = try await reopened.serverTranslations(for: key, lines: lines) {
            throw TranslationLoadError.unavailable
        }
        let prepared = await reopened.preparation(for: key, lines: lines)

        #expect(result.isEmpty)
        #expect(prepared.serverTranslations == [:])
        #expect(prepared.translations == nil)
        #expect(prepared.isAvailable)
    }
}

private enum TranslationLoadError: Error, Equatable {
    case unavailable
}

extension LyricsTranslationServerCacheTests {
    private static let lines = ["Mann mast magan", "Bas tera naam dohraaye"]

    @Test func savedServerResultsAreAskedForAgainOnceTheyAreOld() async throws {
        let directory = URL.temporaryDirectory.appending(path: "Translation age \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en")
        let cache = LyricsTranslationCache(directory: directory)

        // Nothing saved is the first read's business, not a refresh.
        #expect(await !cache.serverRefreshIsDue(for: key, lines: Self.lines))
        try await cache.storeServerTranslations([1: "Just repeat your name"], for: key, lines: Self.lines)
        #expect(await !cache.serverRefreshIsDue(for: key, lines: Self.lines))
        let later = Date.now.addingTimeInterval(LyricsTranslationCache.serverFreshness + 1)
        #expect(await cache.serverRefreshIsDue(for: key, lines: Self.lines, now: later))

        // The server has since learned to translate the romanized line.
        let better = [0: "My heart is lost in joy", 1: "Just repeat your name"]
        #expect(try await cache.refreshServerTranslations(for: key, lines: Self.lines) { better })
        #expect(await cache.preparation(for: key, lines: Self.lines).serverTranslations == better)
        #expect(try await !cache.refreshServerTranslations(for: key, lines: Self.lines) { better })
        #expect(
            await LyricsTranslationCache(directory: directory).preparation(for: key, lines: Self.lines)
                .serverTranslations == better)
    }

    @Test func anUpdatedServerIsAskedAgainAtOnce() async throws {
        let directory = URL.temporaryDirectory.appending(
            path: "Translation server version \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en")
        let cache = LyricsTranslationCache(directory: directory)
        try await cache.storeServerTranslations(
            [1: "Just repeat your name"], for: key, lines: Self.lines, serverVersion: "git-1")

        #expect(await !cache.serverRefreshIsDue(for: key, lines: Self.lines, serverVersion: "git-1"))
        // A release is when the server's translations change.
        #expect(await cache.serverRefreshIsDue(for: key, lines: Self.lines, serverVersion: "git-2"))
        _ = try await cache.refreshServerTranslations(for: key, lines: Self.lines, serverVersion: "git-2") {
            [0: "I am very happy", 1: "Just repeat your name"]
        }
        #expect(
            await !LyricsTranslationCache(directory: directory).serverRefreshIsDue(
                for: key, lines: Self.lines, serverVersion: "git-2"))
        // Without a known version only age counts.
        #expect(await !cache.serverRefreshIsDue(for: key, lines: Self.lines))
    }

    @Test func aFailedRefreshKeepsTheSavedTranslations() async throws {
        let directory = URL.temporaryDirectory.appending(
            path: "Translation refresh failure \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en")
        let cache = LyricsTranslationCache(directory: directory)
        let saved = [1: "Just repeat your name"]
        try await cache.storeServerTranslations(saved, for: key, lines: Self.lines)

        await #expect(throws: URLError.self) {
            _ = try await cache.refreshServerTranslations(for: key, lines: Self.lines) { throw URLError(.timedOut) }
        }
        #expect(await cache.preparation(for: key, lines: Self.lines).serverTranslations == saved)
    }

    @Test func translationsSavedBeforeTheirAgeWasKeptAreAskedForAgain() async throws {
        let directory = URL.temporaryDirectory.appending(
            path: "Translation without age \(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = LyricsTranslationCacheKey(songID: "song", targetLanguage: "en")
        try await LyricsTranslationCache(directory: directory)
            .storeServerTranslations([1: "Just repeat your name"], for: key, lines: Self.lines)
        // A file as earlier builds wrote it, without the time of the read.
        let file = directory.appendingPathComponent(key.fileName)
        var saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(saved.removeValue(forKey: "serverReadAt") != nil)
        try JSONSerialization.data(withJSONObject: saved).write(to: file)

        let reopened = LyricsTranslationCache(directory: directory)
        #expect(
            await reopened.preparation(for: key, lines: Self.lines).serverTranslations == [1: "Just repeat your name"])
        #expect(await reopened.serverRefreshIsDue(for: key, lines: Self.lines))
    }
}

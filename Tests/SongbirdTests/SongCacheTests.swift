import AVFAudio
import AudioToolbox
import Foundation
import ServerKit
import SongbirdModels
import Synchronization
import Testing

@testable import Persistence
@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
struct SongCacheTests {
    @Test func onlyAFileThatPlaysAsTheWholeSongCountsAsComplete() throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        #expect(
            SongPrefetcher.isComplete(try WholeSongFixture.write(in: fixture.root), container: "flac", duration: 180))
        // A server can end a stream early without saying so.
        let cutOff = try WholeSongFixture.write(WholeSongFixture.cutOffFLAC, in: fixture.root)
        #expect(!SongPrefetcher.isComplete(cutOff, container: "flac", duration: 180))
        #expect(!SongPrefetcher.isComplete(try fixture.file(1_000), container: "flac", duration: 180))
        // A FLAC written while streaming declares no length, and is measured by its last frames.
        var streaming = [UInt8](WholeSongFixture.flac)
        streaming[21] &= 0xf0
        for index in 22..<42 { streaming[index] = 0 }
        #expect(
            SongPrefetcher.isComplete(
                try WholeSongFixture.write(Data(streaming), in: fixture.root), container: "flac", duration: 180))
        let streamingCutOff = Data(streaming.prefix(streaming.count / 3))
        #expect(
            !SongPrefetcher.isComplete(
                try WholeSongFixture.write(streamingCutOff, in: fixture.root), container: "flac", duration: 180))
    }

    /// The server describes no file of a streamed song, so its quality and size come from the copy kept here.
    @Test func aCopyTellsItsQualityAndSize() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        let key = fixture.key("ext-deezer-song-42")
        await fixture.cache.insert(try WholeSongFixture.write(in: fixture.root), for: key, container: "flac")
        let file = try #require(await fixture.cache.latestFile(accountId: fixture.account, itemId: key.itemId))
        let copy = try #require(await PhoneCopy.read(file, container: SongCacheKey.container(of: file)))
        #expect(copy.bytes == Int64(WholeSongFixture.flac.count))
        #expect(copy.sound?.codec == "flac")
        #expect(copy.sound?.isLossless == true)
        #expect(copy.sound?.sampleRate == 44_100)
        #expect(copy.bitrate(duration: 180) == Int(Double(WholeSongFixture.flac.count) * 8 / 180))
        #expect(copy.bitrate(duration: nil) == nil)
        let said = PhoneCopy(sound: AudioQuality(codec: "mp3", isLossless: false, bitrate: 320_000), bytes: 6_480_000)
        #expect(said.bitrate(duration: 100) == 320_000)
        #expect(await fixture.cache.latestFile(accountId: UUID(), itemId: key.itemId) == nil)
        #expect(await fixture.cache.latestFile(accountId: fixture.account, itemId: "another") == nil)
    }

    /// Looking at a song's file moved it to the front of the songs to keep, ahead of ones that were played.
    @Test func lookingAtACopyIsNotAPlay() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        for id in ["first", "second"] {
            await fixture.cache.insert(
                try fixture.file(1_000), for: fixture.key(id), container: "mp3",
                track: PlayableTrack(id: id, title: id, artist: "Juno Reyes"))
        }
        _ = await fixture.cache.latestFile(accountId: fixture.account, itemId: "first")
        #expect(await fixture.cache.cachedSongs(accountId: fixture.account).map(\.track.id) == ["second", "first"])
    }

    @Test func variantLeavesOutSessionDetails() throws {
        let first = try #require(
            URL(
                string:
                    "https://music.example/Audio/song/stream.mp3?container=mp3&audioBitRate=320000&deviceId=one&playSessionId=a&api_key=secret"
            ))
        let second = try #require(
            URL(
                string:
                    "https://music.example/Audio/song/stream.mp3?audioBitRate=320000&container=mp3&deviceId=two&playSessionId=b"
            ))
        let lower = try #require(
            URL(string: "https://music.example/Audio/song/stream.mp3?audioBitRate=192000&playSessionId=a"))
        let original = try #require(URL(string: "https://music.example/Audio/song/stream?static=true&deviceId=one"))
        #expect(
            SongCacheVariant(source: .transcode(url: first, headers: ["Authorization": "one"], container: "mp3"))
                == SongCacheVariant(source: .transcode(url: second, headers: [:], container: "MP3")))
        #expect(
            SongCacheVariant(source: .transcode(url: lower, headers: [:], container: "mp3"))
                == .transcode(container: "mp3", bitrate: 192_000))
        #expect(SongCacheVariant(source: .file(url: original, headers: [:], container: "flac")) == .original)
    }

    @Test(arguments: ["0f8a3c2d", "ext-deezer-song-42", "odd~id.with%chars/and spaces"])
    func fileNamesRoundTrip(itemId: String) {
        let account = UUID()
        for variant in [SongCacheVariant.original, .transcode(container: "mp3", bitrate: 320_000)] {
            for container in ["flac", nil] as [String?] {
                let key = SongCacheKey(accountId: account, itemId: itemId, variant: variant)
                let file = key.file(in: URL(filePath: "/tmp/songs"), container: container)
                #expect(SongCacheKey(file: file) == key)
                #expect(SongCacheKey.container(of: file) == container)
                #expect(file.deletingLastPathComponent().lastPathComponent == account.uuidString)
            }
        }
    }

    @Test func playsOnlyTheSameVariantUnlessAnyWillDo() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        let original = fixture.key("song")
        await fixture.cache.insert(try fixture.file(1_000), for: original, container: "flac")

        let source = try #require(await fixture.cache.source(for: original))
        guard case .file(let url, let headers, let container) = source else {
            Issue.record("Expected a local file")
            return
        }
        #expect(url.isFileURL)
        #expect(url.path().hasPrefix(fixture.directory.path()))
        #expect(headers.isEmpty)
        #expect(container == "flac")
        #expect(
            await fixture.cache.source(for: fixture.key("song", .transcode(container: "mp3", bitrate: 320_000))) == nil)
        #expect(await fixture.cache.source(for: fixture.key("other")) == nil)
        let any = try #require(await fixture.cache.anySource(accountId: fixture.account, itemId: "song"))
        #expect(any.key == original)
        #expect(await fixture.cache.anySource(accountId: UUID(), itemId: "song") == nil)
    }

    @Test func evictsTheSongPlayedLongestAgoAndCountsCachePlaysAsRecent() async throws {
        let fixture = try SongCacheFixture(limit: .gigabytes1)
        defer { fixture.cleanUp() }
        for item in ["a", "b"] {
            await fixture.cache.insert(try fixture.file(400_000_000), for: fixture.key(item), container: "flac")
        }
        // Playing "a" from the cache makes "b" the one played longest ago.
        #expect(await fixture.cache.source(for: fixture.key("a")) != nil)
        await fixture.cache.insert(try fixture.file(400_000_000), for: fixture.key("c"), container: "flac")

        #expect(await fixture.cache.contains(fixture.key("a")))
        #expect(await !fixture.cache.contains(fixture.key("b")))
        #expect(await fixture.cache.contains(fixture.key("c")))
        #expect(await fixture.cache.byteCount() == 800_000_000)
    }

    @Test func loweringTheLimitTrimsRightAway() async throws {
        let fixture = try SongCacheFixture(limit: .gigabytes5)
        defer { fixture.cleanUp() }
        for item in ["a", "b", "c"] {
            await fixture.cache.insert(try fixture.file(400_000_000), for: fixture.key(item), container: "flac")
        }
        #expect(await fixture.cache.byteCount() == 1_200_000_000)

        fixture.settings.limit.withLock { $0 = .megabytes500 }
        await fixture.cache.applyLimit()

        #expect(await fixture.cache.byteCount() == 400_000_000)
        #expect(await fixture.cache.contains(fixture.key("c")))
        #expect(try fixture.storedFiles().count == 1)
    }

    @Test func offClearsTheCacheAndStopsKeepingStreams() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        await fixture.cache.insert(try fixture.file(1_000), for: fixture.key("a"), container: "flac")
        fixture.settings.limit.withLock { $0 = .off }
        await fixture.cache.applyLimit()
        #expect(await fixture.cache.byteCount() == 0)
        #expect(try fixture.storedFiles().isEmpty)

        let stream = try fixture.file(1_000)
        #expect(fixture.cache.stage(stream) == nil)
        await fixture.cache.insert(try fixture.file(1_000), for: fixture.key("b"), container: "flac")
        #expect(await !fixture.cache.contains(fixture.key("b")))
        #expect(try fixture.storedFiles().isEmpty)
    }

    @Test func neverRemovesThePlayingSong() async throws {
        let fixture = try SongCacheFixture(limit: .gigabytes2)
        defer { fixture.cleanUp() }
        for item in ["playing", "other"] {
            await fixture.cache.insert(try fixture.file(400_000_000), for: fixture.key(item), container: "flac")
        }
        await fixture.cache.setActive(playing: "playing", held: ["playing"])

        fixture.settings.limit.withLock { $0 = .megabytes500 }
        await fixture.cache.applyLimit()
        #expect(await fixture.cache.contains(fixture.key("playing")))
        #expect(await !fixture.cache.contains(fixture.key("other")))

        await fixture.cache.insert(try fixture.file(1_000), for: fixture.key("newer"), container: "flac")
        await fixture.cache.removeAll()
        #expect(await fixture.cache.contains(fixture.key("playing")))
        #expect(await !fixture.cache.contains(fixture.key("newer")))

        fixture.settings.limit.withLock { $0 = .off }
        await fixture.cache.applyLimit()
        #expect(await fixture.cache.contains(fixture.key("playing")))
    }

    @Test func withTheCacheOffAPrefetchedSongStaysUntilItHasPlayedOrLeftTheQueue() async throws {
        let fixture = try SongCacheFixture(limit: .off)
        defer { fixture.cleanUp() }
        await fixture.cache.setActive(playing: "a", held: ["a", "b"])
        await fixture.cache.insert(try fixture.file(1_000), for: fixture.key("b"), container: "flac", prefetched: true)
        await fixture.cache.insert(
            try fixture.file(1_000), for: fixture.key("elsewhere"), container: "flac", prefetched: true)
        #expect(await fixture.cache.contains(fixture.key("b")))
        #expect(await !fixture.cache.contains(fixture.key("elsewhere")))

        await fixture.cache.setActive(playing: "b", held: ["b", "c"])
        #expect(await fixture.cache.contains(fixture.key("b")))
        await fixture.cache.setActive(playing: "c", held: ["c"])
        #expect(await !fixture.cache.contains(fixture.key("b")))

        await fixture.cache.setActive(playing: "c", held: ["c", "d"])
        await fixture.cache.insert(try fixture.file(1_000), for: fixture.key("d"), container: "flac", prefetched: true)
        await fixture.cache.setActive(playing: "c", held: ["c", "e"])
        #expect(await !fixture.cache.contains(fixture.key("d")))
        #expect(try fixture.storedFiles().isEmpty)
    }

    @Test func signedOutAccountsLoseTheirSongs() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        let other = UUID()
        await fixture.cache.insert(try fixture.file(1_000), for: fixture.key("kept"), container: "flac")
        await fixture.cache.insert(try fixture.file(1_000), for: fixture.key("gone", account: other), container: "flac")

        await fixture.cache.retainAccounts([fixture.account])

        #expect(await fixture.cache.contains(fixture.key("kept")))
        #expect(await !fixture.cache.contains(fixture.key("gone", account: other)))
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.appending(path: other.uuidString).path()))
        // A stream that finishes after sign-out isn't kept either.
        await fixture.cache.insert(try fixture.file(1_000), for: fixture.key("late", account: other), container: "flac")
        #expect(await !fixture.cache.contains(fixture.key("late", account: other)))
    }

    @Test func remembersSongsAndTheirPlayOrderAcrossLaunches() async throws {
        let fixture = try SongCacheFixture(limit: .gigabytes1)
        defer { fixture.cleanUp() }
        for item in ["older", "newer"] {
            await fixture.cache.insert(try fixture.file(400_000_000), for: fixture.key(item), container: "flac")
        }

        let relaunched = fixture.makeCache()
        #expect(await relaunched.byteCount() == 800_000_000)
        await relaunched.insert(try fixture.file(400_000_000), for: fixture.key("third"), container: "mp3")

        #expect(await !relaunched.contains(fixture.key("older")))
        #expect(await relaunched.contains(fixture.key("newer")))
        #expect(await relaunched.contains(fixture.key("third")))
    }

    @Test func cachedSongsListOncePerSongMostRecentlyPlayedFirstWithTheirDetails() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        await fixture.cache.insert(
            try fixture.file(1_000), for: fixture.key("first"), container: "flac", track: songTrack("first"))
        await fixture.cache.insert(
            try fixture.file(1_000), for: fixture.key("second", .transcode(container: "mp3", bitrate: 320_000)),
            container: "mp3", track: songTrack("second")
        )
        await fixture.cache.insert(
            try fixture.file(1_000), for: fixture.key("second"), container: "flac", track: songTrack("second"))
        // Cached before details were kept: not listed.
        await fixture.cache.insert(try fixture.file(1_000), for: fixture.key("unknown"), container: "flac")
        await fixture.cache.insert(
            try fixture.file(1_000), for: fixture.key("elsewhere", account: UUID()), container: "flac",
            track: songTrack("elsewhere")
        )
        // Playing "first" from the cache makes it the most recent.
        #expect(await fixture.cache.source(for: fixture.key("first")) != nil)

        let songs = await fixture.cache.cachedSongs(accountId: fixture.account)
        #expect(songs.map(\.track.id) == ["first", "second"])
        #expect(songs.first?.track == songTrack("first"))
    }

    @Test func aSongLeavesTheListWithItsLastCachedCopy() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        let mp3 = fixture.key("song", .transcode(container: "mp3", bitrate: 320_000))
        await fixture.cache.insert(try fixture.file(1_000), for: mp3, container: "mp3", track: songTrack("song"))
        await fixture.cache.insert(
            try fixture.file(1_000), for: fixture.key("song"), container: "flac", track: songTrack("song"))

        await fixture.cache.discard(mp3)
        #expect(await fixture.cache.cachedSongs(accountId: fixture.account).map(\.track.id) == ["song"])
        await fixture.cache.discard(fixture.key("song"))
        #expect(await fixture.cache.cachedSongs(accountId: fixture.account).isEmpty)
        // Cached again without details, it isn't listed from the old record.
        await fixture.cache.insert(try fixture.file(1_000), for: fixture.key("song"), container: "flac")
        #expect(await fixture.makeCache().cachedSongs(accountId: fixture.account).isEmpty)
    }

    @Test func cachedSongsKeepTheirDetailsAcrossLaunchesAndLeaveWithTheirAccount() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        let other = UUID()
        await fixture.cache.insert(
            try fixture.file(1_000), for: fixture.key("kept"), container: "flac", track: songTrack("kept"))
        await fixture.cache.insert(
            try fixture.file(1_000), for: fixture.key("gone", account: other), container: "flac",
            track: songTrack("gone")
        )

        let relaunched = fixture.makeCache()
        #expect(await relaunched.cachedSongs(accountId: fixture.account).map(\.track) == [songTrack("kept")])
        // The details folder isn't mistaken for an account's songs.
        #expect(await relaunched.byteCount() == 2_000)

        await relaunched.retainAccounts([fixture.account])
        #expect(await relaunched.cachedSongs(accountId: other).isEmpty)
        #expect(await fixture.makeCache().cachedSongs(accountId: other).isEmpty)
        #expect(await fixture.makeCache().cachedSongs(accountId: fixture.account).map(\.track.id) == ["kept"])
    }

    @Test func withTheCacheOffAHeldSongIsNotListed() async throws {
        let fixture = try SongCacheFixture(limit: .off)
        defer { fixture.cleanUp() }
        await fixture.cache.setActive(playing: nil, held: ["next"])
        await fixture.cache.insert(
            try fixture.file(1_000), for: fixture.key("next"), container: "flac", prefetched: true,
            track: songTrack("next")
        )
        #expect(await fixture.cache.contains(fixture.key("next")))
        #expect(await fixture.cache.cachedSongs(accountId: fixture.account).isEmpty)
    }

    @MainActor
    @Test func songsCachedWithoutDetailsStillPlayOfflineAndFilesTheSystemRemovedLeave() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        await fixture.cache.insert(
            try fixture.file(1_000), for: fixture.key("listed"), container: "flac", track: songTrack("listed"))
        await fixture.cache.insert(try fixture.file(1_000), for: fixture.key("older"), container: "flac")
        let index = CachedSongsIndex(cache: fixture.cache)
        await index.activate(accountId: fixture.account)
        #expect(index.contains("older"))
        #expect(index.songs.map(\.track.id) == ["listed"])

        // The system empties Caches while the app is away.
        for file in try fixture.storedFiles() { try FileManager.default.removeItem(at: file) }
        await index.refresh()
        #expect(!index.contains("listed"))
        #expect(!index.contains("older"))
        #expect(index.songs.isEmpty)
    }

    @MainActor
    @Test func theIndexFollowsTheAccountsCachedSongsAsTheyComeAndGo() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        await fixture.cache.insert(
            try fixture.file(1_000), for: fixture.key("first"), container: "flac", track: songTrack("first"))
        let index = CachedSongsIndex(cache: fixture.cache)
        await index.activate(accountId: fixture.account)
        #expect(index.contains("first"))

        await fixture.cache.insert(
            try fixture.file(1_000), for: fixture.key("second"), container: "flac", track: songTrack("second"))
        try await playerEventually { index.contains("second") }
        #expect(index.songs.map(\.track.id) == ["second", "first"])
        await fixture.cache.discard(fixture.key("first"))
        try await playerEventually { !index.contains("first") }

        // Another account starts empty and doesn't see the first one's songs.
        await index.activate(accountId: UUID())
        #expect(index.songs.isEmpty)
        #expect(!index.contains("second"))
    }

    @Test func evictionChoosesTheOldestUntilTheRestFits() {
        let start = Date(timeIntervalSince1970: 0)
        let entries = [
            CacheEviction.Entry(id: "new", bytes: 300, lastUsed: start.addingTimeInterval(3)),
            CacheEviction.Entry(id: "old", bytes: 300, lastUsed: start.addingTimeInterval(1)),
            CacheEviction.Entry(id: "kept", bytes: 300, lastUsed: start),
            CacheEviction.Entry(id: "middle", bytes: 300, lastUsed: start.addingTimeInterval(2)),
        ]
        #expect(CacheEviction.victims(entries, fittingIn: 1_200).isEmpty)
        #expect(CacheEviction.victims(entries, fittingIn: 700, keeping: ["kept"]) == ["old", "middle"])
        #expect(CacheEviction.victims(entries, fittingIn: 0, keeping: ["kept"]) == ["old", "middle", "new"])
    }

    @Test func limitsReadTheirSavedChoice() throws {
        let suite = "song-cache-limits-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(SongCacheLimit.saved(in: defaults) == .gigabytes2)
        #expect(CoverCacheLimit.saved(in: defaults) == .megabytes300)
        defaults.set(SongCacheLimit.off.rawValue, forKey: SongCacheLimit.defaultsKey)
        defaults.set(CoverCacheLimit.gigabytes1.rawValue, forKey: CoverCacheLimit.defaultsKey)
        #expect(SongCacheLimit.saved(in: defaults) == .off)
        #expect(CoverCacheLimit.saved(in: defaults) == .gigabytes1)
        defaults.set("lots", forKey: SongCacheLimit.defaultsKey)
        #expect(SongCacheLimit.saved(in: defaults) == .gigabytes2)
        #expect(
            SongCacheLimit.allCases.map(\.bytes) == [
                0, 500_000_000, 1_000_000_000, 2_000_000_000, 5_000_000_000, 10_000_000_000,
            ])
        #expect(CoverCacheLimit.allCases.map(\.bytes) == [150_000_000, 300_000_000, 500_000_000, 1_000_000_000])
        // Lowering the covers limit trims below it, so the next few covers don't start another trim.
        #expect(CoverCacheLimit.megabytes300.trimmedBytes == 240_000_000)
    }
}

@MainActor
@Suite(.patientLimit)
struct SongPrefetcherTests {
    @Test func startsOnlyOnceThePlayingSongHasLoaded() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        let network = PrefetchNetwork(files: fixture)
        let prefetcher = SongPrefetcher(cache: fixture.cache, fetch: network.fetch, wait: { _ in })

        prefetcher.update(next: songTrack("b"), playingIsLoaded: false, plan: fixture.plan)
        #expect(prefetcher.task == nil)
        prefetcher.update(next: songTrack("b"), playingIsLoaded: true, plan: fixture.plan)
        await prefetcher.task?.value
        // The same next song doesn't download again.
        prefetcher.update(next: songTrack("b"), playingIsLoaded: true, plan: fixture.plan)
        #expect(prefetcher.task == nil)

        #expect(network.requests == ["b"])
        #expect(await fixture.cache.contains(fixture.key("b")))
    }

    @Test func runsOneAtATimeAndStopsWhenTheNextSongChanges() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        let network = PrefetchNetwork(files: fixture, holds: true)
        let prefetcher = SongPrefetcher(cache: fixture.cache, fetch: network.fetch, wait: { _ in })

        prefetcher.update(next: songTrack("b"), playingIsLoaded: true, plan: fixture.plan)
        let first = try #require(prefetcher.task)
        await network.waitForRequests(1)
        prefetcher.update(next: songTrack("ext-provider-c"), playingIsLoaded: true, plan: fixture.plan)
        await first.value
        #expect(network.cancelled == ["b"])
        await network.waitForRequests(2)
        network.release()
        await prefetcher.task?.value

        #expect(network.requests == ["b", "ext-provider-c"])
        #expect(await !fixture.cache.contains(fixture.key("b")))
        #expect(await fixture.cache.contains(fixture.key("ext-provider-c")))

        prefetcher.update(next: nil, playingIsLoaded: true, plan: fixture.plan)
        #expect(prefetcher.task == nil)
        #expect(prefetcher.itemId == nil)
    }

    @Test func skipsCachedSongsAndSongsWithNothingToFetch() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        let network = PrefetchNetwork(files: fixture)
        let prefetcher = SongPrefetcher(cache: fixture.cache, fetch: network.fetch, wait: { _ in })
        await fixture.cache.insert(try fixture.file(1_000), for: fixture.key("cached"), container: "flac")

        prefetcher.update(next: songTrack("cached"), playingIsLoaded: true, plan: fixture.plan)
        await prefetcher.task?.value
        // The resolver plans nothing for downloaded songs or with no way to the server.
        prefetcher.update(next: songTrack("downloaded"), playingIsLoaded: true) { _ in nil }
        await prefetcher.task?.value

        #expect(network.requests.isEmpty)
    }

    @Test func refusesAddressesTheAccountDoesNotAllow() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        let network = PrefetchNetwork(files: fixture)
        let prefetcher = SongPrefetcher(cache: fixture.cache, fetch: network.fetch, wait: { _ in })

        prefetcher.update(next: songTrack("remote"), playingIsLoaded: true) { track in
            fixture.request(track, address: "http://music.example.com/Audio/\(track.id)/stream?static=true")
        }
        await prefetcher.task?.value

        #expect(network.requests.isEmpty)
        #expect(await !fixture.cache.contains(fixture.key("remote")))
    }

    @Test func retriesOnTheInjectedClockAfterAFailure() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        let network = PrefetchNetwork(files: fixture, failures: 1)
        let waits = Mutex<[Duration]>([])
        let prefetcher = SongPrefetcher(
            cache: fixture.cache, fetch: network.fetch, wait: { duration in waits.withLock { $0.append(duration) } }
        )

        prefetcher.update(next: songTrack("b"), playingIsLoaded: true, plan: fixture.plan)
        await prefetcher.task?.value

        #expect(network.requests == ["b", "b"])
        #expect(waits.withLock { $0 } == [.seconds(5)])
        #expect(await fixture.cache.contains(fixture.key("b")))
    }

    @Test func aSongShorterThanTheLibrarySaysIsFetchedOnlyOnce() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        let fetches = Mutex(0)
        let prefetcher = SongPrefetcher(
            cache: fixture.cache,
            fetch: { _ in
                fetches.withLock { $0 += 1 }
                throw SongPrefetcher.ShorterThanStated()
            }, wait: { _ in })

        prefetcher.update(next: songTrack("b"), playingIsLoaded: true, plan: fixture.plan)
        await prefetcher.task?.value

        #expect(fetches.withLock { $0 } == 1)
        #expect(await !fixture.cache.contains(fixture.key("b")))
    }

    @Test func yieldingStopsTheDownloadWithoutStartingItAgain() async throws {
        let fixture = try SongCacheFixture()
        defer { fixture.cleanUp() }
        let network = PrefetchNetwork(files: fixture, holds: true)
        let prefetcher = SongPrefetcher(cache: fixture.cache, fetch: network.fetch, wait: { _ in })

        prefetcher.update(next: songTrack("b"), playingIsLoaded: true, plan: fixture.plan)
        let running = try #require(prefetcher.task)
        await network.waitForRequests(1)
        prefetcher.yield("b")
        await running.value
        prefetcher.update(next: songTrack("b"), playingIsLoaded: true, plan: fixture.plan)

        #expect(prefetcher.task == nil)
        #expect(network.requests == ["b"])
        #expect(await !fixture.cache.contains(fixture.key("b")))
    }

    @Test func keepsAPrefetchedSongWhileTheCacheIsOff() async throws {
        let fixture = try SongCacheFixture(limit: .off)
        defer { fixture.cleanUp() }
        let network = PrefetchNetwork(files: fixture)
        let prefetcher = SongPrefetcher(cache: fixture.cache, fetch: network.fetch, wait: { _ in })
        await fixture.cache.setActive(playing: "a", held: ["a", "b"])

        prefetcher.update(next: songTrack("b"), playingIsLoaded: true, plan: fixture.plan)
        await prefetcher.task?.value

        #expect(await fixture.cache.contains(fixture.key("b")))
    }
}

@MainActor
@Suite(.patientLimit)
struct SongCacheResolverTests {
    @Test func playsTheCachedVariantAndAnyVariantWhenOffline() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let song = songTrack("cached")
        await fixture.files.cache.insert(
            try WholeSongFixture.write(in: fixture.files.root), for: fixture.files.key(song.id), container: "flac")

        fixture.resolver.prepare(song, next: nil)
        let cached = try await fixture.resolver.source(for: song)
        #expect(cached.url.path().hasPrefix(fixture.files.directory.path()))
        #expect(fixture.resolver.current?.method == .directPlay)

        // A lower quality on Wi-Fi is another variant, so it streams.
        fixture.resolver.update(settings: StreamingQualitySettings(onWiFi: .low))
        fixture.resolver.prepare(song, next: nil)
        let streamed = try await fixture.resolver.source(for: song)
        guard case .transcode(let url, _, _) = streamed else {
            Issue.record("Expected the low-quality transcode")
            return
        }
        #expect(!url.isFileURL)

        var settings = fixture.downloads.settings
        settings.offlineMode = true
        await fixture.downloads.update(settings: settings)
        fixture.resolver.prepare(song, next: nil)
        let offline = try await fixture.resolver.source(for: song)
        #expect(offline.url.path().hasPrefix(fixture.files.directory.path()))
        await #expect(throws: DownloadPlaybackError.self) {
            try await fixture.resolver.source(for: songTrack("never-played"))
        }
    }

    @Test func aCutOffCachedFileLeavesTheCacheAndTheSongStreams() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let song = songTrack("cut-off")
        let key = fixture.files.key(song.id)
        let cutOff = try WholeSongFixture.write(WholeSongFixture.cutOffFLAC, in: fixture.files.root)
        await fixture.files.cache.insert(cutOff, for: key, container: "flac")

        fixture.resolver.prepare(song, next: nil)
        let source = try await fixture.resolver.source(for: song)
        #expect(!source.isLocalFile)
        #expect(await !fixture.files.cache.contains(key))
    }

    @Test func aCachedCopyThatWontPlayIsThrownAwayAndTheSongStreams() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let song = songTrack("broken")
        let key = fixture.files.key(song.id)
        await fixture.files.cache.insert(
            try WholeSongFixture.write(in: fixture.files.root), for: key, container: "flac")
        fixture.resolver.prepare(song, next: nil)
        #expect(try await fixture.resolver.source(for: song).isLocalFile)

        // The player found it empty: the copy goes, and the song streams.
        await fixture.resolver.discardLocalCopy(of: song)
        #expect(await !fixture.files.cache.contains(key))
        #expect(try await !fixture.resolver.source(for: song).isLocalFile)
    }

    @Test func anotherRecordingReplacesWhatThePhoneKeptOnceTheSongIsOver() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let song = songTrack("rematched")
        let other = songTrack("other")
        let key = fixture.files.key(song.id)
        for song in [song, other] {
            await fixture.files.cache.insert(
                try WholeSongFixture.write(in: fixture.files.root), for: fixture.files.key(song.id), container: "flac")
        }
        fixture.resolver.prepare(song, next: nil)
        #expect(try await fixture.resolver.source(for: song).isLocalFile)

        // It is playing from that file, so the file stays for now.
        fixture.resolver.recordingChanged(itemId: song.id)
        await fixture.resolver.cacheChanges?.value
        #expect(await fixture.files.cache.contains(key))

        fixture.resolver.prepare(other, next: nil)
        await fixture.resolver.cacheChanges?.value
        #expect(await !fixture.files.cache.contains(key))
        #expect(await fixture.files.cache.contains(fixture.files.key(other.id)))
        fixture.resolver.prepare(song, next: nil)
        #expect(try await !fixture.resolver.source(for: song).isLocalFile)
    }

    @Test func aDownloadOfTheOldRecordingComesAgain() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let song = songTrack("rematched")
        await fixture.downloads.download(song)
        await fixture.transport.complete(await fixture.transport.firstStart(), in: fixture.files.root)
        fixture.resolver.prepare(song, next: nil)
        #expect(try await fixture.resolver.source(for: song).isLocalFile)

        fixture.resolver.prepare(songTrack("other"), next: nil)
        fixture.resolver.recordingChanged(itemId: song.id)
        await fixture.resolver.cacheChanges?.value
        fixture.resolver.prepare(song, next: nil)
        #expect(try await !fixture.resolver.source(for: song).isLocalFile)
    }

    /// A better copy in the library keeps the song's id. The old file played on under the new one's details.
    /// A song given up before it was asked for again, by a skip or a pause, stayed marked to stream. Its new download was
    /// passed over then, and without a connection the song didn't play.
    @Test(arguments: [true, false])
    func aNewDownloadPlaysAfterItsOldCopyWasGivenUp(byThePlayer: Bool) async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let song = songTrack("given-up")
        let other = songTrack("other")
        await fixture.downloads.download(song)
        await fixture.transport.complete(await fixture.transport.firstStart(), in: fixture.files.root)
        fixture.resolver.prepare(byThePlayer ? song : other, next: byThePlayer ? nil : song)
        #expect(try await fixture.resolver.source(for: song).isLocalFile)

        if byThePlayer {
            await fixture.resolver.discardLocalCopy(of: song)
        } else {
            fixture.resolver.recordingChanged(itemId: song.id)
            await fixture.resolver.cacheChanges?.value
        }
        await fixture.transport.complete(await fixture.transport.start(at: 1), in: fixture.files.root)
        fixture.resolver.prepare(song, next: nil)
        #expect(try await fixture.resolver.source(for: song).isLocalFile)
    }

    @Test func aFileReplacedOnTheServerPlaysInPlaceOfTheKeptOne() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        var song = songTrack("upgraded")
        song.bitrate = 900_000
        for variant in [SongCacheVariant.original, .transcode(container: "mp3", bitrate: 320_000)] {
            await fixture.files.cache.insert(
                try WholeSongFixture.write(in: fixture.files.root), for: fixture.files.key(song.id, variant),
                container: "flac", track: song)
        }
        song.bitrate = 1_700_000
        fixture.serverLength.withLock { $0 = 40_000_000 }
        fixture.resolver.prepare(song, next: nil)
        #expect(try await !fixture.resolver.source(for: song).isLocalFile)
        // The smaller copy was made of the old file too.
        #expect(await fixture.files.cache.cachedItemIDs(accountId: fixture.files.account).isEmpty)
    }

    @Test func aReplacedFileWithTheSameDetailsPlaysFromTheNextTimeOn() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let song = songTrack("upgraded")
        let key = fixture.files.key(song.id)
        await fixture.files.cache.insert(
            try WholeSongFixture.write(in: fixture.files.root), for: key, container: "flac", track: song)
        fixture.serverLength.withLock { $0 = 40_000_000 }
        fixture.resolver.prepare(song, next: nil)
        #expect(try await fixture.resolver.source(for: song).isLocalFile)
        for comparison in fixture.resolver.copyComparisons { await comparison.value }

        fixture.resolver.prepare(songTrack("other"), next: nil)
        await fixture.resolver.cacheChanges?.value
        #expect(await !fixture.files.cache.contains(key))
        fixture.resolver.prepare(song, next: nil)
        #expect(try await !fixture.resolver.source(for: song).isLocalFile)
    }

    @Test(arguments: [Int64(WholeSongFixture.flac.count), nil])
    func theKeptFilePlaysWhenTheServerHasTheSameOneOrDoesNotSay(length: Int64?) async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        var song = songTrack("rounded")
        song.bitrate = 900_000
        let key = fixture.files.key(song.id)
        await fixture.files.cache.insert(
            try WholeSongFixture.write(in: fixture.files.root), for: key, container: "flac", track: song)
        song.bitrate = 950_000
        fixture.serverLength.withLock { $0 = length }
        fixture.resolver.prepare(song, next: nil)
        #expect(try await fixture.resolver.source(for: song).isLocalFile)
        #expect(await fixture.files.cache.contains(key))
    }

    @Test func aDownloadOfAReplacedFileComesAgainOnce() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        var song = songTrack("upgraded")
        song.bitrate = 900_000
        await fixture.downloads.download(song)
        await fixture.transport.complete(await fixture.transport.firstStart(), in: fixture.files.root)
        song.bitrate = 1_700_000
        fixture.serverLength.withLock { $0 = 40_000_000 }
        fixture.resolver.prepare(song, next: nil)
        #expect(try await !fixture.resolver.source(for: song).isLocalFile)

        // What comes this time is no longer than before; asking for it at every play would never end.
        await fixture.transport.complete(await fixture.transport.start(at: 1), in: fixture.files.root)
        fixture.resolver.prepare(song, next: nil)
        #expect(try await fixture.resolver.source(for: song).isLocalFile)
    }

    /// The download kept the old file's details, and was thrown away and fetched again at every play.
    @Test func aSmallerDownloadOfAReplacedFileComesAgainOnce() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        var song = songTrack("upgraded")
        song.bitrate = 128_000
        await fixture.downloads.download(song, quality: .small)
        await fixture.transport.complete(await fixture.transport.firstStart(), in: fixture.files.root)
        fixture.resolver.prepare(song, next: nil)
        #expect(try await fixture.resolver.source(for: song).isLocalFile)

        let old = song
        song.bitrate = 1_700_000
        // A server that doesn't answer costs nobody the file that is here.
        fixture.resolver.prepare(song, next: nil)
        #expect(try await fixture.resolver.source(for: song).isLocalFile)

        fixture.serverLength.withLock { $0 = 40_000_000 }
        fixture.resolver.prepare(song, next: nil)
        #expect(try await !fixture.resolver.source(for: song).isLocalFile)

        await fixture.transport.complete(await fixture.transport.start(at: 1), in: fixture.files.root)
        // Neither the new details nor a page that still has the old ones bring it a third time.
        for track in [song, old, song] {
            fixture.resolver.prepare(track, next: nil)
            #expect(try await fixture.resolver.source(for: track).isLocalFile)
        }
    }

    /// Some servers are asked where a song's file is before they are asked about it. A song on the phone waited for that.
    @Test func aServerThatNeverSaysWhereTheFileIsHoldsNothingUp() async throws {
        let files = try SongCacheFixture(account: UUID())
        defer { files.cleanUp() }
        let copy = KeptCopy(file: try WholeSongFixture.write(in: files.root), isOriginal: true, details: nil)
        let checks = KeptCopyChecks(
            length: { _, _ in 1 }, defaults: try #require(UserDefaults(suiteName: "kept copies \(UUID().uuidString)")))
        let (silence, end) = AsyncStream<Void>.makeStream()
        defer { end.finish() }
        // Can't be called off, as an answer that several requests share.
        let shared = Task { for await _ in silence {} }
        let server: KeptCopyChecks.Server = {
            await shared.value
            throw URLError(.timedOut)
        }
        let clock = ContinuousClock()
        let began = clock.now
        #expect(await !checks.isReplaced("song", copy: copy, on: server, policy: TransportSecurityPolicy()))
        #expect(began.duration(to: clock.now) < KeptCopyChecks.patience * 3)
    }

    @Test func pagesThatNameABitrateDifferentlySpeakOnlyAgainstTheServersOwnFile() {
        var kept = songTrack("song")
        kept.bitrate = 900_000
        var now = kept
        now.bitrate = 950_000
        #expect(KeptCopyChecks.differ(kept, now) && !KeptCopyChecks.differ(kept, now, isOriginal: false))
        now.bitrate = 1_700_000
        #expect(KeptCopyChecks.differ(kept, now, isOriginal: false))
        now.bitrate = 320_000
        #expect(!KeptCopyChecks.differ(kept, now, isOriginal: false))
        now.duration = (kept.duration ?? 0) + 30
        kept.duration = (kept.duration ?? 0) + 60
        #expect(KeptCopyChecks.differ(kept, now, isOriginal: false))
    }

    /// The next song is prepared before its turn; a recording picked for it then still played the old one.
    @Test func anotherRecordingOfThePreparedNextSongIsOpenedInItsPlace() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let song = songTrack("playing")
        let next = songTrack("rematched")
        await fixture.files.cache.insert(
            try WholeSongFixture.write(in: fixture.files.root), for: fixture.files.key(next.id), container: "flac")
        let openings = Mutex<[Bool]>([])
        let sources = PCMSourceFactory { source, _ in
            let url = source.url
            let id =
                url.isFileURL
                ? SongCacheKey(file: url)?.itemId : url.deletingLastPathComponent().lastPathComponent
            if id == next.id { openings.withLock { $0.append(url.isFileURL) } }
            return PlayerTestPCMSource(seconds: 20)
        }
        let player = try PlayerRegressionFixture(
            tracks: [song, next], database: fixture.database, accountId: fixture.files.account,
            sources: sources, resolver: fixture.resolver
        )
        defer { player.cleanUp() }
        player.controller.play([song, next])
        try await player.audio.prepareForRendering()
        #expect(openings.withLock { $0 } == [true])

        player.controller.recordingChanged(forTrackID: next.id)
        try await player.audio.prepareForRendering()
        #expect(openings.withLock { $0 } == [true, false])
    }

    /// A song swapped for another file on the server under the same id and details played its old copy to the end, and a
    /// prepared next song did too.
    @Test(arguments: [true, false])
    func theServersNewFileTakesThePlaceOfTheOldCopyAtOnce(isPlaying: Bool) async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let swapped = songTrack("swapped")
        let other = songTrack("other")
        let key = fixture.files.key(swapped.id)
        await fixture.files.cache.insert(
            try WholeSongFixture.write(in: fixture.files.root), for: key, container: "flac", track: swapped)
        fixture.serverLength.withLock { $0 = 40_000_000 }
        let openings = Mutex<[Bool]>([])
        let sources = PCMSourceFactory { source, _ in
            let url = source.url
            let id =
                url.isFileURL
                ? SongCacheKey(file: url)?.itemId : url.deletingLastPathComponent().lastPathComponent
            if id == swapped.id { openings.withLock { $0.append(url.isFileURL) } }
            return PlayerTestPCMSource(seconds: 20)
        }
        let songs = isPlaying ? [swapped, other] : [other, swapped]
        let player = try PlayerRegressionFixture(
            tracks: songs, database: fixture.database, accountId: fixture.files.account,
            sources: sources, resolver: fixture.resolver
        )
        defer { player.cleanUp() }
        player.controller.play(songs)
        try await player.audio.prepareForRendering()
        let play = fixture.resolver.current?.playSessionId
        #expect(await fixture.waitFor { fixture.resolver.copyComparisons.isEmpty })
        try await player.audio.prepareForRendering()
        #expect(openings.withLock { $0 }.last == false)
        #expect(await !fixture.files.cache.contains(key))
        // It is still the same song in the same place, and the same play.
        #expect(player.controller.currentTrack?.id == songs[0].id)
        #expect(player.controller.isPlaying)
        #expect(fixture.resolver.current?.playSessionId == play)
    }

    /// The output can change to another sample rate, and the song is opened anew. All of it had arrived, and it was
    /// still asked from the server again, which stopped it without a connection.
    @Test func aSongThatHasFinishedDownloadingOpensAgainFromItsCopy() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        fixture.resolver.update(settings: StreamingQualitySettings(onWiFi: .low))
        let song = toneTrack("reopened")
        fixture.resolver.prepare(song, next: nil)
        let source = try await fixture.resolver.source(for: song)
        try #require(!source.isLocalFile)
        #expect(try await fixture.resolver.source(for: song) == source)
        let factory = try fixture.transcodeFactory()
        try await Task.detached {
            let decoder = try StreamCache.withPlaybackContext(track: song) { try factory.open(source, 0) }
            while try decoder.read(maxFrames: 8192) != nil {}
        }.value
        let loaded = await fixture.waitFor { fixture.resolver.current?.isFullyLoaded == true }
        try #require(loaded)

        let session = fixture.resolver.current
        #expect(try await fixture.resolver.source(for: song).isLocalFile)
        #expect(fixture.resolver.current === session)
        #expect(TranscodeFixtureServer.requests(for: song.id) == 1)
    }

    @Test(arguments: [false, true])
    func aCachedFailureRetriesOnlyDecodingAndOnlyOnce(unsupported: Bool) async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let song = songTrack("broken")
        let next = songTrack("next")
        let key = fixture.files.key(song.id)
        await fixture.files.cache.insert(
            try WholeSongFixture.write(in: fixture.files.root), for: key, container: "flac")
        let openings = Mutex<[Bool]>([])
        let sources = PCMSourceFactory { source, _ in
            let url = source.url
            let isBroken =
                url.isFileURL
                ? SongCacheKey(file: url)?.itemId == song.id
                : url.deletingLastPathComponent().lastPathComponent == song.id
            if isBroken {
                openings.withLock { $0.append(url.isFileURL) }
                if unsupported { throw StreamDecoder.Failure.open(kAudioFileUnsupportedFileTypeError) }
                throw ProgressiveDecoder.Failure.decode("Corrupt audio")
            }
            return PlayerTestPCMSource(seconds: 180)
        }
        let player = try PlayerRegressionFixture(
            tracks: [song, next], database: fixture.database, accountId: fixture.files.account,
            sources: sources, resolver: fixture.resolver
        )
        defer { player.cleanUp() }
        player.controller.play([song, next])
        try await player.audio.prepareForRendering()
        #expect(openings.withLock { $0 } == (unsupported ? [true] : [true, false]))
        #expect(await fixture.files.cache.contains(key) == unsupported)
        #expect(player.controller.queue.current?.track == next)
        #expect(player.controller.playbackFailure?.message == "Couldn't play broken. Skipped to the next song.")
    }

    @Test func aFailedStreamDiscardsItsCacheEntryBeforeItsSessionIsCleared() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let song = songTrack("streamed")
        let key = fixture.files.key(song.id)
        fixture.resolver.prepare(song, next: nil)
        let source = try await fixture.resolver.source(for: song)
        #expect(!source.isLocalFile)
        await fixture.files.cache.insert(
            try WholeSongFixture.write(in: fixture.files.root), for: key, container: "flac")

        let discarded = fixture.resolver.discardFailedSource(of: song)
        fixture.resolver.clear()
        await discarded.value
        #expect(await !fixture.files.cache.contains(key))
        fixture.resolver.prepare(song, next: nil)
        let retried = try await fixture.resolver.source(for: song)
        #expect(!retried.isLocalFile)
    }

    @Test func prefetchesTheNextSongOnceThePlayingOneLoadsAndPlaysThatFile() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let playing = songTrack("playing")
        let following = songTrack("ext-provider-following")
        await fixture.files.cache.insert(
            try WholeSongFixture.write(in: fixture.files.root), for: fixture.files.key(playing.id), container: "flac")

        fixture.resolver.prepare(playing, next: following)
        _ = try await fixture.resolver.source(for: playing)
        await fixture.resolver.songPrefetch?.value

        #expect(fixture.network.requests == [following.id])
        let request = try #require(fixture.network.lastRequest)
        #expect(request.key == fixture.files.key(following.id))
        #expect(request.source.url.path() == "/Audio/\(following.id)/stream")
        #expect(request.source.headers["Authorization"] == fixture.connection.authorization)

        fixture.resolver.advance(to: following)
        let next = try await fixture.resolver.source(for: following)
        #expect(next.url.path().hasPrefix(fixture.files.directory.path()))
        #expect(fixture.network.requests == [following.id])
    }

    @Test func doesNotPrefetchDownloadedSongs() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let playing = songTrack("playing")
        let downloaded = songTrack("downloaded")
        await fixture.files.cache.insert(
            try WholeSongFixture.write(in: fixture.files.root), for: fixture.files.key(playing.id), container: "flac")
        await fixture.downloads.download(downloaded)
        // Switching accounts can hold the queue for a moment, so wait for the transfer itself.
        let id = await fixture.transport.firstStart()
        await fixture.transport.complete(id, in: fixture.files.root)

        fixture.resolver.prepare(playing, next: downloaded)
        _ = try await fixture.resolver.source(for: playing)
        await fixture.resolver.songPrefetch?.value

        #expect(fixture.network.requests.isEmpty)
        fixture.resolver.advance(to: downloaded)
        let source = try await fixture.resolver.source(for: downloaded)
        #expect(source.url.path().hasPrefix(fixture.downloadsDirectory.path()))
        #expect(await !fixture.files.cache.contains(fixture.files.key(downloaded.id)))
    }

    @Test func aTranscodeThatFinishesDownloadingJoinsTheCacheAndStartsTheNextSongsPrefetch() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        fixture.resolver.update(settings: StreamingQualitySettings(onWiFi: .low))
        let playing = toneTrack("transcoded")
        let following = toneTrack("ext-provider-following")
        fixture.resolver.prepare(playing, next: following)
        let source = try await fixture.resolver.source(for: playing)
        try #require(source.isTranscode)
        let key = fixture.files.key(playing.id, SongCacheVariant(source: source))
        #expect(fixture.network.requests.isEmpty)

        let factory = try fixture.transcodeFactory()
        let frames = try await Task.detached {
            let decoder = try StreamCache.withPlaybackContext(track: playing) { try factory.open(source, 0) }
            var frames = 0
            while let buffer = try decoder.read(maxFrames: 8192) { frames += Int(buffer.frameLength) }
            return frames
        }.value
        #expect(frames == 265_377)

        // The finished transcode is the song cache's copy of this quality, as the server sent it.
        let cached = await fixture.waitFor { await fixture.files.cache.contains(key) }
        #expect(cached)
        let file = try #require(await fixture.files.cache.source(for: key)).url
        #expect(try Data(contentsOf: file) == TranscodeFixtureServer.audio)
        // It also counts as the playing song having loaded, so the next song's prefetch begins.
        let prefetching = await fixture.waitFor { fixture.network.requests == [following.id] }
        #expect(prefetching)
        await fixture.resolver.songPrefetch?.value
        #expect(TranscodeFixtureServer.requests(for: playing.id) == 1)
    }

    /// A service picked for the playing song can fail to open, and the song plays on from the one it had. The player had
    /// already forgotten that one: the song counted as not loaded for the rest of its play, so the next one wasn't loaded
    /// ahead, and a new output opened the address that had just failed.
    @Test(arguments: [true, false])
    func aChosenSourceThatFailsLeavesTheSongWithItsOwn(arrivesMeanwhile: Bool) async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        fixture.resolver.enablePlaybackFailureTracking()
        fixture.resolver.update(settings: StreamingQualitySettings(onWiFi: .low))
        let playing = toneTrack("own-source-\(arrivesMeanwhile)")
        let following = toneTrack("ext-provider-after-pick-\(arrivesMeanwhile)")
        fixture.resolver.prepare(playing, next: following)
        let source = try await fixture.resolver.source(for: playing)
        let key = fixture.files.key(playing.id, SongCacheVariant(source: source))
        let own = try #require(fixture.resolver.current)
        var told: [ObjectIdentifier] = []
        fixture.resolver.onResolved = { told.append(ObjectIdentifier($0)) }

        #expect(try await fixture.resolver.chosenSource(for: playing) != source)
        #expect(fixture.resolver.current === own)
        #expect(told.isEmpty)
        let factory = try fixture.transcodeFactory()
        let playToItsEnd = {
            try await Task.detached {
                let decoder = try StreamCache.withPlaybackContext(track: playing) { try factory.open(source, 0) }
                while try decoder.read(maxFrames: 8192) != nil {}
            }.value
        }
        if arrivesMeanwhile {
            try await playToItsEnd()
            #expect(await fixture.waitFor { own.isFullyLoaded })
            // The source that is opening has the line to itself.
            #expect(fixture.network.requests.isEmpty)
        }
        fixture.resolver.chosenSourceSettled(for: playing, isTaken: false)
        #expect(fixture.resolver.current === own)
        #expect(own.cacheKey == key)
        #expect(own.format != nil)
        if !arrivesMeanwhile {
            #expect(try await fixture.resolver.source(for: playing) == source)
            try await playToItsEnd()
        }

        #expect(await fixture.waitFor { fixture.network.requests == [following.id] })
        await fixture.resolver.songPrefetch?.value
        #expect(told.allSatisfy { $0 == ObjectIdentifier(own) })
        // Kept, the file would undo the listener's choice the next time the song plays.
        if arrivesMeanwhile { #expect(await !fixture.files.cache.contains(key)) }
    }

    /// The song that goes over to the chosen source is loaded once that one has arrived, not when the old one has.
    @Test func aChosenSourceTakesTheSongOverWithinItsPlay() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        fixture.resolver.enablePlaybackFailureTracking()
        fixture.resolver.update(settings: StreamingQualitySettings(onWiFi: .low))
        let playing = toneTrack("chosen-source")
        let following = toneTrack("ext-provider-after-chosen")
        fixture.resolver.prepare(playing, next: following)
        let source = try await fixture.resolver.source(for: playing)
        let key = fixture.files.key(playing.id, SongCacheVariant(source: source))
        let play = try #require(fixture.resolver.current?.playSessionId)
        var told: [PlayerStreamSession] = []
        fixture.resolver.onResolved = { told.append($0) }

        let chosen = try await fixture.resolver.chosenSource(for: playing)
        fixture.resolver.chosenSourceSettled(for: playing, isTaken: true)
        let session = try #require(fixture.resolver.current)
        #expect(told.count == 1 && told.first === session)
        #expect(session.playSessionId == play)

        let factory = try fixture.transcodeFactory()
        for opened in [source, chosen] {
            #expect(await !fixture.files.cache.contains(key))
            #expect(!session.isFullyLoaded)
            try await Task.detached {
                let decoder = try StreamCache.withPlaybackContext(track: playing) { try factory.open(opened, 0) }
                while try decoder.read(maxFrames: 8192) != nil {}
            }.value
        }
        #expect(await fixture.waitFor { session.isFullyLoaded })
        #expect(await fixture.waitFor { await fixture.files.cache.contains(key) })
        #expect(await fixture.waitFor { fixture.network.requests == [following.id] })
    }

    /// With Repeat One the song that plays is also the one that comes next. The source chosen for it went to that one, or
    /// to neither, and the play had no source, no quality and no way to tell that it was loaded.
    @Test(arguments: [true, false])
    func aSourceChosenUnderRepeatOneIsThePlayingSongs(playsOn: Bool) async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        fixture.resolver.enablePlaybackFailureTracking()
        let song = songTrack("repeated")
        fixture.resolver.prepare(song, next: song)
        _ = try await fixture.resolver.source(for: song)
        let prepared = try await fixture.resolver.source(for: song)
        let next = try #require(fixture.resolver.next)
        #expect(prepared.url.fragment(percentEncoded: false)?.contains(next.id) == true)

        let chosen: StreamSource
        if playsOn {
            chosen = try await fixture.resolver.chosenSource(for: song)
            fixture.resolver.chosenSourceSettled(for: song, isTaken: true)
        } else {
            await fixture.resolver.discardLocalCopy(of: song)
            chosen = try await fixture.resolver.source(for: song)
        }
        let session = try #require(fixture.resolver.current)
        #expect(chosen.url.fragment(percentEncoded: false)?.contains(session.id) == true)
        #expect(session.source != nil)
        #expect(session.format != nil)
        #expect(fixture.resolver.next === next)
        #expect(next.source != nil)
    }

    @Test func aTranscodeResumedPartWayJoinsTheCacheWholeOnceItsStartHasDownloaded() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        fixture.resolver.update(settings: StreamingQualitySettings(onWiFi: .low))
        let playing = toneTrack("transcoded-resumed")
        let following = toneTrack("ext-provider-later")
        fixture.resolver.prepare(playing, next: following)
        let source = try await fixture.resolver.source(for: playing)
        try #require(source.isTranscode)
        let key = fixture.files.key(playing.id, SongCacheVariant(source: source))

        // A restored queue resumes the song 3 seconds in.
        let factory = try fixture.transcodeFactory()
        let decoder = try await Task.detached {
            try StreamCache.withPlaybackContext(track: playing) { try factory.open(source, 3) }
        }.value

        // The song downloads again from its start after the rest, and that copy joins the cache.
        let cached = await fixture.waitFor { await fixture.files.cache.contains(key) }
        #expect(cached)
        let file = try #require(await fixture.files.cache.source(for: key)).url
        #expect(try Data(contentsOf: file) == TranscodeFixtureServer.audio)
        let prefetching = await fixture.waitFor { fixture.network.requests == [following.id] }
        #expect(prefetching)
        await fixture.resolver.songPrefetch?.value
        #expect(TranscodeFixtureServer.requests(for: playing.id) == 2)
        withExtendedLifetime(decoder) {}
    }

    @Test func withTheCacheOffThePlayingTranscodeStillLoadsWholeAndLeavesNoFile() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        fixture.files.settings.limit.withLock { $0 = .off }
        await fixture.prepare()
        fixture.resolver.update(settings: StreamingQualitySettings(onWiFi: .low))
        let playing = toneTrack("transcoded-uncached")
        let following = toneTrack("ext-provider-after")
        fixture.resolver.prepare(playing, next: following)
        let source = try await fixture.resolver.source(for: playing)
        try #require(source.isTranscode)
        let key = fixture.files.key(playing.id, SongCacheVariant(source: source))

        let factory = try fixture.transcodeFactory()
        var decoder: (any PCMSource)? = try await Task.detached {
            try StreamCache.withPlaybackContext(track: playing) { try factory.open(source, 0) }
        }.value
        let loaded = await fixture.waitFor { fixture.network.requests == [following.id] }
        #expect(loaded)
        // This playback keeps the whole song in a file of its own until it ends.
        #expect(try fixture.playbackFiles().count == 1)
        let frames = try await Task.detached { [decoder] in
            var frames = 0
            while let buffer = try decoder?.read(maxFrames: 8192) { frames += Int(buffer.frameLength) }
            return frames
        }.value
        #expect(frames == 265_377)
        #expect(await !fixture.files.cache.contains(key))
        decoder = nil
        let removed = await fixture.waitFor { (try? fixture.playbackFiles().isEmpty) == true }
        #expect(removed)
        #expect(TranscodeFixtureServer.requests(for: playing.id) == 1)
    }
}

/// Song files as long as `songTrack`'s three minutes: silent, so they're only a few kilobytes.
enum WholeSongFixture {
    /// A whole three-minute FLAC.
    static let flac: Data = {
        let url = FileManager.default.temporaryDirectory.appending(path: "whole-song-\(UUID().uuidString).flac")
        defer { try? FileManager.default.removeItem(at: url) }
        guard
            let file = try? AVAudioFile(
                forWriting: url,
                settings: [
                    AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
                    AVEncoderBitDepthHintKey: 16,
                ],
                commonFormat: .pcmFormatFloat32, interleaved: false
            ), let second = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44_100)
        else { return Data() }
        second.frameLength = 44_100
        for channel in 0..<2 { second.floatChannelData![channel].initialize(repeating: 0, count: 44_100) }
        for _ in 0..<180 { try? file.write(from: second) }
        file.close()
        return (try? Data(contentsOf: url)) ?? Data()
    }()

    /// The same song as a server cut it off a minute in, as an early end leaves it.
    static let cutOffFLAC: Data = flac.prefix(flac.count / 3)

    static func write(_ data: Data = flac, in directory: URL) throws -> URL {
        let url = directory.appending(path: "incoming-\(UUID().uuidString)")
        try data.write(to: url)
        return url
    }
}

/// The first seconds of the next two songs, fetched ahead so a quick skip starts at once.
@MainActor
@Suite(.patientLimit)
struct SongHeadsTests {
    @Test func fetchesTheNextTwoSongsFirstSecondsButNotACachedSongs() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let playing = songTrack("playing")
        let first = songTrack("first")
        let second = songTrack("second")
        let third = songTrack("third")
        await fixture.files.cache.insert(
            try WholeSongFixture.write(in: fixture.files.root), for: fixture.files.key(second.id), container: "flac")

        fixture.resolver.prepare(playing, next: first)
        fixture.resolver.setUpcoming([first, second, third])
        await fixture.resolver.headFetches?.value

        // The third is past the two, and the cached second needs none.
        #expect(fixture.heads.items == [first.id])
        #expect(fixture.heads.counts == [SongHeads.byteCount(for: first)])
        #expect(fixture.resolver.headKeys == [fixture.files.key(first.id)])
    }

    @Test func aStartingSongTakesItsHeadForItsFirstStreamOnlyAndSongsThatLeaveLoseTheirs() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let playing = songTrack("playing")
        let first = songTrack("first")
        let second = songTrack("second")
        let later = songTrack("later")
        fixture.resolver.prepare(playing, next: first)
        fixture.resolver.setUpcoming([first, second])
        await fixture.resolver.headFetches?.value
        #expect(fixture.resolver.headKeys == [fixture.files.key(first.id), fixture.files.key(second.id)])

        // A skip to the first: it keeps its head until its stream opens, and the song after the second is fetched.
        fixture.resolver.prepare(first, next: second)
        fixture.resolver.setUpcoming([second, later])
        #expect(fixture.resolver.headKeys.contains(fixture.files.key(first.id)))
        let opened = Mutex<[StreamHead?]>([])
        let factory = fixture.resolver.sourceFactory(
            using: PCMSourceFactory { _, _ in
                opened.withLock { $0.append(StreamCache.currentHead) }
                throw CancellationError()
            })
        let source = try await fixture.resolver.source(for: first)
        // The stream takes it as it opens, not when the song is prepared: the engine prepares the next song early.
        #expect(fixture.resolver.headKeys.contains(fixture.files.key(first.id)))
        _ = try? factory.open(source, 0)
        #expect(!fixture.resolver.headKeys.contains(fixture.files.key(first.id)))
        _ = try? factory.open(source, 0)
        #expect(opened.withLock { $0 } == [fixture.heads.head, nil])
        await fixture.resolver.headFetches?.value
        #expect(fixture.heads.items == [first.id, second.id, later.id])

        // A song starting keeps its head until its stream opens; songs no longer playing or upcoming lose theirs.
        fixture.resolver.prepare(later, next: nil)
        fixture.resolver.setUpcoming([])
        #expect(fixture.resolver.headKeys == [fixture.files.key(later.id)])
        fixture.resolver.prepare(songTrack("elsewhere"), next: nil)
        #expect(fixture.resolver.headKeys.isEmpty)
    }

    @Test func aHeadThatArrivesAfterItsSongWasPreparedStillReachesItsStream() async throws {
        let fixture = try SongCacheResolverFixture()
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let playing = songTrack("playing")
        let next = songTrack("next")
        fixture.resolver.prepare(playing, next: next)
        // The engine prepares the next song early, before its head has come.
        let source = try await fixture.resolver.source(for: next)
        fixture.resolver.setUpcoming([next])
        await fixture.resolver.headFetches?.value
        let opened = Mutex<[StreamHead?]>([])
        let factory = fixture.resolver.sourceFactory(
            using: PCMSourceFactory { _, _ in
                opened.withLock { $0.append(StreamCache.currentHead) }
                throw CancellationError()
            })
        _ = try? factory.open(source, 0)
        #expect(opened.withLock { $0 } == [fixture.heads.head])
    }

    @Test func aSongThatStaysUpcomingKeepsItsFetchWhenTheListAroundItChanges() async throws {
        let fixture = try SongCacheResolverFixture(heads: HeadNetwork(holds: ["second"]))
        defer { fixture.cleanUp() }
        await fixture.prepare()
        let playing = songTrack("playing")
        let first = songTrack("first")
        let second = songTrack("second")
        let third = songTrack("third")
        fixture.resolver.prepare(playing, next: first)
        fixture.resolver.setUpcoming([first, second])
        #expect(await fixture.waitFor { fixture.heads.items.count == 2 })

        // A skip to the first while the second's head is on its way: the second stays upcoming, so its fetch goes on.
        fixture.resolver.prepare(first, next: second)
        fixture.resolver.setUpcoming([second, third])
        fixture.heads.release()
        #expect(await fixture.waitFor { fixture.resolver.headKeys.contains(fixture.files.key(second.id)) })
        await fixture.resolver.headFetches?.value
        #expect(fixture.heads.cancelled.isEmpty)
        #expect(fixture.heads.items == [first.id, second.id, third.id])
    }

    @Test func aHeadIsSizedForTheCoverAndSixSecondsOfSound() {
        #expect(SongHeads.byteCount(for: songTrack("unknown")) == 1_048_576)
        var flac = songTrack("flac")
        flac.bitrate = 1_000_000
        #expect(SongHeads.byteCount(for: flac) == 262_144 + 750_000)
        var mp3 = songTrack("mp3")
        mp3.bitrate = 128_000
        #expect(SongHeads.byteCount(for: mp3) == 393_216)
        var hiRes = songTrack("hi-res")
        hiRes.bitrate = 4_600_000
        #expect(SongHeads.byteCount(for: hiRes) == 1_572_864)
    }
}

/// Answers head fetches with the same few bytes, recording which songs asked and for how many; the songs in `holds`
/// wait for `release()`.
private final class HeadNetwork: Sendable {
    private struct State {
        var requests: [(item: String, count: Int)] = []
        var held: [CheckedContinuation<Void, Never>] = []
        var released = false
        var cancelled: [String] = []
    }

    let head = StreamHead(bytes: Data(repeating: 7, count: 16), length: 1_000)
    private let holds: Set<String>
    private let state = Mutex(State())

    init(holds: Set<String> = []) { self.holds = holds }

    var items: [String] { state.withLock { $0.requests.map(\.item) } }
    var counts: [Int] { state.withLock { $0.requests.map(\.count) } }
    var cancelled: [String] { state.withLock { $0.cancelled } }

    var fetch: SongHeads.Fetch {
        { [self] request, count in
            let item = request.key.itemId
            state.withLock { $0.requests.append((item, count)) }
            if holds.contains(item) {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        let goes = state.withLock { state -> Bool in
                            if state.released { return true }
                            state.held.append(continuation)
                            return false
                        }
                        if goes { continuation.resume() }
                    }
                } onCancel: {
                    state.withLock { $0.cancelled.append(item) }
                    release()
                }
                try Task.checkCancellation()
            }
            return head
        }
    }

    func release() {
        let held = state.withLock { state in
            defer { state.held = [] }
            state.released = true
            return state.held
        }
        for continuation in held { continuation.resume() }
    }
}

private func songTrack(_ id: String) -> PlayableTrack {
    PlayableTrack(
        id: id, title: id, artist: "Artist", album: "Album", albumId: "album", duration: 180, container: "flac")
}

/// A song as long as the transcode fixture, which is about six seconds.
private func toneTrack(_ id: String) -> PlayableTrack {
    PlayableTrack(id: id, title: id, artist: "Artist", album: "Album", albumId: "album", duration: 6, container: "flac")
}

/// Answers every transcode request with the tone fixture, as a chunked response without a length.
// `recorded` guards the request log; URLSession owns each request and client.
private final class TranscodeFixtureServer: URLProtocol, @unchecked Sendable {
    static let audio: Data = {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "PlaybackEngineTests/Fixtures/tone-320.mp3")
        return (try? Data(contentsOf: url)) ?? Data()
    }()

    private static let recorded = Mutex<[URL]>([])

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TranscodeFixtureServer.self]
        return configuration
    }

    static func requests(for itemId: String) -> Int {
        recorded.withLock { $0.filter { $0.path().contains("/Audio/\(itemId)/") }.count }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        Self.recorded.withLock { $0.append(url) }
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "audio/mpeg", "Transfer-Encoding": "chunked"]
        )!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: Self.audio)
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class SongCacheSettings: Sendable {
    let limit: Mutex<SongCacheLimit>
    private let time = Mutex(Date(timeIntervalSince1970: 1_000_000))

    init(limit: SongCacheLimit) { self.limit = Mutex(limit) }

    /// Each reading is a second later, so plays order themselves without a real clock.
    func now() -> Date {
        time.withLock {
            $0 = $0.addingTimeInterval(1)
            return $0
        }
    }
}

private final class SongCacheFixture: Sendable {
    let root: URL
    let directory: URL
    let account: UUID
    let settings: SongCacheSettings
    let cache: SongCache

    init(limit: SongCacheLimit = .gigabytes2, account: UUID = UUID()) throws {
        root = FileManager.default.temporaryDirectory.appending(
            path: "song cache \(UUID().uuidString)", directoryHint: .isDirectory)
        directory = root.appending(path: "Songs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        self.account = account
        settings = SongCacheSettings(limit: limit)
        let settings = settings
        cache = SongCache(directory: directory, limit: { settings.limit.withLock { $0 } }, now: { settings.now() })
    }

    func makeCache() -> SongCache {
        let settings = settings
        return SongCache(directory: directory, limit: { settings.limit.withLock { $0 } }, now: { settings.now() })
    }

    func key(_ itemId: String, _ variant: SongCacheVariant = .original, account: UUID? = nil) -> SongCacheKey {
        SongCacheKey(accountId: account ?? self.account, itemId: itemId, variant: variant)
    }

    /// A sparse file: it reports `bytes` without taking that room on disk.
    func file(_ bytes: Int64) throws -> URL {
        let url = root.appending(path: "incoming-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(bytes))
        try handle.close()
        return url
    }

    func storedFiles() throws -> [URL] {
        let folders = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return try folders.filter { UUID(uuidString: $0.lastPathComponent) != nil }
            .flatMap { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
    }

    func request(_ track: PlayableTrack, address: String) -> SongPrefetcher.Request {
        SongPrefetcher.Request(
            key: key(track.id), source: .file(url: URL(string: address)!, headers: [:], container: "flac"),
            container: "flac", policy: TransportSecurityPolicy(), duration: track.duration
        )
    }

    var plan: @MainActor (PlayableTrack) async throws -> SongPrefetcher.Request? {
        { [self] track in request(track, address: "https://music.example/Audio/\(track.id)/stream?static=true") }
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }
}

private final class SharedLength: Sendable {
    private let value: Mutex<Int64?>

    init(_ value: Int64?) { self.value = Mutex(value) }

    func withLock<Result: Sendable>(_ body: (inout sending Int64?) -> sending Result) -> Result {
        value.withLock(body)
    }
}

/// Stands in for the network: records requests, can fail or hold them until released or cancelled.
private final class PrefetchNetwork: Sendable {
    private struct State {
        var requests: [String] = []
        var lastRequest: SongPrefetcher.Request?
        var cancelled: [String] = []
        var failures: Int
        var held: [UUID: CheckedContinuation<Void, any Error>] = [:]
        var released = false
        var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    }

    private let state: Mutex<State>
    private let files: SongCacheFixture
    private let holds: Bool

    init(files: SongCacheFixture, holds: Bool = false, failures: Int = 0) {
        self.files = files
        self.holds = holds
        state = Mutex(State(failures: failures))
    }

    var requests: [String] { state.withLock { $0.requests } }
    var lastRequest: SongPrefetcher.Request? { state.withLock { $0.lastRequest } }
    var cancelled: [String] { state.withLock { $0.cancelled } }

    var fetch: SongPrefetcher.Fetch {
        { [self] request in try await respond(to: request) }
    }

    private func respond(to request: SongPrefetcher.Request) async throws -> URL {
        let item = request.key.itemId
        let (fails, ready) = state.withLock { state -> (Bool, [CheckedContinuation<Void, Never>]) in
            state.requests.append(item)
            state.lastRequest = request
            let fails = state.failures > 0
            if fails { state.failures -= 1 }
            let count = state.requests.count
            let ready = state.waiters.filter { $0.count <= count }.map(\.continuation)
            state.waiters.removeAll { $0.count <= count }
            return (fails, ready)
        }
        for waiter in ready { waiter.resume() }
        if holds {
            let id = UUID()
            do {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        let outcome = state.withLock { state -> Bool? in
                            if Task.isCancelled { return false }
                            if state.released { return true }
                            state.held[id] = continuation
                            return nil
                        }
                        switch outcome {
                        case true?: continuation.resume()
                        case false?: continuation.resume(throwing: CancellationError())
                        case nil: break
                        }
                    }
                } onCancel: {
                    state.withLock { $0.held.removeValue(forKey: id) }?.resume(throwing: CancellationError())
                }
            } catch {
                state.withLock { $0.cancelled.append(item) }
                throw error
            }
        }
        if fails { throw URLError(.networkConnectionLost) }
        return try WholeSongFixture.write(in: files.root)
    }

    /// Returns once `count` requests have arrived, without polling.
    func waitForRequests(_ count: Int) async {
        await withCheckedContinuation { continuation in
            let ready = state.withLock { state -> Bool in
                if state.requests.count >= count { return true }
                state.waiters.append((count, continuation))
                return false
            }
            if ready { continuation.resume() }
        }
    }

    func release() {
        let held = state.withLock { state in
            defer { state.held = [:] }
            state.released = true
            return Array(state.held.values)
        }
        for continuation in held { continuation.resume() }
    }
}

@MainActor
private final class SongCacheResolverFixture {
    let files: SongCacheFixture
    let network: PrefetchNetwork
    let transport = SongCacheDownloadTransport()
    let database: AppDatabase
    let downloads: DownloadManager
    let downloadsDirectory: URL
    let resolver: PlayerStreamResolver
    let heads: HeadNetwork
    /// How long the server says a song's file is; nil when it doesn't answer.
    let serverLength = SharedLength(nil)
    let connection = JellyfinConnection(
        baseURL: URL(string: "https://music.example.test")!, authorization: "test-authorization",
        deviceId: "device", userId: "user", isAllstarr: false
    )

    init(heads: HeadNetwork = HeadNetwork()) throws {
        self.heads = heads
        database = try AppDatabase.makeInMemory()
        let account = try database.save(
            Account(
                serverId: "server", serverName: "Music", userId: "user", userName: "Listener",
                addresses: [connection.baseURL]
            ))
        try database.setCurrentAccountId(account.id)
        files = try SongCacheFixture(account: account.id)
        network = PrefetchNetwork(files: files)
        downloadsDirectory = files.root.appending(path: "Downloads", directoryHint: .isDirectory)
        let database = database
        downloads = DownloadManager(
            directory: downloadsDirectory, database: { database }, transport: transport, observesNetwork: false
        )
        resolver = PlayerStreamResolver(networkKind: { .wifi }, downloads: downloads)
        let serverLength = serverLength
        resolver.enableSongCache(
            files.cache, fetch: network.fetch, headFetch: heads.fetch, headWait: { _ in },
            fileLength: { _, _ in
                guard let length = serverLength.withLock({ $0 }) else { throw URLError(.badServerResponse) }
                return length
            }, defaults: try #require(UserDefaults(suiteName: "song cache \(UUID().uuidString)")))
    }

    func prepare() async {
        await downloads.activate(accountId: files.account, connection: connection)
        resolver.configure(connection: connection, settings: StreamingQualitySettings(onWiFi: .original))
    }

    /// The player's own sources, with transcodes answered by the fixture server and kept in `Playback`.
    func transcodeFactory() throws -> PCMSourceFactory {
        let directory = files.root.appending(path: "Playback", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return resolver.sourceFactory(
            using: PCMSourceFactory { source, startTime in
                try PCMSourceFactory.openNetworkSource(
                    source, startTime: startTime, configuration: TranscodeFixtureServer.configuration,
                    directory: directory
                )
            })
    }

    func playbackFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: files.root.appending(path: "Playback", directoryHint: .isDirectory), includingPropertiesForKeys: nil
        )
    }

    /// Polls a condition for up to five seconds.
    func waitFor(_ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while await !condition(), ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(5)) } catch { return false }
        }
        return await condition()
    }

    func cleanUp() { files.cleanUp() }
}

private actor SongCacheDownloadTransport: DownloadTransport {
    private var handler: (@Sendable (DownloadTransportEvent) async -> Void)?
    private var started: [DownloadTaskID] = []
    private var startWaiters: [CheckedContinuation<DownloadTaskID, Never>] = []

    func setHandler(_ handler: @escaping @Sendable (DownloadTransportEvent) async -> Void) async {
        self.handler = handler
    }
    func restore() async -> [DownloadTaskID] { [] }

    func start(_ request: URLRequest, id: DownloadTaskID, resumeData: Data?) async {
        started.append(id)
        for waiter in startWaiters { waiter.resume(returning: id) }
        startWaiters = []
    }

    /// The first transfer, waiting for it without polling.
    func firstStart() async -> DownloadTaskID {
        if let first = started.first { return first }
        return await withCheckedContinuation { startWaiters.append($0) }
    }

    /// A later transfer, once it has started.
    func start(at index: Int) async -> DownloadTaskID {
        while started.count <= index {
            _ = await withCheckedContinuation { startWaiters.append($0) }
        }
        return started[index]
    }

    func cancel(_ id: DownloadTaskID) async -> Data? { nil }
    func setSuspended(_ suspended: Bool) async {}

    func complete(_ id: DownloadTaskID, in directory: URL) async {
        let file = directory.appending(path: "download-\(UUID().uuidString)")
        try? WholeSongFixture.flac.write(to: file)
        await handler?(.completed(id, file: file, bytes: Int64(WholeSongFixture.flac.count)))
    }
}

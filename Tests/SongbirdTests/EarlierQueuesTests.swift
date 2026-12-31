import Foundation
import SongbirdModels
import Testing

@testable import Persistence
@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
@MainActor
struct EarlierQueuesTests {
    private let database: AppDatabase
    private let accountId: UUID

    init() throws {
        database = try .makeInMemory()
        accountId = try Self.account("listener", in: database)
    }

    private static func account(_ user: String, in database: AppDatabase) throws -> UUID {
        try database.save(
            Account(serverId: "server", serverName: "Home", userId: user, userName: user, addresses: [])
        ).id
    }

    private func songs(_ name: String, _ count: Int = 4) -> [PlayableTrack] {
        (1...count).map {
            PlayableTrack(
                id: "\(name)-\($0)", title: "\(name) \($0)", artist: "Artist", duration: 60, container: "flac")
        }
    }

    private func album(_ name: String) -> QueueContext { QueueContext(kind: .album, id: name, title: name) }

    private func fixture(
        _ tracks: [PlayableTrack] = [], similar: [PlayableTrack] = []
    ) async throws -> PlayerRegressionFixture {
        let fixture = try PlayerRegressionFixture(
            tracks: tracks, database: database, accountId: accountId, similar: { _, _ in similar })
        await fixture.controller.waitForQueueRestoration()
        return fixture
    }

    private func bringBack(_ earlier: EarlierQueue, in player: PlayerController) async throws {
        let track = earlier.track.id
        player.bringBack(earlier.id)
        try await playerEventually {
            player.currentTrack?.id == track && !player.earlierQueues.contains { $0.id == earlier.id }
        }
        await player.flushPersistence()
    }

    // MARK: What is kept

    @Test func aReplacedQueueIsKeptWithItsSongAndCount() async throws {
        let first = songs("First")
        let fixture = try await fixture(first + songs("Second"))
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(first, startingAt: 2, context: album("First"))
        await player.flushPersistence()
        #expect(player.earlierQueues.isEmpty)

        player.play(songs("Second"), context: album("Second"))
        await player.flushPersistence()
        let earlier = try #require(player.earlierQueues.first)
        #expect(player.earlierQueues.count == 1)
        #expect(earlier.context == album("First"))
        #expect(earlier.songCount == 4)
        #expect(earlier.track == first[2])
        #expect(abs(earlier.stoppedAt.timeIntervalSinceNow) < 60)
    }

    @Test func aSingleSongIsNotKeptWhateverAutoplayAddedToIt() async throws {
        let picks = songs("Pick")
        let fixture = try await fixture(songs("Single", 1) + picks + songs("Second"), similar: picks)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.setAutoplay(true)
        player.play(songs("Single", 1), context: album("Single"))
        try await playerEventually { !player.queue.autoplay.isEmpty }
        #expect(player.queue.chosenCount == 1)

        player.play(songs("Second"), context: album("Second"))
        await player.flushPersistence()
        #expect(player.earlierQueues.isEmpty)
    }

    @Test func aSongWithOthersQueuedAfterItIsKeptWithoutAContext() async throws {
        let fixture = try await fixture(songs("Single", 1) + songs("Queued", 2) + songs("Second"))
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs("Single", 1), context: QueueContext(kind: .search, title: "sing"))
        player.playLast(songs("Queued", 2))
        player.play(songs("Second"), context: album("Second"))
        await player.flushPersistence()
        #expect(player.earlierQueues.map(\.songCount) == [3])
        #expect(player.earlierQueues.first?.context == nil)
    }

    @Test func songAfterSongFromOneAlbumLeavesOneEntry() async throws {
        let first = songs("First")
        let fixture = try await fixture(first + songs("Second"))
        defer { fixture.cleanUp() }
        let player = fixture.controller
        for index in first.indices { player.play(first, startingAt: index, context: album("First")) }
        player.play(songs("Second"), context: album("Second"))
        await player.flushPersistence()
        #expect(player.earlierQueues.map(\.track) == [first[3]])
    }

    /// Each start of the library's songs has an id of its own.
    @Test func theLibrarysSongsAreOneContext() async throws {
        let library = songs("Library")
        let fixture = try await fixture(library)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        for index in library.indices {
            player.play(
                library, startingAt: index, context: QueueContext(kind: .songs, id: UUID().uuidString, title: "Songs"))
        }
        await player.flushPersistence()
        #expect(player.earlierQueues.map(\.track) == [library[2]])
    }

    @Test func theTenNewestAreKept() async throws {
        let names = (1...12).map { "Album \($0)" }
        let fixture = try await fixture(names.flatMap { songs($0) })
        defer { fixture.cleanUp() }
        for name in names { fixture.controller.play(songs(name), context: album(name)) }
        await fixture.controller.flushPersistence()
        #expect(fixture.controller.earlierQueues.compactMap(\.context?.title) == names.dropLast().suffix(10).reversed())
    }

    @Test func aQueueReplacedWhileItIsStillLoadingIsKept() async throws {
        let first = songs("First")
        let before = try await fixture(first)
        before.controller.play(first, startingAt: 1, context: album("First"))
        await before.controller.flushPersistence()
        before.cleanUp()

        let after = try PlayerRegressionFixture(tracks: songs("Second"), database: database, accountId: accountId)
        defer { after.cleanUp() }
        after.controller.play(songs("Second"), context: album("Second"))
        await after.controller.flushPersistence()
        #expect(after.controller.earlierQueues.map(\.track) == [first[1]])
        #expect(after.controller.queue.context == album("Second"))
    }

    // MARK: Bringing one back

    @Test func bringingOneBackSwapsTheTwoQueues() async throws {
        let first = songs("First", 8)
        let second = songs("Second")
        let queued = songs("Queued", 2)
        let fixture = try await fixture(first + second + queued)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(first, startingAt: 2, context: album("First"), shuffle: true)
        try await fixture.audio.prepareForRendering()
        player.playNext([queued[0]])
        player.playLast([queued[1]])
        player.setRepeat(.all)
        player.seek(to: 31)
        await player.flushPersistence()
        let left = player.queue

        player.play(second, startingAt: 1, context: album("Second"))
        player.clearPlayingNext()
        player.setRepeat(.off)
        try await fixture.audio.prepareForRendering()
        player.seek(to: 12)
        await player.flushPersistence()
        // Clear kept a copy of the second album with the songs queued by hand, and that one stays through both swaps.
        let earlier = try #require(player.earlierQueues.first { $0.context == album("First") })

        try await bringBack(earlier, in: player)
        try await fixture.audio.prepareForRendering()
        #expect(player.queue == left)
        #expect(player.queue.isShuffled)
        #expect(player.queue.repeatMode == .all)
        #expect(player.queue.playingNext.map(\.track) == queued)
        #expect(player.isPlaying)
        #expect(fixture.audio.currentTrack == left.current?.track)
        #expect(abs(player.position - 31) < 0.5)
        #expect(player.earlierQueues.map(\.context) == [album("Second"), album("Second")])

        let back = try #require(player.earlierQueues.first)
        #expect(back.track == second[1])
        try await bringBack(back, in: player)
        try await fixture.audio.prepareForRendering()
        #expect(player.queue.context == album("Second"))
        #expect(abs(player.position - 12) < 0.5)
        #expect(player.earlierQueues.map(\.context) == [album("First"), album("Second")])
    }

    @Test func aQueuePlayedToItsEndStartsOver() async throws {
        let first = songs("First", 2)
        var queue = PlayQueue()
        queue.start(first, at: 1, context: album("First"))
        queue.setAutoplay(false)
        let storage = PlayerQueueStorage(database: database)
        try storage.keep(
            PlayerSavedQueue(queue: queue, position: 60, contextTracks: first, hasEnded: true), id: UUID(),
            accountId: accountId)
        let fixture = try await fixture(first)
        defer { fixture.cleanUp() }
        let earlier = try #require(fixture.controller.earlierQueues.first)
        fixture.controller.bringBack(earlier.id)
        try await playerEventually { fixture.controller.isPlaying }
        try await fixture.audio.prepareForRendering()
        #expect(fixture.controller.currentTrack == first[0])
        #expect(fixture.controller.position < 1)
    }

    @Test func oneThatCannotBeReadLeavesTheListAndTheMusicAlone() async throws {
        let fixture = try await fixture(songs("First") + songs("Second"))
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs("First"), context: album("First"))
        player.play(songs("Second"), context: album("Second"))
        await player.flushPersistence()
        try await database.writer.write { try $0.execute(sql: "UPDATE earlierQueue SET queue = x'00'") }
        player.bringBack(try #require(player.earlierQueues.first).id)
        try await playerEventually { player.earlierQueues.isEmpty }
        #expect(player.queue.context == album("Second"))
        #expect(player.isPlaying)
    }

    @Test func songsAddedToTheLibrarySinceComeBackWithTheirNewIds() async throws {
        let first = songs("First")
        let fixture = try await fixture(first + songs("Second") + [PlayableTrack(id: "added", title: "", artist: "")])
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(first, context: album("First"))
        player.play(songs("Second"), context: album("Second"))
        await player.flushPersistence()
        player.replaceTrackIDs([first[1].id: "added"])
        try await bringBack(try #require(player.earlierQueues.first), in: player)
        #expect(player.queue.continuePlaying.map(\.track.id) == ["added", first[2].id, first[3].id])
    }

    @Test func aQueueBroughtBackPlaysOnTheOtherDevice() async throws {
        let first = songs("First")
        let fixture = try await fixture(first + songs("Second"))
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(first, startingAt: 1, context: album("First"))
        try await fixture.audio.prepareForRendering()
        player.seek(to: 20)
        player.play(songs("Second"), context: album("Second"))
        await player.flushPersistence()
        let speaker = EarlierQueuesSpeaker()
        player.setRemoteTarget(speaker)
        try await bringBack(try #require(player.earlierQueues.first), in: player)
        let load = try #require(speaker.loads.last)
        #expect(load.entries.first?.id == player.queue.current?.id)
        #expect(load.position == 20)
        #expect(load.isPlaying)
        #expect(fixture.audio.status != .playing)
    }

    // MARK: Clear and radio

    @Test func whatClearTookAwayComesBackAroundTheSameSong() async throws {
        let first = songs("First")
        let queued = songs("Queued", 2)
        let fixture = try await fixture(first + queued)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(first, context: album("First"))
        player.playLast(queued)
        try await fixture.audio.prepareForRendering()
        let before = player.queue
        // Both buttons, one after the other: one copy, with everything in it.
        player.clearPlayingNext()
        player.clearContinuePlaying()
        await player.flushPersistence()
        #expect(player.queue.upcomingCount == 0)
        #expect(player.earlierQueues.map(\.songCount) == [6])

        try await bringBack(try #require(player.earlierQueues.first), in: player)
        #expect(player.queue == before)
        #expect(fixture.audio.currentTrack == first[0])
        #expect(player.earlierQueues.isEmpty)
    }

    @Test func whatIsLeftAfterClearDoesNotReplaceTheWholeAlbum() async throws {
        let first = songs("First")
        let fixture = try await fixture(first + songs("Second"))
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(first, startingAt: 1, context: album("First"))
        player.clearContinuePlaying()
        player.play(songs("Second"), context: album("Second"))
        await player.flushPersistence()
        #expect(player.earlierQueues.count == 1)
        try await bringBack(try #require(player.earlierQueues.first), in: player)
        #expect(player.queue.continuePlaying.map(\.track) == Array(first[2...]))
    }

    @Test func songsQueuedByHandComeBackAfterClearAndAnotherAlbum() async throws {
        let first = songs("First")
        let queued = songs("Queued", 2)
        let fixture = try await fixture(first + queued + songs("Second"))
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(first, context: album("First"))
        player.playLast(queued)
        player.clearPlayingNext()
        player.play(songs("Second"), context: album("Second"))
        await player.flushPersistence()
        // What was left of the album, and all of it as it was before Clear.
        #expect(Set(player.earlierQueues.map(\.songCount)) == [4, 6])

        try await bringBack(try #require(player.earlierQueues.first { $0.songCount == 6 }), in: player)
        #expect(player.queue.playingNext.map(\.track) == queued)
    }

    @Test func songsQueuedAfterOneClearComeBackAfterTheNext() async throws {
        let first = songs("First")
        let queued = songs("Queued", 2)
        let fixture = try await fixture(first + queued)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(first, context: album("First"))
        player.clearContinuePlaying()
        player.playLast(queued)
        player.clearPlayingNext()
        await player.flushPersistence()
        try await bringBack(try #require(player.earlierQueues.first { $0.songCount == 3 }), in: player)
        #expect(player.queue.playingNext.map(\.track) == queued)
    }

    @Test func radioKeepsTheQueueWithTheSongsQueuedByHand() async throws {
        let first = songs("First")
        let queued = songs("Queued", 2)
        let mix = songs("Mix")
        let fixture = try await fixture(first + queued + mix, similar: mix)
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(first, context: album("First"))
        player.playLast(queued)
        player.startRadio(from: mix[0])
        try await playerEventually { player.queue.context?.kind == .mix }
        await player.flushPersistence()
        #expect(player.queue.playingNext.isEmpty)
        try await bringBack(try #require(player.earlierQueues.first), in: player)
        #expect(player.queue.playingNext.map(\.track) == queued)
    }

    // MARK: Storage

    @Test func earlierQueuesSurviveARestart() async throws {
        let first = songs("First")
        let before = try await fixture(first + songs("Second"))
        before.controller.play(first, startingAt: 1, context: album("First"))
        try await before.audio.prepareForRendering()
        before.controller.seek(to: 25)
        before.controller.play(songs("Second"), context: album("Second"))
        await before.controller.flushPersistence()
        let kept = before.controller.earlierQueues
        before.cleanUp()

        let after = try await fixture(first + songs("Second"))
        defer { after.cleanUp() }
        #expect(after.controller.earlierQueues.map(\.id) == kept.map(\.id))
        try await bringBack(try #require(after.controller.earlierQueues.first), in: after.controller)
        try await after.audio.prepareForRendering()
        #expect(after.controller.queue.current?.track == first[1])
        #expect(abs(after.controller.position - 25) < 0.5)
    }

    @Test func eachAccountHasItsOwn() async throws {
        let other = try Self.account("other", in: database)
        let fixture = try await fixture(songs("First") + songs("Second"))
        defer { fixture.cleanUp() }
        let player = fixture.controller
        player.play(songs("First"), context: album("First"))
        player.play(songs("Second"), context: album("Second"))
        await player.flushPersistence()
        #expect(player.earlierQueues.count == 1)
        player.activateAccount(other)
        await player.flushPersistence()
        #expect(player.earlierQueues.isEmpty)
        player.activateAccount(accountId)
        await player.flushPersistence()
        #expect(player.earlierQueues.count == 1)
    }

    @Test func signingOutRemovesThem() async throws {
        let fixture = try await fixture(songs("First") + songs("Second"))
        defer { fixture.cleanUp() }
        fixture.controller.play(songs("First"), context: album("First"))
        fixture.controller.play(songs("Second"), context: album("Second"))
        await fixture.controller.flushPersistence()
        let storage = PlayerQueueStorage(database: database)
        #expect(storage.earlierQueues(accountId: accountId).count == 1)

        try database.delete(accountId: accountId)
        #expect(storage.earlierQueues(accountId: accountId).isEmpty)

        // One still being written when the account goes doesn't come back with it.
        var queue = PlayQueue()
        queue.start(songs("Late"), context: album("Late"))
        try storage.keep(
            PlayerSavedQueue(queue: queue, position: 0, contextTracks: songs("Late"), hasEnded: false), id: UUID(),
            accountId: accountId)
        #expect(storage.earlierQueues(accountId: accountId).isEmpty)
    }

    @Test func aQueuePausedLongAgoStoppedThen() throws {
        let heard = Date(timeIntervalSince1970: 1_800_000_000)
        var queue = PlayQueue()
        queue.start(songs("First"), context: album("First"))
        let saved = PlayerSavedQueue(
            queue: queue, position: 5, contextTracks: songs("First"), hasEnded: false, heardAt: heard)
        #expect(EarlierQueue(saved, id: UUID())?.stoppedAt == heard)
    }
}

@MainActor
private final class EarlierQueuesSpeaker: RemotePlaybackTarget {
    let deviceName = "Living Room"
    var onUpdate: (@MainActor (RemotePlaybackState) -> Void)?
    var onDisconnect: (@MainActor () -> Void)?
    private(set) var loads: [RemotePlaybackQueue] = []

    func load(_ queue: RemotePlaybackQueue) { loads.append(queue) }
    func updateQueue(_ queue: RemotePlaybackQueue) {}
    func play() {}
    func pause() {}
    func seek(to seconds: TimeInterval) {}
    func stop() {}
    func setVolume(_ volume: Float, rampDuration: TimeInterval) {}
}

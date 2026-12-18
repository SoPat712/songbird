import AVFAudio
import Foundation
import Persistence
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@MainActor
struct PlayerRegressionFixture {
    let controller: PlayerController
    let audio: AudioPlayer
    let database: AppDatabase
    let defaults: UserDefaults
    let reporter: PlayerTestReporter
    private let suiteName: String?

    init(
        tracks: [PlayableTrack] = [], database: AppDatabase? = nil, accountId: UUID = UUID(),
        defaults: UserDefaults? = nil, settings: PlaybackSettings? = nil,
        sources: PCMSourceFactory? = nil, sourceResolver: (any StreamResolving)? = nil,
        resolver: PlayerStreamResolver? = nil,
        similar: @escaping @Sendable (String, Int) async throws -> [PlayableTrack] = { _, _ in [] },
        isConnected: @escaping @Sendable () -> Bool = { true },
        connectionRetryNow: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        connectionRetrySleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) throws {
        self.database = try database ?? .makeInMemory()
        if let defaults {
            self.defaults = defaults
            suiteName = nil
        } else {
            let name = "PlayerRegressionTests.\(UUID().uuidString)"
            self.defaults = try #require(UserDefaults(suiteName: name))
            suiteName = name
        }
        let usesPreparedResolver = resolver != nil
        let resolver = resolver ?? PlayerStreamResolver(resolver: sourceResolver ?? PlayerTestResolver())
        resolver.enablePlaybackFailureTracking()
        var playback = settings ?? PlaybackSettings()
        if settings == nil {
            playback.crossfadeSeconds = 0
            playback.normalization = .off
        }
        let specifications = Dictionary(
            tracks.map { ($0.id, PlayerTestSourceSpec(seconds: $0.duration ?? 20)) },
            uniquingKeysWith: { first, _ in first }
        )
        let sourceFactory = sources ?? playerTestSources(specifications)
        audio = AudioPlayer(
            resolver: resolver, settings: playback,
            sources: usesPreparedResolver
                ? resolver.sourceFactory(using: sourceFactory) : sourceFactory.trackingPlayerFailures,
            rendering: .offline(sampleRate: 44_100)
        )
        reporter = PlayerTestReporter()
        controller = PlayerController(
            audio: audio, resolver: resolver, reporter: reporter, similarTracks: similar,
            database: self.database, accountId: accountId, defaults: self.defaults,
            isConnected: isConnected, connectionRetryNow: connectionRetryNow, connectionRetrySleep: connectionRetrySleep
        )
        controller.setAutoplay(false)
    }

    func cleanUp() {
        controller.cancelSleepTimer()
        controller.pause()
        audio.stop()
        if let suiteName { defaults.removePersistentDomain(forName: suiteName) }
    }
}

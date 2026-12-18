import Foundation
import Persistence
import ServerKit
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
@MainActor
struct PlayerAccountSettingsTests {
    @Test func switchingAccountsRestoresIndependentSettingsIncludingPendingWrites() async throws {
        let firstId = UUID()
        let secondId = UUID()
        let fixture = try PlayerRegressionFixture(accountId: firstId, settings: PlaybackSettings())
        defer { fixture.cleanUp() }
        var firstPlayback = PlaybackSettings()
        firstPlayback.crossfadeSeconds = 3
        firstPlayback.crossfadeInsideAlbums = true
        firstPlayback.normalization = .album
        firstPlayback.equalizer = .preset(.bassBoost)
        let firstQuality = StreamingQualitySettings(onWiFi: .normal, onCellular: .low)
        fixture.controller.update(playback: firstPlayback)
        fixture.controller.update(quality: firstQuality)
        fixture.controller.update(sleepTimerFadeEnabled: false)
        let custom = EqualizerSettings(preset: .custom, bands: [1, 2, 3, 4, 3, 2, 1, 0, -1, -2], preamp: -3)
        fixture.controller.update(equalizer: .init(isEnabled: false, curve: .preset(.vocal), customCurve: custom))
        let firstState = fixture.controller.equalizerState
        firstPlayback.equalizer = .flat

        fixture.controller.activateAccount(secondId)
        #expect(fixture.controller.playbackSettings == PlaybackSettings())
        #expect(fixture.audio.settings == PlaybackSettings())
        #expect(fixture.controller.qualitySettings == StreamingQualitySettings())
        #expect(fixture.controller.equalizerState == PlayerEqualizerState())
        #expect(fixture.controller.sleepTimerFadeEnabled)
        var secondPlayback = PlaybackSettings()
        secondPlayback.crossfadeSeconds = 10
        secondPlayback.normalization = .off
        fixture.controller.update(playback: secondPlayback)
        let secondQuality = StreamingQualitySettings(onWiFi: .high, onCellular: .normal)
        fixture.controller.update(quality: secondQuality)

        fixture.controller.activateAccount(firstId)
        #expect(fixture.controller.playbackSettings == firstPlayback)
        #expect(fixture.audio.settings == firstPlayback)
        #expect(fixture.controller.equalizerState == firstState)
        #expect(fixture.controller.qualitySettings == firstQuality)
        #expect(!fixture.controller.sleepTimerFadeEnabled)
        fixture.controller.activateAccount(secondId)
        #expect(fixture.audio.settings == secondPlayback)
        #expect(fixture.controller.qualitySettings == secondQuality)
        await fixture.controller.flushPersistence()

        let restored = try PlayerRegressionFixture(
            database: fixture.database, accountId: firstId, defaults: fixture.defaults)
        defer { restored.cleanUp() }
        #expect(restored.controller.playbackSettings == firstPlayback)
        #expect(restored.audio.settings == firstPlayback)
        #expect(restored.controller.equalizerState == firstState)
        #expect(restored.controller.qualitySettings == firstQuality)
        #expect(!restored.controller.sleepTimerFadeEnabled)
        #expect(try fixture.database.setting(PlaybackSettings.self, forKey: "playback") == nil)
    }

    @Test func firstUseCopiesGlobalPlaybackQualityEqualizerAndFadeWithoutChangingTheGlobals() async throws {
        let database = try AppDatabase.makeInMemory()
        let name = "PlayerAccountSettingsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var legacy = PlaybackSettings()
        legacy.crossfadeSeconds = 4
        legacy.normalization = .album
        let quality = StreamingQualitySettings(onWiFi: .high, onCellular: .low)
        let curve = EqualizerSettings.preset(.lateNight)
        let custom = EqualizerSettings(preset: .custom, bands: Array(repeating: 2, count: 10), preamp: -2)
        try database.setSetting(legacy, forKey: "playback")
        try database.setSetting(quality, forKey: "streamingQuality")
        try database.setSetting(false, forKey: "sleepTimer.fade")
        defaults.set(false, forKey: "eq.isEnabled")
        defaults.set(String(decoding: try JSONEncoder().encode(curve), as: UTF8.self), forKey: "eq.enabledCurve")
        defaults.set(String(decoding: try JSONEncoder().encode(custom), as: UTF8.self), forKey: "eq.custom")
        let id = UUID()
        let fixture = try PlayerRegressionFixture(database: database, accountId: id, defaults: defaults)
        defer { fixture.cleanUp() }
        #expect(fixture.controller.playbackSettings == legacy)
        #expect(fixture.controller.qualitySettings == quality)
        #expect(fixture.controller.equalizerState == .init(isEnabled: false, curve: curve, customCurve: custom))
        #expect(fixture.audio.settings.equalizer == .flat)
        #expect(!fixture.controller.sleepTimerFadeEnabled)
        #expect(try database.setting(PlaybackSettings.self, forKey: "playback.\(id.uuidString)") == legacy)
        #expect(
            try database.setting(StreamingQualitySettings.self, forKey: "streamingQuality.\(id.uuidString)") == quality)
        #expect(
            try database.setting(PlayerEqualizerState.self, forKey: "equalizer.\(id.uuidString)")
                == fixture.controller.equalizerState)
        #expect(try database.setting(Bool.self, forKey: "sleepTimer.fade.\(id.uuidString)") == false)
        #expect(try database.setting(PlaybackSettings.self, forKey: "playback") == legacy)

        var changedGlobal = legacy
        changedGlobal.crossfadeSeconds = 11
        try database.setSetting(changedGlobal, forKey: "playback")
        defaults.set(true, forKey: "eq.isEnabled")
        fixture.controller.activateAccount(UUID())
        #expect(fixture.controller.playbackSettings.crossfadeSeconds == 11)
        #expect(fixture.audio.settings.equalizer == .flat)
        fixture.controller.activateAccount(id)
        #expect(fixture.controller.playbackSettings == legacy)
        #expect(!fixture.controller.equalizerState.isEnabled)
    }

    @Test func unconfiguredAccountsKeepTheApprovedPlaybackDefaults() throws {
        let fixture = try PlayerRegressionFixture(settings: PlaybackSettings())
        defer { fixture.cleanUp() }
        #expect(fixture.controller.playbackSettings.crossfadeSeconds == 0)
        #expect(!fixture.controller.playbackSettings.crossfadeInsideAlbums)
        #expect(fixture.controller.playbackSettings.normalization == .track)
        #expect(fixture.controller.playbackSettings.equalizer == .flat)
        #expect(fixture.controller.sleepTimerFadeEnabled)
        #expect(fixture.controller.opensNowPlayingInLyrics)
    }

    @Test func lyricsOpeningPreferenceMigratesAndUsesTheExactAccountKey() throws {
        let name = "PlayerLyricsSettingsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "nowPlaying.opensInLyrics")
        let firstId = UUID()
        let secondId = UUID()
        let fixture = try PlayerRegressionFixture(accountId: firstId, defaults: defaults)
        defer { fixture.cleanUp() }
        #expect(!fixture.controller.opensNowPlayingInLyrics)
        #expect(defaults.object(forKey: "nowPlaying.opensInLyrics.\(firstId.uuidString)") as? Bool == false)
        fixture.controller.update(opensNowPlayingInLyrics: true)
        fixture.controller.activateAccount(secondId)
        #expect(!fixture.controller.opensNowPlayingInLyrics)
        fixture.controller.update(opensNowPlayingInLyrics: false)
        fixture.controller.activateAccount(firstId)
        #expect(fixture.controller.opensNowPlayingInLyrics)
        #expect(defaults.object(forKey: "nowPlaying.opensInLyrics.\(firstId.uuidString)") as? Bool == true)
        #expect(defaults.object(forKey: "nowPlaying.opensInLyrics.\(secondId.uuidString)") as? Bool == false)
        #expect(defaults.object(forKey: "nowPlaying.opensInLyrics") as? Bool == false)
    }
}

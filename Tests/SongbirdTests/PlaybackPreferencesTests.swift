import Foundation
import PlaybackEngine
import ServerKit
import Testing

@testable import Persistence
@testable import Player

@Suite(.patientLimit)
@MainActor
struct PlaybackPreferencesTests {
    @Test(arguments: [
        (OriginalFilePreference.always, true, true),
        (OriginalFilePreference.wiFiOnly, true, false),
        (OriginalFilePreference.never, false, false),
    ])
    func originalFileSelectionMapsToStoredNetworkPreferences(
        preference: OriginalFilePreference, wiFi: Bool, cellular: Bool
    ) throws {
        var quality = StreamingQualitySettings(onWiFi: .normal, onCellular: .low)
        quality.originalFilePreference = preference
        #expect(quality.preferOriginalOnWiFi == wiFi)
        #expect(quality.preferOriginalOnCellular == cellular)
        #expect(quality.onWiFi == .normal)
        #expect(quality.onCellular == .low)

        let restored = try JSONDecoder().decode(StreamingQualitySettings.self, from: JSONEncoder().encode(quality))
        #expect(restored.originalFilePreference == preference)
        #expect(restored == quality)
        #expect(StreamingQualitySettings().originalFilePreference == .wiFiOnly)
    }

    @Test func firstCrossfadeEnableUsesFourSeconds() throws {
        let fixture = try PlayerRegressionFixture(settings: PlaybackSettings())
        defer { fixture.cleanUp() }
        #expect(fixture.controller.playbackSettings.crossfadeSeconds == 0)
        fixture.controller.update(crossfadeEnabled: true)
        #expect(fixture.controller.playbackSettings.crossfadeSeconds == 4)
        #expect(fixture.audio.settings.crossfadeSeconds == 4)
        fixture.controller.update(crossfadeEnabled: false)
        #expect(fixture.controller.playbackSettings.crossfadeSeconds == 0)
        fixture.controller.update(crossfadeEnabled: true)
        #expect(fixture.controller.playbackSettings.crossfadeSeconds == 4)
    }

    @Test func crossfadeLengthSurvivesDisablingAccountChangesAndReloading() async throws {
        let firstId = UUID()
        let fixture = try PlayerRegressionFixture(accountId: firstId, settings: PlaybackSettings())
        defer { fixture.cleanUp() }
        var playback = fixture.controller.playbackSettings
        playback.crossfadeSeconds = 9
        fixture.controller.update(playback: playback)
        fixture.controller.update(crossfadeEnabled: false)
        fixture.controller.update(equalizer: .init(curve: .preset(.vocal)))
        #expect(fixture.controller.playbackSettings.crossfadeSeconds == 0)

        fixture.controller.activateAccount(UUID())
        fixture.controller.update(crossfadeEnabled: true)
        #expect(fixture.controller.playbackSettings.crossfadeSeconds == 4)
        var secondPlayback = fixture.controller.playbackSettings
        secondPlayback.crossfadeSeconds = 2
        fixture.controller.update(playback: secondPlayback)
        fixture.controller.update(crossfadeEnabled: false)
        fixture.controller.activateAccount(firstId)
        #expect(fixture.controller.playbackSettings.crossfadeSeconds == 0)
        fixture.controller.update(crossfadeEnabled: true)
        #expect(fixture.controller.playbackSettings.crossfadeSeconds == 9)
        fixture.controller.update(crossfadeEnabled: false)
        await fixture.controller.flushPersistence()

        let restored = try PlayerRegressionFixture(
            database: fixture.database, accountId: firstId, defaults: fixture.defaults)
        defer { restored.cleanUp() }
        #expect(restored.controller.playbackSettings.crossfadeSeconds == 0)
        restored.controller.update(crossfadeEnabled: true)
        #expect(restored.controller.playbackSettings.crossfadeSeconds == 9)
        #expect(restored.audio.settings.crossfadeSeconds == 9)
    }

    @Test func legacyPlaybackJSONMigratesItsActiveLengthWithoutChangingTheSharedContract() async throws {
        let database = try AppDatabase.makeInMemory()
        let accountId = UUID()
        var legacy = PlaybackSettings()
        legacy.crossfadeSeconds = 6
        let json = String(decoding: try JSONEncoder().encode(legacy), as: UTF8.self)
        let key = "playback.\(accountId.uuidString)"
        try await database.writer.write { db in
            try db.execute(sql: "INSERT INTO setting (key, value) VALUES (?, ?)", arguments: [key, json])
        }
        let fixture = try PlayerRegressionFixture(database: database, accountId: accountId)
        defer { fixture.cleanUp() }
        #expect(fixture.controller.playbackSettings == legacy)
        fixture.controller.update(crossfadeEnabled: false)
        await fixture.controller.flushPersistence()

        let saved = try #require(try database.setting(PlayerPlaybackPreferences.self, forKey: key))
        #expect(saved.lastCrossfadeLength == 6)
        #expect(saved.playback.crossfadeSeconds == 0)
        #expect(try database.setting(PlaybackSettings.self, forKey: key) == saved.playback)
        fixture.controller.update(crossfadeEnabled: true)
        #expect(fixture.controller.playbackSettings.crossfadeSeconds == 6)
    }
}

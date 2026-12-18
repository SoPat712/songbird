import Foundation
import PlaybackEngine
import ServerKit
import SongbirdModels
import Testing

@testable import Player

@Suite(.patientLimit)
struct StreamingQualityPreferenceTests {
    @Test func defaultsAndLegacySettingsKeepIndependentNetworkPreferences() throws {
        let defaults = StreamingQualitySettings()
        #expect(defaults.onWiFi == .original)
        #expect(defaults.onCellular == .original)
        #expect(defaults.preferOriginalOnWiFi)
        #expect(!defaults.preferOriginalOnCellular)
        let legacy = try JSONDecoder().decode(
            StreamingQualitySettings.self, from: Data(#"{"onWiFi":"normal","onCellular":"low"}"#.utf8)
        )
        #expect(legacy.onWiFi == .normal)
        #expect(legacy.onCellular == .low)
        #expect(legacy.preferOriginalOnWiFi)
        #expect(!legacy.preferOriginalOnCellular)
    }

    @Test(arguments: [NetworkKind.wifi, .cellular], [false, true])
    func eachNetworkUsesItsOwnOriginalFileToggle(network: NetworkKind, enabled: Bool) async throws {
        let settings = StreamingQualitySettings(
            onWiFi: .normal, onCellular: .low,
            preferOriginalOnWiFi: network == .wifi ? enabled : !enabled,
            preferOriginalOnCellular: network == .cellular ? enabled : !enabled
        )
        let source = try await resolver(settings: settings, network: network).source(for: track())
        if enabled {
            guard case .file = source else {
                Issue.record("Expected the enabled original file route")
                return
            }
        } else {
            expectTranscode(source, bitrate: network == .wifi ? 192_000 : 128_000)
        }
    }

    @Test(arguments: [NetworkKind.wifi, .cellular])
    func migratedDefaultsOnlyOverrideExternalQualityOnWiFi(network: NetworkKind) async throws {
        let settings = StreamingQualitySettings(onWiFi: .low, onCellular: .low)
        let source = try await resolver(settings: settings, network: network).source(for: track())
        if network == .wifi {
            guard case .file = source else {
                Issue.record("Expected Wi-Fi originals by default")
                return
            }
        } else {
            expectTranscode(source, bitrate: 128_000)
        }
    }

    @Test(arguments: [NetworkKind.wifi, .cellular])
    func originalPreferenceDoesNotOverrideOrdinaryTracksOrUnsupportedFormats(network: NetworkKind) async throws {
        let settings = StreamingQualitySettings(
            onWiFi: .low, onCellular: .low, preferOriginalOnWiFi: true, preferOriginalOnCellular: true
        )
        let resolver = resolver(settings: settings, network: network)
        let ordinary = try await resolver.source(for: track(id: "library-song"))
        let unsupported = try await resolver.source(for: track(container: "opus"))
        expectTranscode(ordinary, bitrate: 128_000)
        expectTranscode(unsupported, bitrate: 128_000)
    }

    @Test func disablingTheOverrideStillHonorsOriginalQualityAndEfficientFiles() async throws {
        let settings = StreamingQualitySettings(
            onWiFi: .original, onCellular: .low, preferOriginalOnWiFi: false, preferOriginalOnCellular: false
        )
        let original = try await resolver(settings: settings, network: .wifi).source(for: track())
        let efficient = try await resolver(settings: settings, network: .cellular).source(
            for: track(container: "mp3", bitrate: 96_000)
        )
        guard case .file = original, case .file = efficient else {
            Issue.record("Disabling the override must preserve the selected quality's original-file rules")
            return
        }
    }

    @Test
    @MainActor
    func originalPreferencesPersistWithAccountQualityAndSurviveReloading() async throws {
        let accountId = UUID()
        let fixture = try PlayerRegressionFixture(accountId: accountId)
        defer { fixture.cleanUp() }
        let settings = StreamingQualitySettings(
            onWiFi: .normal, onCellular: .low, preferOriginalOnWiFi: false, preferOriginalOnCellular: true
        )
        fixture.controller.update(quality: settings)
        fixture.controller.activateAccount(UUID())
        #expect(fixture.controller.qualitySettings.preferOriginalOnWiFi)
        #expect(!fixture.controller.qualitySettings.preferOriginalOnCellular)
        await fixture.controller.flushPersistence()
        let restored = try PlayerRegressionFixture(
            database: fixture.database, accountId: accountId, defaults: fixture.defaults)
        defer { restored.cleanUp() }
        #expect(restored.controller.qualitySettings == settings)
        #expect(
            try fixture.database.setting(
                StreamingQualitySettings.self, forKey: "streamingQuality.\(accountId.uuidString)") == settings)
    }

    private func resolver(settings: StreamingQualitySettings, network: NetworkKind) -> JellyfinStreamResolver {
        JellyfinStreamResolver(
            connection: JellyfinConnection(
                baseURL: URL(string: "https://music.example/jellyfin")!, authorization: "test-authorization",
                deviceId: "device", userId: "listener", isAllstarr: true
            ), settings: settings, networkKind: { network })
    }

    private func track(id: String = "ext-song", container: String = "flac", bitrate: Int = 900_000) -> PlayableTrack {
        PlayableTrack(id: id, title: "Song", artist: "Artist", container: container, bitrate: bitrate)
    }

    private func expectTranscode(_ source: StreamSource, bitrate: Int) {
        guard case .transcode(let url, _, let container) = source else {
            Issue.record("Expected the selected quality's transcode route")
            return
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(container == "mp3")
        #expect(query?.first { $0.name == "audioBitRate" }?.value == String(bitrate))
    }
}

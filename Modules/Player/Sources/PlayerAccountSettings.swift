import Foundation
import PlaybackEngine
import ServerKit

/// An account's equalizer curve and bypass state, including its remembered custom curve.
public struct PlayerEqualizerState: Codable, Equatable, Sendable {
    /// Whether the selected curve is applied to playback.
    public var isEnabled: Bool
    /// The selected preset or edited curve, retained while bypassed.
    public var curve: EqualizerSettings
    /// The last edited custom curve, restored when Custom is selected.
    public var customCurve: EqualizerSettings?

    /// Creates equalizer preferences, defaulting to an enabled flat curve.
    public init(isEnabled: Bool = true, curve: EqualizerSettings = .flat, customCurve: EqualizerSettings? = nil) {
        self.isEnabled = isEnabled
        self.curve = curve
        self.customCurve = customCurve
    }

    init(defaults: UserDefaults, playback: PlaybackSettings) {
        isEnabled = defaults.object(forKey: "eq.isEnabled") as? Bool ?? true
        curve =
            isEnabled
            ? playback.equalizer : (Self.decodeCurve(defaults.string(forKey: "eq.enabledCurve")) ?? playback.equalizer)
        customCurve = Self.decodeCurve(defaults.string(forKey: "eq.custom"))
    }

    private static func decodeCurve(_ json: String?) -> EqualizerSettings? {
        guard let json, let data = json.data(using: .utf8),
            let value = try? JSONDecoder().decode(EqualizerSettings.self, from: data),
            value.bands.count == EqualizerSettings.frequencies.count,
            value.bands.allSatisfy({ $0.isFinite && EqualizerSettings.gainRange.contains($0) }),
            value.preamp.isFinite, EqualizerSettings.gainRange.contains(value.preamp)
        else { return nil }
        return value
    }
}

struct PlayerAccountSettings {
    var playback: PlaybackSettings
    var lastCrossfadeLength: Double
    var quality: StreamingQualitySettings
    var equalizer: PlayerEqualizerState
    var sleepTimerFadeEnabled: Bool
}

struct PlayerPlaybackPreferences: Codable, Sendable {
    var playback: PlaybackSettings
    var lastCrossfadeLength: Double

    init(playback: PlaybackSettings, lastCrossfadeLength: Double? = nil) {
        self.playback = playback
        self.lastCrossfadeLength =
            lastCrossfadeLength ?? (playback.crossfadeSeconds > 0 ? playback.crossfadeSeconds : 4)
    }

    private enum CodingKeys: String, CodingKey {
        case lastCrossfadeLength
    }

    init(from decoder: any Decoder) throws {
        let playback = try PlaybackSettings(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            playback: playback,
            lastCrossfadeLength: try container.decodeIfPresent(Double.self, forKey: .lastCrossfadeLength)
        )
    }

    func encode(to encoder: any Encoder) throws {
        // Keep the existing playback JSON readable by the shared engine settings type.
        try playback.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(lastCrossfadeLength, forKey: .lastCrossfadeLength)
    }
}

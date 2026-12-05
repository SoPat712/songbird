import Foundation

public extension EqualizerSettings {
    /// Gains for a built-in preset; Custom starts with the flat curve.
    static func preset(_ preset: Preset) -> EqualizerSettings {
        let bands: [Float]
        let preamp: Float
        switch preset {
        case .flat, .custom:
            bands = Array(repeating: 0, count: frequencies.count)
            preamp = 0
        case .bassBoost:
            bands = [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]
            preamp = -4
        case .vocal:
            bands = [-2, -2, -1, 0, 2, 3, 3, 2, 0, -1]
            preamp = -2
        case .acoustic:
            bands = [3, 3, 2, 1, 1, 1, 2, 2, 2, 1]
            preamp = -2
        case .lateNight:
            bands = [2, 2, 1, 0, 0, 0, -1, -2, -3, -4]
            preamp = -2
        }
        return EqualizerSettings(preset: preset, bands: bands.map(clampedGain), preamp: clampedGain(preamp))
    }

    internal static func clampedGain(_ gain: Float) -> Float {
        guard gain.isFinite else { return 0 }
        return min(gainRange.upperBound, max(gainRange.lowerBound, gain))
    }

    internal var clampedForPlayback: EqualizerSettings {
        let bands = (0..<Self.frequencies.count).map { index in
            Self.clampedGain(self.bands.indices.contains(index) ? self.bands[index] : 0)
        }
        let preamp = Self.clampedGain(self.preamp)
        let original = Self.preset(preset)
        let selected: Preset = bands == original.bands && preamp == original.preamp ? preset : .custom
        return EqualizerSettings(preset: selected, bands: bands, preamp: preamp)
    }
}

extension PlaybackSettings {
    var clampedForPlayback: PlaybackSettings {
        var value = self
        value.crossfadeSeconds = crossfadeSeconds.isFinite ? min(12, max(0, crossfadeSeconds)) : 0
        value.equalizer = equalizer.clampedForPlayback
        return value
    }
}

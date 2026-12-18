import Foundation
import PlaybackEngine
import ServerKit

enum SettingsFormatting {
    static func qualityName(_ quality: StreamingQuality) -> String {
        switch quality {
        case .original: String(localized: "Original", comment: "Streaming audio quality setting.")
        case .high: String(localized: "High", comment: "Streaming audio quality setting.")
        case .normal: String(localized: "Normal", comment: "Streaming audio quality setting.")
        case .low: String(localized: "Low", comment: "Streaming audio quality setting.")
        case .smallest:
            String(localized: "Smallest", comment: "The quality a song is asked at on a line too slow for more.")
        }
    }

    static func qualityDescription(_ quality: StreamingQuality) -> String {
        switch quality {
        case .original: String(localized: "Original (lossless)")
        case .high: String(localized: "High · 320 kbps")
        case .normal: String(localized: "Normal · 192 kbps")
        case .low: String(localized: "Low · 128 kbps")
        case .smallest: String(localized: "Smallest · 64 kbps")
        }
    }

    static func crossfade(_ seconds: Double) -> String {
        let seconds = seconds.isFinite ? Int(min(12, max(0, seconds)).rounded()) : 0
        return seconds == 0
            ? String(localized: "Off", comment: "Crossfade disabled.")
            : String(localized: "\(seconds.formatted()) s", comment: "Crossfade duration in seconds.")
    }

    static func decibels(_ gain: Float) -> String {
        let gain = gain.isFinite ? gain : 0
        return String(localized: "\(gain < 0 ? "−" : "")\(magnitude(gain)) dB", comment: "Equalizer gain in decibels.")
    }

    static func accessibleDecibels(_ gain: Float) -> String {
        let gain = gain.isFinite ? gain : 0
        if gain < 0 {
            return abs(gain) == 1
                ? String(localized: "minus 1 decibel") : String(localized: "minus \(magnitude(gain)) decibels")
        }
        if gain > 0 {
            return abs(gain) == 1
                ? String(localized: "plus 1 decibel") : String(localized: "plus \(magnitude(gain)) decibels")
        }
        return String(localized: "0 decibels")
    }

    static func frequency(_ hertz: Float) -> String {
        hertz >= 1_000
            ? String(
                localized: "\(Int(hertz / 1_000).formatted())k", comment: "Compact equalizer frequency in kilohertz.")
            : Int(hertz).formatted()
    }

    static func presetName(_ preset: EqualizerSettings.Preset) -> String {
        switch preset {
        case .flat: String(localized: "Flat", comment: "Equalizer preset.")
        case .bassBoost: String(localized: "Bass Boost", comment: "Equalizer preset.")
        case .vocal: String(localized: "Vocal", comment: "Equalizer preset.")
        case .acoustic: String(localized: "Acoustic", comment: "Equalizer preset.")
        case .lateNight: String(localized: "Late Night", comment: "Equalizer preset.")
        case .custom: String(localized: "Custom", comment: "Equalizer preset.")
        }
    }

    static func presetDescription(_ preset: EqualizerSettings.Preset) -> String {
        let description: String
        switch preset {
        case .flat: description = String(localized: "the music as it was mastered.")
        case .bassBoost: description = String(localized: "more low end, with the preamp lowered so it doesn't clip.")
        case .vocal: description = String(localized: "voices forward, a little less boom.")
        case .acoustic: description = String(localized: "warm lows and airy highs for guitars and piano.")
        case .lateNight: description = String(localized: "softer highs, a little warmth, gentle on headphones.")
        case .custom: description = String(localized: "your own curve.")
        }
        return String(
            localized: "\(presetName(preset)): \(description)", comment: "Equalizer preset name and description.")
    }

    private static func magnitude(_ gain: Float) -> String {
        abs(gain).formatted(.number.precision(.fractionLength(0...1)))
    }
}

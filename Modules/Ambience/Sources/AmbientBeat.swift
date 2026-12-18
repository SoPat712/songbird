import Foundation

/// The playing audio's levels, each 0...1, read by the backdrop once per frame.
public struct AmbientLevels: Equatable, Sendable {
    /// Smoothed overall loudness: calmer drift when quiet, livelier when loud.
    public var loudness: Double
    /// Smoothed low-frequency energy.
    public var bass: Double
    /// Rises briefly on each kick or bass hit.
    public var pulse: Double

    public init(loudness: Double, bass: Double, pulse: Double) {
        self.loudness = Self.unit(loudness)
        self.bass = Self.unit(bass)
        self.pulse = Self.unit(pulse)
    }

    private static func unit(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0
    }
}

/// Where a backdrop reads live audio levels. A class, so a backdrop's inputs stay equal from one body to the next.
@MainActor
public protocol AmbientLevelSource: AnyObject {
    /// The levels heard at a system-uptime instant, or nil when there's nothing here to follow.
    func ambientLevels(at time: TimeInterval) -> AmbientLevels?
    /// The backdrop can show a response (visible, active and moving), so measuring may run.
    func beginAmbientLevels()
    /// The backdrop stopped responding; measuring can stop.
    func endAmbientLevels()
}

/// How the field's colors answer the beat.
/// Several ways, tried on a phone from Settings › Test tuning until one is chosen.
public enum AmbientBeatColors: String, CaseIterable, Sendable {
    /// Clouds grow and the field brightens a touch on each hit; the colors themselves stay.
    case still
    /// Each hit swells one part of the cover more than the rest, and every fourth hit hands the lead on, so the mix
    /// of the cover's own colors keeps moving with the music.
    case turns
    /// Colors deepen in loud passages and soften in quiet ones, over a few seconds. Nothing flashes.
    case richer
    /// Clouds take turns on the hits, and loudness sets how rich it all is.
    case turnsAndRicher
    /// Each hit tints the field toward the cover's boldest color for a moment, without changing its light.
    case flash

    /// The default until one is chosen on the phone (turns and richer together).
    public static let standard = AmbientBeatColors.turnsAndRicher
    /// The way in use. Set by the app from its setting; read by the backdrop each frame.
    @MainActor public static var current = standard

    var takesTurns: Bool { self == .turns || self == .turnsAndRicher }
    var deepens: Bool { self == .richer || self == .turnsAndRicher }
}

/// What the beat does to one frame of the field.
struct AmbientBeatLook: Equatable, Sendable {
    /// The beat response, 0...1: clouds grow and colors brighten a touch at its height.
    var swell = 0.0
    /// Each cover part's share of the lead, by patch: 1 leads, 0 is as drawn, below 0 draws back. The base is 0,
    /// the clouds follow it.
    var emphasis: [Double] = []
    /// Color saturation, 1 as drawn.
    var saturation = 1.0
    /// How far the field is tinted toward the cover's boldest color, 0...1.
    var tint = 0.0

    static let still = AmbientBeatLook()

    /// The extra size for each cloud at this frame, as a fraction.
    var grow: Double { AmbientBeatResponse.swellScale * swell }
    var brightness: Double { 1 + AmbientBeatResponse.swellBrightness * swell }

    func emphasis(of index: Int) -> Double {
        emphasis.indices.contains(index) ? emphasis[index] : 0
    }

    /// The beat's size for one cloud: the cloud that leads swells twice as much on a hit and stays a little larger;
    /// clouds drawing back stay a little smaller.
    func scale(of index: Int) -> Double {
        let share = emphasis(of: index)
        return (1 + grow * (1 + max(0, share))) * (1 + AmbientBeatResponse.leadGrowth * share)
    }
}

/// The field's answer to the beat: a brief swell on each hit, and drift that quickens with loudness; and
/// with `AmbientBeatColors`, colors that move with it. A reference, so per-frame updates never write view state.
final class AmbientBeatResponse {
    /// Twenty percent stronger audio response, without changing the field's idle motion or frame rate.
    static let responseStrength = 1.2
    /// At the height of a hit the clouds grow by this fraction.
    static let swellScale = 0.07 * responseStrength
    /// At the height of a hit colors brighten by this fraction, in linear light.
    static let swellBrightness = 0.06 * responseStrength
    /// Drift speed in silence and at full loudness, where 1 is the field's usual pace.
    static let quietSpeed = 1 - 0.25 * responseStrength
    static let loudSpeed = 1 + 0.5 * responseStrength
    /// Loudness that keeps the usual pace, used when there's nothing to follow.
    static let neutralLoudness = (1 - quietSpeed) / (loudSpeed - quietSpeed)

    /// The parts of the cover that take the lead in turn, by patch: the two clouds of its other bold colors, then
    /// the base (its boldest part), whose turn draws every cloud back. The dark patch never leads.
    static let leadOrder = [1, 2, 0]
    static let hitsPerLead = 4
    /// The leading part stays this much larger; parts drawing back, up to half of it smaller.
    static let leadGrowth = 0.28
    /// How long a change of lead takes to show, in seconds.
    static let leadEase = 0.6
    /// A pulse this high is a hit; it must fall below `rearm` before another counts, so one long kick is one hit.
    static let hitLevel = 0.5
    static let rearm = 0.25
    /// Saturation in silence and at full loudness; the usual loudness keeps the colors as drawn.
    static let quietSaturation = 0.86
    static let loudSaturation = 1.16
    /// The strongest tint toward the boldest color, at the height of a hit.
    static let strongestTint = 0.42

    /// Phase gained or lost by livelier or calmer drift, added to the motion's own phase.
    private(set) var phaseOffset: TimeInterval = 0
    /// How swollen the field is, 0...1.
    private(set) var swell = 0.0
    /// Each part's share of the lead, eased.
    private(set) var emphasis = [0.0, 0.0, 0.0, 0.0]
    /// The current saturation, eased.
    private(set) var saturation = 1.0
    /// Which entry of `leadOrder` leads, and the hits counted towards handing it on.
    private(set) var leadTurn = 0
    private(set) var hits = 0
    private var isArmed = true
    private var loudness = AmbientBeatResponse.neutralLoudness
    private var updatedAt: TimeInterval?

    var lead: Int { Self.leadOrder[leadTurn % Self.leadOrder.count] }

    /// Follows `levels` at a frame time. Nil eases back to the usual pace and colors, with no swell. Every way
    /// of answering with colors is followed at once, so fields that show different ones stay in step, and `look`
    /// picks what one shows.
    /// - Parameter motionSpeed: The motion's own phase speed, 0 while still.
    func advance(_ levels: AmbientLevels?, at time: TimeInterval, motionSpeed: Double) {
        // A long gap (Now Playing closed) resumes from the current state rather than jumping.
        let elapsed = updatedAt.map { min(0.1, max(0, time - $0)) } ?? 0
        updatedAt = time
        guard elapsed > 0 else { return }
        // Speed changes over a couple of seconds, so a loud chorus picks up instead of lurching.
        loudness += ((levels?.loudness ?? Self.neutralLoudness) - loudness) * (1 - exp(-elapsed / 1.5))
        let speed = Self.quietSpeed + (Self.loudSpeed - Self.quietSpeed) * loudness
        phaseOffset += elapsed * max(0, motionSpeed) * (speed - 1)
        // Quiet passages swell less; sustained bass adds a little.
        let target = levels.map { min(1, $0.pulse * (0.55 + 0.45 * loudness) + 0.15 * $0.bass) } ?? 0
        // The pulse already eases in and out; this only rounds off a hit that arrives late.
        swell += (target - swell) * (1 - exp(-elapsed / 0.03))
        countHit(levels?.pulse)
        let leads = levels != nil ? Self.emphasisTargets(lead: lead) : [0, 0, 0, 0]
        let leadStep = 1 - exp(-elapsed / Self.leadEase)
        for index in emphasis.indices { emphasis[index] += (leads[index] - emphasis[index]) * leadStep }
        let deep =
            levels != nil ? min(Self.loudSaturation, max(Self.quietSaturation, Self.saturation(at: loudness))) : 1
        saturation += (deep - saturation) * (1 - exp(-elapsed / 0.5))
    }

    /// The look of this frame for a way of answering the beat.
    func look(colors: AmbientBeatColors) -> AmbientBeatLook {
        AmbientBeatLook(
            swell: swell, emphasis: colors.takesTurns ? emphasis : [],
            saturation: colors.deepens ? saturation : 1, tint: colors == .flash ? Self.strongestTint * swell : 0
        )
    }

    private func countHit(_ pulse: Double?) {
        guard let pulse else {
            isArmed = true
            return
        }
        if isArmed, pulse >= Self.hitLevel {
            isArmed = false
            hits += 1
            if hits >= Self.hitsPerLead {
                hits = 0
                leadTurn = (leadTurn + 1) % Self.leadOrder.count
            }
        } else if pulse < Self.rearm {
            isArmed = true
        }
    }

    /// The leading cloud is larger and the others as drawn; at the base's turn every cloud draws back.
    static func emphasisTargets(lead: Int) -> [Double] {
        guard lead != 0 else { return [1, -0.5, -0.5, -0.5] }
        return (0..<4).map { $0 == lead ? 1 : 0 }
    }

    /// Saturation for a smoothed loudness, 1 at the usual loudness.
    static func saturation(at loudness: Double) -> Double {
        if loudness >= neutralLoudness {
            return 1 + (loudSaturation - 1) * (loudness - neutralLoudness) / (1 - neutralLoudness)
        }
        return 1 - (1 - quietSaturation) * (neutralLoudness - loudness) / neutralLoudness
    }
}

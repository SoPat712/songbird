import Ambience
import Foundation
import PlaybackEngine
import Player

/// Feeds the playing audio's loudness, bass and beat to the Now Playing colors.
@MainActor
final class NowPlayingBeatLevels: AmbientLevelSource {
    /// Settings › Playback › Colors move with the music, on by default.
    nonisolated static let settingKey = "nowPlaying.colorsMoveWithMusic"

    private static var current: NowPlayingBeatLevels?
    private weak var player: PlayerController?

    /// The same source for the same player, so Now Playing's backdrop inputs stay equal between redraws.
    static func following(_ player: PlayerController) -> NowPlayingBeatLevels {
        if let current, current.player === player { return current }
        let source = NowPlayingBeatLevels(player: player)
        current = source
        applyColorsSetting()
        return source
    }

    /// Settings › Test tuning › Colors and the beat: how the colors answer the beat, until one is chosen. Also a
    /// launch argument, `-debug.beatColors flash`.
    nonisolated static let colorsKey = "debug.beatColors"

    /// Hands the chosen way to the backdrop; release builds keep the standard one.
    static func applyColorsSetting() {
        #if DEBUG
        AmbientBeatColors.current =
            UserDefaults.standard.string(forKey: colorsKey)
            .flatMap(AmbientBeatColors.init(rawValue:)) ?? .standard
        #endif
    }

    private init(player: PlayerController) {
        self.player = player
    }

    /// System uptime and the audio host clock share a timebase. Nil while another device plays.
    func ambientLevels(at time: TimeInterval) -> AmbientLevels? {
        #if DEBUG
        // Test builds: levels measured from queued audio, where there are any, in place of the tap's.
        if Self.measuresAhead, let levels = player?.levelsAhead(at: time, lead: Self.lead) {
            trace(levels, fromQueue: true, at: time)
            return AmbientLevels(
                loudness: Double(levels.loudness), bass: Double(levels.bass), pulse: Double(levels.pulse))
        }
        #endif
        guard let levels = player?.audioLevels?.levels(at: time) else { return nil }
        #if DEBUG
        trace(levels, fromQueue: false, at: time)
        #endif
        return AmbientLevels(loudness: Double(levels.loudness), bass: Double(levels.bass), pulse: Double(levels.pulse))
    }

    func beginAmbientLevels() {
        #if DEBUG
        player?.setMeasuresLevelsAhead(Self.measuresAhead)
        #endif
        player?.beginLevelMetering()
    }

    #if DEBUG
    /// Settings › Now Playing & lyrics in test builds: the colors follow the beat from audio measured before it
    /// plays, so a hit can show as it is heard. The tap hears a hit only after it has played.
    static let aheadKey = "debug.beatFromQueuedAudio"
    /// How early a hit shows, in milliseconds: the swell takes 40 ms to rise and the field draws 30 frames a second.
    static let leadKey = "debug.beatLeadMilliseconds"
    static let standardLead = 60.0
    static var measuresAhead = UserDefaults.standard.bool(forKey: aheadKey)
    static var lead: TimeInterval = (UserDefaults.standard.object(forKey: leadKey) as? Double ?? standardLead) / 1_000

    /// `-SongbirdDebugBeatTrace`: says on stderr where in the song each hit shows and whether it came from queued audio
    /// or the tap, and every five seconds how often each answered, to check the queued path without sound.
    private static let traces = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugBeatTrace")
    private var traced = (pulse: Float(0), queued: 0, tap: 0, reportedAt: TimeInterval(0))

    private func trace(_ levels: AudioLevels, fromQueue: Bool, at time: TimeInterval) {
        guard Self.traces, let player else { return }
        func say(_ line: String) { FileHandle.standardError.write(Data((line + "\n").utf8)) }
        if fromQueue { traced.queued += 1 } else { traced.tap += 1 }
        if levels.pulse >= 0.5, traced.pulse < 0.5 {
            let position = player.timingAnchor.position(at: time) - player.timingAnchor.outputLatency
            say(
                String(
                    format: "BEAT %@ at %.2f s of the song, pulse %.2f", fromQueue ? "queued" : "tap", position,
                    levels.pulse))
        }
        traced.pulse = levels.pulse
        if time - traced.reportedAt >= 5 {
            traced.reportedAt = time
            say(
                String(
                    format: "BEAT answers so far: %d from queued audio, %d from the tap; loudness %.2f", traced.queued,
                    traced.tap, levels.loudness))
        }
    }
    #endif

    func endAmbientLevels() {
        player?.endLevelMetering()
    }
}

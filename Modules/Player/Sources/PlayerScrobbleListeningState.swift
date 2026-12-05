import SongbirdModels
import Foundation

struct PlayerScrobbleListeningState {
    private(set) var listen: ScrobblingListen?
    private(set) var retiredListens: [ScrobblingListen] = []
    var submitted = false
    private var entryId: UUID?
    private var playbackId: UUID?
    private var listenedSeconds: TimeInterval = 0
    private var previousPosition: TimeInterval = 0
    private var previousInstant: ContinuousClock.Instant?
    private var previousDuration: TimeInterval?
    private var wasPlaying = false
    private var fadingListen: FadingListen?

    private struct FadingListen {
        let listen: ScrobblingListen
        let duration: TimeInterval?
        var listenedSeconds: TimeInterval
        var remaining: TimeInterval
    }

    mutating func sample(
        track: PlayableTrack, entryId: UUID, playbackId: UUID, position: TimeInterval,
        isPlaying: Bool, instant: ContinuousClock.Instant, duration: TimeInterval? = nil,
        crossfadeSeconds: TimeInterval = 0, crossfadeInsideAlbums: Bool = false
    ) -> Bool {
        let changed = self.entryId != entryId || self.playbackId != playbackId || listen?.track.id != track.id
        let elapsed = previousInstant.map { seconds($0.duration(to: instant)) } ?? 0
        let duration = duration ?? track.duration
        if changed {
            let advance = crossfadeAdvance(
                to: track, position: position, duration: duration, elapsed: elapsed,
                fade: crossfadeSeconds, insideAlbums: crossfadeInsideAlbums
            )
            if wasPlaying, let advance {
                let heard = min(elapsed, advance)
                listenedSeconds += heard
                advanceFadingListen(by: heard)
            }
            retireListen(tail: advance != nil && isPlaying ? max(0, crossfadeSeconds - position) : 0)
            if !isPlaying {
                let retired = retiredListens
                self = PlayerScrobbleListeningState()
                retiredListens = retired
                return true
            }
            listen = ScrobblingListen(id: UUID(), track: track, startedAt: .now)
            self.entryId = entryId
            self.playbackId = playbackId
            listenedSeconds = 0
            submitted = false
        } else if wasPlaying {
            let advance = position - previousPosition
            // Count audible progression, excluding paused time, stalls and seek jumps.
            if advance > 0, advance <= elapsed + 1.5 {
                let heard = min(elapsed, advance)
                listenedSeconds += heard
                advanceFadingListen(by: heard)
            } else if advance != 0 {
                fadingListen = nil
            }
        } else if position != previousPosition {
            fadingListen = nil
        }
        if changed || !wasPlaying || !isPlaying || position != previousPosition { previousInstant = instant }
        previousPosition = position
        previousDuration = duration
        wasPlaying = isPlaying
        return changed
    }

    func pendingListen(duration: TimeInterval?) -> ScrobblingListen? {
        !submitted && listenedSeconds >= threshold(duration: duration) ? listen : nil
    }

    mutating func didSubmit(_ id: UUID) {
        if listen?.id == id { submitted = true }
        retiredListens.removeAll { $0.id == id }
    }

    private mutating func retireListen(tail: TimeInterval) {
        fadingListen = nil
        guard !submitted, let listen else { return }
        if listenedSeconds >= threshold(duration: previousDuration) {
            retiredListens.append(listen)
        } else if tail > 0 {
            fadingListen = FadingListen(
                listen: listen, duration: previousDuration, listenedSeconds: listenedSeconds, remaining: tail
            )
        }
    }

    private mutating func advanceFadingListen(by heard: TimeInterval) {
        guard var fading = fadingListen else { return }
        let heard = min(heard, fading.remaining)
        fading.listenedSeconds += heard
        fading.remaining -= heard
        if fading.listenedSeconds >= threshold(duration: fading.duration) {
            retiredListens.append(fading.listen)
            fadingListen = nil
        } else {
            fadingListen = fading.remaining > 0 ? fading : nil
        }
    }

    private func crossfadeAdvance(
        to track: PlayableTrack, position: TimeInterval, duration: TimeInterval?, elapsed: TimeInterval,
        fade: TimeInterval, insideAlbums: Bool
    ) -> TimeInterval? {
        guard wasPlaying, let listen, let previousDuration, previousDuration.isFinite,
              let duration, duration.isFinite, fade.isFinite, fade > 0,
              previousDuration >= 2 * fade, duration >= 2 * fade,
              insideAlbums || listen.track.albumId == nil || listen.track.albumId != track.albumId,
              position >= 0, position < fade else { return nil }
        // The incoming position also measures how much of the outgoing fade has played.
        let advance = previousDuration - fade + position - previousPosition
        return advance >= 0 && advance <= elapsed + 1.5 ? advance : nil
    }

    private func threshold(duration: TimeInterval?) -> TimeInterval {
        duration.flatMap { $0.isFinite && $0 > 0 ? min($0 / 2, 240) : nil } ?? 240
    }

    private func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1_000_000_000_000_000_000
    }
}

import Foundation
import SongbirdModels

enum SongFormatting {
    static func artistAndDuration(_ track: PlayableTrack) -> String {
        var parts = [MediaTitleFormatting.artist(track.artist)]
        if let duration = track.duration, duration.isFinite, duration >= 0, duration < Double(Int.max) {
            let seconds = Int(duration)
            parts.append(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1))))
        }
        return joined(parts)
    }

    static func previewMetadata(
        _ song: LibraryTrack,
        playCount: Int?,
        facts: ItemFacts? = nil,
        playback: PlaybackFacts? = nil,
        sound: AudioQuality? = nil
    ) -> String {
        let provider = Self.provider(facts: facts, playback: playback)
        let audio = playback?.delivered ?? sound.map(AllstarrAudioFacts.init(sound:)) ?? facts?.audio
        let format = Self.format(song: song, quality: nil, audio: audio)
        let depth = audio?.bitDepth.flatMap { $0 > 0 ? $0.formatted(.number.grouping(.never)) : nil }
        let rate = audio?.sampleRate.flatMap { $0 > 0 ? kilohertz($0) : nil }
        let resolution: String?
        switch (depth, rate) {
        case (let depth?, let rate?): resolution = "\(depth)/\(rate)"
        case (let depth?, nil): resolution = String(localized: "\(depth)-bit")
        case (nil, let rate?): resolution = String(localized: "\(rate) kHz")
        case (nil, nil): resolution = nil
        }
        let quality = [format, resolution].compactMap { $0 }.joined(separator: " ")
        return joined([
            provider?.name,
            quality,
            // None is also what a song says whose plays aren't known, as one from the queue.
            playCount.flatMap { $0 > 0 ? String(localized: "played \($0.formatted())×") : nil },
        ])
    }

    static func provider(facts: ItemFacts?, playback: PlaybackFacts?) -> AllstarrProvider? {
        guard facts?.isExternal == true else { return nil }
        let provider: AllstarrProvider?
        if let playback, playback.provider != nil || facts?.keep.state == .kept {
            provider = playback.provider
        } else {
            // Nothing plays, or the server doesn't know who delivers it: where the song was found.
            provider = facts?.provider
        }
        guard var provider, let name = nonempty(provider.name) else { return nil }
        provider.name = name
        return provider
    }

    static func sourceDescription(facts: ItemFacts?, playback: PlaybackFacts?) -> String? {
        if facts?.isExternal == false { return String(localized: "from your server") }
        guard provider(facts: facts, playback: playback) != nil else { return nil }
        let retention: String?
        switch facts?.keep.state {
        case .kept: retention = String(localized: "saved on your server")
        case .inProgress: retention = String(localized: "saving on your server")
        case .failed: retention = String(localized: "couldn't save on your server")
        case .some(.none), nil: retention = facts?.saved == true ? String(localized: "saved to your library") : nil
        }
        return retention
    }

    /// Nothing for 0: a server says so where it compared nothing, and "0% match" reads as a wrong song.
    static func confidence(_ value: Double?) -> String? {
        guard let value, value.isFinite, value > 0, value <= 1 else { return nil }
        let percentage = Int((value * 100).rounded())
        return (Double(percentage) / 100).formatted(.percent.precision(.fractionLength(0)))
    }

    static func lyrics(
        facts: ItemFacts?,
        sources: AllstarrLyricsSources?,
        compact: Bool = false
    ) -> (title: String, source: String?)? {
        let chosen = sources?.chosen.flatMap { chosen in
            sources?.sources.first { $0.id == chosen.sourceId }
        }
        let available =
            facts?.lyrics.available == true
            || nonempty(chosen?.preview) != nil
        guard available else { return nil }
        let title: String
        switch facts?.lyrics.format ?? chosen?.format {
        case .word:
            title =
                compact
                ? String(localized: "Word-timed", comment: "Lyrics timing format.")
                : String(localized: "Word-timed lyrics")
        case .line:
            title =
                compact
                ? String(localized: "Line-timed", comment: "Lyrics timing format.")
                : String(localized: "Line-timed lyrics")
        case .plain:
            title =
                compact
                ? String(localized: "Plain", comment: "Lyrics timing format.") : String(localized: "Plain lyrics")
        case nil: title = String(localized: "Lyrics")
        }
        let source = nonempty(facts?.lyrics.source) ?? chosen.flatMap { nonempty($0.id) }
        return (
            title,
            source.map {
                let name =
                    ["server", "local", "embedded"].contains($0.lowercased()) ? String(localized: "your server") : $0
                return String(localized: "from \(name)")
            }
        )
    }

    static func format(song: LibraryTrack, quality: AudioQuality?, audio: AllstarrAudioFacts? = nil) -> String? {
        [audio?.format, audio?.codec, song.track.container, quality?.codec]
            .compactMap(nonempty)
            .first?.uppercased()
    }

    static func resolution(_ quality: AudioQuality?, audio: AllstarrAudioFacts? = nil) -> String {
        var parts: [String] = []
        if let depth = audio == nil ? quality?.bitDepth : audio?.bitDepth, depth > 0 {
            parts.append(String(localized: "\(depth.formatted(.number.grouping(.never)))-bit"))
        }
        if let rate = audio == nil ? quality?.sampleRate : audio?.sampleRate, rate > 0 {
            parts.append(String(localized: "\(kilohertz(rate)) kHz"))
        }
        return joined(parts)
    }

    static func credit(_ credit: Credit) -> String? {
        let names = credit.names.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !names.isEmpty else { return nil }
        let role = credit.role.trimmingCharacters(in: .whitespacesAndNewlines)
        let label: String
        switch role.lowercased() {
        case "composer", "writer", "lyricist", "written by": label = String(localized: "Written by")
        case "producer", "produced by": label = String(localized: "Produced by")
        default: label = role
        }
        return [label, names.formatted(.list(type: .and))].filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func tags(_ detail: SongDetail) -> [String] {
        var seen: Set<String> = []
        return (detail.genres + detail.tags).compactMap { tag in
            let tag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty, seen.insert(tag.lowercased()).inserted else { return nil }
            return tag
        }
    }

    private static func joined(_ parts: [String?]) -> String {
        parts.compactMap { $0 }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: " · ")
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    private static func kilohertz(_ sampleRate: Int) -> String {
        (Double(sampleRate) / 1_000)
            .formatted(.number.precision(.fractionLength(0...3)).grouping(.never))
    }
}

extension AllstarrAudioFacts {
    /// What a copy on this iPhone holds, told like a stream.
    init(sound: AudioQuality) {
        self.init(
            codec: sound.codec, bitDepth: sound.bitDepth, sampleRate: sound.sampleRate, bitrate: sound.bitrate)
    }
}

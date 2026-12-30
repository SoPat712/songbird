import Player
import SongbirdModels

/// Which file Song Details describes, and which sound its badge names. The phone can hold a copy of a song that nobody
/// hears: one kept on a mobile connection, smaller than the original that plays at home.
struct SongDetailsFile: Equatable {
    /// The song's file on this iPhone.
    var copy: PhoneCopy?
    var isDownload = false
    var isOffline = false
    /// What the player has opened, while this is the playing song.
    var playing: PlayerStreamFormat?
    /// The song is a service's, whose file only the server hears of.
    var isStreamed = false

    /// The server's word for the file it has. Without one there is only the copy to describe.
    private func isNamed(in detail: SongDetail?) -> Bool {
        detail.map { $0.fileSize != nil || $0.bitrate != nil } ?? !isStreamed
    }

    /// The copy, where it is what is heard, what would be, or all there is to describe.
    private func shownCopy(_ detail: SongDetail?) -> PhoneCopy? {
        if isOffline || !isNamed(in: detail) { return copy }
        guard let playing else { return isDownload ? copy : nil }
        // A download that has come in while the song streams isn't heard yet.
        return playing.sound != nil && playing.sound == copy?.sound ? copy : nil
    }

    /// What is heard: the stream the server sends, or the copy that plays from here. `offered` is the server's word for
    /// what the song's service has, and can say FLAC while an MP3 of it plays.
    func sound(
        delivered: AllstarrAudioFacts?, offered: AllstarrAudioFacts?, detail: SongDetail?
    ) -> AllstarrAudioFacts? {
        let copy = shownCopy(detail)?.sound.map(AllstarrAudioFacts.init(sound:))
        if isOffline, let codec = detail?.quality.codec {
            return copy ?? AllstarrAudioFacts(codec: codec, bitDepth: nil, sampleRate: nil, bitrate: nil)
        }
        if let delivered { return delivered }
        if let playing {
            if let sound = playing.sound { return AllstarrAudioFacts(sound: sound) }
            // The server makes a smaller file of its own on the way.
            if playing.isTranscoded, !isStreamed { return AllstarrAudioFacts(sound: playing.quality(original: nil)) }
        }
        return copy ?? offered
    }

    /// The song's details with the copy's file, where the server names none. Its format, bitrate and size go together:
    /// the server's word for the format beside a copy's size would describe neither.
    func filled(_ detail: SongDetail, duration: Double?) -> SongDetail {
        guard !isNamed(in: detail), let copy = shownCopy(detail) else { return detail }
        var filled = detail
        filled.quality = copy.sound ?? AudioQuality(codec: nil, isLossless: false)
        filled.fileSize = copy.bytes
        filled.bitrate = copy.bitrate(duration: duration)
        return filled
    }
}

extension AllstarrAudioFacts {
    /// What a copy on this iPhone holds, told like a stream.
    init(sound: AudioQuality) {
        self.init(
            codec: sound.codec, bitDepth: sound.bitDepth, sampleRate: sound.sampleRate, bitrate: sound.bitrate)
    }
}

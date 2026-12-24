import Foundation
import PlaybackEngine
import SongbirdModels

/// The encoding selected by stream resolution for the current play.
public struct PlayerStreamFormat: Equatable, Sendable {
    /// Whether the server is producing a transcode.
    public let isTranscoded: Bool
    /// The resolved codec or file container when codec metadata is unavailable.
    public let codec: String?
    /// The requested transcode bitrate, or the original file's bitrate, in bits per second.
    public let bitrate: Int?
    /// The sound as the copy on this iPhone holds it; nil for a stream.
    public let sound: AudioQuality?
    private let usesOriginalMetadata: Bool

    init(source: StreamSource, track: PlayableTrack, sound: AudioQuality? = nil) {
        self.sound = sound
        switch source {
        case .transcode(let url, _, let container):
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            isTranscoded = true
            codec = query.first { $0.name.lowercased() == "audiocodec" }?.value ?? container
            bitrate = query.first { $0.name.lowercased() == "audiobitrate" }?.value.flatMap(Int.init).flatMap {
                $0 > 0 ? $0 : nil
            }
            usesOriginalMetadata = false
        case .file(_, _, let container):
            isTranscoded = false
            codec = container ?? track.container
            usesOriginalMetadata =
                container == nil || track.container == nil || container?.lowercased() == track.container?.lowercased()
            bitrate = usesOriginalMetadata ? track.bitrate : nil
        }
    }

    /// Combines a direct file with its library resolution; transcodes always discard original resolution.
    public func quality(original: AudioQuality?) -> AudioQuality {
        if let sound { return sound }
        if usesOriginalMetadata, var original {
            original.codec = original.codec ?? codec
            original.bitrate = original.bitrate ?? bitrate
            return original
        }
        let lossless = !isTranscoded && ["flac", "alac", "wav", "aiff", "aif"].contains(codec?.lowercased() ?? "")
        return AudioQuality(codec: codec, isLossless: lossless, bitrate: bitrate)
    }
}

import Foundation
import PlaybackEngine
import SongbirdModels

/// The requested quality for one network type.
public enum StreamingQuality: String, CaseIterable, Codable, Sendable {
    case original, high, normal, low
    /// What a song is asked at after its stream timed out or stalled: small enough for a line that carries about
    /// 100 kbps, where 128 starts and then stalls every few seconds. The listener doesn't choose it.
    case smallest

    /// The qualities offered in Settings.
    public static let allCases: [StreamingQuality] = [.original, .high, .normal, .low]

    /// The MP3 transcode bitrate, or nil to prefer the original file.
    public var bitrate: Int? {
        switch self {
        case .original: nil
        case .high: 320_000
        case .normal: 192_000
        case .low: 128_000
        case .smallest: 64_000
        }
    }
}

/// Separate quality preferences for Wi-Fi and cellular connections.
public struct StreamingQualitySettings: Hashable, Codable, Sendable {
    public var onWiFi: StreamingQuality
    public var onCellular: StreamingQuality
    /// Prefers a playable external song's original file over the Wi-Fi quality setting.
    public var preferOriginalOnWiFi: Bool
    /// Prefers a playable external song's original file over the cellular quality setting.
    public var preferOriginalOnCellular: Bool

    /// Defaults to original files on both networks (cellular showed MP3 where a FLAC was expected), with
    /// external originals enabled on Wi-Fi.
    public init(
        onWiFi: StreamingQuality = .original, onCellular: StreamingQuality = .original,
        preferOriginalOnWiFi: Bool = true, preferOriginalOnCellular: Bool = false
    ) {
        self.onWiFi = onWiFi
        self.onCellular = onCellular
        self.preferOriginalOnWiFi = preferOriginalOnWiFi
        self.preferOriginalOnCellular = preferOriginalOnCellular
    }

    /// Restores saved quality choices, applying the network defaults to older settings.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        onWiFi = try values.decodeIfPresent(StreamingQuality.self, forKey: .onWiFi) ?? .original
        onCellular = try values.decodeIfPresent(StreamingQuality.self, forKey: .onCellular) ?? .original
        preferOriginalOnWiFi = try values.decodeIfPresent(Bool.self, forKey: .preferOriginalOnWiFi) ?? true
        preferOriginalOnCellular = try values.decodeIfPresent(Bool.self, forKey: .preferOriginalOnCellular) ?? false
    }
}

/// Builds authenticated direct file or MP3 transcode URLs for Jellyfin audio.
public struct JellyfinStreamResolver: MusicStreamResolving {
    private let connection: JellyfinConnection
    private let settings: StreamingQualitySettings
    private let networkKind: @Sendable () -> NetworkKind
    private let audioCodec: @Sendable (PlayableTrack) -> String?
    private let playSessionId: @Sendable () -> String

    /// Creates a resolver. Supply codec metadata to recognize AAC inside an M4A container,
    /// and a session id provider to share a transcode's id with playback reporting.
    public init(
        connection: JellyfinConnection,
        settings: StreamingQualitySettings = StreamingQualitySettings(),
        networkKind: @escaping @Sendable () -> NetworkKind,
        audioCodec: @escaping @Sendable (PlayableTrack) -> String? = { _ in nil },
        playSessionId: @escaping @Sendable () -> String = { UUID().uuidString }
    ) {
        self.connection = connection
        self.settings = settings
        self.networkKind = networkKind
        self.audioCodec = audioCodec
        self.playSessionId = playSessionId
    }

    /// Resolves a track using the network's current quality preference.
    /// External originals override that preference only when enabled for the current network.
    public func source(for track: PlayableTrack, startOffset: TimeInterval = 0) async throws -> StreamSource {
        guard startOffset.isFinite, startOffset >= 0 else { throw URLError(.badURL) }
        let network = networkKind()
        let quality = network == .cellular ? settings.onCellular : settings.onWiFi
        let container = track.container?.lowercased()
        let supported = ["flac", "m4a", "mp4", "alac", "aac", "mp3", "wav", "aiff", "aif", "caf"]
        // Unknown containers stream as-is: Core Audio identifies the file from its bytes.
        let canPlayOriginal = container.map { supported.contains($0) } ?? true
        let codec = audioCodec(track)?.lowercased()
        // The player passes no codec, so an M4A of known low bitrate counts as AAC: lossless ALAC in stereo runs far
        // above 400 kbps, and transcoding an AAC 256 file to MP3 on cellular only lost quality.
        let isLowBitrateM4A = codec == nil && (track.bitrate ?? 0) > 0 && (track.bitrate ?? 0) <= 400_000
        let isEfficientFile =
            container == "mp3" || container == "aac"
            || (container == "m4a" && (codec == "aac" || isLowBitrateM4A))
        let fitsTarget =
            quality.bitrate.map { target in
                guard isEfficientFile else { return false }
                if let bitrate = track.bitrate, bitrate > 0, bitrate <= target { return true }
                guard !track.id.hasPrefix("ext-") else { return false }
                // Jellyfin passes these files through, so StartTimeTicks cannot seek them.
                if container == "mp3", target >= 320_000 { return true }
                return track.bitrate == nil || track.bitrate == 0
            } ?? false
        let hasNativeExternalContainer = ["aac", "m4a", "mp3", "flac"].contains(container ?? "")
        let hasNativeExternalCodec = ["aac", "mp3", "flac"].contains(codec ?? "")
        let supportsExternalOriginal =
            (hasNativeExternalContainer
                && (codec == nil || hasNativeExternalCodec || (container == "m4a" && codec == "alac")))
            || (hasNativeExternalCodec && (container == nil || container == "mp4"))
        let preferOriginal = network == .cellular ? settings.preferOriginalOnCellular : settings.preferOriginalOnWiFi
        let prefersExternalOriginal = track.id.hasPrefix("ext-") && supportsExternalOriginal && preferOriginal
        let commonQuery = [
            URLQueryItem(name: "mediaSourceId", value: track.id),
            URLQueryItem(name: "deviceId", value: connection.deviceId),
        ]
        if (quality == .original && canPlayOriginal) || fitsTarget || prefersExternalOriginal {
            let url = try connection.url(
                path: ["Audio", track.id, "stream"],
                query: [URLQueryItem(name: "static", value: "true")] + commonQuery
            )
            return .file(url: url, headers: connection.headers, container: track.container)
        }
        var offsetQuery: [URLQueryItem] = []
        if startOffset > 0 {
            guard let ticks = Int64(exactly: (startOffset * 10_000_000).rounded(.towardZero)) else {
                throw URLError(.badURL)
            }
            offsetQuery.append(URLQueryItem(name: "startTimeTicks", value: String(ticks)))
        }
        // At 64 kbps the song is asked as AAC, which holds up far better than MP3 that small; the server sends it
        // as an ADTS stream for library and streamed songs alike (checked against Allstarr).
        let format = quality == .smallest ? "aac" : "mp3"
        let url = try connection.url(
            path: ["Audio", track.id, "stream.\(format)"],
            query: [
                URLQueryItem(name: "container", value: format),
                URLQueryItem(name: "audioCodec", value: format),
                URLQueryItem(name: "audioBitRate", value: String(quality.bitrate ?? 320_000)),
                URLQueryItem(name: "enableAudioVbrEncoding", value: "false"),
                URLQueryItem(name: "static", value: "false"),
            ] + commonQuery + [URLQueryItem(name: "playSessionId", value: playSessionId())] + offsetQuery
        )
        return .transcode(url: url, headers: connection.headers, container: format)
    }
}

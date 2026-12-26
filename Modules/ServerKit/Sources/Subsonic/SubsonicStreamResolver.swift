import Foundation
import PlaybackEngine
import SongbirdModels
import SubsonicAPI

/// Resolves signed original files or MP3 transcodes using the current network's quality setting.
public struct SubsonicStreamResolver: MusicStreamResolving {
    private let connection: SubsonicConnection
    private let settings: StreamingQualitySettings
    private let networkKind: @Sendable () -> NetworkKind

    /// Creates a resolver sharing the connection's authentication and detected extensions.
    public init(
        connection: SubsonicConnection,
        settings: StreamingQualitySettings = StreamingQualitySettings(),
        networkKind: @escaping @Sendable () -> NetworkKind
    ) {
        self.connection = connection
        self.settings = settings
        self.networkKind = networkKind
    }

    /// Resolves a stream, negotiating with the transcoding extension when the server advertises it and asking for a
    /// plain stream when that comes to nothing. A refused sign-in throws `ServerError.wrongCredentials`: a stream
    /// asked for with it would answer HTTP 200 with an error where the audio belongs.
    public func source(for track: PlayableTrack, startOffset: TimeInterval = 0) async throws -> StreamSource {
        guard startOffset.isFinite, startOffset >= 0 else { throw URLError(.badURL) }
        do {
            try await connection.loadCapabilities()
        } catch  where ServerError.refusesSignIn(error) {
            throw ServerError.wrongCredentials
        }
        try Task.checkCancellation()
        let quality = networkKind() == .cellular ? settings.onCellular : settings.onWiFi
        if SubsonicConnection.supports("transcoding", in: connection.serverCapabilities) {
            let negotiated = try await negotiatedSource(for: track, quality: quality, startOffset: startOffset)
            if let negotiated { return negotiated }
        }
        let container = track.container?.lowercased()
        let supported = ["flac", "m4a", "mp4", "alac", "aac", "mp3", "wav", "aiff", "aif", "caf"]
        let canPlayOriginal = container.map { supported.contains($0) } ?? true
        let fitsTarget =
            quality.bitrate.map { target in
                ["mp3", "aac", "m4a"].contains(container ?? "")
                    && (track.bitrate ?? 0) > 0 && (track.bitrate ?? Int.max) <= target
            } ?? false
        if (quality == .original && canPlayOriginal) || fitsTarget {
            let url = try connection.mediaURL(endpoint: "stream", parameters: ["id": track.id, "format": "raw"])
            return .file(url: url, headers: connection.customHeaderFields(for: url), container: track.container)
        }
        var parameters = [
            "id": track.id, "format": "mp3", "maxBitRate": String((quality.bitrate ?? 320_000) / 1_000),
        ]
        if startOffset > 0 {
            if SubsonicConnection.supports("transcodeOffset", in: connection.serverCapabilities) {
                parameters["offset"] = String(startOffset)
            } else {
                // The legacy parameter takes whole seconds; the extension preserves fractional seconds.
                parameters["timeOffset"] = String(format: "%.0f", startOffset.rounded(.down))
            }
        }
        let url = try connection.mediaURL(endpoint: "stream", parameters: parameters)
        return .transcode(url: url, headers: connection.customHeaderFields(for: url), container: "mp3")
    }

    /// The stream the server settles on, or nil when it can't be asked how or its answer is no use, so that the song
    /// plays the way it does on a server without the extension.
    private func negotiatedSource(
        for track: PlayableTrack, quality: StreamingQuality, startOffset: TimeInterval
    ) async throws -> StreamSource? {
        let url = try connection.mediaURL(
            endpoint: "getTranscodeDecision", parameters: ["mediaId": track.id, "mediaType": "song"])
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = connection.configuration.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(SubsonicTranscodeProfile(quality: quality))
        // A dropped connection is thrown: the plain stream has nothing better to go on.
        let (data, response) = try await connection.transport.data(for: request)
        try Task.checkCancellation()
        if response.statusCode == 401 { throw ServerError.wrongCredentials }
        guard response.statusCode == 200,
            let result = try? JSONDecoder().decode(SubsonicTranscodeEnvelope.self, from: data).response
        else { return nil }
        if let code = result.error?.code {
            if (40...44).contains(code) { throw ServerError.wrongCredentials }
            // The song itself is gone.
            if code == 70 { throw SubsonicLibraryError.unsupportedOperation }
        }
        guard result.status == "ok", let decision = result.transcodeDecision else { return nil }
        if decision.canDirectPlay {
            let url = try connection.mediaURL(endpoint: "stream", parameters: ["id": track.id, "format": "raw"])
            return .file(
                url: url, headers: connection.customHeaderFields(for: url),
                container: decision.sourceStream?.container ?? track.container)
        }
        guard decision.canTranscode, let parameters = decision.transcodeParams, !parameters.isEmpty,
            let stream = decision.transcodeStream, stream.transportProtocol == "http",
            ["mp3", "flac", "wav", "m4a", "mp4", "aac"].contains(stream.container.lowercased())
        else { return nil }
        let streamURL = try connection.mediaURL(
            endpoint: "getTranscodeStream",
            parameters: [
                "mediaId": track.id, "mediaType": "song", "offset": startOffset == 0 ? "0" : String(startOffset),
                "transcodeParams": parameters.removingPercentEncoding ?? parameters,
            ])
        return .transcode(
            url: streamURL, headers: connection.customHeaderFields(for: streamURL), container: stream.container)
    }
}

private struct SubsonicTranscodeProfile: Encodable {
    let name = "Songbird"
    let platform = "Apple"
    let maxAudioBitrate: Int?
    let maxTranscodingAudioBitrate: Int
    let directPlayProfiles: [DirectProfile]
    let transcodingProfiles = [TranscodeProfile()]

    init(quality: StreamingQuality) {
        maxAudioBitrate = quality.bitrate
        maxTranscodingAudioBitrate = quality.bitrate ?? 320_000
        directPlayProfiles = [
            DirectProfile(containers: ["mp3"], audioCodecs: ["mp3"]),
            DirectProfile(containers: ["m4a", "mp4"], audioCodecs: ["aac", "alac"]),
            DirectProfile(containers: ["aac"], audioCodecs: ["aac"]),
            DirectProfile(containers: ["flac"], audioCodecs: ["flac"]),
            DirectProfile(containers: ["wav", "aiff", "aif", "caf"], audioCodecs: ["pcm"]),
        ]
    }

    struct DirectProfile: Encodable {
        let containers: [String]
        let audioCodecs: [String]
        let protocols = ["http"]
        let maxAudioChannels = 2
    }

    struct TranscodeProfile: Encodable {
        let container = "mp3"
        let audioCodec = "mp3"
        let transportProtocol = "http"
        let maxAudioChannels = 2

        enum CodingKeys: String, CodingKey {
            case container, audioCodec, maxAudioChannels
            case transportProtocol = "protocol"
        }
    }
}

private struct SubsonicTranscodeEnvelope: Decodable {
    let response: Response
    enum CodingKeys: String, CodingKey { case response = "subsonic-response" }

    struct Response: Decodable {
        let status: String
        let transcodeDecision: Decision?
        let error: Failure?
    }

    struct Failure: Decodable { let code: Int }

    struct Decision: Decodable {
        let canDirectPlay: Bool
        let canTranscode: Bool
        let transcodeParams: String?
        let sourceStream: Stream?
        let transcodeStream: Stream?
    }

    struct Stream: Decodable {
        let container: String
        let transportProtocol: String?
        enum CodingKeys: String, CodingKey {
            case container
            case transportProtocol = "protocol"
        }
    }
}

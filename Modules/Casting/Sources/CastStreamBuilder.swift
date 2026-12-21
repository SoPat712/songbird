import Foundation
import ServerKit
import SongbirdModels

struct CastStreamBuilder: Sendable {
    let connection: MusicAccountConnection

    init(connection: JellyfinConnection) {
        self.connection = MusicAccountConnection(connection)
    }

    init(musicConnection: MusicAccountConnection) {
        connection = musicConnection
    }

    func contentType(for track: PlayableTrack) -> String {
        switch track.container?.lowercased() {
        case "flac": "audio/flac"
        case "aac": "audio/aac"
        default: "audio/mpeg"
        }
    }

    func streamURL(for track: PlayableTrack) async throws -> URL {
        try await stream(for: track).url
    }

    func stream(for track: PlayableTrack) async throws -> (url: URL, contentType: String) {
        var resolvedTrack = track
        let nativeContainer = ["flac", "aac"].contains(track.container?.lowercased() ?? "")
        if connection.subsonic != nil, !nativeContainer {
            // Ask for MP3 for receiver formats the universal Jellyfin route would convert.
            resolvedTrack.container = nil
            resolvedTrack.bitrate = nil
        }
        let quality: StreamingQuality = connection.subsonic != nil && !nativeContainer ? .high : .original
        let resolver = connection.musicStreamResolver(
            settings: .init(onWiFi: quality), networkKind: { .wifi }
        )
        let source = try await resolver.source(for: resolvedTrack)
        let streamURL: URL
        let container: String?
        switch source {
        case .file(let url, _, let format):
            streamURL = url
            container = format
        case .transcode(let url, _, let format):
            streamURL = url
            container = format
        }
        if connection.subsonic != nil {
            try connection.securityPolicy.validate(streamURL)
            let type: String =
                switch container?.lowercased() {
                case "flac": "audio/flac"
                case "aac": "audio/aac"
                case "m4a", "mp4", "alac": "audio/mp4"
                case "wav": "audio/wav"
                default: "audio/mpeg"
                }
            return (streamURL, type)
        }
        let universal = streamURL.deletingLastPathComponent().appendingPathComponent("universal")
        guard var components = URLComponents(url: universal, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        // Preserve compatible encodings; the universal route caps sample rate on direct play too.
        let receiverContainer: String
        switch track.container?.lowercased() {
        case "flac": receiverContainer = "flac"
        case "aac": receiverContainer = "aac"
        default: receiverContainer = "mp3"
        }
        let retained = URLComponents(url: streamURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        components.queryItems =
            retained.filter { ["mediasourceid", "deviceid"].contains($0.name.lowercased()) } + [
                URLQueryItem(name: "container", value: "\(receiverContainer)|\(receiverContainer)"),
                URLQueryItem(name: "audioCodec", value: receiverContainer),
                URLQueryItem(name: "transcodingContainer", value: receiverContainer),
                URLQueryItem(name: "transcodingProtocol", value: "http"),
                URLQueryItem(name: "maxAudioSampleRate", value: "48000"),
                URLQueryItem(name: "maxAudioBitDepth", value: "24"),
                URLQueryItem(name: "maxAudioChannels", value: "2"),
                URLQueryItem(name: "maxStreamingBitrate", value: receiverContainer == "flac" ? "100000000" : "320000"),
                URLQueryItem(name: "audioBitRate", value: "320000"),
                URLQueryItem(name: "enableAudioVbrEncoding", value: "false"),
                URLQueryItem(name: "enableRedirection", value: "false"),
            ] + (try tokenQuery())
        return (try encodedURL(components), contentType(for: track))
    }

    func artworkURL(for track: PlayableTrack) throws -> URL? {
        guard let url = track.artworkURL else { return nil }
        if connection.subsonic != nil {
            try connection.securityPolicy.validate(url)
            return url
        }
        guard let server = URLComponents(url: connection.baseURL, resolvingAgainstBaseURL: false),
            var artwork = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        let serverPath = connection.baseURL.path(percentEncoded: false).trimmingCharacters(
            in: CharacterSet(charactersIn: "/"))
        let artworkPath = url.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard artwork.scheme == server.scheme, artwork.host == server.host, artwork.port == server.port,
            serverPath.isEmpty || artworkPath == serverPath || artworkPath.hasPrefix(serverPath + "/")
        else {
            return url
        }
        artwork.queryItems =
            (artwork.queryItems ?? []).filter { !["api_key", "apikey"].contains($0.name.lowercased()) }
            + (try tokenQuery())
        return try encodedURL(artwork)
    }

    /// A receiver sends no headers, so the address carries the token. Jellyfin 12 reads only `ApiKey` unless its
    /// older sign-in is turned on; other servers may know only the older name.
    private func tokenQuery() throws -> [URLQueryItem] {
        let token = try accessToken()
        return [URLQueryItem(name: "ApiKey", value: token), URLQueryItem(name: "api_key", value: token)]
    }

    private func accessToken() throws -> String {
        let fields = connection.authorization.split(separator: ",")
        for field in fields {
            let value = field.trimmingCharacters(in: .whitespaces)
            guard value.hasPrefix("Token=\""), value.hasSuffix("\"") else { continue }
            let token = String(value.dropFirst(7).dropLast())
            if !token.isEmpty { return token }
        }
        throw URLError(.userAuthenticationRequired)
    }

    private func encodedURL(_ components: URLComponents) throws -> URL {
        var components = components
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components.fragment = nil
        guard let url = components.url else { throw URLError(.badURL) }
        try connection.securityPolicy.validate(url)
        return url
    }
}

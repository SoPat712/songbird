import Foundation
import SongbirdModels

/// A quality Allstarr's playback resolver can be asked for, in the server's words. `high` is 256 kbps, `normal`
/// 160, `low` 96 and `lowest` 64; `original` is the file as it is.
public enum AllstarrPlaybackTier: String, CaseIterable, Sendable {
    case original, lossless, high, normal, low, lowest
}

/// What a resolved link is for. The server prepares each differently: for a download, a converted quality is made
/// once into a whole file with a length and byte ranges, so a transfer can pick up where a dropped connection left it.
public enum AllstarrPlaybackPurpose: String, Sendable {
    case play, prefetch, download, cast
}

/// The answer of `POST /allstarr/v1/playback/resolve`: a signed link to one song at one quality, and what it sends.
/// Only the link is required; a field the server leaves out or spells unexpectedly stays unknown.
public struct AllstarrResolvedPlayback: Decodable, Equatable, Sendable {
    /// An audio format as the server describes it, for the file it has (`source`) or what it sends (`delivered`).
    public struct Format: Decodable, Equatable, Sendable {
        public var container: String?
        public var codec: String?
        /// Bits per second.
        public var bitrate: Int?
        public var sampleRate: Int?
        public var bitDepth: Int?
        public var isLossless: Bool?

        public init(
            container: String? = nil, codec: String? = nil, bitrate: Int? = nil, sampleRate: Int? = nil,
            bitDepth: Int? = nil, isLossless: Bool? = nil
        ) {
            self.container = container
            self.codec = codec
            self.bitrate = bitrate
            self.sampleRate = sampleRate
            self.bitDepth = bitDepth
            self.isLossless = isLossless
        }
    }

    /// The link to fetch, good until `expiresAt`. Its token authorizes it: it is sent as given, with no account
    /// header.
    public var url: URL
    /// When the link stops working, twelve hours after it was made.
    public var expiresAt: Date?
    /// Names the copy the link serves: the song, the quality asked for, what is delivered and where it comes from.
    /// Two links with the same key serve the same bytes; a later link for a song from a service can name another.
    public var cacheKey: String?
    /// Whether the server converts the song instead of sending the file it has.
    public var transcoded: Bool
    /// The size of what the link sends, or nil while a converted copy hasn't been made yet.
    public var contentLength: Int64?
    /// "bytes" when the link answers byte ranges, "none" when it doesn't.
    public var seek: String?
    public var source: Format?
    public var delivered: Format?
    /// The service the audio comes from, or the library, under the id and name the server gives it.
    public var provider: AllstarrProvider?

    /// Whether a transfer cut short can ask for the rest alone.
    public var answersByteRanges: Bool { seek == "bytes" }

    public init(
        url: URL, expiresAt: Date? = nil, cacheKey: String? = nil, transcoded: Bool = false,
        contentLength: Int64? = nil, seek: String? = nil, source: Format? = nil, delivered: Format? = nil,
        provider: AllstarrProvider? = nil
    ) {
        self.url = url
        self.expiresAt = expiresAt
        self.cacheKey = cacheKey
        self.transcoded = transcoded
        self.contentLength = contentLength
        self.seek = seek
        self.source = source
        self.delivered = delivered
        self.provider = provider
    }

    private enum CodingKeys: String, CodingKey {
        case url, expiresAt, cacheKey, transcoded, contentLength, seek, source, delivered, provider
    }

    /// The answer names the service without its icons, which the server has at addresses of its own.
    private struct Provider: Decodable {
        let id: String
        let name: String
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let address = try fields.decode(String.self, forKey: .url)
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(),
            ["https", "http"].contains(scheme),
            url.host() != nil
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .url, in: fields, debugDescription: "Expected an absolute link to the audio."
            )
        }
        self.url = url
        expiresAt = (try? fields.decodeIfPresent(String.self, forKey: .expiresAt))
            .flatMap { try? ServerDateTranscoder().decode($0) }
        cacheKey = try? fields.decodeIfPresent(String.self, forKey: .cacheKey)
        transcoded = (try? fields.decodeIfPresent(Bool.self, forKey: .transcoded)) ?? false
        contentLength = try? fields.decodeIfPresent(Int64.self, forKey: .contentLength)
        seek = try? fields.decodeIfPresent(String.self, forKey: .seek)
        source = try? fields.decodeIfPresent(Format.self, forKey: .source)
        delivered = try? fields.decodeIfPresent(Format.self, forKey: .delivered)
        provider = (try? fields.decodeIfPresent(Provider.self, forKey: .provider))
            .map { AllstarrProvider(id: $0.id, name: $0.name, iconURL: nil) }
    }
}

/// Asks Allstarr which link a song plays or downloads from (`POST /allstarr/v1/playback/resolve`). The server picks
/// the source and the delivered format; the app only says which song, how good and what for.
public struct AllstarrPlaybackResolver: Sendable {
    static let path = "allstarr/v1/playback/resolve"
    private let client: AllstarrJSONClient
    private let connection: JellyfinConnection

    /// Calls Allstarr with the connection's authorization and transport security.
    public init(connection: JellyfinConnection, session: URLSession = .api) {
        client = AllstarrJSONClient(connection: connection, session: session)
        self.connection = connection
    }

    /// A link for `trackId`, which may be allstarr's track id, an older `ext-` id or a library item id. Asked once: a
    /// failure is the caller's to try again, since each answer is a new link.
    public func resolve(
        trackId: String, tier: AllstarrPlaybackTier, purpose: AllstarrPlaybackPurpose
    ) async throws -> AllstarrResolvedPlayback {
        var answer = try await client.post(
            Self.path, body: ResolveBody(trackId: trackId, tier: tier.rawValue, purpose: purpose.rawValue),
            // For a download the server fetches a streamed song before it answers, so the answer's length and
            // format are true: up to about eight seconds for some services, and more on a slow line.
            timeout: purpose == .download ? 45 : nil,
            as: AllstarrResolvedPlayback.self
        )
        if let provider = answer.provider {
            answer.provider = AllstarrProvider(
                id: provider.id, name: provider.name, iconURL: icon(of: provider.id),
                glyphURL: icon(of: provider.id, variant: "glyph"))
        }
        return answer
    }

    /// Where the server has a service's icon, as its other answers write it.
    private func icon(of id: String, variant: String? = nil) -> URL? {
        var address = URLComponents()
        address.path = "/allstarr/v1/providers/\(id)/icon"
        address.queryItems = variant.map { [URLQueryItem(name: "variant", value: $0)] }
        return connection.allstarrResourceURL(address.string)
    }
}

private struct ResolveBody: Encodable, Sendable {
    let trackId: String
    let tier: String
    let purpose: String
}

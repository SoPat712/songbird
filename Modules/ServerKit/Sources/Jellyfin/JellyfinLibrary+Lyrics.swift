import AllstarrAPI
import Foundation
import HTTPTypes
import JellyfinAPI
import LyricsKit
import OpenAPIRuntime
import OpenAPIURLSession
import SongbirdModels

extension JellyfinLibrary {
    /// The best lyrics for a song, or nil when it has none.
    public func lyrics(itemId: String, allstarrRich: Bool) async throws -> Lyrics? {
        try await lyrics(itemId: itemId, allstarrRich: allstarrRich, richTransport: URLSessionTransport.api)
    }

    /// Loads lyrics with an injectable transport for the rich route; Jellyfin uses the library's transport.
    public func lyrics(itemId: String, allstarrRich: Bool, richTransport: any ClientTransport) async throws -> Lyrics? {
        try Task.checkCancellation()
        // allstarr's lyrics come from its lyrics route (`AllstarrRetiredRoutes`) where the server announces it; without
        // it the song has Jellyfin's lyrics, as on a plain server.
        if allstarrRich, connection.allstarrTrackLyrics {
            let middlewares: [any ClientMiddleware] = [
                JellyfinAuthenticationMiddleware(connection: connection), LyricsRichResponseMiddleware(),
                AllstarrRetiredRouteMiddleware(
                    capabilities: AllstarrCapabilities(
                        serverVersion: "", apiVersion: 2,
                        features: [AllstarrCapabilities.Feature.trackLyrics.rawValue: true]
                    )),
            ]
            let richClient = AllstarrAPI.Client(
                serverURL: connection.baseURL,
                configuration: ServerDateTranscoder.configuration,
                transport: TransportSecurityClientTransport(
                    policy: connection.securityPolicy, transport: richTransport),
                middlewares: middlewares
            )
            do {
                let response = try await richClient.getItemLyrics(.init(path: .init(itemId: itemId)))
                switch response {
                case .notFound:
                    break
                case .undocumented(statusCode: 204, _):
                    break
                case .serviceUnavailable:
                    throw ServerNotReady(busy: 503)
                case .undocumented(let status, _) where NetworkRetryPolicy.isTransient(status: status):
                    throw ServerNotReady(busy: status)
                default:
                    let rich = try response.ok.body.json
                    let parsed = Self.richLyrics(rich)
                    if Self.hasLyricText(parsed) { return parsed }
                }
            } catch let error as ClientError {
                // Older servers can return an empty or HTML 404 instead of the documented JSON.
                guard error.response?.status.code == 404 else { throw ServerNotReady.orOwn(error) }
            }
        }
        try Task.checkCancellation()
        do {
            let response = try await client.getLyrics(.init(path: .init(itemId: itemId)))
            switch response {
            case .notFound, .undocumented(statusCode: 204, _):
                return nil
            case .serviceUnavailable:
                throw ServerNotReady(busy: 503)
            case .undocumented(let status, _) where NetworkRetryPolicy.isTransient(status: status):
                throw ServerNotReady(busy: status)
            default:
                let dto: JellyfinAPI.Components.Schemas.LyricDto
                switch try response.ok.body {
                case .json(let value), .applicationJsonProfile_Quot_camelcase_quot_(let value),
                    .applicationJsonProfile_Quot_pascalcase_quot_(let value):
                    dto = value
                }
                let parsed = Self.jellyfinLyrics(dto)
                return Self.hasLyricText(parsed) ? parsed : nil
            }
        } catch let error as ClientError {
            guard error.response?.status.code == 404 else { throw ServerNotReady.orOwn(error) }
            return nil
        }
    }

    private static func jellyfinLyrics(_ dto: JellyfinAPI.Components.Schemas.LyricDto) -> Lyrics {
        LyricsParser.jellyfin(
            lines: (dto.lyrics ?? []).map { line in
                LyricsParser.JellyfinLine(
                    text: line.text ?? "",
                    startTicks: line.start,
                    cues: (line.cues ?? []).map {
                        LyricsParser.JellyfinCue(
                            position: $0.position.map(Int.init), endPosition: $0.endPosition.map(Int.init),
                            startTicks: $0.start, endTicks: $0.end)
                    }
                )
            },
            offsetTicks: dto.metadata?.value1.offset ?? 0,
            sourceName: "your server"
        )
    }

    private static func richLyrics(_ dto: AllstarrAPI.Components.Schemas.RichLyrics) -> Lyrics {
        let timing =
            Lyrics.Timing(rawValue: dto.format)
            ?? (dto.lines.contains { !$0.words.isEmpty }
                ? .word : (dto.lines.contains { $0.startMs != nil } ? .line : .plain))
        return LyricsParser.rich(
            lines: dto.lines.map { line in
                LyricsParser.RichLine(
                    startMs: line.startMs,
                    endMs: line.endMs,
                    text: line.text,
                    part: line.part == "background" ? .background : .lead,
                    singer: nonempty(line.singer) ?? nonempty(line.voice),
                    words: line.words.map { LyricsParser.RichWord(startMs: $0.startMs, endMs: $0.endMs, text: $0.text) }
                )
            },
            timing: timing,
            sourceName: nonempty(dto.source.name) ?? "your server"
        )
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func hasLyricText(_ lyrics: Lyrics) -> Bool {
        lyrics.lines.contains { nonempty($0.text) != nil }
    }
}

private struct LyricsRichResponseMiddleware: ClientMiddleware {
    func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let (response, responseBody) = try await next(request, body, baseURL)
        guard response.status == .ok else { return (response, responseBody) }
        let data: Data
        if let responseBody {
            data = try await Data(collecting: responseBody, upTo: 4_194_304)
        } else {
            data = Data()
        }
        // Some servers return a successful empty response when no provider has lyrics.
        if data.allSatisfy({ $0 == 9 || $0 == 10 || $0 == 13 || $0 == 32 }) {
            return (HTTPResponse(status: .noContent), nil)
        }
        return (response, HTTPBody(data))
    }
}

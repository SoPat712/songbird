import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

struct AllstarrLyricsTranslationTests {
    private static let body = #"""
        {"trackId":"trk_1","to":"pt-BR","provider":"google","lines":[
          {"index":0,"source":"평온한 오후","text":"Uma tarde tranquila","from":"ko"},
          {"index":1,"source":"…","text":null,"from":null}
        ]}
        """#

    @Test func translationUsesTrackRouteLanguageAndAccountAuthorization() async throws {
        let requests = Mutex<[URLRequest]>([])
        let server = ServerTestSession { request in
            requests.withLock { $0.append(request) }
            return (try translationResponse(request, status: 200), Data(Self.body.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let service = translationService(server)

        let result = try await service.lyricsTranslation(
            trackId: "ext-service-song with space/1", to: "pt-BR", session: server.session
        )

        let translation = try #require(result)
        #expect(translation.trackId == "trk_1")
        #expect(translation.to == "pt-BR")
        #expect(translation.provider == "google")
        #expect(translation.lines.count == 2)
        #expect(translation.lines[0].index == 0)
        #expect(translation.lines[0].source == "평온한 오후")
        #expect(translation.lines[0].text == "Uma tarde tranquila")
        #expect(translation.lines[0].from == "ko")
        #expect(translation.lines[1].text == nil)
        #expect(translation.lines[1].from == nil)
        let recorded = requests.withLock { $0 }
        let request = try #require(recorded.first)
        let url = try #require(request.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(recorded.count == 1)
        #expect(request.httpMethod == "GET")
        #expect(
            url.path(percentEncoded: false)
                == "/music/allstarr/v1/tracks/ext-service-song with space/1/lyrics/translation")
        #expect(components.percentEncodedPath.contains("song%20with%20space%2F1"))
        #expect(components.queryItems == [URLQueryItem(name: "to", value: "pt-BR")])
        #expect(
            request.value(forHTTPHeaderField: "Authorization") == #"MediaBrowser Client="Songbird", Token="test-token""#
        )
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
    }

    @Test func responseAllowsANullProviderAndNullTranslations() async throws {
        let server = ServerTestSession { request in
            (
                try translationResponse(request, status: 200),
                Data(
                    #"{"trackId":"trk_1","to":"en","provider":null,"lines":[{"index":0,"source":"Hello","text":null,"from":null}]}"#
                        .utf8)
            )
        }
        defer { withExtendedLifetime(server) {} }

        let result = try await translationService(server).lyricsTranslation(
            trackId: "trk_1", to: "en", session: server.session)

        let translation = try #require(result)
        #expect(translation.provider == nil)
        #expect(translation.lines.count == 1)
        #expect(translation.lines[0].text == nil)
    }

    @Test func missingLyricsOrDisabledTranslationThrowsNotFound() async {
        let server = ServerTestSession { request in
            (try translationResponse(request, status: 404), Data())
        }
        defer { withExtendedLifetime(server) {} }

        await #expect(throws: AllstarrServiceError.notFound) {
            try await translationService(server).lyricsTranslation(trackId: "trk_1", to: "en", session: server.session)
        }
    }

    @Test func invalidTargetLanguagePreservesTheBadRequestError() async {
        let server = ServerTestSession { request in
            (
                try translationResponse(request, status: 400),
                Data(#"{"code":"invalid_language","error":"Invalid target language"}"#.utf8)
            )
        }
        defer { withExtendedLifetime(server) {} }

        await #expect(
            throws: AllstarrServiceError.server(
                statusCode: 400, code: "invalid_language", message: "Invalid target language"
            )
        ) {
            try await translationService(server).lyricsTranslation(
                trackId: "trk_1", to: "not a language", session: server.session)
        }
    }

    @Test(arguments: [
        "{",
        #"{"trackId":"trk_1","to":"en","provider":null,"lines":[{"index":"zero","source":"Hello","text":null,"from":null}]}"#,
    ])
    func malformedResponseThrowsInsteadOfBecomingAnEmptySuccess(body: String) async {
        let server = ServerTestSession { request in
            (try translationResponse(request, status: 200), Data(body.utf8))
        }
        defer { withExtendedLifetime(server) {} }

        await #expect(throws: DecodingError.self) {
            try await translationService(server).lyricsTranslation(trackId: "trk_1", to: "en", session: server.session)
        }
    }

    @Test(arguments: [(false, true), (true, false)])
    func unsupportedAndPlainServersAreNeverAsked(isAllstarr: Bool, supportsTranslation: Bool) async throws {
        let requests = Mutex(0)
        let server = ServerTestSession { request in
            requests.withLock { $0 += 1 }
            return (try translationResponse(request, status: 200), Data(Self.body.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let service = translationService(server, isAllstarr: isAllstarr, supportsTranslation: supportsTranslation)

        let result = try await service.lyricsTranslation(trackId: "trk_1", to: "en", session: server.session)
        let requestCount = requests.withLock { $0 }

        #expect(result == nil)
        #expect(requestCount == 0)
    }

    @Test func capabilityFlagDecodesWithOtherFeatures() throws {
        let capabilities = try JSONDecoder().decode(
            AllstarrCapabilities.self,
            from: Data(#"{"serverVersion":"524ebb9d","apiVersion":2,"features":{"lyricsTranslation":true}}"#.utf8)
        )

        #expect(capabilities.supports(.lyricsTranslation))
        #expect(!capabilities.supports(.artistLinks))
    }
}

private func translationService(
    _ server: ServerTestSession, isAllstarr: Bool = true, supportsTranslation: Bool = true
) -> AllstarrService {
    AllstarrService(
        connection: JellyfinConnection(
            baseURL: server.address.appending(path: "music"),
            authorization: #"MediaBrowser Client="Songbird", Token="test-token""#,
            deviceId: "device", userId: "user", isAllstarr: isAllstarr
        ),
        capabilities: AllstarrCapabilities(
            serverVersion: "1", apiVersion: 2, features: ["lyricsTranslation": supportsTranslation])
    )
}

private func translationResponse(_ request: URLRequest, status: Int) throws -> HTTPURLResponse {
    let url = try #require(request.url)
    return try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
        ))
}

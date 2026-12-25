#if DEBUG
@testable import SongbirdModels
import Foundation
import Testing

struct FullNetworkLogTests {
    private let start = Date(timeIntervalSince1970: 10_000)
    private let server = URL(string: "https://music.example")!

    @Test func preservesTheRequestTargetWhileRemovingEveryTokenValue() throws {
        let url = try #require(
            URL(
                string:
                    "https://listener:password@music.example/Items/a%2Fb?SearchTerm=a+b%20c&api_key=one&ApiKey=two&token=three&X-Emby-Token=four&%74oken=five&token=six&empty=&bare&&Limit=20#fragment"
            ))
        var transaction = sample(url)
        transaction.request.httpMethod = "POST"
        transaction.request.setValue("private authorization", forHTTPHeaderField: "Authorization")
        transaction.request.setValue("private cookie", forHTTPHeaderField: "Cookie")
        transaction.request.httpBody = Data("private body".utf8)
        transaction.serverTiming = "db;dur=12.3, app;desc=\"first byte\";dur=40"

        let object = try jsonObject(transaction, screen: "search:overnight")
        #expect(object["method"] as? String == "POST")
        #expect(
            object["path"] as? String
                == "/Items/a%2Fb?SearchTerm=a+b%20c&api_key=REDACTED&ApiKey=REDACTED&token=REDACTED&X-Emby-Token=REDACTED&%74oken=REDACTED&token=REDACTED&empty=&bare&&Limit=20"
        )
        #expect(object["host"] as? String == "jellyfin")
        #expect(object["status"] as? Int == 206)
        #expect(object["bytes"] as? Int == 8_192)
        #expect(object["ttfb_ms"] as? Double == 125)
        #expect(object["total_ms"] as? Double == 500)
        #expect(object["request_ms"] as? Double == 62.5)
        #expect(object["connect_ms"] is NSNull)
        #expect(object["start_ms"] as? Double == 2_000)
        #expect(object["reused"] as? Bool == true)
        #expect(object["cached"] as? Bool == false)
        #expect(object["source"] as? String == "api")
        #expect(object["server_timing"] as? String == transaction.serverTiming)
        #expect(object["screen"] as? String == "search:overnight")
        #expect(
            Set(object.keys) == [
                "method", "path", "host", "status", "bytes", "ttfb_ms", "request_ms", "connect_ms", "total_ms",
                "start_ms",
                "reused", "cached", "source", "server_timing", "screen",
            ])
    }

    @Test func quickConnectCodesAndSecretsStayOutOfTheLog() throws {
        for (target, logged) in [
            ("/QuickConnect/Authorize?code=123456", "/QuickConnect/Authorize?code=REDACTED"),
            ("/QuickConnect/Connect?secret=abc123", "/QuickConnect/Connect?secret=REDACTED"),
        ] {
            let url = try #require(URL(string: "https://music.example" + target))
            let object = try jsonObject(sample(url))
            #expect(object["path"] as? String == logged)
        }
    }

    @Test func classifiesTheServerOriginAndAllstarrOverrides() throws {
        let cases: [(String, String)] = [
            ("https://music.example/Items", "jellyfin"),
            ("https://MUSIC.example:443/Audio/song/stream", "jellyfin"),
            ("https://music.example/prefix/allstarr/v1/items/details", "jellyfin"),
            ("https://music.example/allstarrish", "jellyfin"),
            ("https://images.example/cover", "other"),
            ("https://music.example:8096/Items", "other"),
            ("https://images.example/allstarr/v1/releases", "allstarr"),
            ("http://music.example:5274/Items", "allstarr"),
        ]
        for (address, expected) in cases {
            let url = try #require(URL(string: address))
            let object = try jsonObject(sample(url))
            #expect(object["host"] as? String == expected)
        }
    }

    @Test func cachedResourcesHaveZeroTransferCostAndExplicitNulls() throws {
        var transaction = sample(server.appending(path: "Items/song/Images/Primary"))
        transaction.cached = true
        transaction.source = .image
        transaction.status = nil
        let object = try jsonObject(transaction)
        #expect(object["cached"] as? Bool == true)
        #expect(object["bytes"] as? Int == 0)
        #expect(object["ttfb_ms"] as? Int == 0)
        #expect(object["total_ms"] as? Int == 0)
        #expect(object["source"] as? String == "image")
        #expect(object["status"] is NSNull)
        #expect(object["server_timing"] is NSNull)
        #expect(object["screen"] is NSNull)
    }

    @Test func classifiesLyricsAndEventsWithoutChangingExplicitSources() throws {
        var lyrics = sample(server.appending(path: "Audio/song/Lyrics"))
        let lyricsObject = try jsonObject(lyrics)
        #expect(lyricsObject["source"] as? String == "lyrics")
        lyrics.source = .download
        let downloadObject = try jsonObject(lyrics)
        #expect(downloadObject["source"] as? String == "download")
        let eventsObject = try jsonObject(sample(server.appending(path: "allstarr/v1/events")))
        #expect(eventsObject["source"] as? String == "events")
        let newerEventsObject = try jsonObject(sample(server.appending(path: "allstarr/v1/events")))
        #expect(newerEventsObject["source"] as? String == "events")
    }

    @Test func missingResponseTimingsRemainUnknown() throws {
        var transaction = sample(server)
        transaction.firstByte = nil
        transaction.end = nil
        transaction.status = nil
        let object = try jsonObject(transaction)
        #expect(object["path"] as? String == "/")
        #expect(object["ttfb_ms"] is NSNull)
        #expect(object["total_ms"] is NSNull)
        #expect(object["status"] is NSNull)
    }

    private func sample(_ url: URL) -> FullNetworkLog.Transaction {
        FullNetworkLog.Transaction(
            request: URLRequest(url: url), status: 206, bytes: 8_192, start: start,
            firstByte: start.addingTimeInterval(0.125), end: start.addingTimeInterval(0.5),
            reused: true, serverTiming: nil, source: .api, cached: false,
            requestStart: start.addingTimeInterval(0.0625)
        )
    }

    private func jsonObject(_ transaction: FullNetworkLog.Transaction, screen: String? = nil) throws -> [String: Any] {
        let line = try #require(
            FullNetworkLog.makeLine(
                transaction, serverURLs: [server], launchDate: start.addingTimeInterval(-2), screen: screen
            ))
        #expect(line.hasPrefix("NETFULL "))
        #expect(!line.contains("\n"))
        let data = Data(line.dropFirst("NETFULL ".count).utf8)
        let value = try JSONSerialization.jsonObject(with: data)
        return try #require(value as? [String: Any])
    }
}
#endif

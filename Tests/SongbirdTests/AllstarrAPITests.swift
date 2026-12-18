import AllstarrAPI
import Foundation
import Testing

/// Guards the spec cleaning in scripts/sanitize-openapi.py: allstarr's nullable objects and
/// enums must survive generation as optional properties and decode both null and present values.
struct AllstarrGeneratedModelTests {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    @Test func itemDetailsDecodeNativeAndExternalItems() throws {
        let json = #"""
            {
              "items": [
                {
                  "id": "a1b2", "isExternal": false, "canonicalRecordingId": "rec-1", "isrc": null,
                  "provider": null, "audio": null, "explicit": null, "saved": true,
                  "keep": {"state": "none", "progress": null}, "match": null,
                  "lyrics": {"available": false, "format": null, "source": null}
                },
                {
                  "id": "ext-apple-download-song-1", "isExternal": true, "canonicalRecordingId": null,
                  "isrc": "USUM71703861",
                  "provider": {"id": "apple-musickit", "name": "Apple Music", "iconUrl": "/allstarr/v1/providers/apple-musickit/icon"},
                  "audio": {"codec": "alac", "bitDepth": 24, "sampleRate": 48000, "bitrate": null},
                  "explicit": true, "saved": false,
                  "keep": {"state": "inProgress", "progress": 0.4},
                  "match": {"state": "matched", "confidence": 0.97, "authority": "isrc"},
                  "lyrics": {"available": true, "format": "word", "source": "apple"}
                }
              ],
              "missing": ["unknown-id"]
            }
            """#
        let response = try decoder.decode(Components.Schemas.ItemDetailsResponse.self, from: Data(json.utf8))
        #expect(response.missing == ["unknown-id"])
        let native = try #require(response.items.first)
        #expect(native.provider == nil)
        #expect(native.audio == nil)
        #expect(native.match == nil)
        let external = try #require(response.items.last)
        #expect(external.provider?.name == "Apple Music")
        #expect(external.audio?.sampleRate == 48000)
        #expect(external.match?.confidence == 0.97)
        #expect(external.keep.progress == 0.4)
    }

    @Test func playbackDecodesProviderScopeAndDelivery() throws {
        let json = #"""
            {
              "provider": {"id": "deezer", "name": "Deezer", "iconUrl": "/allstarr/v1/providers/deezer/icon"},
              "accountScope": "shared", "cached": false,
              "delivered": {"format": "mp3", "codec": "mp3", "bitDepth": null, "sampleRate": 44100, "bitrate": null},
              "routeReason": "playback-start-balanced:shared-account:remote",
              "itemId": "ext-deezer-song-67238735", "startedAt": "2026-11-02T23:40:00Z"
            }
            """#
        let playback = try decoder.decode(Components.Schemas.ClientPlayback.self, from: Data(json.utf8))
        #expect(playback.provider?.id == "deezer")
        #expect(playback.accountScope == .shared)
        #expect(playback.delivered?.sampleRate == 44100)
        #expect(playback.delivered?.bitDepth == nil)
    }

    @Test func playbackForOwnLibrarySongHasNoProvider() throws {
        let json = #"""
            {"provider": null, "accountScope": null, "cached": true, "delivered": null,
             "routeReason": null, "itemId": "a1b2", "startedAt": "2026-11-02T23:40:00Z"}
            """#
        let playback = try decoder.decode(Components.Schemas.ClientPlayback.self, from: Data(json.utf8))
        #expect(playback.provider == nil)
        #expect(playback.accountScope == nil)
        #expect(playback.cached)
    }
}

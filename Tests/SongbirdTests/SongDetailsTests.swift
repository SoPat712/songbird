import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import Testing

struct SongDetailsTests {
    @Test func mapsReleaseLibraryAndFileMetadataFromOneItem() async throws {
        let detail = try await load(
            #"""
            {
              "Id":"song","Type":"Audio","Name":"Northbound","Album":"Open Roads",
              "ProductionYear":2021,"PremiereDate":"2021-06-25T00:00:00Z",
              "DateCreated":"2026-10-12T13:00:00Z","IndexNumber":5,"ParentIndexNumber":2,
              "RunTimeTicks":2102500000,"NormalizationGain":-6.1,
              "Studios":[{"Name":"Kemosabe"},{"Name":" RCA "},{"Name":" "},{}],
              "ProviderIds":{"ISRC":"USRC12101543"},
              "MediaSources":[
                {"Container":"flac","Bitrate":1411000,"Size":38200000,"MediaStreams":[
                  {"Type":"Video","Channels":8},
                  {"Type":"Audio","Codec":"flac","BitRate":1400000,"Channels":2,"BitDepth":24,"SampleRate":44100}
                ]},
                {"Bitrate":320000,"Size":10000000,"MediaStreams":[{"Type":"Audio","Channels":1}]}
              ]
            }
            """#)

        let released = try date("2021-06-25T00:00:00Z")
        let added = try date("2026-10-12T13:00:00Z")
        #expect(detail.releaseDate == released)
        #expect(detail.year == 2021)
        #expect(detail.labels == ["Kemosabe", "RCA"])
        #expect(detail.trackNumber == 5)
        #expect(detail.discNumber == 2)
        #expect(detail.trackCount == nil)
        #expect(detail.discCount == nil)
        #expect(detail.duration == 210.25)
        #expect(detail.bitrate == 1_411_000)
        #expect(detail.fileSize == 38_200_000)
        #expect(detail.channels == 2)
        #expect(detail.loudness == .gain(-6.1))
        #expect(detail.dateAdded == added)
        #expect(detail.isrc == "USRC12101543")
        #expect(detail.quality.codec == "flac")
        #expect(detail.quality.bitDepth == 24)
        #expect(detail.quality.sampleRate == 44_100)
    }

    /// A tag with only a year arrives as January 1 at midnight UTC; the details show the year, not a made-up day.
    @Test(arguments: [
        "2025-01-01T00:00:00Z", "2025-01-01T00:00:00.0000000Z", "2025-01-01T05:00:00Z", "2024-12-31T23:00:00Z",
        "0001-01-01T00:00:00Z",
    ])
    func aYearOnlyDateShowsNoDay(premiere: String) async throws {
        let detail = try await load(
            #"{"Id":"song","Type":"Audio","Name":"Northbound","ProductionYear":2025,"PremiereDate":"\#(premiere)"}"#)
        #expect(detail.releaseDate == nil)
        #expect(detail.year == 2025)
    }

    /// Midnight in UTC, New York, Honolulu, Berlin, Tokyo and Auckland, as servers there send the same day.
    @Test(arguments: [
        "2026-11-13T00:00:00Z", "2026-11-13T05:00:00Z", "2026-11-13T10:00:00Z", "2026-11-12T23:00:00Z",
        "2026-11-12T15:00:00Z", "2026-11-12T11:00:00Z",
    ])
    func aReleaseDateIsTheSameDayWhereverTheServerIs(premiere: String) async throws {
        let detail = try await load(
            #"{"Id":"song","Type":"Audio","Name":"Northbound","ProductionYear":2026,"PremiereDate":"\#(premiere)"}"#)
        #expect(detail.releaseDate == (try date("2026-11-13T00:00:00Z")))
    }

    @Test func aJanuaryReleaseWithATimeKeepsItsDay() async throws {
        let detail = try await load(
            #"{"Id":"song","Type":"Audio","Name":"Northbound","ProductionYear":2025,"PremiereDate":"2025-01-03T00:00:00Z"}"#
        )
        #expect(detail.releaseDate == (try date("2025-01-03T00:00:00Z")))
    }

    @Test func missingMetadataStaysUnknown() async throws {
        let detail = try await load(#"{"Id":"song","Type":"Audio","Name":"Northbound","ProductionYear":2021}"#)

        #expect(detail.year == 2021)
        #expect(detail.releaseDate == nil)
        #expect(detail.labels.isEmpty)
        #expect(detail.trackNumber == nil)
        #expect(detail.trackCount == nil)
        #expect(detail.discNumber == nil)
        #expect(detail.discCount == nil)
        #expect(detail.duration == nil)
        #expect(detail.bitrate == nil)
        #expect(detail.fileSize == nil)
        #expect(detail.channels == nil)
        #expect(detail.loudness == nil)
        #expect(detail.dateAdded == nil)
        #expect(detail.isrc == nil)
    }

    @Test func usesItemAudioStreamWhenSourceStreamsAreAbsent() async throws {
        let detail = try await load(
            #"""
            {
              "Id":"song","Type":"Audio","ProviderIds":{"isrc":"USRC12101543"},
              "MediaSources":[{"Size":42000000}],
              "MediaStreams":[{"Type":"Audio","Codec":"flac","BitRate":1536000,"Channels":6}]
            }
            """#)

        #expect(detail.bitrate == 1_536_000)
        #expect(detail.fileSize == 42_000_000)
        #expect(detail.channels == 6)
        #expect(detail.isrc == "USRC12101543")
    }

    @Test func groupsMappedCreditsWithReadableLabels() async throws {
        let detail = try await load(
            #"""
            {
              "Id":"song","Type":"Audio","People":[
                {"Name":"Header artist","Type":"Artist"},
                {"Name":"Album artist","Type":"AlbumArtist"},
                {"Name":"Amala","Type":"Composer"},
                {"Name":"AMALA","Type":"Lyricist"},
                {"Name":"Lukasz","Type":"Lyricist"},
                {"Name":"Robin","Type":"Writer"},
                {"Name":"Producer name","Type":"Producer"},
                {"Name":"Mixer name","Type":"Mixer"},
                {"Name":"Engineer name","Type":"Engineer"},
                {"Name":"Arranger name","Type":"Arranger"},
                {"Name":"Additional name","Type":"Unknown","Role":"stringArranger"}
              ]
            }
            """#)

        #expect(
            detail.groupedCredits == [
                Credit(role: "Written by", names: ["Amala", "Lukasz", "Robin"]),
                Credit(role: "Produced by", names: ["Producer name"]),
                Credit(role: "Mixed by", names: ["Mixer name"]),
                Credit(role: "Engineered by", names: ["Engineer name"]),
                Credit(role: "Arranger", names: ["Arranger name"]),
                Credit(role: "String Arranger", names: ["Additional name"]),
            ])
    }

    @Test func groupsRawRolesAndOmitsEmptyNames() {
        let detail = SongDetail(
            song: LibraryTrack(track: PlayableTrack(id: "song", title: "Northbound", artist: "Juno")),
            albumTitle: nil, year: nil, quality: AudioQuality(codec: nil, isLossless: false),
            lastPlayed: nil,
            credits: [
                Credit(role: "Composer", names: [" Juno "]),
                Credit(role: "Lyricist", names: ["JUNO", "Ada"]),
                Credit(role: "Writer", names: ["Robin"]),
                Credit(role: "Artist", names: ["Header artist"]),
                Credit(role: "AlbumArtist", names: ["Album artist"]),
                Credit(role: "string_arranger", names: ["Lee", " "]),
                Credit(role: "arranger", names: ["Pat"]),
                Credit(role: "Producer", names: [" "]),
            ], genres: [], tags: []
        )

        #expect(
            detail.groupedCredits == [
                Credit(role: "Written by", names: ["Juno", "Ada", "Robin"]),
                Credit(role: "String Arranger", names: ["Lee"]),
                Credit(role: "Arranger", names: ["Pat"]),
            ])
        #expect(detail.releaseDate == nil && detail.labels.isEmpty)
        #expect(detail.trackNumber == nil && detail.trackCount == nil)
        #expect(detail.discNumber == nil && detail.discCount == nil)
        #expect(detail.duration == nil && detail.bitrate == nil && detail.fileSize == nil)
        #expect(detail.channels == nil && detail.loudness == nil)
        #expect(detail.dateAdded == nil && detail.isrc == nil)
    }

    private func load(_ fixture: String) async throws -> SongDetail {
        let transport = SongDetailsTransport(fixture: fixture)
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!,
            authorization: "test-authorization", deviceId: "device", userId: "user-1", isAllstarr: false
        )
        let detail = try await JellyfinLibrary(connection: connection, transport: transport).songDetail(id: "song")
        #expect(await transport.operations == ["GetItem"])
        return detail
    }

    private func date(_ value: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: value))
    }
}

private actor SongDetailsTransport: ClientTransport {
    let fixture: String
    private(set) var operations: [String] = []

    init(fixture: String) {
        self.fixture = fixture
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        operations.append(operationID)
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(fixture.utf8)))
    }
}

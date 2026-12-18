import Foundation
import HTTPTypes
import LyricsKit
import OpenAPIRuntime
import SongbirdModels
import Testing

@testable import ServerKit

struct AllstarrComparisonTests {
    @Test func versionsFollowTheSamePositionAndSeekIndependently() {
        let studio = LyricsTimeline(
            lyrics: Lyrics(
                timing: .line,
                lines: [
                    LyricLine(id: 0, start: 80, end: 94, text: "First line"),
                    LyricLine(id: 1, start: 94, end: 101, text: "Second line"),
                ]))
        let live = LyricsTimeline(
            lyrics: Lyrics(
                timing: .line,
                lines: [
                    LyricLine(id: 0, start: 90, end: 98, text: "First line"),
                    LyricLine(id: 1, start: 98, end: 106, text: "Second line"),
                ]))
        #expect(studio.currentLineIndex(at: 96) == 1)
        #expect(live.currentLineIndex(at: 96) == 0)
        #expect(studio.currentLineIndex(at: 86) == 0)
        #expect(live.currentLineIndex(at: 86) == nil)
        #expect(studio.currentLineIndex(at: 98) == 1)
        #expect(live.currentLineIndex(at: 98) == 1)
    }

    @Test func comparisonHighlightsOverlappingVocalsAndTimedWords() {
        let timeline = LyricsTimeline(
            lyrics: Lyrics(
                timing: .word,
                lines: [
                    LyricLine(
                        id: 0, start: 94, end: 101, text: "Two moons",
                        words: [
                            LyricWord(start: 94, end: 95, text: "Two"),
                            LyricWord(start: 95, end: 97, text: "moons"),
                        ]),
                    LyricLine(id: 1, start: 95, end: 99, text: "one for you", part: .background),
                ]))
        #expect(timeline.currentLineIndex(at: 96) == 0)
        #expect(timeline.isLineActive(lineIndex: 1, at: 96))
        #expect(timeline.wordProgress(lineIndex: 0, at: 96) == [1, 0.5])
        #expect(timeline.wordProgress(lineIndex: 0, at: 86) == [0, 0])
        #expect(timeline.currentLineIndex(at: 101) == nil)
    }

    @Test func previewsWithoutTimingNeverInventAPosition() {
        let timeline = LyricsTimeline(
            lyrics: Lyrics(
                timing: .plain,
                lines: [
                    LyricLine(id: 0, start: nil, end: nil, text: "Text preview")
                ]))
        #expect(timeline.currentLineIndex(at: 96) == nil)
        #expect(!timeline.isLineActive(lineIndex: 0, at: 96))
    }

    @Test func optionalFeaturesRequireAllstarrAndAnAdvertisedCapability() {
        let capabilities = AllstarrCapabilities(
            serverVersion: "1", apiVersion: 1,
            features: [
                "fixesMatch": true, "lyricsSources": true, "reports": true,
                "mixes": true, "releases": true, "follow": false,
            ])
        let enabled = comparisonService(isAllstarr: true, capabilities: capabilities)
        let plain = comparisonService(isAllstarr: false, capabilities: capabilities)
        let absent = comparisonService(isAllstarr: true, capabilities: nil)
        for feature in [AllstarrCapabilities.Feature.fixesMatch, .lyricsSources, .reports, .mixes, .releases] {
            #expect(enabled.supports(feature))
            #expect(!plain.supports(feature))
            #expect(!absent.supports(feature))
        }
        #expect(!enabled.supports(.follow))
        #expect(!enabled.supports(.lyricsSearch))
    }

    @Test func reportRejectsEmptyAndOversizedTrimmedNotesBeforeSending() async {
        let transport = ComparisonReportTransport()
        let service = comparisonService(transport: transport)
        for note in ["", " \n\t ", "  " + String(repeating: "x", count: 2_001) + "\n"] {
            do {
                _ = try await service.report(itemId: "song", kind: .wrongLyrics, note: note)
                Issue.record("An invalid report note was accepted")
            } catch let error as AllstarrServiceError {
                #expect(error == .invalidRequest("Notes must contain 1–2,000 characters."))
            } catch {
                Issue.record("Unexpected report validation error: \(error)")
            }
        }
        #expect(await transport.notes.isEmpty)
    }

    @Test func reportTrimsNotesAndCountsCharactersRatherThanBytes() async throws {
        let transport = ComparisonReportTransport()
        let service = comparisonService(transport: transport)
        let note = String(repeating: "🌙", count: 2_000)
        #expect(try await service.report(itemId: "song", kind: .wrongLyrics, note: " \n\(note)\t ") == "receipt")
        #expect(await transport.notes == [note])
        #expect(try await service.report(itemId: "song", kind: .other, note: " x ") == "receipt")
        #expect(await transport.notes == [note, "x"])
    }
}

private func comparisonService(
    isAllstarr: Bool = true,
    capabilities: AllstarrCapabilities? = .init(serverVersion: "2", apiVersion: 2, features: ["reports": true]),
    transport: ComparisonReportTransport = ComparisonReportTransport()
) -> AllstarrService {
    AllstarrService(
        connection: JellyfinConnection(
            baseURL: URL(string: "https://music.example.test")!, authorization: "test", deviceId: "device",
            userId: "listener", isAllstarr: isAllstarr
        ),
        capabilities: capabilities, transport: transport
    )
}

private actor ComparisonReportTransport: ClientTransport {
    private(set) var notes: [String] = []

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        #expect(operationID == "createReport")
        if let body {
            let data = try await Data(collecting: body, upTo: 64 * 1024)
            let report = try JSONDecoder().decode(ReportBody.self, from: data)
            notes.append(report.note)
        }
        var response = HTTPResponse(status: .created)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody("{\"id\":\"receipt\"}"))
    }

    private struct ReportBody: Decodable {
        let note: String
    }
}

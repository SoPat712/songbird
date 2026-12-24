import AVFAudio
import Foundation
import Testing

@testable import PlaybackEngine

/// A file on this iPhone counts as the whole song only when its bytes reach the song's end: a FLAC
/// written while streaming declares no length, and a stream the server ended early looks finished.
@Suite(.patientLimit)
struct AudioFileCheckTests {
    private static let seconds = Double(StreamDecoderTests.frameCount) / StreamDecoderTests.sampleRate

    @Test(arguments: [false, true])
    func aWholeFLACPlaysToItsEndWithOrWithoutALengthInItsHeader(noLengthInHeader: Bool) throws {
        var data = try StreamDecoderTests.encodedTone(.flac)
        if noLengthInHeader { data = try StreamConnectionTests.streamingFLAC(data) }
        let file = try write(data, as: "flac")
        defer { try? FileManager.default.removeItem(at: file) }
        let playable = try #require(AudioFileCheck.playableDuration(ofFileAt: file, container: "flac"))
        #expect(abs(playable - Self.seconds) < 0.2)
        #expect(AudioFileCheck.holdsWholeSong(file, container: "flac", duration: 6))
    }

    @Test(arguments: [false, true])
    func aFLACCutOffHalfWayIsNotTheWholeSong(noLengthInHeader: Bool) throws {
        var data = try StreamDecoderTests.encodedTone(.flac)
        if noLengthInHeader { data = try StreamConnectionTests.streamingFLAC(data) }
        let file = try write(data.prefix(data.count / 2), as: "flac")
        defer { try? FileManager.default.removeItem(at: file) }
        let playable = try #require(AudioFileCheck.playableDuration(ofFileAt: file, container: "flac"))
        #expect(playable < Self.seconds * 0.6)
        #expect(!AudioFileCheck.holdsWholeSong(file, container: "flac", duration: 6))
        // Without a length from the library, a file that plays at all is kept.
        #expect(AudioFileCheck.holdsWholeSong(file, container: "flac", duration: nil))
    }

    @Test func anMP3PlaysToItsEnd() throws {
        let file = try write(try ProgressiveDecoderTests.fixture(), as: "mp3")
        defer { try? FileManager.default.removeItem(at: file) }
        let playable = try #require(AudioFileCheck.playableDuration(ofFileAt: file, container: "mp3"))
        #expect(abs(playable - Self.seconds) < 0.2)
        #expect(AudioFileCheck.holdsWholeSong(file, container: "mp3", duration: 6))
    }

    @Test func theFileItselfSaysWhatItHolds() throws {
        for codec in StreamDecoderTests.Codec.allCases {
            // What it was saved as doesn't matter.
            let file = try write(try StreamDecoderTests.encodedTone(codec), as: "audio")
            defer { try? FileManager.default.removeItem(at: file) }
            let quality = try #require(AudioFileCheck.quality(ofFileAt: file, container: "mp3"))
            #expect(quality.codec == codec.rawValue)
            #expect(quality.isLossless == codec.isLossless)
            #expect(quality.sampleRate == Int(StreamDecoderTests.sampleRate))
            // Apple's FLAC encoder writes 24 bits, whatever depth it is asked for.
            #expect(quality.bitDepth == [.flac: 24, .alac: 16][codec])
        }
        let ripped = try write(try StreamDecoderTests.referenceFLAC(), as: "flac")
        defer { try? FileManager.default.removeItem(at: ripped) }
        #expect(AudioFileCheck.quality(ofFileAt: ripped, container: "flac")?.bitDepth == 16)
        let lossy = try write(try ProgressiveDecoderTests.fixture(), as: "mp3")
        defer { try? FileManager.default.removeItem(at: lossy) }
        #expect(AudioFileCheck.quality(ofFileAt: lossy, container: "mp3")?.codec == "mp3")
    }

    @Test func emptyAndUnreadableFilesAreNotSongs() throws {
        for data in [Data(), Data(repeating: 1, count: 100), Data(repeating: 0, count: 64 * 1024)] {
            let file = try write(data, as: "flac")
            defer { try? FileManager.default.removeItem(at: file) }
            #expect(!AudioFileCheck.holdsWholeSong(file, container: "flac", duration: 180))
            #expect(!AudioFileCheck.holdsWholeSong(file, container: "flac", duration: nil))
        }
    }

    private func write(_ data: Data, as fileExtension: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "check-\(UUID().uuidString).\(fileExtension)")
        try data.write(to: url)
        return url
    }
}

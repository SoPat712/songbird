import Foundation
import PlaybackEngine
import SongbirdModels
import Testing

@testable import Player

/// Song Details names the file that is heard, and never one file's format beside another's size.
struct SongDetailsFileTests {
    private let small = PhoneCopy(
        sound: AudioQuality(codec: "aac", isLossless: false, sampleRate: 44_100, bitrate: 128_000), bytes: 3_200_000)
    private let track = PlayableTrack(
        id: "song", title: "Paper Moons", artist: "Juno Reyes", duration: 200, container: "flac")

    private func detail(codec: String?, bitrate: Int?, size: Int64?) -> SongDetail {
        SongDetail(
            song: LibraryTrack(track: track), albumTitle: nil, year: nil,
            quality: AudioQuality(codec: codec, isLossless: codec == "flac"), lastPlayed: nil, credits: [], genres: [],
            tags: [], trackNumber: nil, discNumber: nil, duration: 200, bitrate: bitrate, fileSize: size,
            dateAdded: nil)
    }

    private var original: SongDetail { detail(codec: "flac", bitrate: 900_000, size: 24_000_000) }

    private func playing(_ source: StreamSource, sound: AudioQuality? = nil) -> PlayerStreamFormat {
        PlayerStreamFormat(source: source, track: track, sound: sound)
    }

    private func url(_ text: String) throws -> URL { try #require(URL(string: text)) }

    @Test func aSmallCopyFromAMobileConnectionIsNotNamedOverTheOriginal() throws {
        var file = SongDetailsFile(copy: small)
        #expect(file.sound(delivered: nil, offered: nil, detail: original) == nil)
        file.playing = playing(
            .file(url: try url("https://music.example.com/song.flac"), headers: [:], container: "flac"))
        #expect(file.sound(delivered: nil, offered: nil, detail: original) == nil)
        #expect(file.filled(original, duration: 200) == original)
    }

    @Test func aCopyIsNamedWhereItIsWhatPlays() throws {
        let local = StreamSource.file(url: try url("file:///copy.m4a"), headers: [:], container: "m4a")
        let heard = SongDetailsFile(copy: small, playing: playing(local, sound: small.sound))
        #expect(heard.sound(delivered: nil, offered: nil, detail: original)?.codec == "aac")
        #expect(
            SongDetailsFile(copy: small, isDownload: true).sound(delivered: nil, offered: nil, detail: original)?.codec
                == "aac")
        #expect(
            SongDetailsFile(copy: small, isOffline: true).sound(delivered: nil, offered: nil, detail: original)?.codec
                == "aac")
        // The server has a file of its own: that one keeps its row.
        #expect(heard.filled(original, duration: 200) == original)
    }

    @Test func aFileTheServerMakesSmallerOnTheWayIsNamedAsSuch() throws {
        let source = StreamSource.transcode(
            url: try url("https://music.example.com/song?audioCodec=aac&audioBitRate=128000"), headers: [:],
            container: "aac")
        let file = SongDetailsFile(playing: playing(source))
        #expect(file.sound(delivered: nil, offered: nil, detail: original)?.codec == "aac")
        #expect(file.sound(delivered: nil, offered: nil, detail: original)?.bitDepth == nil)
    }

    @Test func aStreamedSongsCopyIsDescribedWhole() {
        let offered = AllstarrAudioFacts(codec: "flac", bitDepth: 16, sampleRate: 44_100, bitrate: nil)
        let file = SongDetailsFile(copy: small, isStreamed: true)
        let streamed = detail(codec: "flac", bitrate: nil, size: nil)
        #expect(file.sound(delivered: nil, offered: offered, detail: nil)?.codec == "aac")
        #expect(file.sound(delivered: nil, offered: offered, detail: streamed)?.codec == "aac")
        #expect(file.sound(delivered: offered, offered: nil, detail: streamed)?.codec == "flac")
        let filled = file.filled(streamed, duration: 200)
        #expect(filled.quality.codec == "aac")
        #expect(filled.bitrate == 128_000 && filled.fileSize == 3_200_000)

        // A copy that doesn't say what it holds leaves its format out.
        let silent = SongDetailsFile(copy: PhoneCopy(sound: nil, bytes: 5_000_000), isStreamed: true)
        #expect(silent.filled(streamed, duration: 200).quality.codec == nil)
        #expect(silent.filled(streamed, duration: 200).bitrate == 200_000)
    }

    @Test func withoutACopyTheServersWordStays() {
        let offered = AllstarrAudioFacts(codec: "flac", bitDepth: 16, sampleRate: 44_100, bitrate: nil)
        #expect(SongDetailsFile().sound(delivered: nil, offered: offered, detail: original) == offered)
        let streamed = detail(codec: "flac", bitrate: nil, size: nil)
        #expect(SongDetailsFile().filled(streamed, duration: 200) == streamed)
    }
}

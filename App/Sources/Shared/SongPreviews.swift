import DesignSystem
import LyricsKit
import ServerKit
import SongbirdModels
import SwiftUI

/// Covers for the samples on the debug screens. `-SongbirdDebugCovers <address>` gives every sample album, song and artist
/// the picture `<address>/<its name in lowercase, with hyphens>.jpg`, to see those pages with artwork and no server. Without
/// the argument they have none.
enum SampleCovers {
    /// Albums whose covers the sample mixes are made of.
    private static let albums = [
        "Through The Olive Branches", "Let Yourself Be Huge", "Unending", "quiet music", "Interplanetary Forest",
        "The Shade from Our Trees", "Cylinders", "Songs From An Unmade World 2", "The Wake", "Light Years", "Monomyth",
        "CHILL FOR REAL !", "Fellow Traveler", "EAU",
    ]

    static var areShown: Bool { url("") != nil }

    static func url(_ name: String) -> URL? {
        #if DEBUG
        guard let address = UserDefaults.standard.string(forKey: "SongbirdDebugCovers") else { return nil }
        let words = name.lowercased().split { !($0.isLetter || $0.isNumber) }
        return URL(string: address)?.appending(path: words.joined(separator: "-") + ".jpg")
        #else
        return nil
        #endif
    }

    /// Four different covers, as a mix drawn from its songs has. Mixes numbered in a row share none, and the factor keeps
    /// the other sample mixes from starting with the same album.
    static func mix(id: String) -> [URL]? {
        let start = Int(id.unicodeScalars.reduce(UInt32(0)) { $0 &* 117 &+ $1.value } % UInt32(albums.count))
        let covers = (0..<4).compactMap { url(albums[(start + $0 * 3) % albums.count]) }
        return covers.isEmpty ? nil : covers
    }
}

private enum SongPreviewData {
    static let song = LibraryTrack(
        track: PlayableTrack(
            id: "two-moons",
            title: "Two Moons Over Ohio",
            artist: "Juno Reyes & Ada Mirren",
            artistId: "juno-reyes",
            album: "Paper Moons",
            albumId: "paper-moons",
            trackNumber: 2,
            duration: 252,
            container: "flac"
        ),
        playCount: 22,
        isExplicit: true
    )

    static let detail = SongDetail(
        song: song,
        albumTitle: "Paper Moons",
        year: 2026,
        quality: AudioQuality(codec: "flac", isLossless: true, bitDepth: 24, sampleRate: 96_000),
        lastPlayed: Date(timeIntervalSince1970: 1_772_928_000),
        credits: [
            Credit(role: "Written by", names: ["Juno Reyes", "Ada Mirren"]),
            Credit(role: "Produced by", names: ["T. Okafor"]),
        ],
        genres: ["indie folk"],
        tags: ["duet", "late night", "calm · 82 bpm"]
    )

    static let palette = ArtworkPalette(
        background: Color(red: 0.29, green: 0.06, blue: 0.14),
        primaryText: .white,
        secondaryText: .white.opacity(0.65),
        isDark: true
    )

    static let provider = AllstarrProvider(id: "orbit", name: "Orbit", iconURL: nil)

    static let audio = AllstarrAudioFacts(
        format: "flac", codec: "flac", bitDepth: 24, sampleRate: 96_000, bitrate: nil
    )

    static let facts = ItemFacts(
        id: song.id,
        isExternal: true,
        canonicalRecordingId: nil,
        isrc: nil,
        provider: provider,
        audio: audio,
        explicit: true,
        saved: true,
        keep: .init(state: .kept, progress: nil),
        match: .init(state: "matched", confidence: 0.98, authority: "server"),
        lyrics: .init(available: true, format: .word, source: "server")
    )

    static let playback = PlaybackFacts(
        provider: provider,
        accountScope: nil,
        cached: true,
        delivered: audio,
        routeReason: nil,
        itemId: song.id,
        startedAt: Date(timeIntervalSince1970: 1_772_928_000)
    )
}

#if DEBUG
/// fixture-song-details: a song of a server without allstarr whose lyrics come from LRCLIB; `line` for ones without word
/// times.
struct SongDetailsFixtureScreen: View {
    let isLineTimed: Bool

    var body: some View {
        SongDetailsContent(
            song: SongPreviewData.song, detail: SongPreviewData.detail, isLoading: false, hasError: false,
            showArtist: nil, showAlbum: nil, close: {}, retry: {},
            lrclibLyrics: Lyrics(timing: isLineTimed ? .line : .word, lines: [], sourceName: Lyrics.lrclibName)
        )
        .modifier(SongDetailsTheme(style: .app, artworkURL: nil))
    }
}
#endif

private struct SongDetailsPreview: View {
    var isLoading = false

    var body: some View {
        SongDetailsContent(
            song: SongPreviewData.song,
            detail: isLoading ? nil : SongPreviewData.detail,
            palette: SongPreviewData.palette,
            isLoading: isLoading,
            hasError: false,
            showArtist: {},
            showAlbum: {},
            close: {},
            retry: {},
            facts: isLoading ? nil : SongPreviewData.facts,
            playback: isLoading ? nil : SongPreviewData.playback
        )
        .background { SongTintedBackground(artworkURL: nil, palette: SongPreviewData.palette, isPlaying: false) }
        .preferredColorScheme(.dark)
    }
}

#Preview("Song menu preview") {
    SongMenuPreview(
        song: SongPreviewData.song,
        facts: SongPreviewData.facts,
        playback: SongPreviewData.playback
    )
    .padding(16)
}

#Preview("Song Details") {
    SongDetailsPreview()
}

#Preview("Song menu preview · Accessibility") {
    SongMenuPreview(
        song: SongPreviewData.song,
        facts: SongPreviewData.facts,
        playback: SongPreviewData.playback
    )
    .padding(16)
    .dynamicTypeSize(.accessibility5)
}

#Preview("Song Details · Loading") {
    SongDetailsPreview(isLoading: true)
}

#Preview("Song Details · Accessibility") {
    SongDetailsPreview()
        .dynamicTypeSize(.accessibility5)
}

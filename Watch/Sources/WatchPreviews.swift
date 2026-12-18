#if DEBUG
import SwiftUI
import WatchLink

/// A stand-in iPhone for previews, with the mockup's songs.
private final class PreviewSource: WatchMusicSource, @unchecked Sendable {
    let events: AsyncStream<WatchSourceEvent>
    private let continuation: AsyncStream<WatchSourceEvent>.Continuation
    private let state: WatchPhoneState?

    init(state: WatchPhoneState?) {
        self.state = state
        (events, continuation) = AsyncStream.makeStream()
    }

    func start() {
        continuation.yield(.reachable(true))
        if let state { continuation.yield(.state(state)) }
    }

    func send(_ request: WatchRequest) async throws -> WatchReply {
        switch request {
        case .state:
            guard let state else { throw WatchFailure.unavailable }
            return .state(state)
        case .command:
            guard let state else { throw WatchFailure.unavailable }
            return .state(state)
        case .lyrics:
            return .lyrics(PreviewData.lyrics)
        case .browse(let request):
            switch request {
            case .playlist, .album:
                return .page(WatchPaging.page(songs: PreviewData.songs, offset: request.offset))
            default:
                return .page(WatchPaging.page(items: PreviewData.collections, offset: request.offset))
            }
        case .artwork:
            return .failed(.notFound)
        }
    }
}

private enum PreviewData {
    static let song = WatchSong(
        id: "s1", title: "Two Moons Over Ohio", artist: "Juno Reyes", album: "Paper Moons", duration: 214)
    static let songs = [
        song,
        WatchSong(id: "s2", title: "Long Lost", artist: "Ada Mirren", album: "Paper Moons", duration: 188),
        WatchSong(id: "s3", title: "Paper Moons", artist: "Juno Reyes", album: "Paper Moons", duration: 201),
    ]
    static let collections = [
        WatchBrowseItem(
            collection: WatchCollection(kind: .playlist, id: "p1", title: "Heavy Rotation"), subtitle: "48 songs"),
        WatchBrowseItem(
            collection: WatchCollection(kind: .album, id: "a1", title: "Paper Moons"), subtitle: "Juno Reyes"),
        WatchBrowseItem(
            collection: WatchCollection(kind: .artist, id: "r1", title: "Ada Mirren"), subtitle: "3 albums"),
    ]

    static let lyrics: WatchLyrics = {
        let texts = [
            "Meet me by the river", "Watch the evening turn to gold", "Two moons over Ohio", "Long lost and paper thin",
        ]
        var lines: [WatchLyrics.Line] = []
        var cues = [WatchLyrics.Cue(at: 0, gap: WatchLyrics.Gap(next: 0, start: 0, end: 4))]
        for (index, text) in texts.enumerated() {
            let start = 4 + Double(index) * 4
            var time = start
            var pieces: [WatchLyrics.Piece] = []
            for (offset, word) in text.split(separator: " ").enumerated() {
                if offset > 0 { pieces.append(WatchLyrics.Piece(" ")) }
                pieces.append(WatchLyrics.Piece(String(word), start: time, end: time + 0.6))
                time += 0.6
            }
            lines.append(WatchLyrics.Line(start: start, pieces: pieces))
            cues.append(WatchLyrics.Cue(at: start - 0.2, line: index))
        }
        return WatchLyrics(songID: "s1", timing: .word, lines: lines, cues: cues)
    }()

    static func state(saved: Bool = true) -> WatchPhoneState {
        WatchPhoneState(
            account: .ready,
            nowPlaying: WatchNowPlaying(
                song: song, isPlaying: true, anchor: WatchPlaybackAnchor(position: 5, date: .now, rate: 1),
                isSaved: saved, lyrics: .available(revision: "preview"), source: "Heavy Rotation"
            ),
            upNext: songs.dropFirst().map { WatchQueueEntry(id: UUID(), song: $0) }, upNextCount: 47
        )
    }
}

private struct PreviewHost<Content: View>: View {
    @State private var model: WatchModel
    let content: Content

    init(state: WatchPhoneState?, @ViewBuilder content: () -> Content) {
        _model = State(initialValue: WatchModel(source: PreviewSource(state: state)))
        self.content = content()
    }

    var body: some View {
        content
            .environment(model)
            .tint(.songbirdAccent)
            .task { model.start() }
    }
}

#Preview("Now Playing") {
    PreviewHost(state: PreviewData.state()) { WatchRootView() }
}

#Preview("Lyrics") {
    PreviewHost(state: PreviewData.state()) { NavigationStack { LyricsScreen() } }
}

#Preview("Library") {
    PreviewHost(state: PreviewData.state()) { NavigationStack { BrowseListScreen(list: .playlists) } }
}

#Preview("Album") {
    PreviewHost(state: PreviewData.state()) {
        NavigationStack { CollectionScreen(collection: WatchCollection(kind: .album, id: "a1", title: "Paper Moons")) }
    }
}

#Preview("Up Next") {
    PreviewHost(state: PreviewData.state()) { NavigationStack { UpNextScreen() } }
}

#Preview("Signed out") {
    PreviewHost(state: WatchPhoneState(account: .signedOut)) { WatchRootView() }
}

#Preview("Not reachable") {
    PreviewHost(state: nil) { WatchRootView() }
}
#endif

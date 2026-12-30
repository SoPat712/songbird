#if DEBUG
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import WatchLink

/// `-SongbirdDebugScreen <name>`: the app on one screen with a stand-in iPhone, to look at each without a phone.
enum WatchDebugScreen: String {
    case nowPlaying, longNames, noLyrics, paused, waiting, casting, starting, nothing, outOfReach, lyrics, lyricsNone
    case whiteCover, library, playlists, artists, album, playlist, empty, failed, upNext, signedOut, noPhone

    static var launched: Self? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "-SongbirdDebugScreen"), arguments.indices.contains(flag + 1) else {
            return nil
        }
        return Self(rawValue: arguments[flag + 1])
    }

    var source: any WatchMusicSource {
        PreviewSource(state: state, isReachable: self != .outOfReach && self != .noPhone, browse: browse)
    }

    private var browse: PreviewSource.Browse {
        switch self {
        case .empty: .empty
        case .failed: .failed
        default: .filled
        }
    }

    private var state: WatchPhoneState? {
        var state = PreviewData.state()
        switch self {
        case .noPhone: return nil
        case .signedOut: return WatchPhoneState(account: .signedOut)
        case .nothing: return WatchPhoneState(account: .ready)
        case .longNames: state.nowPlaying?.song = PreviewData.longSong
        case .whiteCover: state.nowPlaying?.song = PreviewData.whiteSong
        case .noLyrics, .lyricsNone: state.nowPlaying?.lyrics = .none
        case .paused:
            state.nowPlaying?.isPlaying = false
            state.nowPlaying?.anchor = WatchPlaybackAnchor(position: 13, date: .now, rate: 0)
        case .waiting:
            state.nowPlaying?.trouble = .waitingForConnection
            state.nowPlaying?.anchor.rate = 0
        case .casting: state.nowPlaying?.device = "Living Room"
        default: break
        }
        return state
    }

    @MainActor
    func open(_ model: WatchModel) {
        switch self {
        case .lyrics, .lyricsNone: model.page = .lyrics
        case .library: model.path = [.library]
        case .playlists, .empty, .failed: model.path = [.library, .list(.playlists)]
        case .artists: model.path = [.library, .list(.artists)]
        case .album:
            model.path = [.collection(WatchCollection(kind: .album, id: "a1", title: "Paper Moons"))]
        case .playlist:
            model.path = [.collection(WatchCollection(kind: .playlist, id: "p1", title: "Heavy Rotation"))]
        case .upNext: model.path = [.upNext]
        case .starting:
            model.play(
                WatchCollection(kind: .album, id: "slow", title: "Paper Moons"), index: nil, songID: nil, shuffle: false
            )
        default: break
        }
    }
}

/// A stand-in iPhone, with the mockup's songs.
private final class PreviewSource: WatchMusicSource, @unchecked Sendable {
    enum Browse {
        case filled, empty, failed
    }

    let events: AsyncStream<WatchSourceEvent>
    private let continuation: AsyncStream<WatchSourceEvent>.Continuation
    private let state: WatchPhoneState?
    private let isReachable: Bool
    private let browse: Browse

    init(state: WatchPhoneState?, isReachable: Bool = true, browse: Browse = .filled) {
        self.state = state
        self.isReachable = isReachable
        self.browse = browse
        (events, continuation) = AsyncStream.makeStream()
    }

    func start() {
        continuation.yield(.reachable(isReachable))
        if let state { continuation.yield(.state(state)) }
    }

    func send(_ request: WatchRequest) async throws -> WatchReply {
        switch request {
        case .state:
            guard let state else { throw WatchFailure.unavailable }
            return .state(state)
        case .command(let command):
            guard let state else { throw WatchFailure.unavailable }
            // The music that takes its time.
            if case .play(let collection, _, _, _) = command, collection.id == "slow" {
                try await Task.sleep(for: .seconds(60))
            }
            return .state(state)
        case .lyrics:
            return .lyrics(PreviewData.lyrics)
        case .browse(let request):
            guard browse != .failed else { throw WatchFailure.offline }
            guard browse != .empty else { return .page(WatchPaging.page(items: [], offset: 0)) }
            switch request {
            case .playlist, .album:
                return .page(WatchPaging.page(songs: PreviewData.songs, offset: request.offset))
            default:
                return .page(WatchPaging.page(items: PreviewData.collections, offset: request.offset))
            }
        case .artwork(let url, let pixels):
            return PreviewData.cover(url, pixels: pixels).map(WatchReply.artwork) ?? .failed(.notFound)
        }
    }
}

/// `-SongbirdDebugSample <folder>`: the song the stand-in iPhone plays, from `song.json` and `cover.jpg` in that folder on
/// the Mac running the simulator, so pictures can show a real album and its words without either in the repository.
private struct PreviewSample: Decodable {
    struct Line: Decodable {
        let start: Double
        let end: Double
        let text: String
    }

    let title: String
    let artist: String
    let album: String
    let duration: Double
    let position: Double
    let lines: [Line]

    static let folder = UserDefaults.standard.string(forKey: "SongbirdDebugSample").map {
        URL(filePath: $0, directoryHint: .isDirectory)
    }
    static let given: Self? = folder.flatMap { folder in
        guard let data = try? Data(contentsOf: folder.appending(path: "song.json")) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    var song: WatchSong {
        WatchSong(id: "s1", title: title, artist: artist, album: album, artwork: "sample", duration: duration)
    }
}

private enum PreviewData {
    static let song =
        PreviewSample.given?.song
        ?? WatchSong(
            id: "s1", title: "Two Moons Over Ohio", artist: "Juno Reyes", album: "Paper Moons", artwork: "0.08",
            duration: 214)
    static let longSong = WatchSong(
        id: "s1", title: "The Longest Evening of the Year (Live at the River House)",
        artist: "Juno Reyes, Ada Mirren & The Northern Lights Orchestra", album: "Paper Moons", artwork: "0.55",
        duration: 214)
    static let whiteSong = WatchSong(
        id: "s1", title: "Two Moons Over Ohio", artist: "Juno Reyes", album: "Paper Moons", artwork: "white",
        duration: 214)
    static let songs = [
        song,
        WatchSong(
            id: "s2", title: "Long Lost", artist: "Ada Mirren", album: "Paper Moons", artwork: "0.62", duration: 188),
        WatchSong(id: "s3", title: "Paper Moons", artist: "Juno Reyes", album: "Paper Moons", duration: 201),
        WatchSong(
            id: "s4", title: longSong.title, artist: longSong.artist, album: "Paper Moons", artwork: "0.33",
            duration: 245),
    ]
    static let collections = [
        WatchBrowseItem(
            collection: WatchCollection(kind: .playlist, id: "p1", title: "Heavy Rotation"), subtitle: "48 songs",
            artwork: "0.9"),
        WatchBrowseItem(
            collection: WatchCollection(kind: .album, id: "a1", title: "Paper Moons"), subtitle: "Juno Reyes",
            artwork: "0.08"),
        WatchBrowseItem(
            collection: WatchCollection(kind: .artist, id: "r1", title: "Ada Mirren"), subtitle: "3 albums",
            artwork: "0.62"),
        WatchBrowseItem(
            collection: WatchCollection(
                kind: .playlist, id: "p2", title: "Songs for a Very Long Drive Along the Coast"),
            subtitle: "212 songs"),
    ]

    /// A plain cover in the hue the address names, or in white.
    static func cover(_ url: String, pixels: Int) -> Data? {
        if url == "sample" {
            return PreviewSample.folder.flatMap { try? Data(contentsOf: $0.appending(path: "cover.jpg")) }
        }
        guard let hue = url == "white" ? 0 : Double(url),
            let context = CGContext(
                data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let side = CGFloat(pixels)
        context.setFillColor(
            UIColor(hue: hue, saturation: url == "white" ? 0 : 0.7, brightness: url == "white" ? 1 : 0.75, alpha: 1)
                .cgColor)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.setFillColor(
            UIColor(hue: hue + 0.08, saturation: url == "white" ? 0.04 : 0.45, brightness: 0.98, alpha: 1).cgColor)
        context.fillEllipse(in: CGRect(x: side * 0.2, y: side * 0.25, width: side * 0.6, height: side * 0.6))
        let data = NSMutableData()
        guard let image = context.makeImage(),
            let file = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(file, image, nil)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }

    static let lyrics: WatchLyrics = {
        let texts =
            PreviewSample.given?.lines.map { (text: $0.text, start: $0.start, end: $0.end) }
            ?? [
                "Meet me by the river", "Watch the evening turn to gold", "Two moons over Ohio",
                "Long lost and paper thin",
            ].enumerated().map { index, text in
                let start = 4 + Double(index) * 4
                return (text, start, start + 0.6 * Double(text.split(separator: " ").count))
            }
        var lines: [WatchLyrics.Line] = []
        var cues = [WatchLyrics.Cue(at: 0, gap: WatchLyrics.Gap(next: 0, start: 0, end: texts.first?.start ?? 0))]
        for (index, (text, start, end)) in texts.enumerated() {
            var time = start
            var pieces: [WatchLyrics.Piece] = []
            let words = text.split(separator: " ")
            let share = (end - start) / Double(max(1, words.count))
            for (offset, word) in words.enumerated() {
                if offset > 0 { pieces.append(WatchLyrics.Piece(" ")) }
                pieces.append(WatchLyrics.Piece(String(word), start: time, end: time + share))
                time += share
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
                song: song, isPlaying: true,
                anchor: WatchPlaybackAnchor(position: PreviewSample.given?.position ?? 5, date: .now, rate: 1),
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

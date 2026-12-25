import Observation
import SwiftUI
import WatchLink

/// Playlists, Albums and Artists.
struct LibraryScreen: View {
    var body: some View {
        List {
            ForEach(WatchLibraryList.allCases, id: \.self) { list in
                NavigationLink(value: WatchRoute.list(list)) {
                    Label(list.title, systemImage: list.systemImage)
                }
            }
        }
        .navigationTitle("Library")
    }
}

extension WatchLibraryList {
    var title: String {
        switch self {
        case .playlists: String(localized: "Playlists")
        case .albums: String(localized: "Albums")
        case .artists: String(localized: "Artists")
        }
    }

    var systemImage: String {
        switch self {
        case .playlists: "music.note.list"
        case .albums: "square.stack"
        case .artists: "person"
        }
    }
}

/// Loads a browse list a page at a time as the listener scrolls toward its end.
@MainActor
@Observable
final class BrowseLoader {
    private(set) var items: [WatchBrowseItem] = []
    private(set) var songs: [WatchSong] = []
    private(set) var isLoading = false
    private(set) var failure: WatchFailure?
    private var next: WatchBrowseRequest?
    private var hasLoaded = false

    var isEmpty: Bool { hasLoaded && items.isEmpty && songs.isEmpty && failure == nil }

    func start(_ request: WatchBrowseRequest, source: any WatchMusicSource) async {
        guard !hasLoaded, !isLoading else { return }
        next = request
        await loadMore(source: source)
    }

    /// The next page, when the row on screen is among the last few loaded.
    func loadMore(after id: String? = nil, source: any WatchMusicSource) async {
        if let id {
            let ids = songs.isEmpty ? items.map(\.id) : songs.map(\.id)
            guard let index = ids.lastIndex(of: id), index >= ids.count - 8 else { return }
        }
        guard let request = next, !isLoading else { return }
        isLoading = true
        failure = nil
        defer { isLoading = false }
        do {
            let page = try await source.browse(request)
            items += page.items
            songs += page.songs
            next = page.nextOffset.map { request.from($0) }
            hasLoaded = true
        } catch {
            failure = error as? WatchFailure ?? .unavailable
        }
    }
}

/// A playlist, album or artist list.
struct BrowseListScreen: View {
    let list: WatchLibraryList
    @Environment(WatchModel.self) private var model
    @State private var loader = BrowseLoader()

    var body: some View {
        List {
            ForEach(loader.items) { item in
                NavigationLink(value: WatchRoute.collection(item.collection)) {
                    CollectionRow(item: item)
                }
                .task { await loader.loadMore(after: item.id, source: model.source) }
            }
            BrowseStatusRows(loader: loader, emptyText: String(localized: "Nothing here yet")) {
                await loader.loadMore(source: model.source)
            }
        }
        .navigationTitle(list.title)
        .task { await loader.start(list.request, source: model.source) }
    }
}

/// An album or playlist's songs under a Shuffle row, which play on the iPhone from the one tapped; or an
/// artist's albums.
struct CollectionScreen: View {
    let collection: WatchCollection
    @Environment(WatchModel.self) private var model
    @State private var loader = BrowseLoader()

    private var request: WatchBrowseRequest {
        switch collection.kind {
        case .album: .album(id: collection.id, offset: 0)
        case .playlist: .playlist(id: collection.id, offset: 0)
        case .artist: .artist(id: collection.id, offset: 0)
        }
    }

    var body: some View {
        List {
            if collection.kind != .artist, !loader.songs.isEmpty {
                Button {
                    model.play(collection, index: nil, songID: nil, shuffle: true)
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .foregroundStyle(.tint)
                }
                .disabled(!model.isReachable)
            }
            ForEach(Array(loader.songs.enumerated()), id: \.offset) { index, song in
                Button {
                    model.play(collection, index: index, songID: song.id, shuffle: false)
                } label: {
                    SongRow(
                        song: song, showsCover: collection.kind == .playlist,
                        isPlaying: model.nowPlaying?.song.id == song.id)
                }
                .disabled(!model.isReachable)
                .task { await loader.loadMore(after: song.id, source: model.source) }
            }
            ForEach(loader.items) { item in
                NavigationLink(value: WatchRoute.collection(item.collection)) {
                    CollectionRow(item: item)
                }
                .task { await loader.loadMore(after: item.id, source: model.source) }
            }
            BrowseStatusRows(
                loader: loader,
                emptyText: collection.kind == .artist
                    ? String(localized: "No albums") : String(localized: "No songs")
            ) {
                await loader.loadMore(source: model.source)
            }
        }
        .navigationTitle(collection.title)
        .task { await loader.start(request, source: model.source) }
    }
}

/// Loading, empty and failed rows at the end of a list; never a spinner that waits forever, since every request
/// gives up after a few seconds.
private struct BrowseStatusRows: View {
    let loader: BrowseLoader
    let emptyText: String
    let retry: @MainActor @Sendable () async -> Void

    var body: some View {
        if loader.isLoading {
            ProgressView()
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        } else if let failure = loader.failure {
            VStack(alignment: .leading, spacing: 8) {
                Text(failure.listMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                // A plain button in a list looks like any other text.
                Button("Try Again") { Task { await retry() } }
                    .buttonStyle(.bordered)
            }
            .listRowBackground(Color.clear)
        } else if loader.isEmpty {
            Text(emptyText)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .listRowBackground(Color.clear)
        }
    }
}

struct CollectionRow: View {
    let item: WatchBrowseItem
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 8) {
            CoverView(url: item.artwork, size: 32)
                .clipShape(item.collection.kind == .artist ? AnyShape(.circle) : AnyShape(.rect))
            VStack(alignment: .leading, spacing: 0) {
                Text(item.collection.title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct SongRow: View {
    let song: WatchSong
    var showsCover = true
    var isPlaying = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 8) {
            if showsCover { CoverView(url: song.artwork, size: 32) }
            VStack(alignment: .leading, spacing: 0) {
                Text(song.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(isPlaying ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(song.artist)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
            Spacer(minLength: 0)
            if isPlaying, differentiateWithoutColor || contrast == .increased {
                Image(systemName: "checkmark")
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isPlaying ? Text("Current song") : Text(""))
    }
}

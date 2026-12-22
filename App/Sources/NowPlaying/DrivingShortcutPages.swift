import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

enum DrivingShortcut: String, Identifiable {
    case saved, mixes, queue
    var id: String { rawValue }
}

struct DrivingShortcutView: View {
    let shortcut: DrivingShortcut
    let back: @MainActor () -> Void

    var body: some View {
        switch shortcut {
        case .saved: DrivingSavedPage(back: back)
        case .mixes: DrivingMixesPage(back: back)
        case .queue: DrivingQueuePage(back: back)
        }
    }
}

/// What a shortcut page was loaded for. With the server gone, or back, it loads again.
private struct DrivingLoadID: Equatable {
    let source: LibrarySourceID
    let isOffline: Bool
}

/// Favorites and mixes with no server in reach, which is much of a drive: what was last saved of them, and of that the
/// songs on this iPhone, since the others can't play.
@MainActor
private enum DrivingOffline {
    static func favorites(_ source: LibrarySourceID) async -> [LibraryTrack] {
        let index = OnPhoneLibrary.shared.index(accountID: source.accountID)
        for page in ["saved-songs", "saved"] {
            let cached = await ScreenResponseCache.loadPage(SearchHit.self, accountID: source.accountID, key: page)
            let saved = await SavedPages.list(
                SearchHit.self, accountID: source.accountID,
                key: SavedPages.key(page, libraries: source.musicLibraryIDs)
            ).value
            let hits = [cached?.items ?? [], saved?.items ?? []].max { $0.count < $1.count } ?? []
            var seen: Set<String> = []
            let songs = hits.compactMap { hit -> LibraryTrack? in
                guard case .song(let song) = hit, !index.playable([song.track]).isEmpty else { return nil }
                return seen.insert(song.id).inserted ? song : nil
            }
            if !songs.isEmpty { return songs }
        }
        return []
    }

    static func mixes(_ source: LibrarySourceID) async -> [Mix] {
        let accountID = source.accountID
        let index = OnPhoneLibrary.shared.index(accountID: accountID)
        var mixes =
            await SavedPages.page(
                [Mix].self, accountID: accountID,
                key: SavedPages.key("home.mixes", libraries: source.musicLibraryIDs)
            ).value ?? []
        let stored =
            await SavedPages.page(
                [HomeStoredMix].self, accountID: accountID,
                key: SavedPages.key("home.stored-mixes", libraries: source.musicLibraryIDs)
            ).value ?? []
        for mix in stored where !mixes.contains(where: { $0.id == mix.id }) {
            mixes.append(await SavedMixes.offline(mix.summary, coverURLs: mix.coverURLs, accountID: accountID))
        }
        return mixes.compactMap { mix in
            let tracks = index.playable(mix.tracks)
            guard !tracks.isEmpty else { return nil }
            return Mix(id: mix.id, title: mix.title, reason: mix.reason, tracks: tracks, coverURLs: mix.coverURLs)
        }
    }
}

private struct DrivingSavedPage: View {
    let back: @MainActor () -> Void
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @State private var songs: [LibraryTrack] = []
    @State private var isLoading = true
    @State private var hasError = false
    @State private var loadedSource: LibrarySourceID?
    @State private var generation = UUID()

    var body: some View {
        let connection = accounts.currentMusicConnection
        let source = currentSource
        let tracks = savedTracks

        DrivingShortcutPage(title: String(localized: "Favorites"), back: back) {
            DrivingShuffleButton { play(source: source, shuffle: true) }
                .disabled(loadedSource != source || isLoading || hasError || tracks.isEmpty)
            if loadedSource != source || isLoading {
                LoadingDots()
                    .frame(maxWidth: .infinity, minHeight: 84)
                    .accessibilityLabel("Loading favorites")
            } else if hasError {
                DrivingShortcutError(title: String(localized: "Couldn't load favorites")) {
                    Task { await load(connection: connection, source: source) }
                }
            } else if tracks.isEmpty {
                ContentUnavailableView(
                    isOffline
                        ? String(localized: "No favorites on this \(ThisDevice.name)")
                        : String(localized: "No favorites yet"), systemImage: "star")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(tracks) { track in
                        DrivingShortcutRow(
                            title: MediaTitleFormatting.song(track.title),
                            subtitle: MediaTitleFormatting.artist(track.artist), artworkURL: track.artworkURL,
                            song: songs.first { $0.id == track.id },
                            // Its pages would open on the player, behind this one, and only show once this closed.
                            showsSongActions: false
                        ) {
                            play(startingAt: track.id, source: source)
                        }
                    }
                }
            }
        }
        .task(id: DrivingLoadID(source: source, isOffline: isOffline)) {
            await load(connection: connection, source: source)
        }
        .onDisappear { generation = UUID() }
    }

    private var currentSource: LibrarySourceID {
        accounts.currentLibrarySource
    }

    private var isOffline: Bool { OfflinePages.isOffline(accounts: accounts) }

    private var savedTracks: [PlayableTrack] {
        guard loadedSource == currentSource else { return [] }
        return songs.filter { factsStore?.isFavorite(for: $0.id) != false }.map(\.track)
    }

    private func play(startingAt songID: String? = nil, source: LibrarySourceID, shuffle: Bool = false) {
        guard loadedSource == source, currentSource == source, !isLoading, !hasError else { return }
        let tracks = savedTracks
        let index = songID.flatMap { id in tracks.firstIndex { $0.id == id } }
        guard !tracks.isEmpty, songID == nil || index != nil else { return }
        player.play(
            tracks, startingAt: index, context: .init(kind: .songs, title: String(localized: "Favorites")),
            shuffle: shuffle)
        back()
    }

    private func load(connection: MusicAccountConnection?, source: LibrarySourceID) async {
        guard source == currentSource, !Task.isCancelled else { return }
        let request = UUID()
        generation = request
        loadedSource = source
        songs = []
        isLoading = true
        hasError = false
        defer { if generation == request { isLoading = false } }
        if isOffline {
            let kept = await DrivingOffline.favorites(source)
            guard generation == request, currentSource == source, !Task.isCancelled else { return }
            songs = kept
            return
        }
        guard let connection else {
            hasError = true
            return
        }
        do {
            let library = connection.musicLibrary
            var loaded: [LibraryTrack] = []
            var seen: Set<String> = []
            var offset = 0
            // Playback and Shuffle all need the entire saved collection, not just its first page.
            while true {
                let page = try await library.favoriteSongs(startIndex: offset, limit: 200)
                try Task.checkCancellation()
                guard generation == request, currentSource == source else { return }
                loaded.append(contentsOf: page.songs.filter { seen.insert($0.id).inserted })
                offset += page.songs.count
                if page.songs.isEmpty || offset >= page.total { break }
            }
            songs = loaded
        } catch {
            guard generation == request, currentSource == source, !Task.isCancelled else { return }
            hasError = true
        }
    }
}

private struct DrivingMixesPage: View {
    let back: @MainActor () -> Void
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @State private var mixes: [Mix] = []
    @State private var isLoading = true
    @State private var hasError = false
    @State private var loadedSource: LibrarySourceID?
    @State private var generation = UUID()

    var body: some View {
        let connection = accounts.currentMusicConnection
        let source = currentSource

        DrivingShortcutPage(title: String(localized: "Mixes"), back: back) {
            DrivingShuffleButton { shuffleAll(source: source) }
                .disabled(
                    loadedSource != source || isLoading || hasError || !mixes.contains(where: { !$0.tracks.isEmpty }))
            if loadedSource != source || isLoading {
                LoadingDots()
                    .frame(maxWidth: .infinity, minHeight: 84)
                    .accessibilityLabel("Loading mixes")
            } else if hasError {
                DrivingShortcutError(title: String(localized: "Couldn't load mixes")) {
                    Task { await load(connection: connection, source: source) }
                }
            } else if mixes.isEmpty {
                ContentUnavailableView(
                    isOffline
                        ? String(localized: "No mixes on this \(ThisDevice.name)") : String(localized: "No mixes yet"),
                    systemImage: "sparkles")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(mixes) { mix in
                        DrivingShortcutRow(
                            title: mix.title, subtitle: mix.reason,
                            artworkURL: mix.coverURLs.first ?? mix.tracks.first?.artworkURL
                        ) {
                            guard loadedSource == source, currentSource == source, !isLoading, !mix.tracks.isEmpty
                            else { return }
                            player.play(mix.tracks, context: .init(kind: .mix, id: mix.id, title: mix.title))
                            back()
                        }
                        .disabled(mix.tracks.isEmpty)
                    }
                }
            }
        }
        .task(id: DrivingLoadID(source: source, isOffline: isOffline)) {
            await load(connection: connection, source: source)
        }
        .onDisappear { generation = UUID() }
    }

    private var currentSource: LibrarySourceID {
        accounts.currentLibrarySource
    }

    private var isOffline: Bool { OfflinePages.isOffline(accounts: accounts) }

    private func shuffleAll(source: LibrarySourceID) {
        guard loadedSource == source, currentSource == source, !isLoading, !hasError else { return }
        var seen: Set<String> = []
        let tracks = mixes.flatMap(\.tracks).filter { seen.insert($0.id).inserted }
        guard !tracks.isEmpty else { return }
        player.play(tracks, context: .init(kind: .mix, title: String(localized: "Mixes")), shuffle: true)
        back()
    }

    private func load(connection: MusicAccountConnection?, source: LibrarySourceID) async {
        guard source == currentSource, !Task.isCancelled else { return }
        let request = UUID()
        generation = request
        loadedSource = source
        mixes = []
        isLoading = true
        hasError = false
        defer { if generation == request { isLoading = false } }
        if isOffline {
            let kept = await DrivingOffline.mixes(source)
            guard generation == request, currentSource == source, !Task.isCancelled else { return }
            mixes = kept
            return
        }
        guard let connection else {
            hasError = true
            return
        }
        do {
            let loaded = try await connection.musicLibrary.homeMixes()
            try Task.checkCancellation()
            guard generation == request, currentSource == source else { return }
            mixes = loaded
        } catch {
            guard generation == request, currentSource == source, !Task.isCancelled else { return }
            hasError = true
        }
    }
}

private struct DrivingQueuePage: View {
    let back: @MainActor () -> Void
    @Environment(PlayerController.self) private var player

    var body: some View {
        let entries = player.queue.playingNext + player.queue.continuePlaying + player.queue.autoplay

        DrivingShortcutPage(title: String(localized: "Up next"), back: back) {
            if entries.isEmpty {
                ContentUnavailableView("Nothing up next", systemImage: "list.bullet")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(entries) { entry in
                        DrivingShortcutRow(
                            title: MediaTitleFormatting.song(entry.track.title),
                            subtitle: MediaTitleFormatting.artist(entry.track.artist),
                            artworkURL: entry.track.artworkURL,
                            song: LibraryTrack(track: entry.track), showsSongActions: false
                        ) {
                            let upcoming =
                                player.queue.playingNext + player.queue.continuePlaying + player.queue.autoplay
                            guard upcoming.contains(where: { $0.id == entry.id }) else { return }
                            player.jump(to: entry.id)
                            back()
                        }
                    }
                }
            }
        }
    }
}

private struct DrivingShortcutPage<Content: View>: View {
    let title: String
    let back: @MainActor () -> Void
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 30

    var body: some View {
        VStack(spacing: 16) {
            header
            ScrollView {
                VStack(spacing: 16) {
                    content
                }
                .padding(.bottom, 20)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .phoneLandscapeReadingWidth()
        .background(Color.drivingBackground.ignoresSafeArea())
        .foregroundStyle(.white)
        .tint(SongbirdColor.accent)
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Text(title)
                .font(.system(size: titleSize, weight: .heavy))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
            Button(action: back) {
                Text("Back")
                    .font(.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .frame(minWidth: 44, minHeight: 48)
                    .background(Color(.tertiarySystemBackground), in: .capsule)
            }
            .buttonStyle(DrivingButtonStyle())
            .accessibilityLabel("Back to Driving Mode")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DrivingShuffleButton: View {
    let action: @MainActor () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "shuffle")
                    .font(.system(size: 22, weight: .semibold))
                    .accessibilityHidden(true)
                Text("Shuffle All")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.title3.weight(.heavy))
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 60)
            .foregroundStyle(isEnabled ? SongbirdColor.onAccent : SongbirdColor.accent.opacity(0.6))
            .background(isEnabled ? SongbirdColor.accent : SongbirdColor.accent.opacity(0.16), in: .capsule)
        }
        .buttonStyle(DrivingButtonStyle())
        .accessibilityLabel("Shuffle All")
    }
}

private struct DrivingShortcutRow: View {
    let title: String
    let subtitle: String
    let artworkURL: URL?
    var song: LibraryTrack? = nil
    var showsSongActions = true
    let action: @MainActor () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var subtitleSize: CGFloat = 16

    var body: some View {
        HStack(spacing: 0) {
            button
            if let song, showsSongActions {
                SongRowAccessories(itemId: song.id, song: song)
                SongRowMoreButton(song: song)
            }
        }
        .modifier(LovedSongMark(song: song))
    }

    private var artwork: some View {
        ArtworkImage(url: artworkURL, cornerRadius: SongbirdRadius.cover)
            .frame(width: 64, height: 64)
            .accessibilityHidden(true)
    }

    private var button: some View {
        Button(action: action) {
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(spacing: 16))
            layout {
                Group {
                    if let song {
                        artwork.songCoverDownloadBadge(itemId: song.id)
                    } else {
                        artwork
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(title)
                            .font(.title3.bold())
                        if let song {
                            SongTitleExplicitMark(itemId: song.id, isExplicit: song.isExplicit)
                        }
                    }
                    Text(SongRowFormatting.subtitle(subtitle, duration: song?.track.duration))
                        .font(.system(size: subtitleSize))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
            .contentShape(.rect)
            .overlay(alignment: .bottom) {
                Color(.separator)
                    .frame(height: 0.5)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(DrivingButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [
                String(localized: "Play \(title)"), song?.isExplicit == true ? String(localized: "Explicit") : nil,
                SongRowFormatting.subtitle(subtitle, duration: song?.track.duration),
            ].compactMap { $0 }.joined(separator: ", "))
    }
}

private struct DrivingShortcutError: View {
    let title: String
    let retry: @MainActor () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } actions: {
            Button(action: retry) {
                Text("Try Again")
                    .font(.body.bold())
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .frame(minWidth: 44, minHeight: 48)
                    .background(Color(.secondarySystemBackground), in: .capsule)
            }
            .buttonStyle(DrivingButtonStyle())
            .accessibilityLabel("Try loading again")
        }
    }
}

#if DEBUG
private struct DrivingShortcutPreview: View {
    let shortcut: DrivingShortcut
    private let tracks = [
        PlayableTrack(id: "two-moons", title: "Two Moons Over Ohio", artist: "Juno Reyes", duration: 224),
        PlayableTrack(id: "kindling", title: "Kindling", artist: "The Lantern Choir", duration: 238),
        PlayableTrack(id: "slow-weather", title: "Slow Weather", artist: "Marlowe Kane", duration: 177),
        PlayableTrack(id: "northern-lights", title: "Northern Lights", artist: "Ada Mirren", duration: 211),
    ]

    var body: some View {
        DrivingShortcutPage(title: title, back: {}) {
            if shortcut != .queue { DrivingShuffleButton(action: {}) }
            LazyVStack(spacing: 0) {
                if shortcut == .mixes {
                    DrivingShortcutRow(
                        title: String(localized: "Heavy Rotation"),
                        subtitle: String(localized: "Your most played, last 30 days"), artworkURL: nil, action: {})
                    DrivingShortcutRow(
                        title: String(localized: "Long Lost"),
                        subtitle: String(localized: "Favorites worth another listen"), artworkURL: nil, action: {})
                } else {
                    ForEach(tracks) { track in
                        DrivingShortcutRow(
                            title: MediaTitleFormatting.song(track.title),
                            subtitle: MediaTitleFormatting.artist(track.artist), artworkURL: track.artworkURL,
                            song: LibraryTrack(track: track, isFavorite: shortcut == .saved),
                            showsSongActions: shortcut != .queue, action: {}
                        )
                    }
                }
            }
        }
    }

    private var title: String {
        switch shortcut {
        case .saved: String(localized: "Favorites")
        case .mixes: String(localized: "Mixes")
        case .queue: String(localized: "Up next")
        }
    }
}

/// `fixture-loading`: the Favorites page while its songs load, for inspecting the loading cue without a server.
struct DebugDrivingLoadingScreen: View {
    var body: some View {
        DrivingShortcutPage(title: String(localized: "Favorites"), back: {}) {
            DrivingShuffleButton(action: {})
                .disabled(true)
            LoadingDots()
                .frame(maxWidth: .infinity, minHeight: 84)
                .accessibilityLabel("Loading favorites")
        }
    }
}

#Preview("Favorites · Loading") {
    DebugDrivingLoadingScreen()
}

#Preview("Favorites") {
    SongRowsPreview { DrivingShortcutPreview(shortcut: .saved) }
}

#Preview("Mixes") {
    SongRowsPreview { DrivingShortcutPreview(shortcut: .mixes) }
}

#Preview("Up next") {
    SongRowsPreview { DrivingShortcutPreview(shortcut: .queue) }
}

#Preview("Favorites · Large text") {
    SongRowsPreview { DrivingShortcutPreview(shortcut: .saved) }
        .dynamicTypeSize(.accessibility5)
}
#endif

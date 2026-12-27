import DesignSystem
import PlaybackEngine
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
    let library: DrivingLibrary
    let back: @MainActor () -> Void

    var body: some View {
        switch shortcut {
        case .saved: DrivingSavedPage(library: library, back: back)
        case .mixes: DrivingMixesPage(library: library, back: back)
        case .queue: DrivingQueuePage(back: back)
        }
    }
}

private struct DrivingSavedPage: View {
    let library: DrivingLibrary
    let back: @MainActor () -> Void
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?

    var body: some View {
        let songs = songs

        DrivingShortcutPage(title: String(localized: "Favorites"), back: back) {
            DrivingShuffleButton { play(shuffle: true) }
                .disabled(songs.isEmpty)
            if !songs.isEmpty {
                LazyVStack(spacing: 0) {
                    ForEach(songs) { song in
                        DrivingShortcutRow(
                            title: MediaTitleFormatting.song(song.track.title),
                            subtitle: MediaTitleFormatting.artist(song.track.artist),
                            artworkURL: song.track.artworkURL, song: song,
                            // Its pages would open on the player, behind this one, and only show once this closed.
                            showsSongActions: false
                        ) {
                            play(startingAt: song.id)
                        }
                    }
                }
            } else {
                switch library.favorites.phase {
                case .reading: EmptyView()
                case .loading: DrivingLoadingDots(label: String(localized: "Loading favorites"))
                case .failed:
                    DrivingShortcutError(title: String(localized: "Couldn't load favorites")) {
                        library.refreshFavorites(accounts.currentMusicConnection)
                    }
                case .ready:
                    ContentUnavailableView(
                        OfflinePages.isOffline(accounts: accounts)
                            ? String(localized: "No favorites on this \(ThisDevice.name)")
                            : String(localized: "No favorites yet"), systemImage: "star")
                }
            }
        }
        .onAppear {
            if library.favorites.isOld { library.refreshFavorites(accounts.currentMusicConnection) }
        }
    }

    /// Without those whose star was taken away since the list was read.
    private var songs: [LibraryTrack] {
        guard library.holds(accounts.currentLibrarySource) else { return [] }
        return library.favorites.items.filter { factsStore?.isFavorite(for: $0.id) != false }
    }

    private func play(startingAt songID: String? = nil, shuffle: Bool = false) {
        let tracks = songs.map(\.track)
        let index = songID.flatMap { id in tracks.firstIndex { $0.id == id } }
        guard !tracks.isEmpty, songID == nil || index != nil else { return }
        player.play(
            tracks, startingAt: index, context: .init(kind: .songs, title: String(localized: "Favorites")),
            shuffle: shuffle)
        back()
    }
}

private struct DrivingMixesPage: View {
    let library: DrivingLibrary
    let back: @MainActor () -> Void
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    /// The mix whose songs are on their way, or all of them.
    @State private var loading: Loading?
    @State private var failed: Loading?
    @State private var loadTask: Task<Void, Never>?

    private enum Loading: Equatable {
        case mix(String)
        case all
    }

    var body: some View {
        let mixes = library.holds(accounts.currentLibrarySource) ? library.mixes.items : []

        DrivingShortcutPage(title: String(localized: "Mixes"), back: back) {
            DrivingShuffleButton(isLoading: loading == .all) { shuffleAll(mixes) }
                .disabled(mixes.isEmpty)
            if !mixes.isEmpty {
                LazyVStack(spacing: 0) {
                    ForEach(mixes) { mix in
                        DrivingShortcutRow(
                            title: mix.title,
                            subtitle: failed == .mix(mix.id)
                                ? String(localized: "Couldn't load. Tap to try again.") : mix.reason,
                            artworkURL: mix.artworkURL, isLoading: loading == .mix(mix.id)
                        ) {
                            play(mix)
                        }
                    }
                }
            } else {
                switch library.mixes.phase {
                case .reading: EmptyView()
                case .loading: DrivingLoadingDots(label: String(localized: "Loading mixes"))
                case .failed:
                    DrivingShortcutError(title: String(localized: "Couldn't load mixes")) {
                        library.refreshMixes(accounts.currentMusicConnection, accounts.drivingService)
                    }
                case .ready:
                    ContentUnavailableView(
                        OfflinePages.isOffline(accounts: accounts)
                            ? String(localized: "No mixes on this \(ThisDevice.name)")
                            : String(localized: "No mixes yet"),
                        systemImage: "sparkles")
                }
            }
        }
        .onAppear {
            guard library.mixes.isOld else { return }
            library.refreshMixes(accounts.currentMusicConnection, accounts.drivingService)
        }
        .onDisappear { loadTask?.cancel() }
    }

    private func play(_ mix: DrivingMix) {
        let source = accounts.currentLibrarySource
        let service = accounts.drivingService
        start(.mix(mix.id)) {
            let mix = try await DrivingLibrary.songs(of: mix, accountID: source.accountID, service: service)
            return (mix.tracks, QueueContext(kind: .mix, id: mix.id, title: mix.title), false)
        }
    }

    private func shuffleAll(_ mixes: [DrivingMix]) {
        let source = accounts.currentLibrarySource
        let service = accounts.drivingService
        start(.all) {
            let tracks = await DrivingLibrary.allSongs(of: mixes, accountID: source.accountID, service: service)
            return (tracks, QueueContext(kind: .mix, title: String(localized: "Mixes")), true)
        }
    }

    /// The tap made last is the one that plays.
    private func start(
        _ what: Loading, songs: @escaping @MainActor () async throws -> ([PlayableTrack], QueueContext, shuffle: Bool)
    ) {
        let source = accounts.currentLibrarySource
        loadTask?.cancel()
        loading = what
        failed = nil
        loadTask = Task {
            let answer = try? await songs()
            guard !Task.isCancelled, accounts.currentLibrarySource.library == source.library else { return }
            loading = nil
            guard let (tracks, context, shuffle) = answer, !tracks.isEmpty else {
                failed = what
                return
            }
            player.play(tracks, context: context, shuffle: shuffle)
            back()
        }
    }
}

private struct DrivingLoadingDots: View {
    let label: String

    var body: some View {
        LoadingDots()
            .frame(maxWidth: .infinity, minHeight: 84)
            .accessibilityLabel(label)
    }
}

private struct DrivingQueuePage: View {
    let back: @MainActor () -> Void
    @Environment(PlayerController.self) private var player

    var body: some View {
        let entries = player.queue.playingNext + player.queue.continuePlaying + player.queue.autoplay

        DrivingShortcutPage(title: String(localized: "Up Next"), back: back) {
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
    @Environment(\.drivingColors) private var colors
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
        .background { DrivingBackdrop() }
        .foregroundStyle(.white)
        .tint(colors.bright)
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
            Button(action: back) { DrivingPillLabel(title: "Back") }
                .buttonStyle(DrivingButtonStyle())
                .accessibilityLabel("Back to Driving Mode")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DrivingShuffleButton: View {
    var isLoading = false
    let action: @MainActor () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.drivingColors) private var colors

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "shuffle")
                    .font(.system(size: 22, weight: .semibold))
                    .opacity(isLoading ? 0 : 1)
                    .overlay { if isLoading { ProgressView().tint(colors.onBright) } }
                    .accessibilityHidden(true)
                Text("Shuffle All")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.title3.weight(.heavy))
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 60)
            .foregroundStyle(isEnabled ? colors.onBright : colors.bright.opacity(0.6))
            .background(isEnabled ? colors.bright : colors.bright.opacity(0.16), in: .capsule)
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
    var isLoading = false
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
            .overlay {
                if isLoading {
                    ZStack {
                        Color.black.opacity(0.55).clipShape(.rect(cornerRadius: SongbirdRadius.cover))
                        ProgressView().tint(.white)
                    }
                }
            }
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
        .accessibilityAddTraits(.isButton)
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
        case .queue: String(localized: "Up Next")
        }
    }
}

/// `fixture-loading`: the Favorites page while its songs load, for inspecting the loading cue without a server.
struct DebugDrivingListScreen: View {
    let cover: URL?

    var body: some View {
        DrivingShortcutPage(title: String(localized: "Favorites"), back: {}) {
            DrivingShuffleButton {}
            LazyVStack(spacing: 0) {
                ForEach(["Northern Lights", "Ember Season", "Paper Moons", "Cartographer"], id: \.self) { title in
                    DrivingShortcutRow(title: title, subtitle: "Juno Reyes", artworkURL: cover) {}
                }
            }
        }
    }
}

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

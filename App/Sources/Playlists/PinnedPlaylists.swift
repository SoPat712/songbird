import DesignSystem
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

/// The listener's pinned playlists, in their order. Synced through
/// Jellyfin's per-user display preferences and cached on the device.
@MainActor
@Observable
final class PinnedPlaylists {
    private let store = PlaylistPinStore()
    private var accounts: AccountManager?

    /// The pins that show, in order: at most six, playlists and the favorite songs.
    var pins: [PlaylistPin] {
        #if DEBUG
        if let debugPins = Self.debugPins { return debugPins }
        #endif
        return accounts?.musicFeatures.showsPlaylistPins == false ? [] : store.pins
    }

    #if DEBUG
    /// `-SongbirdDebugPins <n>`: n made-up pins, the favorite songs first, to see the grid on an account that has
    /// pinned nothing. A pin asked for while six show is answered as a seventh.
    private static let debugPins: [PlaylistPin]? = {
        let count = UserDefaults.standard.integer(forKey: "SongbirdDebugPins")
        guard count > 0 else { return nil }
        let names = [
            "Night Drives", "Sunday Morning", "Songs for Long Evenings by the Lake", "Calm Evenings", "Gym",
        ]
        let playlists = names.prefix(max(0, count - 1)).enumerated().map { index, name in
            PlaylistPin.playlist(PlaylistSummary(id: "debug-pin-\(index)", name: name, songCount: 18, duration: 4_260))
        }
        return [.favorites] + playlists
    }()
    #endif
    /// The pinned playlists alone, for the places that list playlists (the sidebar, the Watch, CarPlay, widgets).
    var playlists: [PlaylistSummary] {
        accounts?.musicFeatures.showsPlaylistPins == false ? [] : store.playlists
    }
    var errorMessage: String? { store.errorMessage }
    /// The rows under Pinned in the iPad's sidebar. Made-up pins are listed there alone: the Watch and the widgets
    /// keep what they are given.
    var sidebarPlaylists: [PlaylistSummary] {
        #if DEBUG
        if let debugPins = Self.debugPins {
            return debugPins.compactMap { if case .playlist(let playlist) = $0 { playlist } else { nil } }
        }
        #endif
        return playlists
    }
    /// The pinned playlists' covers for the iPad's sidebar, which takes only a finished picture for a row's icon.
    private(set) var sidebarCovers: [String: UIImage] = [:]
    /// The list where pins are reordered and removed is on screen. Shown from the root of the app, so any pin's
    /// menu can open it.
    var showsEditor = false
    /// A seventh pin was asked for; the root of the app says six is the limit.
    var showsLimit = false

    func isPinned(_ playlistId: String) -> Bool {
        playlists.contains { $0.id == playlistId }
    }

    var isFavoritesPinned: Bool { pins.contains(.favorites) }

    /// Points the store at the current account; MainView calls this, then `refresh()`, on account changes.
    func use(_ accounts: AccountManager) {
        // This account-lifetime hook also keeps screen caches observing sign-out between visits.
        AccountResponseCache.shared.track(accounts)
        self.accounts = accounts
        store.use(
            accountID: accounts.currentAccountId,
            library: accounts.musicFeatures.showsPlaylistPins ? accounts.currentMusicConnection?.musicLibrary : nil
        )
    }

    func pin(_ playlist: PlaylistSummary) {
        guard accounts?.musicFeatures.showsPlaylistPins != false else { return }
        // Pinning a playlist hidden from Library, such as one found in Search, brings it back.
        if let accounts, let accountID = accounts.currentAccountId {
            accounts.hiddenPlaylists.unhide(playlist.id, for: accountID)
        }
        if let accounts { use(accounts) }
        #if DEBUG
        if let debugPins = Self.debugPins, debugPins.count >= PlaylistPinStore.limit {
            showsLimit = true
            return
        }
        #endif
        if !store.pin(playlist) { showsLimit = true }
    }

    func pinFavorites() {
        guard accounts?.musicFeatures.showsPlaylistPins != false else { return }
        if let accounts { use(accounts) }
        if !store.pinFavorites() { showsLimit = true }
    }

    func unpinFavorites() { unpin(PlaylistPinStore.favoritesID) }

    func unpin(_ playlistId: String) {
        if let accounts { use(accounts) }
        store.unpin(playlistId)
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        store.move(fromOffsets: source, toOffset: destination)
    }

    /// Reloads pins for the current account (call on appear and after an account switch).
    func refresh() async {
        if let accounts { use(accounts) }
        guard accounts?.musicFeatures.showsPlaylistPins != false else { return }
        await store.refresh()
    }

    func flush() async { await store.flush() }

    /// All in one step, so the sidebar draws its rows once. A cover that didn't come, on a line that dropped, is asked
    /// for a few times more.
    func loadSidebarCovers(scale: CGFloat) async {
        var covers: [String: UIImage] = [:]
        for wait in [5, 20, 80, 300, nil] {
            var isMissingOne = false
            for playlist in playlists where covers[playlist.id] == nil {
                guard let url = playlist.artworkURL else { continue }
                guard
                    let cover = try? await ArtworkPipeline.shared.decodedImage(
                        for: url, pixelSize: Int(Self.sidebarCoverSide * scale))
                else {
                    isMissingOne = true
                    continue
                }
                covers[playlist.id] = Self.sidebarCover(cover, scale: scale)
            }
            guard !Task.isCancelled else { return }
            if sidebarCovers != covers { sidebarCovers = covers }
            guard isMissingOne, let wait else { return }
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
        }
    }

    private static let sidebarCoverSide: CGFloat = 28

    /// Square and with a cover's rounded corners: the sidebar can't clip an icon itself.
    private static func sidebarCover(_ cover: CGImage, scale: CGFloat) -> UIImage {
        let square = CGRect(x: 0, y: 0, width: sidebarCoverSide, height: sidebarCoverSide)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(bounds: square, format: format).image { _ in
            UIBezierPath(roundedRect: square, cornerRadius: SongbirdRadius.chip).addClip()
            let width = CGFloat(cover.width)
            let height = CGFloat(cover.height)
            let fill = max(square.width / max(1, width), square.height / max(1, height))
            UIImage(cgImage: cover).draw(
                in: CGRect(
                    x: square.midX - width * fill / 2, y: square.midY - height * fill / 2,
                    width: width * fill, height: height * fill))
        }.withRenderingMode(.alwaysOriginal)
    }
}

/// The pins at the top of Library and of the Playlists page: covers three across with their names under them, no
/// title and nothing to scroll sideways. Six at most, so two rows.
struct PinnedPlaylistsGrid: View {
    @Environment(PinnedPlaylists.self) private var pins

    var body: some View {
        if !pins.pins.isEmpty {
            PinnedGridContent(pins: pins.pins)
        }
    }
}

struct PinnedGridContent: View {
    let pins: [PlaylistPin]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.usesWideContent) private var usesWideContent
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin

    private var columns: [GridItem] {
        if let widePage, !dynamicTypeSize.isAccessibilitySize {
            // All six in one row where each stays large enough to tell, ending where the list under them does.
            let count = WidePage.cardCount(in: widePage.contentWidth, narrowest: 100, spacing: 14)
            return Array(
                repeating: GridItem(.flexible(), spacing: 14, alignment: .top),
                count: min(PlaylistPinStore.limit, count))
        }
        if usesWideContent {
            return [
                GridItem(
                    .adaptive(
                        minimum: dynamicTypeSize.isAccessibilitySize ? 200 : 130,
                        maximum: dynamicTypeSize.isAccessibilitySize ? 280 : 170), spacing: 14, alignment: .top)
            ]
        }
        return Array(
            repeating: GridItem(.flexible(), spacing: 14, alignment: .top),
            count: dynamicTypeSize.isAccessibilitySize ? 2 : 3)
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
            ForEach(pins.prefix(PlaylistPinStore.limit)) { pin in
                switch pin {
                case .favorites: PinnedFavoritesTile()
                case .playlist(let playlist): PinnedPlaylistTile(playlist: playlist)
                case .album, .artist: EmptyView()
                }
            }
        }
        .padding(.horizontal, pageMargin)
    }
}

/// A pin's cover with its name centred under it.
private struct PinnedTileLabel<Cover: View>: View {
    let name: String
    @ViewBuilder let cover: Cover
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 6) {
            cover
                .aspectRatio(1, contentMode: .fit)
                .shadow(color: .black.opacity(0.1), radius: 6, y: 3)
                .accessibilityHidden(true)
            Text(name)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
        }
        .contentShape(.rect)
    }
}

private struct PinnedPlaylistTile: View {
    let playlist: PlaylistSummary
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.onPhoneIndex) private var onPhone

    var body: some View {
        NavigationLink(value: AnyHashable(playlist)) {
            PinnedTileLabel(name: playlist.name) {
                PlaylistMosaic(urls: [playlist.artworkURL].compactMap { $0 })
                    .clipShape(.rect(cornerRadius: SongbirdRadius.cover))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(playlist.name), \(PlaylistFormatting.songs(playlist.songCount))")
        .hoverEffect(.lift, isEnabled: usesTabletLayout)
        .playlistContextMenu(playlist)
        // Offline, a pinned playlist that wasn't downloaded keeps its cover, greyed; it opens, and its menu is off.
        .offlineDimmed(onPhone.map { !$0.holds(playlistID: playlist.id) } ?? false, opening: AnyHashable(playlist))
    }
}

/// The favorite songs as a pin: a star where a playlist has its cover.
private struct PinnedFavoritesTile: View {
    @Environment(PinnedPlaylists.self) private var pins
    @Environment(\.usesTabletLayout) private var usesTabletLayout

    var body: some View {
        NavigationLink {
            // Pushed as a view and not by value, so it doesn't pass through `browseDestinations`.
            SavedItemsView(songsOnly: true).measuresPushedPage()
        } label: {
            PinnedTileLabel(name: String(localized: "Favorites")) {
                RoundedRectangle(cornerRadius: SongbirdRadius.cover)
                    .fill(Color(.secondarySystemBackground))
                    .overlay {
                        GeometryReader { proxy in
                            Image(systemName: "star.fill")
                                .font(.system(size: proxy.size.width * 0.46))
                                .foregroundStyle(SongbirdColor.accent)
                                .frame(width: proxy.size.width, height: proxy.size.height)
                        }
                    }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Favorites")
        .hoverEffect(.lift, isEnabled: usesTabletLayout)
        .contentShape(.contextMenuPreview, .rect(cornerRadius: SongbirdRadius.cover))
        .contextMenu {
            Button("Unpin", systemImage: "pin.slash") { pins.unpinFavorites() }
            Button("Edit Pins", systemImage: "arrow.up.arrow.down") { pins.showsEditor = true }
        }
    }
}

struct PinnedPlaylistsEditor: View {
    @Environment(PinnedPlaylists.self) private var pins
    @Environment(AccountManager.self) private var accounts
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(pins.pins) { pin in
                    switch pin {
                    case .favorites:
                        HStack(spacing: 12) {
                            Image(systemName: "star.fill")
                                .font(.title3)
                                .foregroundStyle(SongbirdColor.accent)
                                .frame(width: 48, height: 48)
                                .background(
                                    Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.cover)
                                )
                                .accessibilityHidden(true)
                            Text("Favorites")
                        }
                    case .playlist(let playlist):
                        PlaylistSummaryRow(
                            summary: playlist, subtitle: PlaylistFormatting.songs(playlist.songCount),
                            showsChevron: false
                        )
                        .accessibilityLabel("\(playlist.name), \(PlaylistFormatting.songs(playlist.songCount))")
                    case .album, .artist: EmptyView()
                    }
                }
                .onMove(perform: pins.move)
                .onDelete { offsets in
                    let ids = offsets.compactMap { pins.pins.indices.contains($0) ? pins.pins[$0].id : nil }
                    for id in ids { pins.unpin(id) }
                }
            }
            .environment(\.editMode, .constant(.active))
            .reportsSheetHeight()
            .navigationTitle("Pins")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .toolbar {
                // Every change here is kept as it is made, so there is nothing to cancel: one ✕ closes the sheet.
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        Task { await pins.flush() }
                        dismiss()
                    }
                    .tint(.primary)
                    .accessibilityLabel("Done editing pinned playlists")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let message = pins.errorMessage {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding()
                }
            }
        }
        .tint(SongbirdColor.accent)
        .padSheetShape(.fitted(about: 460))
        .onChange(of: accounts.currentAccountId) { dismiss() }
        .onDisappear { Task { await pins.flush() } }
    }
}

/// The two things any pin's menu can bring up, shown once from the root of the app: the list where pins are
/// reordered and removed, and the note that six is the limit.
struct PinPrompts: ViewModifier {
    @Bindable var pins: PinnedPlaylists
    @Environment(\.isPadDevice) private var isPadDevice
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $pins.showsEditor) {
                PinnedPlaylistsEditor()
            }
            .alert("You can pin six", isPresented: $pins.showsLimit) {
                Button("Edit Pins") { pins.showsEditor = true }
                Button("OK", role: .cancel) {}
            } message: {
                Text("Unpin one first.")
            }
            .task(id: isPadDevice ? pins.playlists.map(\.artworkURL) : []) {
                if isPadDevice { await pins.loadSidebarCovers(scale: displayScale) }
            }
    }
}

#Preview("Pins") {
    PinnedGridContent(pins: [
        .favorites,
        .playlist(PlaylistSummary(id: "night-drives", name: "Night Drives", songCount: 32, duration: 7_440)),
        .playlist(PlaylistSummary(id: "sunday-morning", name: "Sunday Morning", songCount: 18, duration: 4_260)),
        .playlist(PlaylistSummary(id: "heavy-rotation", name: "Heavy Rotation", songCount: 50, duration: 11_520)),
    ])
    .environment(PinnedPlaylists())
}

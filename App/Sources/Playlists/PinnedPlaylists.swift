import DesignSystem
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

/// The listener's pins, in their order: playlists, albums, artists and the favorite songs. Synced through
/// Jellyfin's per-user display preferences and cached on the device.
@MainActor
@Observable
final class PinnedPlaylists {
    private let store = PlaylistPinStore()
    private var accounts: AccountManager?

    /// The pins that show, in order: at most six of all kinds.
    var pins: [PlaylistPin] {
        #if DEBUG
        if let debugPins = Self.debugPins { return debugPins }
        #endif
        return accounts?.musicFeatures.showsPlaylistPins == false ? [] : store.pins
    }

    #if DEBUG
    /// `-SongbirdDebugPins <n>`: n made-up pins of every kind, the favorite songs first, to see the grid on an account
    /// that has pinned nothing. A pin asked for while six show is answered as a seventh.
    private static let debugPins: [PlaylistPin]? = {
        let isFixture = UITestSupport.route?.name == "fixture-library"
        let count = isFixture ? madeUp.count : UserDefaults.standard.integer(forKey: "SongbirdDebugPins")
        guard count > 0 else { return nil }
        return Array(madeUp.prefix(count))
    }()
    static let madeUp: [PlaylistPin] = [
        .favorites,
        .playlist(
            PlaylistSummary(
                id: "debug-pin-0", name: "Night Drives", songCount: 18, duration: 4_260,
                artworkURL: SampleCovers.url("Night Drives"))),
        .album(
            AlbumSummary(
                id: "debug-pin-1", title: "Half Moon Bay", artist: "The Tidelines",
                artworkURL: SampleCovers.url("Half Moon Bay"))),
        .artist(ArtistSummary(id: "debug-pin-2", name: "Juno Reyes", artworkURL: SampleCovers.url("Juno Reyes"))),
        .playlist(
            PlaylistSummary(
                id: "debug-pin-3", name: "Songs for Long Evenings by the Lake", songCount: 1, duration: 240)),
        .artist(ArtistSummary(id: "debug-pin-4", name: "The Paper Lantern Orchestra")),
    ]
    #endif
    /// The pinned playlists alone, for the places that list playlists (the Watch, CarPlay, widgets).
    var playlists: [PlaylistSummary] {
        accounts?.musicFeatures.showsPlaylistPins == false ? [] : store.playlists
    }
    var errorMessage: String? { store.errorMessage }
    /// The rows under Pinned in the iPad's sidebar.
    var sidebarPlaylists: [PlaylistSummary] {
        pins.compactMap { if case .playlist(let playlist) = $0 { playlist } else { nil } }
    }
    /// The rows under Pinned in the iPad's sidebar: every pin but the favorite songs, which have a row of their own.
    var sidebarPins: [PlaylistPin] { pins.filter { $0 != .favorites } }
    /// The pins' covers for the iPad's sidebar by pin, which takes only a finished picture for a row's icon.
    private(set) var sidebarCovers: [String: UIImage] = [:]
    /// The list where pins are reordered and removed is on screen. Shown from the root of the app, so any pin's
    /// menu can open it.
    var showsEditor = false
    /// A seventh pin was asked for; the root of the app says six is the limit.
    var showsLimit = false

    func isPinned(_ id: String) -> Bool { pins.contains { $0.id == id } }

    var isFavoritesPinned: Bool { isPinned(PlaylistPinStore.favoritesID) }

    func pinFavorites() { pin(.favorites) }

    func unpinFavorites() { unpin(PlaylistPinStore.favoritesID) }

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

    func pin(_ pin: PlaylistPin) {
        guard accounts?.musicFeatures.showsPlaylistPins != false else { return }
        // Pinning a playlist hidden from Library, such as one found in Search, brings it back.
        if case .playlist(let playlist) = pin, let accounts, let accountID = accounts.currentAccountId {
            accounts.hiddenPlaylists.unhide(playlist.id, for: accountID)
        }
        if let accounts { use(accounts) }
        #if DEBUG
        if let debugPins = Self.debugPins, debugPins.count >= PlaylistPinStore.limit {
            showsLimit = true
            return
        }
        #endif
        if !store.pin(pin) { showsLimit = true }
    }

    func pin(_ playlist: PlaylistSummary) { pin(.playlist(playlist)) }

    func unpin(_ id: String) {
        if let accounts { use(accounts) }
        store.unpin(id)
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
            for pin in sidebarPins where covers[pin.id] == nil {
                guard let url = pin.artworkURL else { continue }
                guard
                    let cover = try? await ArtworkPipeline.shared.decodedImage(
                        for: url, pixelSize: Int(Self.sidebarCoverSide * scale))
                else {
                    isMissingOne = true
                    continue
                }
                covers[pin.id] = Self.sidebarCover(cover, isRound: pin.isRound, scale: scale)
            }
            guard !Task.isCancelled else { return }
            if sidebarCovers != covers { sidebarCovers = covers }
            guard isMissingOne, let wait else { return }
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
        }
    }

    private static let sidebarCoverSide: CGFloat = 28

    /// Square with a cover's rounded corners, or an artist's circle: the sidebar can't clip an icon itself.
    private static func sidebarCover(_ cover: CGImage, isRound: Bool, scale: CGFloat) -> UIImage {
        let square = CGRect(x: 0, y: 0, width: sidebarCoverSide, height: sidebarCoverSide)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(bounds: square, format: format).image { _ in
            UIBezierPath(roundedRect: square, cornerRadius: isRound ? sidebarCoverSide / 2 : SongbirdRadius.chip)
                .addClip()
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

/// The sheet where pins are arranged and removed, and where a tap on one is made to open or to play it.
struct PinnedPlaylistsEditor: View {
    @Environment(PinnedPlaylists.self) private var pins
    @Environment(AccountManager.self) private var accounts
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PinTap.key) private var tap = PinTap.open

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(pins.pins) { pin in
                        OpeningRowLabel(title: pin.title, subtitle: pin.subtitle, isRound: pin.isRound) {
                            PinCover(pin: pin)
                        } trailing: {
                            EmptyView()
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(pin.spokenName)
                    }
                    .onMove(perform: pins.move)
                    .onDelete { offsets in
                        let ids = offsets.compactMap { pins.pins.indices.contains($0) ? pins.pins[$0].id : nil }
                        for id in ids { pins.unpin(id) }
                    }
                }
                Section {
                    Picker("When you tap a pin", selection: $tap) {
                        ForEach(PinTap.allCases, id: \.self) { Text($0.title) }
                    }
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
                    .accessibilityLabel("Done editing pins")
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
            .task(id: isPadDevice ? pins.sidebarPins.map(\.artworkURL) : []) {
                if isPadDevice { await pins.loadSidebarCovers(scale: displayScale) }
            }
    }
}

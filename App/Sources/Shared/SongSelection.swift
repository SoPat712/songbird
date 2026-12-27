import DesignSystem
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

extension View {
    /// Lets this page's song rows be picked together, with the actions for the picks along the bottom while selecting.
    /// `songs` are the page's songs in its order.
    func songSelectionHost(_ selection: SongSelection, songs: [LibraryTrack]) -> some View {
        modifier(SongSelectionHost(selection: selection, songs: songs))
    }
}

private struct SongSelectionHost: ViewModifier {
    let selection: SongSelection
    let songs: [LibraryTrack]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .environment(\.songSelection, selection)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if selection.isSelecting {
                    SongSelectionBar(selection: selection)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: selection.isSelecting)
            .onAppear { selection.pageSongs = songs }
            .onChange(of: songs.map(\.id)) { selection.pageSongs = songs }
            // Picks belong to one visit of the page.
            .onDisappear { selection.end() }
    }
}

extension EnvironmentValues {
    /// How far a selecting row's check circle pushed the row in. A favorite star drawn in the margin to the row's
    /// left moves out by as much, so it stays left of the circle instead of landing between the circle and the cover.
    @Entry var songSelectionLead: CGFloat = 0
}

/// A song row while its page is selecting: a check circle before it, and a tap anywhere on it picks or unpicks it.
/// The row's own buttons (play, its menu) wait until selecting ends.
struct SelectableSongRow<Content: View>: View {
    let content: Content
    let song: LibraryTrack
    let selection: SongSelection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title3) private var circleWidth = 24
    private let spacing: CGFloat = 12

    var body: some View {
        let isPicked = selection.isPicked(song.id)
        HStack(spacing: spacing) {
            Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isPicked ? SongbirdColor.accent : Color.secondary)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .frame(width: circleWidth)
                .accessibilityHidden(true)
            content
                .environment(\.songSelectionLead, circleWidth + spacing)
                .allowsHitTesting(false)
        }
        .contentShape(.rect)
        .onTapGesture { selection.toggle(song) }
        .sensoryFeedback(.selection, trigger: isPicked)
        .accessibilityElement(children: .combine)
        // Said outright: the merged row would take its first button's action, and play the song instead.
        .accessibilityAction { selection.toggle(song) }
        .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(isPicked ? "Removes it from the selection" : "Adds it to the selection")
    }
}

/// What can be done with the picked songs, along the bottom of the page while selecting.
private struct SongSelectionBar: View {
    let selection: SongSelection
    @Environment(PlayerController.self) private var player
    @Environment(AccountManager.self) private var accounts
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var addsToPlaylist: [LibraryTrack]?
    @State private var showsFavoriteError = false
    @State private var confirmation: AttributedString?

    var body: some View {
        let songs = selection.songs
        VStack(spacing: 10) {
            HStack {
                Button(selection.allArePicked ? String(localized: "Deselect All") : String(localized: "Select All")) {
                    selection.toggleAll()
                }
                .disabled(selection.pageSongs.isEmpty)
                Spacer()
                Text(confirmation ?? AttributedString(localized: "^[\(songs.count) song](inflect: true) selected"))
                    .font(.subheadline.weight(.semibold))
                    .contentTransition(.opacity)
                    .accessibilityAddTraits(.updatesFrequently)
                Spacer()
                Button("Done") { selection.end() }
                    .fontWeight(.semibold)
            }
            .font(.subheadline)
            .tint(SongbirdColor.accent)
            HStack(spacing: 6) {
                action(String(localized: "Play"), systemImage: "play.fill", songs: songs) { songs in
                    guard let tracks = playable(songs) else { return }
                    player.play(
                        tracks, startingAt: 0,
                        context: QueueContext(kind: .songs, title: String(localized: "Selected songs")))
                    selection.end()
                }
                action(
                    String(localized: "Play Last"), systemImage: "text.line.last.and.arrowtriangle.forward",
                    songs: songs
                ) { songs in
                    guard let tracks = playable(songs) else { return }
                    player.playLast(tracks)
                    confirm(AttributedString(localized: "Added to Queue"))
                }
                if accounts.musicFeatures.showsPlaylistEditing {
                    action(String(localized: "Playlist"), systemImage: "text.badge.plus", songs: songs) { songs in
                        addsToPlaylist = songs
                    }
                    // A playlist is changed on the server, as in a song's menu.
                    .disabled(OfflinePages.isOffline(accounts: accounts))
                }
                action(String(localized: "Favorite"), systemImage: "star", songs: songs) { songs in
                    favorite(songs)
                }
                action(String(localized: "Download"), systemImage: "arrow.down.circle", songs: songs) { songs in
                    download(songs)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: SongbirdRadius.cardLarge))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .sheet(isPresented: Binding(get: { addsToPlaylist != nil }, set: { if !$0 { addsToPlaylist = nil } })) {
            AddToPlaylistSheet(songs: addsToPlaylist ?? [])
        }
        .alert("Couldn't save favorites", isPresented: $showsFavoriteError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Some of the songs weren't saved. Try again.")
        }
        .task(id: confirmation) {
            guard confirmation != nil else { return }
            // The next confirmation cancels this one's time, and must not go with it.
            guard (try? await Task.sleep(for: .seconds(2))) != nil, !Task.isCancelled else { return }
            confirmation = nil
        }
    }

    private func action(
        _ title: String, systemImage: String, songs: [LibraryTrack],
        perform: @escaping @MainActor ([LibraryTrack]) -> Void
    ) -> some View {
        Button {
            perform(songs)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.body.weight(.semibold))
                    .frame(height: 22)
                // Five words side by side lose their ends at accessibility sizes: there the symbols stand alone,
                // and holding one shows its name large.
                if !dynamicTypeSize.isAccessibilitySize {
                    Text(title)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityShowsLargeContentViewer {
            Label(title, systemImage: systemImage)
        }
        .foregroundStyle(songs.isEmpty ? Color.secondary : SongbirdColor.accent)
        .disabled(songs.isEmpty)
    }

    /// The picked songs that can play: offline only those on this iPhone. Nil, saying so, when none can.
    private func playable(_ songs: [LibraryTrack]) -> [PlayableTrack]? {
        let tracks = songs.map(\.track)
        guard OfflinePages.isOffline(accounts: accounts) else { return tracks }
        if let here = OfflinePages.onPhone(tracks, startingAt: nil, accountID: accounts.currentAccountId) {
            return here.tracks
        }
        confirm(AttributedString(localized: "Not on this \(ThisDevice.name)"))
        return nil
    }

    private func confirm(_ words: AttributedString) {
        withAnimation(reduceMotion ? nil : SongbirdMotion.quick) { confirmation = words }
    }

    /// Every picked song becomes a favorite; ones that already are stay so. A server that can't be reached keeps the
    /// hearts on the phone and sends them later, as a single heart does.
    private func favorite(_ songs: [LibraryTrack]) {
        guard let accountId = accounts.currentAccountId else { return }
        let source = LibrarySourceID(accountID: accountId, musicConnection: accounts.currentMusicConnection)
        let toFavorite = songs.filter { factsStore?.isFavorite(for: $0.id) ?? $0.isFavorite == false }
        confirm(AttributedString(localized: "^[\(songs.count) song](inflect: true) favorited"))
        Task { @MainActor in
            var failed = false
            for song in toFavorite {
                guard accounts.currentAccountId == accountId else { return }
                do {
                    try await SongFavorites.setFavorite(
                        true, for: song.track, source: source, accounts: accounts, factsStore: factsStore)
                } catch {
                    failed = true
                }
            }
            if failed { showsFavoriteError = true }
        }
    }

    private func download(_ songs: [LibraryTrack]) {
        guard let accountId = accounts.currentAccountId else { return }
        let connection = accounts.currentMusicConnection
        confirm(AttributedString(localized: "Downloading ^[\(songs.count) song](inflect: true)"))
        Task { @MainActor in
            let downloads = DownloadManager.shared
            await downloads.activate(accountId: accountId, musicConnection: connection)
            guard accounts.currentAccountId == accountId, downloads.accountId == accountId else { return }
            await downloads.download(songs: songs.map(\.track))
        }
    }
}

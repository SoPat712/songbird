import Observation
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

extension View {
    /// The long-press menu every song row uses: a preview
    /// card, then Favorite, Add to Library, Play Next, Play Last, Add to Playlist…, Go to Artist, Go to Album, Start Radio and
    /// Song Details… and Share….
    /// `swipes` names the sides a swipe may open on this row (Settings › Swipe actions says what they hold). A list
    /// that already swipes one way (swipe to delete) leaves that side out; a card, or a row whose swipe is put on the
    /// whole row with `songSwipes`, passes none.
    /// `swipeGutter` is the width of the margin the row's favorite star stands in, when it stands outside the row:
    /// the swiped row's card reaches over it, so the star rides inside the card as in Apple Music.
    /// `moreInset`, when given, also puts the row's "…" menu over the `SongRowMoreSpace` the row keeps at its
    /// trailing edge, that far in from it, from this same menu instead of a second one.
    func songContextMenu(
        _ song: LibraryTrack, showsDownloadStatus: Bool = true, loadsFavorite: Bool = false,
        swipes: Set<SongSwipeSettings.Side> = [.leading, .trailing], swipeGutter: CGFloat = 0, moreInset: CGFloat? = nil
    ) -> some View {
        modifier(
            SongContextMenuModifier(
                song: song, showsDownloadStatus: showsDownloadStatus, loadsFavorite: loadsFavorite, swipes: swipes,
                swipeGutter: swipeGutter, moreInset: moreInset
            ))
    }

    /// The swipes alone, for a row whose long-press menu sits on its button and not on the whole row: this goes on
    /// the row, and the button's `songContextMenu` gets `swipes: []`, so the row slides as one piece. `isEnabled` is
    /// fixed for the row's life (it is false where the row has no accounts in its environment).
    @ViewBuilder
    func songSwipes(
        _ song: LibraryTrack, loadsFavorite: Bool = false, isEnabled: Bool = true, gutter: CGFloat = 0
    ) -> some View {
        if isEnabled {
            modifier(
                SongContextMenuModifier(
                    song: song, showsDownloadStatus: false, loadsFavorite: loadsFavorite, swipesOnly: true,
                    swipeGutter: gutter
                ))
        } else {
            self
        }
    }

    /// A whole library row from one menu: the long-press menu on the row's button (`self`), the "…" menu beside it,
    /// the favorite star in the `gutter` and the swipes on the whole row. Rows used to put three of these menus on
    /// each row (long press, "…", swipes), each with its own copy of the menu's state, alerts and sheet; building
    /// three copies for every row that came into view made scrolling a long list stutter.
    func songRowMenus(_ song: LibraryTrack, gutter: CGFloat) -> some View {
        modifier(
            SongContextMenuModifier(
                song: song, showsDownloadStatus: true, loadsFavorite: false, swipeGutter: gutter, isWholeRow: true))
    }

    /// Opens the song's actions from a persistent menu label, sharing the long-press behavior. `loadsFavorite` asks
    /// the server whether the song is a favorite when the row's song doesn't say (as the long-press menu does).
    func songMenu(_ song: LibraryTrack, loadsFavorite: Bool = false) -> some View {
        modifier(
            SongContextMenuModifier(
                song: song, showsDownloadStatus: false, loadsFavorite: loadsFavorite, presentsAsMenu: true))
    }
}

private struct SongContextMenuModifier: ViewModifier {
    let song: LibraryTrack
    let showsDownloadStatus: Bool
    let loadsFavorite: Bool
    var presentsAsMenu = false
    /// The sides a swipe may open on this row.
    var swipes: Set<SongSwipeSettings.Side> = [.leading, .trailing]
    /// Adds the swipes and nothing else: no menu, no row accessibility. See `songSwipes`.
    var swipesOnly = false
    /// The margin the row's star stands in, which the swiped row's card reaches over.
    var swipeGutter: CGFloat = 0
    /// The whole row: long-press menu, "…" menu, star and swipes from this one modifier. See `songRowMenus`.
    var isWholeRow = false
    /// Where the row's "…" menu goes over its `SongRowMoreSpace`, from the trailing edge. See `songContextMenu`.
    var moreInset: CGFloat?
    // Optional: previews give song rows accounts and a router but no player.
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(BrowseRouter.self) private var router: BrowseRouter?
    @State private var swipeSettings = SongSwipeSettingsStore.shared
    @Environment(\.heldMenusAreDark) private var heldMenusAreDark
    @Environment(AccountManager.self) private var accounts
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @State private var presentation: SongMenuPresentation?
    @State private var favoriteOverride: Bool?
    @State private var loadedFavorite: Bool?
    @State private var favoriteLoadFailed = false
    @State private var favoriteRequest: UUID?
    @State private var favoriteLoad: UUID?
    @State private var favoriteFeedback = false
    @State private var showsFavoriteError = false
    @State private var downloadError: String?
    @State private var showsDownloadError = false
    @State private var libraryFailure: LibraryAdditionFailure?
    @State private var isVisible = false
    @State private var downloadFeedbackGeneration = UUID()
    @State private var downloads = DownloadManager.shared
    @State private var cachedSongs = CachedSongsIndex.shared
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.songSelection) private var selection
    @Environment(\.songListIsEdited) private var songListIsEdited

    private var facts: ItemFacts? { factsStore?.facts(for: song.id) }
    private var isFavorite: Bool {
        favoriteOverride ?? factsStore?.isFavorite(for: song.id) ?? loadedFavorite ?? song.isFavorite
    }
    private var knowsFavorite: Bool {
        !loadsFavorite || loadedFavorite != nil || factsStore?.isFavorite(for: song.id) != nil
    }
    private var favoriteTitle: String {
        guard knowsFavorite else {
            return favoriteLoadFailed
                ? String(localized: "Favorite unavailable") : String(localized: "Loading favorite…")
        }
        return isFavorite ? String(localized: "Unfavorite") : String(localized: "Favorite")
    }
    private var isDownloaded: Bool {
        downloads.accountId == accounts.currentAccountId && downloads.isDownloaded(song.id)
    }
    /// Offline, only songs on this iPhone play: downloads and songs kept from listening.
    private var isUnavailable: Bool {
        downloads.accountId == accounts.currentAccountId && downloads.isOffline && !isDownloaded
            && !(cachedSongs.accountId == accounts.currentAccountId && cachedSongs.contains(song.id))
    }
    private var downloadStatus: String? {
        guard downloads.accountId == accounts.currentAccountId else { return nil }
        return SongDownloadFeedback.status(downloads.state(for: song.id), error: downloads.lastError)
    }

    private var currentSong: LibraryTrack {
        var current = song
        current.isFavorite = isFavorite
        return current
    }

    /// How far an add or request for this streaming song has got, for VoiceOver, whose actions offer only the
    /// action itself.
    private var libraryStatus: String? {
        guard
            LibraryAdditionPresentation.isAvailable(
                isAllstarr: accounts.currentMusicConnection?.isAllstarr == true,
                capabilities: accounts.currentCapabilities
            ), LibraryAdditionPresentation.isStreaming(song.id),
            let state = factsStore?.libraryState(for: song.id)
        else { return nil }
        return LibraryAdditionPresentation.libraryStatus(state)?.title
    }

    private var isPresenting: Bool {
        presentation != nil || showsFavoriteError || showsDownloadError || libraryFailure != nil
    }

    func body(content: Content) -> some View {
        menu(content: content)
            .accessibilityCustomContent(
                AccessibilityCustomContentKey("Download status"), swipesOnly ? nil : downloadStatus.map { Text($0) },
                importance: .high
            )
            .accessibilityCustomContent(
                AccessibilityCustomContentKey("Library"), swipesOnly ? nil : libraryStatus.map { Text($0) }
            )
            .sensoryFeedback(.selection, trigger: favoriteFeedback)
            .rarely(isPresenting) {
                $0
                    .sheet(item: $presentation) { destination in
                        switch destination {
                        case .playlist:
                            AddToPlaylistSheet(songs: [currentSong])
                        case .details:
                            SongDetailsSheet(song: currentSong, style: heldMenusAreDark ? .nowPlaying : .app)
                        case .playFrom:
                            AllstarrFixSheet(track: currentSong.track, destination: .playFrom)
                        case .wrongSong:
                            AllstarrFixSheet(track: currentSong.track, destination: .wrongSong)
                        case .wrongLyrics:
                            AllstarrFixSheet(track: currentSong.track, destination: .wrongLyrics)
                        case .report:
                            AllstarrFixSheet(track: currentSong.track, destination: .report)
                        case .lyricsPicture:
                            LyricsPictureSheet(song: currentSong)
                        }
                    }
                    .alert("Couldn't save favorite", isPresented: $showsFavoriteError) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text("Your change wasn't saved. Try again.")
                    }
                    .alert("Couldn't download song", isPresented: $showsDownloadError) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text(downloadError ?? String(localized: "Try downloading it again."))
                    }
                    .libraryFailureAlert($libraryFailure)
            }
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
            .onChange(of: song.id) {
                reset()
            }
            .onChange(of: accounts.currentAccountId) {
                reset()
            }
            .onChange(of: factsStore?.generation) {
                // A new address for the same account, as on leaving home Wi-Fi, too: an open sheet stays then.
                reset(closesSheets: false)
            }
            .onChange(of: song.isFavorite) {
                if favoriteRequest == nil { favoriteOverride = nil }
            }
            .onChange(of: facts?.saved) {
                if favoriteRequest == nil, favoriteOverride == facts?.saved { favoriteOverride = nil }
            }
            .task(
                id: SongMenuFactsRequest(
                    itemId: song.id, generation: factsStore?.generation, voiceOver: voiceOverEnabled)
            ) {
                factsStore?.request([song.id])
                // VoiceOver lists the menu's actions with the row, so the favorite loads when the row shows.
                if voiceOverEnabled, !swipesOnly { loadFavorite() }
            }
    }

    /// Asks the server for a song's favorite only when the menu opens and the facts store doesn't know
    /// it. Rows don't ask as they scroll by, and offline the menu says so at once instead of timing out.
    private func loadFavorite() {
        guard loadsFavorite, favoriteLoad == nil, loadedFavorite == nil, factsStore?.isFavorite(for: song.id) == nil
        else { return }
        // Opened in Offline mode there is no connection at all.
        guard let connection = accounts.currentMusicConnection,
            downloads.accountId != accounts.currentAccountId || !downloads.isOffline
        else {
            favoriteLoadFailed = true
            return
        }
        favoriteLoadFailed = false
        let request = UUID()
        let source = LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: connection)
        let generation = factsStore?.generation
        favoriteLoad = request
        Task {
            let detail = try? await connection.musicLibrary.songDetail(id: song.id)
            guard favoriteLoad == request else { return }
            favoriteLoad = nil
            guard generation == factsStore?.generation,
                source == accounts.currentLibrarySource
            else { return }
            loadedFavorite = detail?.song.isFavorite
            favoriteLoadFailed = detail == nil
        }
    }

    @ViewBuilder
    private func menu(content: Content) -> some View {
        if presentsAsMenu {
            Menu {
                menuItems()
            } label: {
                content
            }
            .buttonStyle(.plain)
        } else if swipesOnly {
            content
                .songRowSwipe(
                    leading: swipeButtons(.leading), trailing: swipeButtons(.trailing),
                    isEnabled: selection?.isSelecting != true, leadingReach: swipeGutter
                ) { loadFavorite() }
        } else if isWholeRow {
            Group {
                if let selection, selection.isSelecting {
                    // Its button waits inside the row, so a tap there picks the song as anywhere else on it.
                    SelectableSongRow(
                        content: HStack(spacing: 0) {
                            content
                            wholeRowMore
                        }, song: currentSong, selection: selection)
                } else {
                    HStack(spacing: 0) {
                        content
                            .modifier(
                                SongDownloadStatus(
                                    title: song.track.title, isDownloaded: isDownloaded && showsDownloadStatus,
                                    isUnavailable: isUnavailable)
                            )
                            .modifier(SongRowFactsAccessibility(song: song))
                            .unlessSkipped("rowHold") {
                                $0.contextMenu {
                                    menuItems()
                                } preview: {
                                    SongMenuPreview(song: currentSong, darkensMenu: heldMenusAreDark)
                                        .onAppear { loadFavorite() }
                                }
                            }
                            .unlessSkipped("rowActions") {
                                $0.accessibilityActions {
                                    menuItems(accessibilityOnly: true)
                                }
                            }
                        SongRowMoreLabel().hidden().reachesIntoMargin().unlessSkipped("rowMore") { _ in wholeRowMore }
                    }
                }
            }
            // The star first, so it slides with the row, inside the swiped row's card.
            .unlessSkipped("rowStar") { $0.modifier(LovedSongMark(song: song, gutterWidth: swipeGutter)) }
            .unlessSkipped("rowSwipe") {
                $0.songRowSwipe(
                    leading: swipeButtons(.leading), trailing: swipeButtons(.trailing),
                    isEnabled: selection?.isSelecting != true, leadingReach: swipeGutter
                ) { loadFavorite() }
            }
        } else if let selection, selection.isSelecting {
            SelectableSongRow(content: withMore(content), song: currentSong, selection: selection)
        } else {
            withMore(content)
                .modifier(
                    SongDownloadStatus(
                        title: song.track.title, isDownloaded: isDownloaded && showsDownloadStatus,
                        isUnavailable: isUnavailable)
                )
                .modifier(SongRowFactsAccessibility(song: song))
                .contextMenu {
                    menuItems()
                } preview: {
                    SongMenuPreview(song: currentSong, darkensMenu: heldMenusAreDark)
                        .onAppear { loadFavorite() }
                }
                .accessibilityActions {
                    menuItems(accessibilityOnly: true)
                }
                // Outside the menu, so the long press lifts the row without its pills. A swipe starting is when a
                // row that doesn't know its favorite asks for it, as opening the menu does.
                .songRowSwipe(
                    leading: swipeButtons(.leading), trailing: swipeButtons(.trailing), isEnabled: !swipes.isEmpty,
                    leadingReach: swipeGutter
                ) { loadFavorite() }
        }
    }

    private var wholeRowMore: some View {
        Menu {
            menuItems()
        } label: {
            SongRowMoreLabel()
        }
        .buttonStyle(.plain)
        .reachesIntoMargin()
        .accessibilityLabel(SongRowMoreButton.name(of: song))
        // While selecting it waits, and the row would take its name and kind.
        .accessibilityHidden(selection?.isSelecting == true)
    }

    @ViewBuilder
    private func withMore(_ content: Content) -> some View {
        if let moreInset {
            content.overlay(alignment: .trailing) {
                Menu {
                    menuItems()
                } label: {
                    SongRowMoreLabel()
                }
                .buttonStyle(.plain)
                .reachesIntoMargin()
                .accessibilityLabel(SongRowMoreButton.name(of: song))
                // A list being edited would also name its handles after it: "Reorder More".
                .accessibilityHidden(selection?.isSelecting == true || songListIsEdited)
                .opacity(songListIsEdited ? 0 : 1)
                .allowsHitTesting(!songListIsEdited)
                .padding(.trailing, moreInset)
            }
        } else {
            content
        }
    }

    private func menuItems(accessibilityOnly: Bool = false) -> SongMenuItems {
        let feedbackGeneration = downloadFeedbackGeneration
        return SongMenuItems(
            song: currentSong, favoriteTitle: favoriteTitle, favoriteLabel: favoriteTitle,
            canToggleFavorite: favoriteRequest == nil && accounts.currentAccountId != nil && knowsFavorite,
            isUnavailable: isUnavailable, toggleFavorite: toggleFavorite,
            present: { presentation = $0 }, opened: loadFavorite, accessibilityOnly: accessibilityOnly,
            reportDownloadError: { message in
                guard isVisible, downloadFeedbackGeneration == feedbackGeneration else { return false }
                downloadError = message
                showsDownloadError = true
                return true
            },
            reportLibraryFailure: { failure in
                guard isVisible, downloadFeedbackGeneration == feedbackGeneration else { return false }
                libraryFailure = failure
                return true
            }
        )
    }

    private func toggleFavorite() {
        // With no server found the heart is kept on the phone and sent later (`KeptLibraryWrites`).
        guard favoriteRequest == nil, knowsFavorite, let accountId = accounts.currentAccountId else { return }
        let source = LibrarySourceID(accountID: accountId, musicConnection: accounts.currentMusicConnection)
        let request = UUID()
        let previous = isFavorite
        let favorite = !previous
        let factsGeneration = factsStore?.generation
        favoriteRequest = request
        favoriteOverride = favorite
        favoriteFeedback.toggle()

        Task { @MainActor in
            do {
                try await SongFavorites.setFavorite(
                    favorite, for: song.track, source: source, accounts: accounts, factsStore: factsStore)
                guard favoriteRequest == request, accounts.currentAccountId == accountId,
                    factsStore?.generation == factsGeneration
                else { return }
                favoriteRequest = nil
                if factsStore?.isFavorite(for: song.id) != nil { favoriteOverride = nil }
            } catch {
                guard favoriteRequest == request, accounts.currentAccountId == accountId,
                    factsStore?.generation == factsGeneration
                else { return }
                favoriteOverride = previous
                favoriteRequest = nil
                showsFavoriteError = true
            }
        }
    }

    private func reset(closesSheets: Bool = true) {
        if closesSheets { presentation = nil }
        favoriteOverride = nil
        favoriteLoad = nil
        loadedFavorite = nil
        favoriteLoadFailed = false
        favoriteRequest = nil
        showsFavoriteError = false
        downloadFeedbackGeneration = UUID()
        downloadError = nil
        showsDownloadError = false
        libraryFailure = nil
    }
}

extension SongContextMenuModifier {
    /// One side's pills for this song, in the order chosen in Settings › Swipe actions. An action the long-press
    /// menu leaves out for the song is left out here too, and one it greys out can't be run.
    func swipeButtons(_ side: SongSwipeSettings.Side) -> [SongRowSwipeButton] {
        guard swipes.contains(side) else { return [] }
        var actions = swipeSettings.settings.shown(on: side, where: accounts.offers)
        // With nothing queued yet, Play Last and Play Next would do the same: Play Next stands alone in Play Last's
        // place, as on Apple Music.
        if player?.hasListenerQueue != true, actions.contains(.playLast) {
            actions = actions.filter { $0 != .playNext }.map { $0 == .playLast ? .playNext : $0 }
        }
        return actions.compactMap { swipeButton($0) }
    }

    private func swipeButton(_ action: SongSwipeAction) -> SongRowSwipeButton? {
        let track = song.track
        let player = self.player
        switch action {
        case .playLast:
            return SongRowSwipeButton(action, isEnabled: player != nil && !isUnavailable) {
                player?.playLast([track])
                QueueConfirmation.show(next: false)
            }
        case .playNext:
            return SongRowSwipeButton(action, isEnabled: player != nil && !isUnavailable) {
                player?.playNext([track])
                QueueConfirmation.show(next: true)
            }
        case .favorite:
            return SongRowSwipeButton(
                action, title: favoriteTitle, symbol: isFavorite ? "star.slash" : "star",
                isEnabled: favoriteRequest == nil && accounts.currentAccountId != nil && knowsFavorite,
                perform: toggleFavorite
            )
        case .addToLibrary:
            return libraryPill
        case .addToPlaylist:
            return SongRowSwipeButton(
                action, isEnabled: !OfflinePages.isOffline(accounts: accounts, downloads: downloads)
            ) {
                presentation = .playlist
            }
        case .goToAlbum:
            // Left out on that album's own page, as in the menu.
            guard let router, let albumID = track.albumId,
                router.shownAlbumID != albumID
            else { return nil }
            return SongRowSwipeButton(action) {
                router.show(
                    AlbumSummary(
                        id: albumID, title: track.album ?? "", artist: track.artist, artworkURL: track.artworkURL))
            }
        case .goToArtist:
            guard let router, let artistID = track.artistId else { return nil }
            return SongRowSwipeButton(action) { router.show(ArtistSummary(id: artistID, name: track.artist)) }
        case .download:
            return downloadPill
        case .startRadio:
            let isOffline = OfflinePages.isOffline(accounts: accounts, downloads: downloads)
            return SongRowSwipeButton(action, isEnabled: player != nil && !isOffline) {
                player?.startRadio(from: track)
            }
        case .songDetails:
            return SongRowSwipeButton(action) { presentation = .details }
        }
    }

    /// Add to Library or Request for Library for a song that streams through allstarr, by the menu's own rule
    /// (`SongMenuItems.libraryMenuItem`); once one is sent, how far it has got, as a pill that can't be tapped.
    /// A song already in the library keeps the pill's place with a dimmed check, so a side shows the same pills on
    /// every song (a library song showed Favorite alone).
    private var libraryPill: SongRowSwipeButton? {
        guard let factsStore else { return nil }
        let capabilities = accounts.currentCapabilities
        let inLibrary = SongRowSwipeButton(
            .addToLibrary, title: String(localized: "In your library"), symbol: "checkmark", isEnabled: false
        ) {}
        guard LibraryAdditionPresentation.isStreaming(song.id) else { return inLibrary }
        let albumState = song.track.albumId.flatMap { albumId in
            LibraryAdditionPresentation.isStreaming(albumId) ? factsStore.libraryState(for: albumId) : nil
        }
        let item = LibraryAdditionPresentation.menuItem(
            itemId: song.id, isExternal: facts?.isExternal, state: factsStore.libraryState(for: song.id),
            albumState: albumState, capabilities: capabilities, unit: LibraryAdditionPresentation.songUnit(capabilities)
        )
        switch item {
        case .action(let action, let unit, _)?:
            let itemId = song.id
            let title = MediaTitleFormatting.song(song.track.title)
            let feedbackGeneration = downloadFeedbackGeneration
            return SongRowSwipeButton(
                .addToLibrary, title: LibraryAdditionPresentation.actionTitle(action, namesAlbum: unit == .album),
                symbol: action == .request ? LibraryAdditionPresentation.actionSymbol(action) : nil
            ) {
                LibraryAdditionSender.send(
                    itemId: itemId, title: title, unit: unit, action: action, store: factsStore
                ) { failure in
                    guard isVisible, downloadFeedbackGeneration == feedbackGeneration else { return false }
                    libraryFailure = failure
                    return true
                }
            }
        case .status(let status)?:
            return SongRowSwipeButton(.addToLibrary, title: status.title, symbol: status.systemImage, isEnabled: false)
            {}
        case nil:
            // A streaming id the server says is the library's own song; otherwise nothing can be added here.
            return facts?.isExternal == false ? inLibrary : nil
        }
    }

    /// Download, or Remove Download once the song is queued or on the phone, as in the menu. Removing takes a tap
    /// on the pill: a long swipe never removes.
    private var downloadPill: SongRowSwipeButton {
        let track = song.track
        let isQueued =
            downloads.accountId == accounts.currentAccountId
            && downloads.state(for: song.id).map { $0 != .failed } == true
        let feedbackGeneration = downloadFeedbackGeneration
        return SongRowSwipeButton(
            .download, title: isQueued ? String(localized: "Remove Download") : nil,
            symbol: isQueued ? "trash" : nil, tint: isQueued ? Color.red : nil,
            isEnabled: accounts.currentAccountId != nil, allowsFullSwipe: !isQueued, isDestructive: isQueued
        ) {
            guard let accountId = accounts.currentAccountId else { return }
            let connection = accounts.currentMusicConnection
            if isQueued {
                Task {
                    await downloads.activate(accountId: accountId, musicConnection: connection)
                    guard accounts.currentAccountId == accountId else { return }
                    await downloads.remove(track)
                }
            } else {
                SongDownloadFeedback.shared.download(
                    track, accountId: accountId, connection: connection, accounts: accounts
                ) { message in
                    guard isVisible, downloadFeedbackGeneration == feedbackGeneration else { return false }
                    downloadError = message
                    showsDownloadError = true
                    return true
                }
            }
        }
    }
}

extension AccountManager {
    /// Whether the signed-in server can do a swipe action at all, whatever the song. Rows and Settings leave out one it
    /// can't.
    func offers(_ action: SongSwipeAction) -> Bool {
        switch action {
        case .addToLibrary:
            LibraryAdditionPresentation.isAvailable(
                isAllstarr: currentMusicConnection?.isAllstarr == true, capabilities: currentCapabilities)
        case .addToPlaylist: musicFeatures.showsPlaylistEditing
        case .startRadio: musicFeatures.showsRadio
        case .playLast, .playNext, .favorite, .goToAlbum, .goToArtist, .download, .songDetails: true
        }
    }
}

struct SongMenuItems: View {
    let song: LibraryTrack
    let favoriteTitle: String
    let favoriteLabel: String
    let canToggleFavorite: Bool
    let isUnavailable: Bool
    let toggleFavorite: @MainActor () -> Void
    let present: @MainActor (SongMenuPresentation) -> Void
    /// The menu is on screen, however it was opened: a row that doesn't know its favorite asks for it now.
    var opened: @MainActor () -> Void = {}
    var accessibilityOnly = false
    /// The player's menu also takes what the listener thinks of the song.
    var takesFeedback = false
    var reportDownloadError: @MainActor (String) -> Bool = { _ in false }
    /// Shows a failed Add to Library or Request for Library; false when it couldn't, so it's announced instead.
    var reportLibraryFailure: @MainActor (LibraryAdditionFailure) -> Bool = { _ in false }
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(BrowseRouter.self) private var router
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.songSelection) private var selection
    @State private var downloads = DownloadManager.shared

    private var facts: ItemFacts? { factsStore?.facts(for: song.id) }
    private var isFavorite: Bool { song.isFavorite }

    var body: some View {
        if accessibilityOnly {
            accessibilityButtons
        } else {
            // Favorite first, then Add to Library, then the queue's two. The group has room for three; a fourth became
            // a row of its own, above everything else.
            let hasLibraryButton = libraryMenuItem != nil
            ControlGroup {
                favoriteButton.onAppear { opened() }
                libraryButton
                playNextButton
                if !hasLibraryButton { playLastButton }
            }
            Section {
                // Playing is what a song is for, and which copy of it plays is chosen before it starts.
                if canFixSong, !OfflinePages.isOffline(accounts: accounts, downloads: downloads) {
                    PlayFromMenu(track: song.track)
                }
                if hasLibraryButton { playLastButton }
                // Offline a playlist can't be changed; the sheet only failed to load its list.
                if accounts.musicFeatures.showsPlaylistEditing {
                    playlistButton.disabled(OfflinePages.isOffline(accounts: accounts, downloads: downloads))
                }
                artistButton
                albumButton
                if accounts.musicFeatures.showsRadio { radioButton }
            }
            if takesFeedback, supports(.trackFeedback),
                !OfflinePages.isOffline(accounts: accounts, downloads: downloads)
            {
                SongFeedbackButtons(
                    song: .init(accountId: accounts.currentAccountId, trackId: song.id), service: allstarr)
            }
            Section {
                downloadMenu
                selectButton
                detailsButton
                shareButton
            }
            Section { correctionMenu }
        }
    }

    private var accessibilityButtons: some View {
        Group {
            favoriteButton
            libraryButton
            playNextButton
            playLastButton
            if canFixSong, !OfflinePages.isOffline(accounts: accounts, downloads: downloads) { playFromButton }
            if accounts.musicFeatures.showsPlaylistEditing,
                !OfflinePages.isOffline(accounts: accounts, downloads: downloads)
            {
                playlistButton
            }
            artistButton
            albumButton
            if accounts.musicFeatures.showsRadio { radioButton }
            downloadButton
            detailsButton
            shareButton
            correctionButtons
        }
    }

    /// Picks this song and starts picking more on its page, where the page offers it (`SongSelection`).
    @ViewBuilder
    private var selectButton: some View {
        if let selection, !selection.isSelecting {
            menuButton(
                String(localized: "Select", comment: "Song menu: start picking several songs to act on together."),
                systemImage: "checkmark.circle"
            ) {
                selection.begin(with: song)
            }
        }
    }

    /// Apple Music's two: Play Next puts the song first in the listener's own queue, Play Last at its end (still
    /// ahead of the rest of the album or playlist).
    private var playNextButton: some View {
        menuButton(String(localized: "Play Next"), systemImage: "text.line.first.and.arrowtriangle.forward") {
            player.playNext([song.track])
            QueueConfirmation.show(next: true)
        }
        .disabled(isUnavailable)
    }

    private var playLastButton: some View {
        menuButton(String(localized: "Play Last"), systemImage: "text.line.last.and.arrowtriangle.forward") {
            player.playLast([song.track])
            QueueConfirmation.show(next: false)
        }
        .disabled(isUnavailable)
    }

    private var favoriteButton: some View {
        Button {
            toggleFavorite()
        } label: {
            Label {
                Text(favoriteTitle)
            } icon: {
                Image(systemName: isFavorite ? "star.slash" : "star")
                    .accessibilityHidden(true)
            }
        }
        .disabled(!canToggleFavorite)
        .accessibilityLabel(favoriteLabel)
    }

    private var playlistButton: some View {
        menuButton(String(localized: "Add to Playlist…"), systemImage: "text.badge.plus") {
            present(.playlist)
        }
        .accessibilityLabel("Add to Playlist")
    }

    /// Add to Library or Request for Library for a song that streams through allstarr, or how far that has got.
    /// VoiceOver's actions list only the action; the state is in the menu.
    @ViewBuilder
    private var libraryButton: some View {
        if let item = libraryMenuItem, !(accessibilityOnly && item.isStatus) {
            LibraryAdditionMenuButton(item: item, namesAlbum: true, isCompact: true) { action, unit in
                guard let factsStore else { return }
                LibraryAdditionSender.send(
                    itemId: song.id, title: MediaTitleFormatting.song(song.track.title), unit: unit, action: action,
                    store: factsStore, report: reportLibraryFailure
                )
            }
        }
    }

    /// Nil on plain Jellyfin, on an allstarr without library additions, and for songs already in the library.
    private var libraryMenuItem: LibraryAdditionPresentation.MenuItem? {
        let capabilities = accounts.currentCapabilities
        guard let factsStore,
            LibraryAdditionPresentation.isAvailable(
                isAllstarr: accounts.currentMusicConnection?.isAllstarr == true, capabilities: capabilities
            ), LibraryAdditionPresentation.isStreaming(song.id)
        else { return nil }
        // An add of the song's whole album shows on the song too, until the song has a state of its own.
        let albumState = song.track.albumId.flatMap { albumId in
            LibraryAdditionPresentation.isStreaming(albumId) ? factsStore.libraryState(for: albumId) : nil
        }
        return LibraryAdditionPresentation.menuItem(
            itemId: song.id, isExternal: facts?.isExternal, state: factsStore.libraryState(for: song.id),
            albumState: albumState, capabilities: capabilities, unit: LibraryAdditionPresentation.songUnit(capabilities)
        )
    }

    /// A song by several artists offers each by name: the one entry opened the first and never said which.
    @ViewBuilder
    private var artistButton: some View {
        if let artists = song.track.artists, artists.count > 1 {
            if accessibilityOnly {
                artistButtons(artists)
            } else {
                Menu {
                    artistButtons(artists)
                } label: {
                    Label("Go to Artist", systemImage: "person")
                }
            }
        } else if let artistID = song.track.artistId {
            menuButton(String(localized: "Go to Artist"), systemImage: "person") {
                router.show(ArtistSummary(id: artistID, name: song.track.artist))
            }
            .accessibilityLabel("Go to Artist")
        }
    }

    private func artistButtons(_ artists: [TrackArtist]) -> some View {
        ForEach(artists, id: \.id) { artist in
            let name = MediaTitleFormatting.artist(artist.name)
            Button(name) { router.show(ArtistSummary(id: artist.id, name: artist.name)) }
                .accessibilityLabel(accessibilityOnly ? Text("Go to artist, \(name)") : Text(name))
        }
    }

    /// Hidden on that album's own page, where it would open the same page again.
    @ViewBuilder
    private var albumButton: some View {
        if let albumID = song.track.albumId,
            router.shownAlbumID != albumID
        {
            menuButton(String(localized: "Go to Album"), systemImage: "square.stack") {
                router.show(
                    AlbumSummary(
                        id: albumID, title: song.track.album ?? "", artist: song.track.artist,
                        artworkURL: song.track.artworkURL))
            }
            .accessibilityLabel("Go to Album")
        }
    }

    private var radioButton: some View {
        menuButton(String(localized: "Start Radio"), systemImage: "dot.radiowaves.left.and.right") {
            player.startRadio(from: song.track)
        }
        .accessibilityLabel("Start Radio")
        // The artist page's own check, so the two agree while a launch in Offline mode is still being confirmed.
        .disabled(OfflinePages.isOffline(accounts: accounts, downloads: downloads))
    }

    @ViewBuilder
    private var downloadButton: some View {
        let isQueued = isDownloadQueued
        menuButton(
            isQueued ? String(localized: "Remove Download") : String(localized: "Download"),
            systemImage: isQueued ? "trash" : "arrow.down.circle"
        ) {
            guard let accountId = accounts.currentAccountId else { return }
            let connection = accounts.currentMusicConnection
            if isQueued {
                Task {
                    await downloads.activate(accountId: accountId, musicConnection: connection)
                    guard accounts.currentAccountId == accountId else { return }
                    await downloads.remove(song.track)
                }
            } else {
                SongDownloadFeedback.shared.download(
                    song.track, accountId: accountId, connection: connection,
                    accounts: accounts, reportError: reportDownloadError
                )
            }
        }
        .disabled(accounts.currentAccountId == nil)
        .accessibilityLabel(isQueued ? String(localized: "Remove Download") : String(localized: "Download"))
        .accessibilityValue(
            downloads.accountId == accounts.currentAccountId
                ? SongDownloadFeedback.status(downloads.state(for: song.id), error: downloads.lastError) ?? "" : "")
        if !isQueued { qualityMenu(String(localized: "Download at…"), symbol: "arrow.down.circle.dotted") }
    }

    private var isDownloadQueued: Bool {
        downloads.accountId == accounts.currentAccountId
            && downloads.state(for: song.id).map { $0 != .failed } == true
    }

    /// One row for a download: it opens the qualities, the usual one first. iOS builds each row of a menu before the
    /// menu shows, so a second row for the other qualities made every song's menu open later.
    @ViewBuilder
    private var downloadMenu: some View {
        if isDownloadQueued {
            downloadButton
        } else {
            qualityMenu(String(localized: "Download"), symbol: "arrow.down.circle")
        }
    }

    private func qualityMenu(_ title: String, symbol: String) -> some View {
        DownloadQualityMenu(title: title, symbol: symbol, tracks: [song.track]) { quality in
            guard let accountId = accounts.currentAccountId else { return }
            SongDownloadFeedback.shared.download(
                song.track, quality: quality, accountId: accountId, connection: accounts.currentMusicConnection,
                accounts: accounts, reportError: reportDownloadError
            )
        }
    }

    private var detailsButton: some View {
        menuButton(String(localized: "Song Details…"), systemImage: "info.circle") {
            present(.details)
        }
        .accessibilityLabel("Song Details")
    }

    /// What is wrong with a song, behind one row; a server that offers only one of the fixes shows that one itself.
    @ViewBuilder
    private var correctionMenu: some View {
        if canFixSong || canFixLyrics || canReport, !OfflinePages.isOffline(accounts: accounts, downloads: downloads) {
            if [canFixSong, canFixLyrics, canReport].filter(\.self).count == 1 {
                onlineCorrectionButtons
            } else {
                Menu {
                    onlineCorrectionButtons
                } label: {
                    Label(
                        String(
                            localized: "Fix This Song",
                            comment: "Song menu: opens Wrong Song, Wrong Lyrics and Report a Problem."),
                        systemImage: "wrench.adjustable")
                }
            }
        }
    }

    /// Which of the services that have the song it plays from: for VoiceOver's list of actions, which has no submenus.
    private var playFromButton: some View {
        menuButton(AllstarrFixDestination.playFrom.title, systemImage: "arrow.triangle.branch") {
            present(.playFrom)
        }
        .accessibilityLabel(
            String(localized: "Play From", comment: "Title of the sheet for choosing a song's source."))
    }

    private var canFixSong: Bool {
        supports(.fixesMatch)
            && AllstarrPresentation.canRematch(
                itemId: song.id, facts: facts, playback: factsStore?.playback(for: song.id))
    }

    private var canFixLyrics: Bool { supports(AllstarrFixDestination.wrongLyrics.feature) }

    private var canReport: Bool { supports(.reports) }

    private func supports(_ feature: AllstarrCapabilities.Feature) -> Bool {
        AllstarrPresentation.supports(
            feature, isAllstarr: accounts.currentMusicConnection?.isAllstarr == true,
            capabilities: accounts.currentCapabilities)
    }

    @ViewBuilder
    private var correctionButtons: some View {
        // Each fix is chosen from what the server offers, so offline the sheets could only fail to load.
        if !OfflinePages.isOffline(accounts: accounts, downloads: downloads) { onlineCorrectionButtons }
    }

    @ViewBuilder
    private var onlineCorrectionButtons: some View {
        if canFixSong {
            menuButton(
                String(localized: "Wrong Song?", comment: "Action to choose the correct recording."),
                systemImage: "arrow.left.arrow.right"
            ) {
                present(.wrongSong)
            }
            .accessibilityLabel(String(localized: "Wrong Song?", comment: "Action to choose the correct recording."))
        }
        if canFixLyrics {
            menuButton(AllstarrFixDestination.wrongLyrics.title, systemImage: "text.badge.xmark") {
                present(.wrongLyrics)
            }
            .accessibilityLabel(AllstarrFixDestination.wrongLyrics.title)
        }
        if canReport {
            menuButton(String(localized: "Report a Problem"), systemImage: "exclamationmark.bubble") {
                present(.report)
            }
            .accessibilityLabel("Report a Problem")
        }
    }

    @ViewBuilder
    private var shareButton: some View {
        let hasLinks =
            supports(.trackShare) && !OfflinePages.isOffline(accounts: accounts, downloads: downloads)
        let hasLyrics = LyricsPictureMenuButton.isOffered(
            for: song, accounts: accounts, player: player, factsStore: factsStore)
        // VoiceOver's list of actions has no submenus; the "…" menu has the links for it too.
        if !accessibilityOnly, hasLinks || hasLyrics {
            ShareSongMenu(song: song, hasLinks: hasLinks, present: present)
        } else {
            ShareLink(item: SongWords.text(song.track)) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
            .accessibilityLabel("Share song")
            if hasLyrics { LyricsPictureMenuButton(song: song, present: present) }
        }
    }

    private func allstarr() -> AllstarrService? {
        accounts.currentConnection.map {
            AllstarrService(connection: $0, capabilities: accounts.currentCapabilities)
        }
    }

    private func menuButton(_ title: String, systemImage: String, action: @escaping @MainActor () -> Void) -> some View
    {
        Button(action: action) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage)
                    .accessibilityHidden(true)
            }
        }
    }
}

@MainActor
private final class SongDownloadFeedback {
    static let shared = SongDownloadFeedback()

    private struct Request {
        let track: PlayableTrack
        let accountId: UUID
        let accounts: AccountManager
        let reportError: @MainActor (String) -> Bool
    }

    private var requests: [UUID: Request] = [:]

    /// Queues the song at `quality`, or at the account's download quality when none is chosen for it.
    func download(
        _ track: PlayableTrack, quality: DownloadQuality? = nil, accountId: UUID, connection: MusicAccountConnection?,
        accounts: AccountManager, reportError: @escaping @MainActor (String) -> Bool
    ) {
        let id = UUID()
        requests[id] = Request(track: track, accountId: accountId, accounts: accounts, reportError: reportError)
        Task {
            let downloads = DownloadManager.shared
            await downloads.activate(accountId: accountId, musicConnection: connection)
            guard accounts.currentAccountId == accountId, downloads.accountId == accountId else {
                requests[id] = nil
                return
            }
            await downloads.download(track, quality: quality)
            observe(id, wasQueued: false)
        }
    }

    private func observe(_ id: UUID, wasQueued: Bool) {
        guard let request = requests[id] else { return }
        let downloads = DownloadManager.shared
        let snapshot = withObservationTracking {
            (
                request.accounts.currentAccountId == request.accountId && downloads.accountId == request.accountId,
                downloads.state(for: request.track.id), downloads.lastError
            )
        } onChange: {
            Task { @MainActor in self.observe(id, wasQueued: true) }
        }
        guard snapshot.0 else {
            requests[id] = nil
            return
        }
        switch snapshot.1 {
        case .queued, .downloading:
            return
        case .downloaded:
            requests[id] = nil
            UIAccessibility.post(
                notification: .announcement,
                argument: String(localized: "Downloaded \(MediaTitleFormatting.song(request.track.title))."))
        case .failed:
            finishFailure(id, request: request, error: snapshot.2)
        case nil:
            requests[id] = nil
            // Removing a queued download cancels its feedback without reporting a failure.
            if !wasQueued { finishFailure(id, request: request, error: snapshot.2) }
        }
    }

    private func finishFailure(_ id: UUID, request: Request, error: String?) {
        requests[id] = nil
        let reason = error ?? String(localized: "Try downloading it again.")
        let message = String(
            localized: "Couldn't download \(MediaTitleFormatting.song(request.track.title)). \(reason)")
        // A presented alert supplies its own spoken feedback; offscreen requests still announce.
        if !request.reportError(message) {
            UIAccessibility.post(notification: .announcement, argument: message)
        }
    }

    static func status(_ state: DownloadState?, error: String?) -> String? {
        switch state {
        case .queued:
            return String(localized: "Download queued")
        case .downloading(let progress):
            guard let progress, progress.isFinite else { return String(localized: "Downloading") }
            let percentage = min(1, max(0, progress)).formatted(.percent.precision(.fractionLength(0)))
            return String(localized: "Downloading, \(percentage)")
        case .downloaded:
            return String(localized: "Downloaded")
        case .failed:
            let reason = error ?? String(localized: "Try downloading it again.")
            return String(localized: "Download failed. \(reason)")
        case nil:
            return nil
        }
    }
}

private struct SongMenuFactsRequest: Hashable {
    let itemId: String
    let generation: UUID?
    var voiceOver = false
}

enum SongMenuPresentation: String, Identifiable {
    case playlist, details, playFrom, wrongSong, wrongLyrics, report, lyricsPicture

    var id: String { rawValue }
}

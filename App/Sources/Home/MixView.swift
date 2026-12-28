import DesignSystem
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// A Made for you mix, with playback and saving as a playlist.
struct MixView: View {
    let mix: Mix
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(BrowseRouter.self) private var router
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.dismiss) private var dismiss
    @State private var refreshedMix: Mix?
    @State private var songs: [String: LibraryTrack] = [:]
    @State private var openedSource: LibrarySourceID?
    @State private var metadataRequest = UUID()
    @State private var saveRequest: UUID?
    @State private var showsSaveError = false
    @State private var selection = SongSelection()
    @State private var songsAnswer = MixSongsAnswer.come

    var body: some View {
        let connection = accounts.currentMusicConnection
        let source = currentSource
        let isOffline = OfflinePages.isOffline(accounts: accounts)

        MixContent(
            mix: displayedMix,
            songs: openedSource == source ? songs : [:],
            isSaving: saveRequest != nil,
            canSave: connection?.capabilities.playlistEditing == true && openedSource == source && !isOffline,
            isOffline: isOffline,
            songsAnswer: songsAnswer,
            retry: { await loadSongs(connection: accounts.currentMusicConnection, source: currentSource) },
            play: { index, shuffle in
                guard openedSource == source, currentSource == source, !displayedMix.tracks.isEmpty else { return }
                var tracks = displayedMix.tracks
                var start = index
                if isOffline {
                    // Offline only the mix's songs on this iPhone play.
                    guard let here = OfflinePages.onPhone(tracks, startingAt: index, accountID: source.accountID) else {
                        return
                    }
                    tracks = here.tracks
                    start = here.start
                }
                player.play(tracks, startingAt: start, context: context, shuffle: shuffle)
            },
            save: { save(connection: connection, source: source) },
            addToQueue: { next in
                guard openedSource == source, currentSource == source else { return }
                let tracks =
                    isOffline
                    ? OnPhoneLibrary.shared.index(accountID: source.accountID).playable(displayedMix.tracks)
                    : displayedMix.tracks
                guard !tracks.isEmpty else { return }
                next ? player.playNext(tracks) : player.playLast(tracks)
                QueueConfirmation.show(next: next)
            }
        )
        .environment(\.onPhoneIndex, isOffline ? OnPhoneLibrary.shared.index(accountID: source.accountID) : nil)
        .songSelectionHost(selection, songs: displayedMix.tracks.map { songs[$0.id] ?? LibraryTrack(track: $0) })
        // A mix opened while the server was away fills up once it answers again.
        .task(id: MixLoad(source: source, isOffline: isOffline, knowsServer: accounts.currentCapabilitiesKnown)) {
            await AccountResponseCache.shared.use(accounts)
            guard !Task.isCancelled else { return }
            if let openedSource, openedSource.accountID != source.accountID {
                dismiss()
                return
            }
            openedSource = source
            factsStore?.prefetch(displayedMix.tracks.map(\.id))
            await loadSongs(connection: connection, source: source)
        }
        .onChange(of: currentSource) {
            metadataRequest = UUID()
            saveRequest = nil
            showsSaveError = false
            songs = [:]
            if openedSource?.accountID != accounts.currentAccountId { dismiss() }
        }
        .onChange(of: factsStore?.generation) {
            guard openedSource?.accountID == accounts.currentAccountId else { return }
            factsStore?.prefetch(displayedMix.tracks.map(\.id))
        }
        // allstarr refreshed this mix while it's open: show its new songs now.
        .onChange(of: factsStore?.mixChanges[mix.id]) {
            guard let openedSource, openedSource == currentSource else { return }
            Task { await loadSongs(connection: accounts.currentMusicConnection, source: openedSource) }
        }
        .alert("Couldn't save playlist", isPresented: $showsSaveError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }

    private var displayedMix: Mix { refreshedMix ?? mix }

    private var context: QueueContext { QueueContext(kind: .mix, id: displayedMix.id, title: displayedMix.title) }

    private var currentSource: LibrarySourceID {
        accounts.currentLibrarySource
    }

    private func loadSongs(connection: MusicAccountConnection?, source: LibrarySourceID) async {
        let request = UUID()
        metadataRequest = request
        if let cached = await ScreenResponseCache.load(
            [LibraryTrack].self, accountID: source.accountID, key: "mix-metadata:\(mix.id)")
        {
            guard metadataRequest == request, currentSource == source, !Task.isCancelled else { return }
            songs = Dictionary(cached.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        }
        guard metadataRequest == request, currentSource == source, !Task.isCancelled else { return }
        // Offline the page is what was saved for the mix, and a mix opened in its shape alone isn't kept as empty.
        guard !OfflinePages.isOffline(accounts: accounts) else { return }
        await SavedMixes.keep(displayedMix, accountID: source.accountID)
        guard let connection, metadataRequest == request, currentSource == source, !Task.isCancelled else { return }
        let library = connection.musicLibrary
        async let recent = try? library.homeRecentPlays()
        if connection.jellyfin?.isAllstarr == true, !accounts.currentCapabilitiesKnown {
            songsAnswer = .waiting
        } else if let jellyfin = connection.jellyfin, jellyfin.isAllstarr,
            accounts.currentCapabilities?.supports(.mixes) == true
        {
            let service = AllstarrService(connection: jellyfin, capabilities: accounts.currentCapabilities)
            songsAnswer = .waiting
            let answer = try? await service.mixItems(mixId: mix.id)
            guard metadataRequest == request, currentSource == source, !Task.isCancelled else { return }
            songsAnswer = answer == nil ? .failed : .come
            // An answer without songs doesn't take away the ones on the page.
            if let tracks = answer, !tracks.isEmpty || displayedMix.tracks.isEmpty {
                let updated = Mix(
                    id: mix.id, title: mix.title, reason: mix.reason, tracks: tracks,
                    coverURLs: tracks.compactMap(\.artworkURL))
                if updated != displayedMix { refreshedMix = updated }
                factsStore?.prefetch(tracks.map(\.id))
                await SavedMixes.keep(updated, accountID: source.accountID)
            }
        }
        if let plays = await recent {
            guard metadataRequest == request, currentSource == source, !Task.isCancelled else { return }
            let metadata = plays.map(\.song)
            let updated = Dictionary(metadata.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            if songs != updated { songs = updated }
            await ScreenResponseCache.save(metadata, accountID: source.accountID, key: "mix-metadata:\(mix.id)")
        }
    }

    private func save(connection: MusicAccountConnection?, source: LibrarySourceID) {
        guard let connection, openedSource == source, currentSource == source, saveRequest == nil,
            !displayedMix.tracks.isEmpty
        else { return }
        let request = UUID()
        saveRequest = request
        Task {
            defer { if saveRequest == request { saveRequest = nil } }
            do {
                let playlist = try await connection.musicLibrary.createPlaylist(
                    named: displayedMix.title, itemIds: displayedMix.tracks.map(\.id))
                PlaylistListChanges.shared.changed()
                guard saveRequest == request, currentSource == source else { return }
                router.show(playlist)
            } catch {
                guard saveRequest == request, currentSource == source else { return }
                showsSaveError = true
            }
        }
    }
}

/// What the page loads for: its source, and whether the server may be asked.
private struct MixLoad: Hashable {
    let source: LibrarySourceID
    let isOffline: Bool
    /// Right after launch it isn't known yet what the server offers. Once it is, the page asks for its songs.
    let knowsServer: Bool
}

/// Whether the server has said which songs the mix holds. Only then may a page without any say it has none.
private enum MixSongsAnswer { case waiting, come, failed }

private struct MixContent: View {
    let mix: Mix
    let songs: [String: LibraryTrack]
    let isSaving: Bool
    let canSave: Bool
    /// The page is drawn from what was saved for the mix; with nothing saved, its rows are empty placeholders.
    var isOffline = false
    var songsAnswer = MixSongsAnswer.come
    var retry: @MainActor () async -> Void = {}
    let play: @MainActor (Int?, Bool) -> Void
    let save: @MainActor () -> Void
    /// Play Next when true, Play Last when false.
    let addToQueue: @MainActor (_ next: Bool) -> Void
    var showsSongContextMenus = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.readingContentWidth) private var readingContentWidth
    @Environment(\.widePage) private var widePage
    @Environment(\.showsSideColumn) private var showsSideColumn
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.locale) private var locale
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.onPhoneIndex) private var onPhone
    @State private var pullDown: CGFloat = 0
    @State private var palette: ArtworkPalette?
    @State private var loadedCoverURLs: [URL] = []
    @State private var loadedArtworkRequest: MixHeaderArtworkRequest?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var coverIsUnderStatusBar = true
    /// What the phone's top buttons stand on.
    @State private var headerUnderBar = HeaderUnderBar.picture(eighth: 1)

    private var artworkRequest: MixHeaderArtworkRequest {
        let songCovers = mix.tracks.compactMap(\.artworkURL)
        return MixHeaderArtworkRequest(
            source: ForYouSourceID(
                accountID: accounts?.currentAccountId, musicConnection: accounts?.currentMusicConnection,
                capabilities: accounts?.currentCapabilities
            ),
            mixID: mix.id,
            fallbackURLs: songCovers.isEmpty ? mix.coverURLs : songCovers,
            revision: factsStore?.mixChanges[mix.id]
        )
    }

    private var coverURLs: [URL] {
        loadedArtworkRequest == artworkRequest ? loadedCoverURLs : artworkRequest.fallbackURLs
    }

    /// Offline, Play and Shuffle are on only when one of the mix's songs is on the phone.
    private var canPlay: Bool {
        onPhone.map { !$0.playable(mix.tracks).isEmpty } ?? !mix.tracks.isEmpty
    }

    /// The cover's colors, at once when the cover was on screen before, so a wide page's header opens in them.
    private var shownPalette: ArtworkPalette? {
        palette ?? (widePage == nil ? nil : ArtworkPalette.known(for: coverURLs.first))
    }

    private var navigationColorScheme: ColorScheme? {
        guard !showsSideColumn, !isPhoneLandscape else { return nil }
        if widePage != nil { return coverIsUnderStatusBar ? CoverTint(shownPalette).colorScheme : nil }
        // The cover fades into the page's own color.
        guard case .picture(let eighth) = headerUnderBar, loadedArtworkRequest == artworkRequest, let palette else {
            return nil
        }
        return palette.isDark(inEighth: eighth) ? .dark : .light
    }

    /// Opened with nothing saved, the mix has no count to give until its songs come.
    private var headerSubtitle: String {
        mix.tracks.isEmpty && (isOffline || songsAnswer != .come)
            ? mix.reason
            // The songs and their length first, as on a playlist's page: one line can't hold a long reason too.
            : [HomeFormatting.mixMetadata(mix, locale: locale), mix.reason]
                .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var wideHeader: some View {
        PlaylistWideHeader(
            eyebrow: String(localized: "MADE FOR YOU"), title: mix.title, subtitle: headerSubtitle,
            coverURLs: coverURLs, palette: shownPalette, canPlay: canPlay, play: play)
    }

    var body: some View {
        GeometryReader { geometry in
            let headerEnd =
                widePage.map(\.headerCoverSize)
                ?? PlaylistCoverHeader.portraitCoverHeight(for: geometry.size.width) - geometry.safeAreaInsets.top
            WideDetailColumns(tint: CoverTint(shownPalette).background) {
                wideHeader
            } content: {
                content(width: geometry.size.width, topInset: geometry.safeAreaInsets.top)
                    .contentMargins(.top, 0, for: .scrollContent)
                    .scrollBarBelowTopBar(usesTabletLayout || isPhoneLandscape ? 0 : geometry.safeAreaInsets.top)
                    .ignoresSafeArea(.container, edges: usesTabletLayout || isPhoneLandscape ? [] : .top)
                    .onScrollGeometryChange(for: Bool.self) { scrollGeometry in
                        !isPhoneLandscape
                            && scrollGeometry.contentOffset.y + scrollGeometry.contentInsets.top < headerEnd
                    } action: { _, isUnderStatusBar in
                        coverIsUnderStatusBar = isUnderStatusBar
                    }
                    .onScrollGeometryChange(for: HeaderUnderBar.self) {
                        [isPhonePage = widePage == nil && !isPhoneLandscape] scrollGeometry in
                        guard isPhonePage else { return .picture(eighth: 1) }
                        return HeaderUnderBar(
                            scrolled: scrollGeometry.contentOffset.y + scrollGeometry.contentInsets.top,
                            topInset: geometry.safeAreaInsets.top,
                            height: PlaylistCoverHeader.portraitCoverHeight(for: geometry.size.width),
                            pictureEnds: PlaylistCoverHeader.pictureEnds)
                    } action: { _, part in
                        // Eased: the buttons turned black in one frame.
                        withAnimation(reduceMotion ? nil : SongbirdMotion.quick) { headerUnderBar = part }
                    }
                    .onScrollGeometryChange(for: CGFloat.self) { geometry in
                        max(0, -(geometry.contentOffset.y + geometry.contentInsets.top))
                    } action: { _, distance in
                        // Only the phone's cover grows with a pull.
                        if !usesTabletLayout { pullDown = distance }
                    }
            }
            .navigationTitle(mix.title)
            .hiddenNavigationTitle()
            .toolbar { navigationControls }
            .toolbarColorScheme(navigationColorScheme, for: .navigationBar)
        }
        .background(Color(.systemBackground))
        .task(id: artworkRequest) { await loadHeaderArtwork(artworkRequest) }
    }

    private func phoneHeader(width: CGFloat, topInset: CGFloat) -> some View {
        VStack(spacing: 10) {
            PlaylistCoverHeader(
                eyebrow: String(localized: "MADE FOR YOU"),
                title: mix.title,
                subtitle: headerSubtitle,
                coverURLs: coverURLs,
                width: width,
                topInset: topInset,
                pullDown: pullDown,
                titleMoved: { _ in },
                canPlayInLandscape: canPlay,
                playInLandscape: play
            )
            if !isPhoneLandscape {
                PlaylistPlaybackButtons(title: mix.title, canPlay: canPlay, play: play)
                    .padding(.horizontal, 16)
            }
        }
    }

    private func content(width: CGFloat, topInset: CGFloat) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                if widePage == nil {
                    phoneHeader(width: width, topInset: topInset)
                } else if !showsSideColumn {
                    wideHeader
                }
                if mix.tracks.isEmpty, isOffline || songsAnswer == .waiting {
                    SavedPagePlaceholder(count: 8)
                        .padding(.horizontal, pageMargin)
                        .padding(.top, showsSideColumn ? 4 : 6)
                        .frame(maxWidth: readingContentWidth)
                } else if mix.tracks.isEmpty, songsAnswer == .failed {
                    InlineLoadError(
                        message: String(localized: "Couldn't load this mix"),
                        spokenRetryLabel: String(localized: "Couldn't load this mix. Try again"), retry: retry
                    )
                    .padding(.top, 24)
                } else if mix.tracks.isEmpty {
                    ContentUnavailableView(
                        "No songs yet", systemImage: "music.note",
                        description: Text("This mix fills up as you listen.")
                    )
                    .padding(.top, 24)
                }
                LazyVStack(spacing: 0) {
                    ForEach(Array(mix.tracks.enumerated()), id: \.offset) { index, track in
                        let metadata = songs[track.id]
                        let played = metadata?.shownPlayCount(factsStore).map {
                            String(
                                localized:
                                    "\(MediaTitleFormatting.artist(track.artist)) · played \($0.formatted())×"
                            )
                        }
                        let subtitle =
                            played
                            ?? [
                                MediaTitleFormatting.artist(track.artist),
                                MediaTitleFormatting.knownAlbum(track.album),
                            ].compactMap { $0 }.joined(separator: " · ")
                        LibrarySongRow(
                            song: librarySong(track, metadata: metadata),
                            subtitle: subtitle,
                            play: { play(index, false) },
                            showsContextMenu: showsSongContextMenus,
                            isLibraryList: true,
                            besideAlbum: played
                        )
                    }
                }
                .padding(.horizontal, pageMargin)
                // Beside the header the first song's cover starts level with the mix's, as on a playlist's page.
                .padding(.top, showsSideColumn ? 4 : 6)
                .frame(maxWidth: readingContentWidth)
            }
            .padding(.bottom, 20)
        }
    }

    private func loadHeaderArtwork(_ request: MixHeaderArtworkRequest) async {
        palette = nil
        var covers = request.fallbackURLs
        if let accounts, let connection = accounts.currentMusicConnection?.jellyfin, connection.isAllstarr,
            request.source.supportsMixes
        {
            await AccountResponseCache.shared.use(accounts)
            guard !Task.isCancelled, artworkRequest == request else { return }
            let cached = await ScreenResponseCache.load(
                [HomeStoredMix].self, accountID: request.source.home.accountID, key: "home.stored-mixes"
            )?.first { AllstarrMixID.matches($0.id, request.mixID) }?.summary
            guard !Task.isCancelled, artworkRequest == request else { return }
            let summaries = try? await AllstarrService(
                connection: connection, capabilities: request.source.capabilities
            )
            .mixes(timeZoneId: TimeZone.current.identifier)
            guard !Task.isCancelled, artworkRequest == request else { return }
            if let summary = summaries?.first(where: { AllstarrMixID.matches($0.id, request.mixID) }) ?? cached {
                covers = await MixArtworkCache.shared.covers(
                    for: MixArtworkRequest(source: request.source, summary: summary),
                    connection: connection, capabilities: request.source.capabilities
                )
            }
        }
        guard !Task.isCancelled, artworkRequest == request else { return }
        loadedCoverURLs = covers
        loadedArtworkRequest = request
        let loaded = await PlaylistMosaic.palette(for: covers)
        guard !Task.isCancelled, artworkRequest == request else { return }
        palette = loaded
    }

    @ToolbarContentBuilder
    private var navigationControls: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { addToQueue(true) }
                Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") { addToQueue(false) }
                Button("Save as Playlist", systemImage: "text.badge.plus", action: save)
                    .disabled(!canSave || isSaving || mix.tracks.isEmpty)
                    .accessibilityLabel("Save as Playlist")
                    .accessibilityValue(isSaving ? String(localized: "Saving") : "")
            } label: {
                navigationIcon("ellipsis")
            }
            .tint(nil)
            .disabled(!canPlay)
            .accessibilityLabel("More")
        }
    }

    private func navigationIcon(_ name: String) -> some View {
        Image(systemName: name)
            .foregroundStyle(.primary)
            .accessibilityHidden(true)
    }

    private func librarySong(_ track: PlayableTrack, metadata: LibraryTrack?) -> LibraryTrack {
        var song = metadata ?? LibraryTrack(track: track)
        song.track = track
        return song
    }
}

private struct MixHeaderArtworkRequest: Hashable, Sendable {
    let source: ForYouSourceID
    let mixID: String
    let fallbackURLs: [URL]
    let revision: Int?
}

private enum MixPreviewData {
    static let tracks = [
        PlayableTrack(
            id: "two-moons", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren", album: "Paper Moons",
            duration: 252),
        PlayableTrack(
            id: "kindling", title: "Kindling", artist: "The Lantern Choir", album: "Ember Season", duration: 238),
        PlayableTrack(
            id: "slow-weather", title: "Slow Weather", artist: "Marlowe Kane", album: "Halcyon Days", duration: 281),
        PlayableTrack(id: "northern-lights", title: "Northern Lights", artist: "Ada Mirren", duration: 213),
    ]
    static let mix = Mix(
        id: "heavy-rotation", title: "Heavy Rotation", reason: "Your most played, last 30 days", tracks: tracks,
        coverURLs: [])
}

private struct MixPreview: View {
    var body: some View {
        NavigationStack {
            MixContent(
                mix: MixPreviewData.mix,
                songs: ["two-moons": LibraryTrack(track: MixPreviewData.tracks[0], playCount: 31, isExplicit: true)],
                isSaving: false,
                canSave: true,
                play: { _, _ in },
                save: {},
                addToQueue: { _ in },
                showsSongContextMenus: false
            )
        }
    }
}

#Preview("Mix") {
    MixPreview()
        .preferredColorScheme(.light)
}

#Preview("Mix · Dark") {
    MixPreview()
        .preferredColorScheme(.dark)
}

#Preview("Mix · Landscape", traits: .fixedLayout(width: 844, height: 390)) {
    MixPreview()
        .environment(\.verticalSizeClass, .compact)
        .preferredColorScheme(.dark)
}

#Preview("Mix · Accessibility") {
    MixPreview()
        .dynamicTypeSize(.accessibility5)
        .preferredColorScheme(.dark)
}

#Preview("Mix · iPad", traits: .fixedLayout(width: 1_024, height: 1_000)) {
    MixPreview()
        .measuresWidePage()
        .environment(\.usesTabletLayout, true)
}

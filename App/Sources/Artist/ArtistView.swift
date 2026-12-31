import DesignSystem
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct ArtistView: View {
    let summary: ArtistSummary
    /// The one service the page is about, for an artist opened from the services under their name.
    var place: ArtistAtService?
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(LibraryPlaybackCoordinator.self) private var playbackCoordinator
    @Environment(BrowseRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var model = ArtistModel()
    @State private var extras = ArtistExtrasModel()
    @State private var selection = SongSelection()
    @State private var openedSource: LibrarySourceID?
    @State private var playbackTask: Task<Void, Never>?
    @State private var follows = ArtistFollowStore.shared

    var body: some View {
        let connection = accounts.currentMusicConnection
        let source = LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: connection)
        let artist = model.detail?.summary ?? summary
        let follow = followAction(artist: place?.whole ?? artist, source: source, connection: connection?.jellyfin)
        // Offline the page is what the phone kept of the artist, and only the songs on the phone play.
        let isOffline = OfflinePages.isOffline(accounts: accounts)
        let onPhone = isOffline ? OnPhoneLibrary.shared.index(accountID: source.accountID) : nil

        ArtistContent(
            summary: summary,
            detail: model.detail,
            latestReleaseDetail: model.latestReleaseDetail,
            isLoading: model.isLoading,
            hasError: model.hasError,
            isOffline: isOffline,
            serviceDidNotAnswer: model.serviceDidNotAnswer,
            isPreparingPlayback: model.isPreparingPlayback,
            play: { shuffled in
                if isOffline {
                    playFromPhone(artist, source: source, shuffle: shuffled)
                } else {
                    preparePlayback(source: source, shuffle: shuffled)
                }
            },
            radio: {
                guard currentSource == source, openedSource == source else { return }
                playbackTask?.cancel()
                player.startRadio(artist: artist)
            },
            playTopSong: { index in
                guard currentSource == source, openedSource == source,
                    let detail = model.detail, detail.topSongs.indices.contains(index)
                else { return }
                playbackTask?.cancel()
                var tracks = detail.topSongs.map(\.track)
                var start: Int? = index
                if isOffline {
                    guard let here = OfflinePages.onPhone(tracks, startingAt: index, accountID: source.accountID) else {
                        return
                    }
                    tracks = here.tracks
                    start = here.start
                }
                player.play(
                    tracks,
                    startingAt: start,
                    context: QueueContext(
                        kind: .artist, id: artist.id,
                        title: String(localized: "\(MediaTitleFormatting.artist(artist.name)) · Top songs")),
                    shuffle: false
                )
            },
            showAll: { shelf in
                guard currentSource == source, openedSource == source, let detail = model.detail else { return }
                // What the page's own shelf holds, a service's releases included.
                let page = isOffline ? nil : extras.page
                let albums =
                    switch shelf {
                    case .albums: ArtistContent.shownAlbums(detail, page: page)
                    case .singles: page?.singles ?? []
                    case .appearsOn: page?.appearsOn ?? []
                    }
                router.show(
                    ArtistAlbumsPage(
                        artist: artist, shelf: shelf, albums: albums, source: source, isAtService: place != nil))
            },
            showSongs: { showSongs(artist, source: source, isOffline: isOffline) },
            retry: {
                guard currentSource == source, openedSource == source else { return }
                playbackTask?.cancel()
                await load(connection: connection, source: source, isOffline: isOffline)
            },
            supportsRadio: accounts.musicFeatures.showsRadio && !isOffline,
            page: isOffline ? nil : extras.page,
            place: place,
            showService: { provider, id in
                guard currentSource == source, openedSource == source else { return }
                let there = ArtistSummary(id: id, name: artist.name, artworkURL: artist.artworkURL)
                router.show(ArtistAtService(artist: there, provider: provider, whole: artist))
            }
        )
        .environment(\.artistFollowAction, follow)
        .environment(\.opensAlbumsAtService, place != nil)
        .environment(\.pageService, place?.streamed)
        .environment(\.onPhoneIndex, onPhone)
        .songSelectionHost(selection, songs: Array((model.detail?.topSongs ?? []).prefix(5)))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSongs(artist, source: source, isOffline: isOffline, findsAtOnce: true)
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .tint(nil)
                .disabled(model.detail == nil)
                .accessibilityLabel("Find a song by \(MediaTitleFormatting.artist(artist.name))")
            }
            // With allstarr's follow, the Follow button is the artist's favorite control: allstarr follows every favourited artist,
            // from any app, so a separate Add to Favorites would be the same action twice.
            if follow == nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            Task {
                                guard currentSource == source, openedSource == source else { return }
                                await model.toggleFavorite()
                            }
                        } label: {
                            Label(
                                model.detail?.isFavorite == true
                                    ? String(localized: "Unfavorite") : String(localized: "Favorite"),
                                systemImage: model.detail?.isFavorite == true ? "star.slash" : "star"
                            )
                        }
                        .disabled(model.detail == nil || model.isSavingFavorite || model.isLoading)
                        PinMenuItems(pin: .artist(place?.whole ?? artist))
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(minWidth: 44, minHeight: 44)
                            .accessibilityHidden(true)
                    }
                    // The page's accent would color the dots; a bar button takes its color from the photo under it.
                    .tint(nil)
                    .accessibilityLabel("More artist actions")
                }
            } else if PlaylistPin.artist(place?.whole ?? artist).isOffered(by: accounts) {
                ToolbarItem(placement: .topBarTrailing) { ArtistPinMenu(artist: place?.whole ?? artist) }
            }
        }
        .alert(
            "Artist",
            isPresented: Binding(
                get: { model.actionError != nil },
                set: { if !$0 { model.actionError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { model.actionError = nil }
                .accessibilityLabel("Dismiss artist message")
        } message: {
            Text(model.actionError ?? "")
        }
        .reloadsWhenShownAgain {
            guard openedSource == source else { return }
            await load(connection: connection, source: source, isOffline: isOffline)
        }
        .task(
            id: ArtistExtrasRequest(
                artistID: summary.id, source: source, isOffline: isOffline,
                artistPages: accounts.currentCapabilities?.supports(.artistPages) == true
            )
        ) {
            let request = ArtistExtrasRequest(
                artistID: summary.id, source: source, isOffline: isOffline,
                artistPages: accounts.currentCapabilities?.supports(.artistPages) == true
            )
            // The joined page is the same whichever of the artist's ids it is asked for.
            guard request.artistPages, place == nil else { return }
            await extras.load(request, connection: connection?.jellyfin, capabilities: accounts.currentCapabilities)
        }
        .task(id: ArtistLoad(source: source, isOffline: isOffline)) {
            await AccountResponseCache.shared.use(accounts)
            guard !Task.isCancelled else { return }
            if let openedSource, openedSource.library != source.library { playbackTask?.cancel() }
            if let openedSource, openedSource.accountID != source.accountID {
                model.clear()
                dismiss()
                return
            }
            openedSource = source
            await load(connection: connection, source: source, isOffline: isOffline)
            #if DEBUG
            if !Task.isCancelled { UITestRouteSession.shared.loaded("artist-first") }
            #endif
        }
        .task(id: ArtistFollowRequest(source: source, capabilities: accounts.currentCapabilities)) {
            guard accounts.currentCapabilities?.supports(.follow) == true,
                accounts.currentCapabilities?.supports(.releases) == true
            else { return }
            guard let connection = connection?.jellyfin else {
                await follows.loadKept(source: source)
                return
            }
            do {
                try await follows.load(
                    source: source, connection: connection, capabilities: accounts.currentCapabilities)
            } catch {
                // The list as it was last read says more than none at all, which showed every artist as not followed.
                await follows.loadKept(source: source)
            }
        }
        .onChange(of: accounts.currentAccountId) {
            playbackTask?.cancel()
            model.clear()
            dismiss()
        }
        .onDisappear { playbackTask?.cancel() }
    }

    private func showSongs(
        _ artist: ArtistSummary, source: LibrarySourceID, isOffline: Bool, findsAtOnce: Bool = false
    ) {
        guard currentSource == source, openedSource == source, let detail = model.detail else { return }
        let page = isOffline ? nil : extras.page
        router.show(
            ArtistSongsPage(
                artist: artist,
                topSongs: isOffline
                    ? OnPhoneLibrary.shared.songs(by: artist, accountID: source.accountID).map {
                        LibraryTrack(track: $0)
                    }
                    : page.flatMap { $0.topSongs.isEmpty ? nil : $0.topSongs } ?? detail.topSongs,
                services: place.map { $0.service.map { [$0] } ?? [] } ?? page?.services ?? [],
                credit: ArtistSongCredit(
                    name: artist.name, ids: (page?.artistIDs ?? []).union([artist.id, summary.id])),
                source: source, place: place, findsAtOnce: findsAtOnce, isFromPhone: isOffline,
                awaitsServices: place == nil && page?.complete != true))
    }

    private var currentSource: LibrarySourceID {
        accounts.currentLibrarySource
    }

    private func followAction(
        artist: ArtistSummary, source: LibrarySourceID, connection: JellyfinConnection?
    ) -> ArtistFollowAction? {
        // The account's last known features, so the button is there with no server too: a follow made then is kept
        // on the phone and sent when the server answers again (`KeptLibraryWrites`).
        guard accounts.currentCapabilities?.supports(.follow) == true,
            accounts.currentCapabilities?.supports(.releases) == true, connection != nil || source.accountID != nil
        else { return nil }
        let capabilities = accounts.currentCapabilities
        return ArtistFollowAction(
            isFollowing: follows.isFollowing(artist, source: source),
            isBusy: follows.isBusy(artist.id, source: source),
            toggle: {
                guard currentSource == source, openedSource == source else { return }
                Task {
                    do {
                        guard let connection else {
                            await follows.toggleKept(artist, source: source)
                            return
                        }
                        try await follows.toggle(
                            artist, source: source, connection: connection, capabilities: capabilities)
                    } catch {
                        guard !Task.isCancelled, currentSource == source, openedSource == source else { return }
                        model.actionError = String(
                            localized: "Couldn't update this artist's follow status. Try again.")
                    }
                }
            }
        )
    }

    private func load(connection: MusicAccountConnection?, source: LibrarySourceID, isOffline: Bool) async {
        await SavedPages.use(accounts)
        await model.load(
            id: summary.id, at: place, connection: connection, accountID: source.accountID, isOffline: isOffline,
            fromPhone: isOffline ? OnPhoneLibrary.shared.artist(summary, accountID: source.accountID) : nil
        )
    }

    /// Offline, Play plays the artist's songs that are on this iPhone.
    private func playFromPhone(_ artist: ArtistSummary, source: LibrarySourceID, shuffle: Bool) {
        guard currentSource == source, openedSource == source else { return }
        playbackTask?.cancel()
        let tracks = OnPhoneLibrary.shared.songs(by: artist, accountID: source.accountID)
        guard !tracks.isEmpty else { return }
        player.play(
            tracks, startingAt: shuffle ? nil : 0,
            context: QueueContext(kind: .artist, id: artist.id, title: artist.name), shuffle: shuffle
        )
    }

    /// Whether the page still shows the account and library a tap was for, whatever the server's address is by now.
    private func isStillOpen(for source: LibrarySourceID) -> Bool {
        currentSource.library == source.library && openedSource?.library == source.library
    }

    private func preparePlayback(source: LibrarySourceID, shuffle: Bool) {
        guard currentSource == source, openedSource == source, !model.isPreparingPlayback else { return }
        playbackTask?.cancel()
        let requestToken = player.beginPlaybackRequest()
        playbackTask = Task {
            guard isStillOpen(for: source), player.playbackRequestToken == requestToken else { return }
            guard let page = await model.playbackPage(), !Task.isCancelled,
                isStillOpen(for: source), player.playbackRequestToken == requestToken
            else { return }
            let artist = model.detail?.summary ?? summary
            let context = QueueContext(kind: .artist, id: artist.id, title: artist.name)
            player.play(
                page.tracks,
                startingAt: shuffle ? nil : 0,
                context: context,
                shuffle: shuffle,
                requestToken: requestToken
            )
            playbackCoordinator.continueLoading(
                library: page.library, artistID: artist.id, offset: page.offset, total: page.total,
                seen: Set(page.tracks.map(\.id)), context: context, accounts: accounts, player: player,
                requestToken: requestToken
            ) {
                guard isStillOpen(for: source), player.playbackRequestToken == requestToken else { return }
                model.actionError = String(localized: "Couldn't load the artist's songs. Try again.")
            }
        }
    }
}

/// What the artist page loads for: the server it asks, and whether it may ask it.
struct ArtistLoad: Hashable {
    let source: LibrarySourceID
    let isOffline: Bool
}

struct ArtistFollowAction: Sendable {
    let isFollowing: Bool
    let isBusy: Bool
    let toggle: @MainActor () -> Void
}

private struct ArtistFollowActionKey: EnvironmentKey {
    static let defaultValue: ArtistFollowAction? = nil
}

extension EnvironmentValues {
    var artistFollowAction: ArtistFollowAction? {
        get { self[ArtistFollowActionKey.self] }
        set { self[ArtistFollowActionKey.self] = newValue }
    }
}

struct ArtistFollowButton: View {
    let action: ArtistFollowAction
    var minHeight: CGFloat = 44
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action.toggle) {
            HStack(spacing: 6) {
                if action.isFollowing {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.heavy))
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                        .accessibilityHidden(true)
                }
                Text(action.isFollowing ? String(localized: "Following") : String(localized: "Follow"))
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
            .animation(reduceMotion ? nil : SongbirdMotion.small, value: action.isFollowing)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil, minHeight: minHeight)
            .background(Color(.secondarySystemBackground), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .disabled(action.isBusy)
        .accessibilityLabel(
            action.isFollowing ? String(localized: "Following artist") : String(localized: "Follow artist")
        )
        .accessibilityValue(action.isBusy ? String(localized: "Updating follow status") : "")
        .accessibilityHint(
            action.isFollowing
                ? String(localized: "Stop following new releases from this artist")
                : String(localized: "Follow new releases from this artist"))
    }
}

private struct ArtistFollowRequest: Hashable {
    let source: LibrarySourceID
    let capabilities: AllstarrCapabilities?
}

@MainActor
@Observable
final class ArtistFollowStore {
    static let shared = ArtistFollowStore()

    private struct ArtistKey: Hashable {
        let source: LibrarySourceID
        let artistID: String
    }

    private struct Load {
        let id = UUID()
        let task: Task<[AllstarrReleaseArtist], Error>
    }

    /// A followed artist as kept for a time with no server.
    private struct SavedFollow: Codable, Sendable {
        let id: String?
        let name: String
    }

    private static let savedKey = "followed-artists"

    private var followedArtists: [LibrarySourceID: [AllstarrReleaseArtist]] = [:]
    /// The list as the server last gave it, read from the phone while the server can't be asked. Apart from
    /// `followedArtists`, so the real list is still asked for once the server answers.
    private var savedArtists: [UUID: [AllstarrReleaseArtist]] = [:]
    /// Follows and unfollows waiting to be sent (`KeptLibraryWrites`), which say more than either list.
    private var keptFollows: [UUID: [String: Bool]] = [:]
    private var loading: Set<LibrarySourceID> = []
    private var saving: Set<ArtistKey> = []
    @ObservationIgnored private var loads: [LibrarySourceID: Load] = [:]

    func isFollowing(_ artist: ArtistSummary, source: LibrarySourceID) -> Bool {
        if let accountID = source.accountID, let kept = keptFollows[accountID]?[artist.id] { return kept }
        let artists = followedArtists[source] ?? source.accountID.flatMap { savedArtists[$0] }
        return artists?.contains(where: { matches($0, artist: artist) }) == true
    }

    /// With no server: the list it last gave and the follows waiting to be sent.
    func loadKept(source: LibrarySourceID) async {
        guard let accountID = source.accountID else { return }
        var kept: [String: Bool] = [:]
        for write in await KeptLibraryWrites.shared.writes(for: accountID) where write.kind == .follow {
            kept[write.itemId] = write.isOn
        }
        keptFollows[accountID] = kept
        guard savedArtists[accountID] == nil else { return }
        let saved = await SavedPageStore.shared.page([SavedFollow].self, accountID: accountID, key: Self.savedKey).value
        savedArtists[accountID] = (saved ?? []).map { AllstarrReleaseArtist(artistId: $0.id, name: $0.name) }
    }

    /// Follows or unfollows with no server to ask: kept on the phone, shown, and sent later.
    func toggleKept(_ artist: ArtistSummary, source: LibrarySourceID) async {
        await keep(!isFollowing(artist, source: source), artist: artist, source: source)
    }

    private func keep(_ following: Bool, artist: ArtistSummary, source: LibrarySourceID) async {
        guard let accountID = source.accountID else { return }
        await loadKept(source: source)
        await KeptLibraryWrites.shared.keep(.follow, itemId: artist.id, isOn: following, accountId: accountID)
        keptFollows[accountID, default: [:]][artist.id] = following
    }

    /// The kept follows were sent: the server's list is the truth again and is asked for afresh.
    func keptWereSent(accountID: UUID) {
        keptFollows[accountID] = nil
        for source in followedArtists.keys where source.accountID == accountID { followedArtists[source] = nil }
    }

    func isBusy(_ artistID: String, source: LibrarySourceID) -> Bool {
        loading.contains(source) || saving.contains(ArtistKey(source: source, artistID: artistID))
    }

    func load(source: LibrarySourceID, connection: JellyfinConnection, capabilities: AllstarrCapabilities?) async throws
    {
        // The service gates the only follows read behind the releases capability.
        guard capabilities?.supports(.releases) == true else { throw URLError(.resourceUnavailable) }
        try await load(source: source, service: AllstarrService(connection: connection, capabilities: capabilities))
    }

    private func load(source: LibrarySourceID, service: AllstarrService) async throws {
        guard followedArtists[source] == nil else { return }
        let load: Load
        if let existing = loads[source] {
            load = existing
        } else {
            load = Load(task: Task { try await service.releases().followedArtists })
            loads[source] = load
            loading.insert(source)
        }
        do {
            let artists = try await load.task.value
            guard loads[source]?.id == load.id else { return }
            followedArtists[source] = artists
            loads[source] = nil
            loading.remove(source)
            if let accountID = source.accountID {
                let saved = artists.map { SavedFollow(id: $0.artistId, name: $0.name) }
                try? await SavedPageStore.shared.save(saved, accountID: accountID, key: Self.savedKey)
            }
        } catch {
            if loads[source]?.id == load.id {
                loads[source] = nil
                loading.remove(source)
            }
            throw error
        }
    }

    func toggle(
        _ artist: ArtistSummary, source: LibrarySourceID, connection: JellyfinConnection,
        capabilities: AllstarrCapabilities?
    ) async throws {
        // What the button said when it was tapped. The list may only arrive now, and then "Follow" on an artist who
        // was followed all along unfollowed them.
        let following = !isFollowing(artist, source: source)
        do {
            try await load(source: source, connection: connection, capabilities: capabilities)
        } catch  where KeptLibraryWrites.isUnreachable(error) {
            // The server has gone quiet since the page opened: as with none found.
            await keep(following, artist: artist, source: source)
            return
        }
        try Task.checkCancellation()
        guard isFollowing(artist, source: source) != following else { return }
        try await saveFollowing(
            following, artist: artist, source: source,
            service: AllstarrService(connection: connection, capabilities: capabilities)
        )
    }

    /// With no server to ask (none found yet, Offline mode, a dead spot) the unfollow is kept on the phone and sent
    /// when the server answers again, as the artist page's own button does.
    func unfollow(_ artist: ArtistSummary, source: LibrarySourceID, service: AllstarrService?) async throws {
        guard let service else {
            await keepUnfollow(artist, source: source)
            return
        }
        do {
            try await load(source: source, service: service)
        } catch  where KeptLibraryWrites.isUnreachable(error) && source.accountID != nil {
            await keepUnfollow(artist, source: source)
            return
        }
        try Task.checkCancellation()
        try await saveFollowing(false, artist: artist, source: source, service: service)
    }

    private func keepUnfollow(_ artist: ArtistSummary, source: LibrarySourceID) async {
        await keep(false, artist: artist, source: source)
    }

    private func saveFollowing(
        _ following: Bool, artist: ArtistSummary, source: LibrarySourceID, service: AllstarrService
    ) async throws {
        // Both callers finish the shared initial load before any optimistic write.
        let key = ArtistKey(source: source, artistID: artist.id)
        guard saving.insert(key).inserted else { throw URLError(.resourceUnavailable) }
        let wasFollowing = isFollowing(artist, source: source)
        setFollowing(following, artist: artist, source: source)
        defer { saving.remove(key) }
        do {
            let result: AllstarrReleaseArtist?
            if following {
                result = try await service.follow(artistId: artist.id)
            } else {
                result = try await service.unfollow(artistId: artist.id)
            }
            guard result != nil else { throw URLError(.resourceUnavailable) }
            if let accountID = source.accountID {
                await KeptLibraryWrites.shared.forget(.follow, itemId: artist.id, accountId: accountID)
                keptFollows[accountID]?[artist.id] = nil
            }
        } catch  where KeptLibraryWrites.isUnreachable(error) && source.accountID != nil {
            // Kept on the phone and sent when the server answers again; the button keeps what was asked.
            if let accountID = source.accountID {
                await KeptLibraryWrites.shared.keep(.follow, itemId: artist.id, isOn: following, accountId: accountID)
                keptFollows[accountID, default: [:]][artist.id] = following
            }
        } catch {
            setFollowing(wasFollowing, artist: artist, source: source)
            throw error
        }
    }

    private func setFollowing(_ following: Bool, artist: ArtistSummary, source: LibrarySourceID) {
        var artists = followedArtists[source] ?? []
        artists.removeAll { matches($0, artist: artist) }
        if following {
            artists.append(AllstarrReleaseArtist(artistId: artist.id, name: artist.name))
        }
        followedArtists[source] = artists
    }

    private func matches(_ followed: AllstarrReleaseArtist, artist: ArtistSummary) -> Bool {
        if let artistID = followed.artistId { return artistID == artist.id }
        return followed.name.localizedCaseInsensitiveCompare(artist.name) == .orderedSame
    }
}

#Preview("Artist · Follow") {
    HStack(spacing: 10) {
        ArtistFollowButton(action: ArtistFollowAction(isFollowing: false, isBusy: false, toggle: {}))
        ArtistFollowButton(action: ArtistFollowAction(isFollowing: true, isBusy: false, toggle: {}))
    }
    .padding(20)
}

#Preview("Artist · Following · Accessibility") {
    ArtistFollowButton(action: ArtistFollowAction(isFollowing: true, isBusy: false, toggle: {}))
        .padding(20)
        .dynamicTypeSize(.accessibility5)
        .preferredColorScheme(.dark)
}

import SongbirdModels
import DesignSystem
import ServerKit
import SwiftUI

struct ForYouFollowingView: View {
    let model: ForYouModel
    let source: ForYouSourceID
    let connection: JellyfinConnection?
    let isCurrentSource: @MainActor () -> Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ForYouFollowingList(model: model, source: source, connection: connection, isCurrentSource: isCurrentSource)
                .navigationTitle("Following")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.hidden, for: .navigationBar)
                .scrollEdgeEffectStyle(.soft, for: .top)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .close) { dismiss() }
                            .tint(.primary)
                            .accessibilityLabel("Close artists you follow")
                    }
                }
        }
        .tint(SongbirdColor.accent)
        .presentationDragIndicator(.visible)
    }
}

/// Following as a page of the You sheet, with its own model like the releases page.
struct ForYouFollowingPage: View {
    @Environment(AccountManager.self) private var accounts
    @State private var model = ForYouModel(includesMixes: false)

    var body: some View {
        let source = currentSource
        let connection = accounts.currentMusicConnection?.jellyfin.flatMap { $0.isAllstarr ? $0 : nil }
        // Offline the list is the one last saved, and the server isn't asked.
        let isOffline = OfflinePages.isOffline(accounts: accounts)
        ForYouFollowingList(
            model: model, source: source, connection: connection,
            isCurrentSource: { source == currentSource }, isSettingsPage: true
        )
        .settingsTheme()
        .navigationTitle("Following")
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
        .task(id: ForYouLoad(source: source, isOffline: isOffline)) {
            await model.load(
                connection: connection, source: source, isOffline: isOffline,
                isCurrentSource: { source == currentSource }
            )
        }
        .onChange(of: source) { model.cancelActions() }
        .onDisappear { model.cancelActions() }
    }

    private var currentSource: ForYouSourceID {
        ForYouSourceID(
            accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection,
            capabilities: accounts.currentServerKind == .allstarr ? accounts.currentCapabilities : nil,
            musicCapabilities: accounts.currentMusicCapabilities
        )
    }
}

private struct ForYouFollowingList: View {
    let model: ForYouModel
    let source: ForYouSourceID
    let connection: JellyfinConnection?
    let isCurrentSource: @MainActor () -> Bool
    /// Inside the You sheet the song-tinted background shows through, as on the other Settings pages.
    var isSettingsPage = false

    var body: some View {
        List {
            Group {
                if isSettingsPage {
                    BrowseContentTitle(title: String(localized: "Following"))
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                        .listRowSeparator(.hidden)
                }
                rows
            }
            .listRowBackground(isSettingsPage ? Color.clear : nil)
        }
        .placeholderReveal(isPlaceholder: model.followedArtists.isEmpty && model.isInitialLoadingFollowing)
        .listStyle(.plain)
        .scrollContentBackground(isSettingsPage ? .hidden : .automatic)
        .phoneLandscapeReadingWidth()
        .refreshesItself {
            guard isCurrentSource() else { return }
            await model.refresh()
        }
        .alert("Couldn't update following", isPresented: Binding(
            get: { isCurrentSource() && model.unfollowError != nil },
            set: { if !$0 { model.unfollowError = nil } }
        )) {
            Button("OK", role: .cancel) { model.unfollowError = nil }
        } message: {
            Text(model.unfollowError ?? "")
        }
    }

    @ViewBuilder
    private var rows: some View {
        if !isCurrentSource() {
            ContentUnavailableView("Account changed", systemImage: "person.crop.circle")
        } else {
            if model.followedArtists.isEmpty {
                if model.isInitialLoadingFollowing {
                    VStack(spacing: 10) {
                        LoadingDots()
                        Text("Loading artists you follow")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Loading artists you follow")
                    .frame(maxWidth: .infinity, minHeight: 88)
                } else if !model.releasesFailed {
                    ContentUnavailableView(
                        "Follow your favorite artists", systemImage: "person.2",
                        description: Text("Artists you follow will appear here, along with their new releases.")
                    )
                }
            } else {
                ForEach(Array(model.followedArtists.enumerated()), id: \.offset) { index, artist in
                    ForYouFollowedArtistRow(
                        artist: artist, source: source, connection: connection,
                        isUnfollowing: model.unfollowingArtistID == artist.artistId,
                        isBusy: model.unfollowingArtistID != nil,
                        isCurrentSource: isCurrentSource,
                        unfollow: {
                            Task {
                                guard isCurrentSource() else { return }
                                await model.unfollow(artist)
                            }
                        }
                    )
                    .revealSlot(index)
                }
            }
            if model.releasesFailed {
                ForYouSectionMessage(
                    title: String(localized: "Couldn't load following"), detail: String(localized: "Check your connection and try again."),
                    retry: {
                        guard isCurrentSource() else { return }
                        await model.refresh()
                    }
                )
            }
        }
    }
}

private struct ForYouArtistImageRequest: Hashable {
    let source: ForYouSourceID
    let artist: AllstarrReleaseArtist
}

/// Followed artists' pictures, remembered so going back to Following shows them at once instead of asking
/// the server for each artist again. A relaunch reads them from disk.
@MainActor
private enum ForYouArtistImages {
    private static var urls: [ForYouArtistImageRequest: URL?] = [:]

    static func cached(_ request: ForYouArtistImageRequest) -> URL?? { urls[request] }

    static func load(_ request: ForYouArtistImageRequest, id: String, connection: JellyfinConnection) async -> URL?? {
        let key = "following-artist-\(id)"
        let accountID = request.source.home.accountID
        if let stored = await ScreenResponseCache.load(ArtistSummary.self, accountID: accountID, key: key) {
            urls[request] = stored.artworkURL
            Task { await refresh(request, id: id, connection: connection, key: key) }
            return stored.artworkURL
        }
        return await refresh(request, id: id, connection: connection, key: key)
    }

    @discardableResult
    private static func refresh(
        _ request: ForYouArtistImageRequest, id: String, connection: JellyfinConnection, key: String
    ) async -> URL?? {
        guard let artist = try? await connection.musicLibrary.artistSummary(id: id) else { return nil }
        urls[request] = artist.artworkURL
        await ScreenResponseCache.save(artist, accountID: request.source.home.accountID, key: key)
        return artist.artworkURL
    }
}

private struct ForYouFollowedArtistRow: View {
    let artist: AllstarrReleaseArtist
    let source: ForYouSourceID
    let connection: JellyfinConnection?
    let isUnfollowing: Bool
    let isBusy: Bool
    let isCurrentSource: @MainActor () -> Bool
    let unfollow: @MainActor () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var imageURL: URL?
    @State private var imageRequest: ForYouArtistImageRequest?

    var body: some View {
        let request = ForYouArtistImageRequest(source: source, artist: artist)
        let shownURL = artist.imageURL
            ?? (imageRequest == request ? imageURL : ForYouArtistImages.cached(request) ?? nil)
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            HStack(spacing: 12) {
                InitialAvatar(
                    name: artist.name,
                    imageURL: isCurrentSource() ? shownURL : nil,
                    size: 44
                )
                Text(MediaTitleFormatting.artist(artist.name))
                    .font(.body.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if source.supportsFollow, let id = artist.artistId, !id.isEmpty {
                Button(action: unfollow) {
                    Group {
                        if isUnfollowing {
                            LoadingDots(size: .small)
                        } else {
                            Text("Unfollow")
                                .font(.subheadline)
                        }
                    }
                    .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .disabled(isBusy)
                .accessibilityLabel("Unfollow \(MediaTitleFormatting.artist(artist.name))")
                .accessibilityValue(isUnfollowing ? String(localized: "Updating") : "")
            }
        }
        .padding(.vertical, 4)
        .task(id: request) {
            guard artist.imageURL == nil, !Task.isCancelled, isCurrentSource() else { return }
            if let cached = ForYouArtistImages.cached(request) {
                imageURL = cached
                imageRequest = request
                return
            }
            imageURL = nil
            imageRequest = nil
            guard source.supportsReleases, let connection, connection.isAllstarr,
                  let id = artist.artistId, !id.isEmpty,
                  let url = await ForYouArtistImages.load(request, id: id, connection: connection) else { return }
            guard !Task.isCancelled, isCurrentSource() else { return }
            imageURL = url
            imageRequest = request
        }
    }
}

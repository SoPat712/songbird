import DesignSystem
import ServerKit
import SongbirdModels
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
        .modifier(SheetGrabber())
        .padSheetShape(.form)
    }
}

private struct ForYouFollowingList: View {
    let model: ForYouModel
    let source: ForYouSourceID
    let connection: JellyfinConnection?
    let isCurrentSource: @MainActor () -> Bool
    @Environment(AccountManager.self) private var accounts

    var body: some View {
        List {
            rows
        }
        .placeholderReveal(isPlaceholder: model.followedArtists.isEmpty && model.isInitialLoadingFollowing)
        .listStyle(.plain)
        .phoneLandscapeReadingWidth()
        .refreshesItself {
            guard isCurrentSource() else { return }
            if OfflinePages.isOffline(accounts: accounts) {
                await OfflinePages.lookForServer(accounts: accounts)
            } else {
                await model.refresh()
            }
        }
        .alert(
            "Couldn't update following",
            isPresented: Binding(
                get: { isCurrentSource() && model.unfollowError != nil },
                set: { if !$0 { model.unfollowError = nil } }
            )
        ) {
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
                        description: Text(
                            "The artists you follow show up here, and their new music shows up in New releases.")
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
                    title: String(localized: "Couldn't load following"),
                    detail: String(localized: "Check your connection and try again."),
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
        let shownURL =
            artist.imageURL
            ?? (imageRequest == request ? imageURL : ForYouArtistImages.cached(request) ?? nil)
        let layout =
            dynamicTypeSize.isAccessibilitySize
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
                let url = await ForYouArtistImages.load(request, id: id, connection: connection)
            else { return }
            guard !Task.isCancelled, isCurrentSource() else { return }
            imageURL = url
            imageRequest = request
        }
    }
}

import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// Every Made for you mix as one list, in the Playlists page's shape. Home's row of large cards "is very long" to
/// swipe through.
struct MadeForYouDestination: Hashable, Sendable {
    let source: HomeSourceID
    /// allstarr's mixes, each loaded when it is opened.
    var storedMixes: [HomeStoredMix] = []
    /// The app's own mixes on plain Jellyfin, which Home already holds whole.
    var mixes: [Mix] = []
    /// The section's own name where the list isn't Made for you (For You's daily mixes and service feeds).
    var title: String? = nil
}

struct MadeForYouView: View {
    let destination: MadeForYouDestination
    @Environment(AccountManager.self) private var accounts
    @Environment(BrowseRouter.self) private var router: BrowseRouter?
    @State private var loadingMixID: String?
    @State private var openTask: Task<Void, Never>?
    @State private var showsError = false
    /// Offline, the songs saved for each of allstarr's mixes, by the mix's id.
    @State private var savedMixSongs: [String: [String]] = [:]

    var body: some View {
        let isOffline = OfflinePages.isOffline(accounts: accounts)
        MadeForYouContent(
            storedMixes: destination.storedMixes, mixes: destination.mixes, loadingMixID: loadingMixID, open: open,
            title: destination.title ?? String(localized: "Made for you"),
            savedMixSongs: isOffline ? savedMixSongs : [:]
        )
        .environment(
            \.onPhoneIndex, isOffline ? OnPhoneLibrary.shared.index(accountID: destination.source.accountID) : nil
        )
        .task(id: isOffline) {
            guard isOffline else { return }
            var songs: [String: [String]] = [:]
            for mix in destination.storedMixes where mix.isReady {
                if let saved = await SavedMixes.mix(mix.id, accountID: destination.source.accountID) {
                    songs[mix.id] = saved.tracks.map(\.id)
                }
            }
            guard !Task.isCancelled else { return }
            savedMixSongs = songs
        }
        .alert("Couldn't load this mix", isPresented: $showsError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check your connection and try again.")
        }
        .onDisappear { openTask?.cancel() }
    }

    private var currentSource: HomeSourceID {
        HomeSourceID(
            accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection,
            capabilities: accounts.currentCapabilities, musicCapabilities: accounts.currentMusicCapabilities
        )
    }

    /// Loads the mix's songs as Home does, from the saved copy when there is one, and opens its page.
    private func open(_ mix: HomeStoredMix) {
        let source = currentSource
        guard mix.isReady, loadingMixID == nil, source.accountID == destination.source.accountID else { return }
        loadingMixID = mix.id
        openTask = Task {
            defer { loadingMixID = nil }
            do {
                let key = "mix:\(mix.id)"
                var result = await ScreenResponseCache.load(Mix.self, accountID: source.accountID, key: key)
                if result == nil, OfflinePages.isOffline(accounts: accounts) {
                    // Offline nothing is asked: the page opens with the songs saved for the mix, or in its shape
                    // with none.
                    result =
                        await SavedMixes.mix(mix.id, accountID: source.accountID)
                        ?? Mix(
                            id: mix.id, title: mix.summary.name, reason: mix.summary.description, tracks: [],
                            coverURLs: mix.coverURLs
                        )
                }
                if result == nil {
                    guard let connection = accounts.currentConnection else { throw URLError(.notConnectedToInternet) }
                    let service = AllstarrService(connection: connection, capabilities: accounts.currentCapabilities)
                    let tracks = try await service.mixItems(mixId: mix.id)
                    try Task.checkCancellation()
                    let loaded = Mix(
                        id: mix.id, title: mix.summary.name, reason: mix.summary.description,
                        tracks: tracks, coverURLs: mix.coverURLs
                    )
                    await ScreenResponseCache.save(loaded, accountID: source.accountID, key: key)
                    await SavedMixes.keep(loaded, accountID: source.accountID)
                    result = loaded
                }
                guard let result, source.accountID == accounts.currentAccountId, !Task.isCancelled else { return }
                router?.show(result)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                showsError = true
            }
        }
    }
}

struct MadeForYouContent: View {
    let storedMixes: [HomeStoredMix]
    let mixes: [Mix]
    var loadingMixID: String?
    var open: @MainActor (HomeStoredMix) -> Void = { _ in }
    var title = String(localized: "Made for you")
    /// Offline, the songs saved for each of allstarr's mixes, by the mix's id.
    var savedMixSongs: [String: [String]] = [:]
    @Environment(\.locale) private var locale
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.onPhoneIndex) private var onPhone

    private var count: Int { storedMixes.count + mixes.count }

    var body: some View {
        let slots = PlaceholderRevealTiming.standard.slots(
            for: (storedMixes.map(\.id) + mixes.map(\.id)).prefix(12).map { $0 })
        ScrollView {
            VStack(spacing: 0) {
                LibraryPageHeader(
                    title: title, count: count,
                    spokenCount: String(AttributedString(localized: "^[\(count) mix](inflect: true)").characters)
                )
                PlaceholderReveal(isPlaceholder: false, spacing: 0) {
                    LazyVStack(spacing: 0) {
                        ForEach(storedMixes) { mix in
                            Button {
                                open(mix)
                            } label: {
                                MadeForYouRow(
                                    title: mix.summary.name, subtitle: subtitle(mix), isLoading: loadingMixID == mix.id,
                                    opens: mix.isReady
                                ) {
                                    MixArtwork(summary: mix.summary)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(!mix.isReady || loadingMixID != nil)
                            .hoverEffect(.highlight, isEnabled: usesTabletLayout)
                            .accessibilityLabel("\(mix.summary.name), \(subtitle(mix))")
                            .accessibilityHint(mix.isReady ? String(localized: "Open mix") : "")
                            .offlineDimmed(isUnavailable(mix)) { open(mix) }
                            .revealSlot(slots[mix.id])
                        }
                        ForEach(mixes) { mix in
                            NavigationLink(value: AnyHashable(mix)) {
                                MadeForYouRow(
                                    title: mix.title, subtitle: HomeFormatting.mixMetadata(mix, locale: locale)
                                ) {
                                    PlaylistMosaic(urls: covers(mix))
                                }
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight, isEnabled: usesTabletLayout)
                            .accessibilityLabel("\(mix.title), \(HomeFormatting.mixMetadata(mix, locale: locale))")
                            .accessibilityHint("Open mix")
                            .offlineDimmed(onPhone.map { !$0.holds(mix: mix) } ?? false, opening: AnyHashable(mix))
                            .revealSlot(slots[mix.id])
                        }
                    }
                    .padding(.horizontal, 16)
                } placeholder: {
                    EmptyView()
                }
            }
            .padding(.bottom, 20)
            .frame(maxWidth: usesTabletLayout ? 900 : .infinity)
            .phoneLandscapeReadingWidth()
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemBackground))
        .navigationTitle(title)
        .hiddenNavigationTitle()
        .toolbar(.visible, for: .navigationBar)
        .tint(SongbirdColor.accent)
    }

    /// Offline, a mix is in full color when its playlist was downloaded, or when one of the songs saved for it is
    /// on the phone.
    private func isUnavailable(_ mix: HomeStoredMix) -> Bool {
        guard let onPhone, mix.isReady else { return false }
        return !onPhone.holds(playlistID: mix.summary.playlistId) && !onPhone.holds(anyOf: savedMixSongs[mix.id] ?? [])
    }

    /// What Home's card says under the name: the mix's size, or why it can't be opened yet.
    private func subtitle(_ mix: HomeStoredMix) -> String {
        if let reason = mix.unavailableReason { return reason }
        let size =
            "\(HomeFormatting.songCount(mix.summary.itemCount, locale: locale)) · \(HomeFormatting.duration(mix.summary.duration, locale: locale))"
        return loadingMixID == mix.id ? String(localized: "Loading…") : size
    }

    private func covers(_ mix: Mix) -> [URL] {
        // Songs' artwork first, as on Home's card; a mix-level cover only when no song has art.
        let songCovers = mix.tracks.compactMap(\.artworkURL)
        var seen: Set<URL> = []
        return Array((songCovers.isEmpty ? mix.coverURLs : songCovers).filter { seen.insert($0).inserted }.prefix(4))
    }
}

/// A mix in the Playlists page's row: a 56 pt cover, the name, a line of detail and a chevron, with the divider
/// starting at the name.
private struct MadeForYouRow<Cover: View>: View {
    let title: String
    let subtitle: String
    let isLoading: Bool
    /// A mix that isn't built yet has nothing to open, so it shows no chevron.
    let opens: Bool
    let cover: Cover

    init(
        title: String, subtitle: String, isLoading: Bool = false, opens: Bool = true, @ViewBuilder cover: () -> Cover
    ) {
        self.title = title
        self.subtitle = subtitle
        self.isLoading = isLoading
        self.opens = opens
        self.cover = cover()
    }

    var body: some View {
        OpeningRowLabel(
            title: title, subtitle: subtitle, showsDivider: true, picture: { cover },
            trailing: {
                if isLoading {
                    LoadingDots(size: .small)
                        .accessibilityHidden(true)
                } else if opens {
                    RowChevron()
                }
            }
        )
    }
}

#Preview("Made for you · See all") {
    NavigationStack {
        MadeForYouContent(
            storedMixes: [],
            mixes: (1...8).map { index in
                Mix(
                    id: "mix-\(index)", title: "Mix \(index)", reason: "Because you played it", tracks: [],
                    coverURLs: [])
            }
        )
    }
}

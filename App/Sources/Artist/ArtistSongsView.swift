import DesignSystem
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct ArtistSongsView: View {
    /// The page as it was opened; `page` has what the server has said since.
    let opened: ArtistSongsPage
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var model = ArtistSongsModel()
    @State private var extras = ArtistExtrasModel()
    @State private var selection = SongSelection()
    @State private var words = ""
    @State private var isFinding = false
    @State private var hasOpened = false
    /// The server is asked which services the artist is on; until it has said so, nobody can be asked for a title.
    @State private var isAskingForServices = false
    @AppStorage(ArtistSongSort.key) private var sort = ArtistSongSort.popular
    @Environment(\.pageMargin) private var pageMargin

    init(page: ArtistSongsPage) { opened = page }

    private var page: ArtistSongsPage { extras.page.map(opened.adding) ?? opened }
    private var name: String { MediaTitleFormatting.artist(page.artist.name) }
    private var typed: String { words.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isTyping: Bool { !typed.isEmpty }

    var body: some View {
        let source = accounts.currentLibrarySource
        let connection = accounts.currentMusicConnection
        let isOffline = OfflinePages.isOffline(accounts: accounts)
        let page = page
        let shown = model.listed(by: sort, finding: typed)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LibraryPageHeader(
                    title: String(localized: "\(name) · Songs"),
                    count: isCounted(shown) ? shown.count : nil,
                    spokenCount: HomeFormatting.songCount(shown.count))
                SongColumns(items: shown, isLong: true) { index, song in
                    ArtistSongRow(song: song, number: nil, albumLine: albumLine(song)) {
                        play(index, in: shown)
                    }
                    .modifier(LovedSongMark(song: song, gutterWidth: pageMargin))
                    .songContextMenu(song, swipeGutter: pageMargin)
                    .fixedSize(horizontal: false, vertical: true)
                }
                footer(shown, page: page, isOffline: isOffline)
            }
            .padding(.bottom, 20)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color(.systemBackground))
        .searchable(
            text: $words, isPresented: $isFinding, placement: .navigationBarDrawer(displayMode: .always),
            prompt: String(localized: "Find a song by \(name)")
        )
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                LibrarySortMenu("Sort songs", currentChoice: sort.name) {
                    CoverMenuChoices(
                        title: "Sort by", selection: $sort, choices: ArtistSongSort.allCases, name: \.name)
                }
            }
        }
        .navigationTitle(String(localized: "\(name) · Songs"))
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
        .songSelectionHost(selection, songs: shown)
        .environment(\.pageService, opened.place?.streamed)
        .environment(\.onPhoneIndex, isOffline ? OnPhoneLibrary.shared.index(accountID: source.accountID) : nil)
        .task(id: extrasRequest(source: source, isOffline: isOffline)) {
            await loadServices()
        }
        .task(id: ArtistSongsLoad(source: source, isOffline: isOffline, services: page.services)) {
            // A new address or music library is the same artist's page; another account's isn't.
            guard source.accountID == opened.source.accountID else {
                dismiss()
                return
            }
            await load()
        }
        .task(
            id: ArtistSongsSearch(
                words: typed, isOffline: isOffline, services: page.services,
                capabilities: accounts.currentCapabilities)
        ) { await find() }
        .onAppear {
            guard !hasOpened else { return }
            hasOpened = true
            isFinding = opened.findsAtOnce
        }
    }

    /// Whether the number of songs is known: not while more may come, nor where some are missing.
    private func isCounted(_ shown: [LibraryTrack]) -> Bool {
        !model.isLoading && !model.hasError
            && !(isTyping && shown.isEmpty && (model.isFinding || isAskingForServices || model.couldNotFind))
    }

    private func extrasRequest(source: LibrarySourceID, isOffline: Bool) -> ArtistExtrasRequest {
        ArtistExtrasRequest(
            artistID: opened.artist.id, source: source, isOffline: isOffline,
            artistPages: accounts.currentCapabilities?.supports(.artistPages) == true)
    }

    private func loadServices() async {
        let request = extrasRequest(
            source: accounts.currentLibrarySource, isOffline: OfflinePages.isOffline(accounts: accounts))
        guard opened.awaitsServices, request.source.accountID == opened.source.accountID, request.artistPages,
            !request.isOffline
        else { return }
        isAskingForServices = extras.page == nil
        await extras.load(
            request, connection: accounts.currentMusicConnection?.jellyfin,
            capabilities: accounts.currentCapabilities)
        if !Task.isCancelled { isAskingForServices = false }
    }

    private func load() async {
        await model.load(
            page,
            library: OfflinePages.isOffline(accounts: accounts) ? nil : accounts.currentMusicConnection?.musicLibrary,
            source: accounts.currentLibrarySource)
    }

    private func find() async { await model.find(typed, page: page, search: search()) }

    /// A search of the artist's services alone, where the server can do that.
    private func search() -> ArtistSongsModel.Search? {
        guard !OfflinePages.isOffline(accounts: accounts), let connection = accounts.currentMusicConnection?.jellyfin
        else { return nil }
        let stream = AllstarrSearchStream(connection: connection)
        let capabilities = accounts.currentCapabilities
        let artist = page.artist.name
        let sources = Array(Set(page.services.map(\.source)).sorted().prefix(20))
        guard stream.searchesSources(for: "\(artist) \(typed)", capabilities: capabilities) else { return nil }
        return { words, found in
            try await stream.search(
                String("\(artist) \(words)".prefix(200)), sources: sources, limit: 40, capabilities: capabilities
            ) { snapshot in
                await found(
                    snapshot.sections.songs.compactMap { hit in
                        guard case .song(let song) = hit else { return nil }
                        return song
                    })
            }
        }
    }

    @ViewBuilder
    private func footer(_ shown: [LibraryTrack], page: ArtistSongsPage, isOffline: Bool) -> some View {
        // The services weren't named either: "no song with these words" would say more than is known.
        let isMissingServices =
            opened.awaitsServices && extras.page == nil && !isOffline
            && accounts.currentCapabilities?.supports(.artistPages) == true
        let isMissingAnswer =
            isTyping
            ? model.hasError || (model.couldNotFind || isMissingServices) && shown.isEmpty : model.hasError
        if isTyping, model.isFinding || model.isLoading || isAskingForServices {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .accessibilityLabel("Finding songs")
        } else if isMissingAnswer, !model.isLoading {
            InlineLoadError(
                message: String(localized: "Couldn't load songs"),
                spokenRetryLabel: String(localized: "Try loading songs again")
            ) {
                if isMissingServices { await loadServices() }
                if model.hasError { await load() }
                if isTyping { await find() }
            }
            .frame(maxWidth: .infinity)
            .padding(20)
        } else if isTyping, shown.isEmpty {
            VStack(spacing: 4) {
                Text("No song by \(name) with these words")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    SearchHandoff.shared.open("\(name) \(typed)")
                } label: {
                    Text("Search for \(name) \(typed)")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(20)
        } else if !isTyping, model.isLoading {
            ShimmerSkeleton(showsTitle: false, wideCount: 12)
                .padding(.horizontal, pageMargin)
                .accessibilityLabel("Loading songs")
        } else if !isTyping, !page.services.isEmpty, !isOffline {
            // The list ends where a service's list of popular songs does, which looks like the end of all there is.
            Text("Not here? Type its name above.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        }
    }

    private func albumLine(_ song: LibraryTrack) -> String? {
        MediaTitleFormatting.knownAlbum(song.track.album)
    }

    /// A tap in the list plays the list from there. A song that was looked for plays now and leaves the queue as it is,
    /// as one picked in Search does.
    private func play(_ index: Int, in shown: [LibraryTrack]) {
        guard shown.indices.contains(index) else { return }
        let context = QueueContext(
            kind: .artist, id: opened.artist.id, title: String(localized: "\(name) · Songs"))
        var tracks = shown.map(\.track)
        var start: Int? = index
        if OfflinePages.isOffline(accounts: accounts) {
            // The connection can go while the page is open, with songs in its list that aren't on the phone.
            guard
                let here = OfflinePages.onPhone(tracks, startingAt: index, accountID: accounts.currentAccountId)
            else { return }
            tracks = here.tracks
            start = here.start
        }
        if isTyping {
            player.playNow(shown[index].track, context: context)
        } else {
            player.play(tracks, startingAt: start, context: context, shuffle: false)
        }
    }
}

private struct ArtistSongsLoad: Hashable {
    let source: LibrarySourceID
    let isOffline: Bool
    let services: [AllstarrArtistPage.Service]
}

private struct ArtistSongsSearch: Hashable {
    let words: String
    let isOffline: Bool
    let services: [AllstarrArtistPage.Service]
    let capabilities: AllstarrCapabilities?
}

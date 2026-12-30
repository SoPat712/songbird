import DesignSystem
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

enum LibrarySection: String, CaseIterable, Hashable {
    case playlists = "Playlists"
    case artists = "Artists"
    case albums = "Albums"
    case songs = "Songs"
    case onDevice = "On this iPhone"

    var title: String {
        switch self {
        case .playlists: String(localized: "Playlists", comment: "Browse or filter label.")
        case .artists: String(localized: "Artists", comment: "Browse or filter label.")
        case .albums: String(localized: "Albums", comment: "Browse or filter label.")
        case .songs: String(localized: "Songs", comment: "Browse or filter label.")
        case .onDevice: String(localized: "On this iPhone", comment: "Browse or filter label.")
        }
    }
}

/// A Library chip destination; changing chips keeps the same page on the stack.
@MainActor
@Observable
final class LibraryChipPage: Hashable {
    var selection: LibrarySection
    /// The order this visit was opened in, as from "Recently added", until another is chosen. The chosen order is
    /// remembered; this one isn't, or Albums opened by date from then on.
    var visitAlbumSort: AlbumSort?

    init(selection: LibrarySection, visitAlbumSort: AlbumSort? = nil) {
        self.selection = selection
        self.visitAlbumSort = visitAlbumSort
    }

    nonisolated static func == (lhs: LibraryChipPage, rhs: LibraryChipPage) -> Bool {
        lhs === rhs
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

struct LibraryChipPageView: View {
    @Bindable var page: LibraryChipPage
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(LibraryPlaybackCoordinator.self) private var playbackCoordinator
    @AppStorage("library.albums.sort") private var albumSortValue = AlbumSort.recentlyAdded.rawValue
    @State private var shuffleTask: Task<Void, Never>?
    @State private var shuffleRequest = UUID()
    @State private var isPreparingShuffle = false
    @State private var showsShuffleError = false
    @State private var hasNoAlbums = false

    private var selection: LibrarySection { page.selection }
    private var sortChoices: [AlbumSort] { AlbumSort.choices(on: accounts.currentMusicCapabilities) }
    private var albumSort: AlbumSort {
        let sort = page.visitAlbumSort ?? AlbumSort(rawValue: albumSortValue) ?? .recentlyAdded
        // Most played may have been chosen on another account, whose server has it.
        return sortChoices.contains(sort) ? sort : .recentlyAdded
    }

    var body: some View {
        LibraryContent(selection: $page.selection) { AlbumsView(sort: albumSort, hasNoAlbums: $hasNoAlbums) }
            .toolbar {
                if selection == .albums {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        // Here rather than in the albums grid, so the view and Shuffle share one pill in this order.
                        AlbumsLayoutMenu(
                            sort: Binding(
                                get: { albumSort },
                                set: {
                                    page.visitAlbumSort = nil
                                    albumSortValue = $0.rawValue
                                }),
                            choices: sortChoices)
                        Button(action: shuffleAlbums) {
                            Image(systemName: "shuffle")
                                .accessibilityHidden(true)
                        }
                        // Offline it needs songs on the phone, not a connection: opened offline the app has none.
                        .disabled(
                            OfflinePages.isOffline(accounts: accounts)
                                ? OnPhoneLibrary.shared.tracks(accountID: accounts.currentAccountId).isEmpty
                                : accounts.currentMusicConnection == nil || isPreparingShuffle || hasNoAlbums
                        )
                        .accessibilityLabel("Shuffle all albums")
                    }
                }
            }
            .onChange(of: currentSource.library) {
                shuffleTask?.cancel()
                shuffleRequest = UUID()
                isPreparingShuffle = false
                showsShuffleError = false
            }
            .onChange(of: selection) { cancelShuffle() }
            .onDisappear { cancelShuffle() }
            .alert("Couldn't shuffle albums", isPresented: $showsShuffleError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Try again. Songs already loaded can keep playing.")
            }
    }

    private var currentSource: LibrarySourceID {
        accounts.currentLibrarySource
    }

    private func cancelShuffle() {
        shuffleTask?.cancel()
        shuffleRequest = UUID()
        isPreparingShuffle = false
    }

    private func shuffleAlbums() {
        // Offline, Shuffle plays what is on the phone and asks the server for nothing.
        if OfflinePages.isOffline(accounts: accounts) {
            cancelShuffle()
            let tracks = OnPhoneLibrary.shared.listedTracks(accountID: accounts.currentAccountId)
            guard !tracks.isEmpty else { return }
            player.play(tracks, context: QueueContext(kind: .songs, title: String(localized: "Albums")), shuffle: true)
            return
        }
        guard let connection = accounts.currentMusicConnection else { return }
        shuffleTask?.cancel()
        let source = currentSource.library
        let request = UUID()
        shuffleRequest = request
        let requestToken = player.beginPlaybackRequest()
        isPreparingShuffle = true
        let context = QueueContext(kind: .songs, id: request.uuidString, title: String(localized: "Albums"))
        shuffleTask = Task {
            defer { if shuffleRequest == request { isPreparingShuffle = false } }
            do {
                let library = connection.musicLibrary
                let first = try await library.shuffleStart()
                try Task.checkCancellation()
                guard source == currentSource.library, shuffleRequest == request, !first.songs.isEmpty,
                    player.playbackRequestToken == requestToken
                else { return }
                let tracks = first.songs.map(\.track)
                player.play(tracks, context: context, shuffle: true, requestToken: requestToken)
                isPreparingShuffle = false
                playbackCoordinator.continueLoading(
                    library: library, offset: first.nextStartIndex, total: first.total,
                    seen: Set(tracks.map(\.id)), context: context, accounts: accounts, player: player,
                    requestToken: requestToken
                ) {
                    guard source == currentSource.library, shuffleRequest == request,
                        player.playbackRequestToken == requestToken
                    else { return }
                    showsShuffleError = true
                }
            } catch {
                guard !Task.isCancelled, source == currentSource.library, shuffleRequest == request,
                    player.playbackRequestToken == requestToken
                else { return }
                showsShuffleError = true
            }
        }
    }
}

struct LibraryContent<Albums: View>: View {
    @Binding var selection: LibrarySection
    let albums: Albums
    @Environment(\.isPadDevice) private var isPadDevice

    private var title: String {
        isPadDevice && selection == .onDevice ? String(localized: "On this iPad") : selection.title
    }

    init(selection: Binding<LibrarySection>, @ViewBuilder albums: () -> Albums) {
        _selection = selection
        self.albums = albums()
    }

    var body: some View {
        // Stacked, so the outgoing and incoming sections overlap while they crossfade.
        ZStack {
            switch selection {
            case .playlists: PlaylistsView().transition(.opacity)
            case .artists: ArtistsView().transition(.opacity)
            case .albums: albums.transition(.opacity)
            case .songs: SongsView().transition(.opacity)
            case .onDevice: OnDeviceView(showsNavigationTitle: false).transition(.opacity)
            }
        }
        .background(Color(.systemBackground))
        .navigationTitle(title)
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }
}

/// A Library page's sort choices, in the top bar's pill beside the page's own button, so no row of the page goes to them.
struct LibrarySortMenu<Choices: View>: View {
    let title: LocalizedStringKey
    let currentChoice: String
    let choices: Choices

    init(_ title: LocalizedStringKey, currentChoice: String, @ViewBuilder choices: () -> Choices) {
        self.title = title
        self.currentChoice = currentChoice
        self.choices = choices()
    }

    var body: some View {
        Menu {
            choices
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .accessibilityHidden(true)
        }
        .accessibilityLabel(Text(title))
        .accessibilityValue(currentChoice)
    }
}

/// A Library page's top: the big title with its count beside it, then the list. On a tablet's own tabs the title is in
/// the bar and this only the space under it (`libraryTitleInBar`). The row of chips that
/// repeated the Library tab's own list under every title is gone: the tab's list is where a page is chosen.
struct LibraryPageHeader: View {
    /// The page's top, for the A–Z slider's first letter.
    static let topID = "library-page-top"

    let title: String
    /// The number beside the title; a blank keeps the title from moving when it arrives.
    let count: Int?
    /// The count in words for VoiceOver, such as "551 artists".
    let spokenCount: String?
    /// The A–Z slider stands at the page's edge. Its rows end a little earlier for it on a wide page, and so does the
    /// count over them.
    var isBesideLetters = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.titleStandsInBar) private var titleStandsInBar

    /// The least the A–Z slider keeps from the page's top: this header, or the space left where the title is in the bar.
    static func height(titleStandsInBar: Bool) -> CGFloat { titleStandsInBar ? 8 : 52 }

    var body: some View {
        if titleStandsInBar {
            // As far under the bar as Home's first section.
            Color.clear
                .frame(height: Self.height(titleStandsInBar: true))
                .accessibilityHidden(true)
                .id(Self.topID)
        } else {
            titleRow.id(Self.topID)
        }
    }

    private var titleRow: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return VStack(alignment: .leading, spacing: 0) {
            layout {
                BrowseContentTitle(title: title)
                LibraryPageCount(count: count, spokenCount: spokenCount)
            }
            .padding(.leading, pageMargin)
            .padding(
                .trailing,
                isBesideLetters && widePage != nil && !dynamicTypeSize.isAccessibilitySize
                    ? max(32, pageMargin) : pageMargin
            )
            Spacer().frame(height: 12)
        }
    }
}

extension View {
    /// What stands alone under a Library page's header, such as the message of an empty list, as tall as the rest of
    /// a page of this height: the message comes to its middle.
    func fillsLibraryPage(height: CGFloat, alignment: Alignment = .center) -> some View {
        modifier(FillsLibraryPage(pageHeight: height, alignment: alignment))
    }
}

private struct FillsLibraryPage: ViewModifier {
    let pageHeight: CGFloat
    let alignment: Alignment
    @Environment(\.titleStandsInBar) private var titleStandsInBar

    func body(content: Content) -> some View {
        let header = LibraryPageHeader.height(titleStandsInBar: titleStandsInBar)
        content.frame(maxWidth: .infinity, minHeight: max(0, pageHeight - header - 8), alignment: alignment)
    }
}

/// The number beside a Library page's title.
struct LibraryPageCount: View {
    let count: Int?
    let spokenCount: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(count.map { $0.formatted() } ?? " ")
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.secondary)
            .contentTransition(.numericText(value: Double(count ?? 0)))
            .animation(reduceMotion ? nil : SongbirdMotion.list, value: count)
            .accessibilityLabel(spokenCount ?? count.map { $0.formatted() } ?? "")
            .accessibilityHidden(count == nil)
    }
}

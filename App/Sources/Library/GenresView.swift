import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// Every genre in the library, A to Z, as the tiles Search shows a handful of, each opening its songs. From Library and
/// from Search's "All genres".
struct GenresView: View {
    @Environment(AccountManager.self) private var accounts
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var genres: [LibraryGenre] = []
    /// The server's names that `genres` was made of.
    @State private var names: [String] = []
    @State private var loadedSource: LibrarySourceID?
    @State private var isLoading = true
    @State private var hasError = false

    /// Two columns on a phone, four on its side; on a tablet four as in Search, and five where the page is wider still. At
    /// the largest text sizes half as many.
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: narrowest), spacing: Self.spacing, alignment: .top)]
    }
    private var narrowest: CGFloat {
        (widePage == nil ? 138 : 170) * (dynamicTypeSize.isAccessibilitySize ? 2 : 1)
    }
    private static let spacing: CGFloat = 12

    var body: some View {
        let source = accounts.currentLibrarySource
        let isCurrent = loadedSource != nil && loadedSource?.accountID == source.accountID
        let shown = isCurrent ? genres : []
        let header = LibraryPageHeader(
            title: String(localized: "Genres"),
            count: isCurrent && !(shown.isEmpty && (isLoading || hasError)) ? shown.count : nil,
            spokenCount: String(AttributedString(localized: "^[\(shown.count) genre](inflect: true)").characters))
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                LazyVGrid(columns: columns, spacing: Self.spacing) {
                    ForEach(shown, id: \.name) { tile in
                        let genre = MusicGenre(name: tile.name)
                        NavigationLink(value: AnyHashable(genre)) {
                            LibraryGenreTile(genre: genre, look: tile.look)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 4)
                .padding(.horizontal, pageMargin)
                if hasError, !shown.isEmpty {
                    InlineLoadError(
                        message: String(localized: "Couldn't load genres"),
                        spokenRetryLabel: String(localized: "Try loading genres again")
                    ) { await load(source) }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
            }
            .padding(.bottom, 20)
            .pageReadingWidth()
        }
        .dissolves(
            between: widePage.map {
                WidePage.cardCount(in: $0.contentWidth, narrowest: narrowest, spacing: Self.spacing)
            }
        )
        .libraryTitleInBar(header)
        .overlay {
            if shown.isEmpty {
                if !isCurrent || isLoading {
                    LoadingDots().accessibilityLabel("Loading genres")
                } else if hasError {
                    PageLoadError(
                        title: String(localized: "Couldn't load genres"),
                        spokenRetryLabel: String(localized: "Try loading genres again")
                    ) { await load(source) }
                } else {
                    ContentUnavailableView("No genres yet", systemImage: "guitars")
                }
            }
        }
        .background(Color(.systemBackground))
        .navigationTitle("Genres")
        .hiddenNavigationTitle()
        .refreshesItself { await load(source) }
        .task(id: source) { await load(source) }
        .tint(SongbirdColor.accent)
        #if DEBUG
        .debugRouteLoaded("genres", when: isCurrent && !isLoading)
        #endif
    }

    private func load(_ source: LibrarySourceID) async {
        isLoading = true
        hasError = false
        // Another account's genres never stand in for this one's.
        if loadedSource?.accountID != source.accountID {
            genres = []
            names = []
        }
        defer { if loadedSource == source { isLoading = false } }
        guard let connection = accounts.currentMusicConnection else {
            loadedSource = source
            hasError = true
            return
        }
        do {
            let names = try await connection.musicLibrary.musicGenres(matching: "", limit: 1_000)
            guard !Task.isCancelled else { return }
            // The page loads again on every return from a genre, while it slides back in: hundreds of names are not
            // taken apart for nothing then, and never on the main thread.
            if names != self.names {
                let tiles = await Task.detached { GenreArt.tiles(for: names) }.value
                guard !Task.isCancelled else { return }
                genres = tiles
                self.names = names
            }
            loadedSource = source
        } catch {
            guard !Task.isCancelled else { return }
            loadedSource = source
            hasError = true
        }
    }
}

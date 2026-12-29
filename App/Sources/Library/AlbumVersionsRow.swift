import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// The album's sources, as the list that opens from the header's line of where the album is: the library's copy, shown now and
/// checked, and the same album on each of the listener's services it was recognized on. Picking one shows that
/// source's album in this page's place. Releases that may be other editions follow under their own heading, and last a
/// search for the album on every service.
struct AlbumVersionsMenu<Label: View>: View {
    let twins: AllstarrAlbumTwins
    /// How many songs the page shows now, for the checked library entry.
    var shownSongCount: Int? = nil
    /// On an allstarr server: allstarr's whole album, checked by default, and the media server's own songs.
    var libraryChoice: AlbumLibraryChoice? = nil
    /// The service whose album the page shows, when the library has no such album: the only source there is to name.
    var onlyService: AllstarrProvider? = nil
    /// What "Search for More" looks for, nil where the services can't be searched.
    var moreSearch: String? = nil
    /// Opens the comparison with the services' albums of this name, where the server takes answers about them.
    var reviewMatches: (@MainActor () -> Void)? = nil
    let open: @MainActor (AllstarrAlbumTwins.Twin) -> Void
    @ViewBuilder let label: () -> Label
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @State private var isOpen = false
    /// What a choice opens once the list is gone: a sheet can't come up while it stands.
    @State private var afterwards: (@MainActor () -> Void)?

    /// Only albums whose page can open are offered.
    private var others: [AllstarrAlbumTwins.Twin] { twins.couldBe.filter { $0.pageID != nil } }
    /// A service's album comes from the server, so offline picking one left an empty page behind.
    private var isOffline: Bool { accounts.map { OfflinePages.isOffline(accounts: $0) } ?? false }

    private var libraryName: String {
        accounts?.currentCapabilities?.library?.provider.name ?? String(localized: "Your library")
    }

    private func isOnPage(_ twin: AllstarrAlbumTwins.Twin) -> Bool {
        twin.pageID != nil && twin.pageID == libraryChoice?.servicePageID
    }

    /// One line of the list.
    private struct Choice: Identifiable {
        enum Mark {
            case provider(AllstarrProvider?)
            case symbol(String)
        }

        let id: String
        let name: String
        var detail: String?
        let mark: Mark
        var isShown = false
        var isEnabled = true
        var hint = ""
        let pick: @MainActor () -> Void
    }

    /// What the page shows and what it can show in its place: the library's album, then every service the album is on,
    /// in the listener's search order.
    private var sources: [Choice] {
        var choices: [Choice] = []
        let library = accounts?.currentCapabilities?.library?.provider
        if let onlyService {
            choices.append(
                Choice(
                    id: "shown", name: onlyService.name, detail: shownSongCount.map(AlbumFormatting.songs),
                    mark: .provider(onlyService), isShown: true, pick: {}))
        } else if let libraryChoice, accounts?.currentMusicConnection?.isAllstarr == true {
            let showsLibrary = libraryChoice.servicePageID == nil
            choices.append(
                Choice(
                    id: "allstarr", name: "allstarr", detail: libraryChoice.wholeSongCount.map(AlbumFormatting.songs),
                    mark: .provider(DetailServicesRow.serviceProvider(id: "allstarr", name: "allstarr")),
                    isShown: showsLibrary && !libraryChoice.showsLibraryOnly, pick: { libraryChoice.select(false) }))
            // The media server is one of the places the album is, also when allstarr's album adds nothing to it.
            if libraryChoice.isInLibrary {
                choices.append(
                    Choice(
                        id: "library", name: libraryName,
                        detail: libraryChoice.librarySongCount.map(AlbumFormatting.songs), mark: .provider(library),
                        isShown: showsLibrary && libraryChoice.showsLibraryOnly, pick: { libraryChoice.select(true) }))
            }
        } else {
            choices.append(
                Choice(
                    id: "shown", name: libraryName, detail: shownSongCount.map(AlbumFormatting.songs),
                    mark: .provider(library), isShown: true, pick: {}))
        }
        return choices
            + twins.serviceSources.map { twin in
                let count = twin.songCount.flatMap { $0 > 0 ? AlbumFormatting.songs($0) : nil }
                return choice(
                    twin, name: twin.provider?.name ?? String(localized: "Your service"),
                    detail: twin.isAvailable ? count : String(localized: "Not answering right now"),
                    isEnabled: twin.isAvailable && !isOffline)
            }
    }

    private var otherVersions: [Choice] {
        others.map { twin in
            choice(
                twin, name: MediaTitleFormatting.album(twin.title), detail: details(of: twin), isEnabled: !isOffline,
                hint: twin.reason ?? "")
        }
    }

    private func choice(
        _ twin: AllstarrAlbumTwins.Twin, name: String, detail: String?, isEnabled: Bool, hint: String = ""
    ) -> Choice {
        let isShown = isOnPage(twin)
        return Choice(
            id: twin.id, name: name, detail: detail, mark: .provider(twin.provider), isShown: isShown,
            isEnabled: isShown || isEnabled, hint: hint, pick: { if !isShown { open(twin) } })
    }

    private var more: [Choice] {
        var choices: [Choice] = []
        if let reviewMatches {
            choices.append(
                Choice(
                    id: "review", name: String(localized: "Same Album?"), mark: .symbol("arrow.left.arrow.right"),
                    pick: { afterwards = reviewMatches }))
        }
        if let moreSearch {
            choices.append(
                Choice(
                    id: "search", name: String(localized: "Search for More"), mark: .symbol("magnifyingglass"),
                    pick: { afterwards = { SearchHandoff.shared.open(moreSearch, filter: .albums) } }))
        }
        return choices
    }

    var body: some View {
        Button {
            isOpen = true
        } label: {
            label()
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint(String(localized: "Shows the album's sources"))
        .popover(isPresented: $isOpen, arrowEdge: .top) {
            list.onDisappear {
                afterwards?()
                afterwards = nil
            }
        }
    }

    private var list: some View {
        let sources = sources
        let versions = otherVersions
        let more = more
        let all = sources + versions + more
        let heights = all.map { $0.detail == nil ? MarkedChoice.rowHeight : MarkedChoice.detailedRowHeight }
        return MarkedChoiceList(
            names: all.map(\.name), details: all.compactMap(\.detail),
            usualHeight: heights.reduce(0, +) + (versions.isEmpty ? 0 : 41) + (more.isEmpty ? 0 : 13)
        ) {
            ForEach(sources, content: row)
            if !versions.isEmpty {
                divider
                Text("Other Versions")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .padding(.horizontal, MarkedChoice.margin)
                    .accessibilityAddTraits(.isHeader)
                ForEach(versions, content: row)
            }
            if !more.isEmpty {
                divider
                ForEach(more, content: row)
            }
        }
    }

    private var divider: some View {
        Divider()
            .padding(.horizontal, MarkedChoice.margin)
            .padding(.vertical, 6)
    }

    private func row(_ choice: Choice) -> some View {
        MarkedChoiceRow(name: choice.name, detail: choice.detail, isChosen: choice.isShown) {
            choice.pick()
            isOpen = false
        } mark: {
            switch choice.mark {
            case .provider(let provider?): SongProviderIcon(provider: provider, size: MarkedChoice.markSize)
            // A plain server's own album.
            case .provider(nil): MarkedChoice.symbol("books.vertical.fill")
            case .symbol(let name): MarkedChoice.symbol(name)
            }
        }
        .disabled(!choice.isEnabled)
        .accessibilityHint(choice.hint)
    }

    /// "Deezer · 2020 · 10 songs"
    private func details(of twin: AllstarrAlbumTwins.Twin) -> String {
        var parts: [String] = []
        if let name = twin.provider?.name { parts.append(name) }
        if let year = twin.year { parts.append(year.formatted(.number.grouping(.never))) }
        if let count = twin.songCount, count > 0 { parts.append(AlbumFormatting.songs(count)) }
        return parts.joined(separator: " · ")
    }
}

/// Which of the album's two lists the page shows on an allstarr server: allstarr's whole album, or only the
/// media server's songs.
struct AlbumLibraryChoice {
    var showsLibraryOnly: Bool
    /// Whether the media server has the album, whole or in part.
    var isInLibrary: Bool
    /// The two lists' sizes, nil while the library's album hasn't loaded.
    var librarySongCount: Int?
    var wholeSongCount: Int?
    /// The service album this page shows, when it was picked from the library album's menu.
    var servicePageID: String? = nil
    var select: @MainActor (Bool) -> Void
}

/// allstarr's mark and name on the album's source line, and small beside them the logo of every place it brought the
/// album together from, as a search result's line has them.
struct AlbumSourceLabel: View {
    let provider: AllstarrProvider
    var places: [AllstarrProvider] = []
    var iconStyle: SongProviderIcon.Style = .neutral

    var body: some View {
        HStack(spacing: 5) {
            SongProviderIcon(provider: provider, size: 20, style: iconStyle)
            Text(provider.name).lineLimit(1).fixedSize()
            if !places.isEmpty {
                // As many as the line has room for, and how many more there are.
                ViewThatFits(in: .horizontal) {
                    ForEach(Array(stride(from: places.count, through: 1, by: -1)), id: \.self) { logos(first: $0) }
                }
                .padding(.leading, 1)
            }
        }
        .font(.caption)
        .padding(.top, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
    }

    private func logos(first count: Int) -> some View {
        HStack(spacing: 3) {
            ForEach(places.prefix(count), id: \.id) { SongProviderIcon(provider: $0, size: 14, style: iconStyle) }
            if count < places.count {
                Text(verbatim: "+\((places.count - count).formatted())")
                    .font(.caption2)
                    .fixedSize()
            }
        }
    }

    private var spokenLabel: String {
        let source = String(localized: "Source: \(provider.name)")
        guard !places.isEmpty else { return source }
        let names = ListFormatter.localizedString(byJoining: places.map(\.name))
        return "\(source), \(String(localized: "also on \(names)"))"
    }
}

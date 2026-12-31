import Foundation
import ServerKit
import SongbirdModels
import SwiftUI

/// Search provenance belongs to this entity and account, rather than every later page in the stack.
struct SearchDetailDestination: Hashable {
    let hit: SearchHit
    let origin: SearchResultSource
    let source: LibrarySourceID
}

private struct DetailSearchOriginKey: EnvironmentKey {
    static let defaultValue: SearchDetailDestination? = nil
}

extension EnvironmentValues {
    var detailSearchOrigin: SearchDetailDestination? {
        get { self[DetailSearchOriginKey.self] }
        set { self[DetailSearchOriginKey.self] = newValue }
    }
}

/// Confirmed entity-level services. Track providers and metadata identifiers cannot establish this list.
struct DetailServicesRow: View {
    enum Kind: String, Hashable { case artist, album }

    let itemID: String
    let kind: Kind
    var iconStyle: SongProviderIcon.Style = .neutral
    /// For a service artist proven to be one of the listener's: that library artist, whose links are every place
    /// the artist is (the library and each tied service). The line then lists them all, the library first, as the
    /// library artist's own page does (a Deezer artist may match Spotify, Apple Music and more).
    var tiedLibraryArtistID: String? = nil
    /// Goes up when the listener changes which artists are the same, so the links are read again.
    var linksRevision = 0
    /// The one service an artist's page is about, which the line then names alone.
    var only: AllstarrProvider? = nil
    /// An artist's services as the server's joined page names them.
    var services: [AllstarrArtistPage.Service] = []
    /// Opens the artist's page at one of the places, by the artist's id there.
    var open: (@MainActor (AllstarrProvider, String) -> Void)? = nil
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(\.detailSearchOrigin) private var searchOrigin
    @Environment(\.detailAlignment) private var alignment
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var resolvedLinks: ResolvedLinks?

    private struct Request: Hashable {
        let itemID: String
        let kind: Kind
        let source: LibrarySourceID
        let capabilities: AllstarrCapabilities?
        var tiedLibraryArtistID: String?
        var linksRevision = 0
    }

    private struct ResolvedLinks {
        let request: Request
        /// The library artist the links were read for: the page's own, or the one its service artist is tied to.
        let linksArtistID: String
        let links: AllstarrArtistLinks
    }

    private var request: Request {
        Request(
            itemID: itemID, kind: kind,
            source: LibrarySourceID(
                accountID: accounts?.currentAccountId, musicConnection: accounts?.currentMusicConnection
            ), capabilities: accounts?.currentCapabilities, tiedLibraryArtistID: tiedLibraryArtistID,
            linksRevision: linksRevision)
    }

    /// The artist's id at one of the places; nil until the server has said it.
    private func artistID(at provider: AllstarrProvider) -> String? {
        guard kind == .artist else { return nil }
        if Self.externalProviderID(of: itemID, kind: .artist) == provider.id { return itemID }
        let links = resolvedLinks.flatMap { $0.request.itemID == itemID ? $0 : nil }
        if provider.id == request.capabilities?.library?.provider.id {
            return links?.linksArtistID ?? (itemID.hasPrefix("ext-") ? nil : itemID)
        }
        return links?.links.links.first { $0.source == provider.id }?.aliases.first { $0.hasPrefix("ext-") }
            ?? services.first { $0.source == provider.id && $0.artistID.hasPrefix("ext-") }?.artistID
    }

    private var providers: [AllstarrProvider] {
        if let only { return [only] }
        guard accounts?.currentMusicConnection?.isAllstarr == true else { return [] }
        let request = request
        let library = request.capabilities?.library?.provider
        var sources: [SearchResultSource] = []
        if kind == .artist, let resolvedLinks,
            resolvedLinks.request.itemID == request.itemID, resolvedLinks.request.source == request.source
        {
            // The fresh links response supersedes search's older links, including any rejected identities.
            if let library { sources.append(SearchResultSource(id: library.id, name: library.name)) }
            sources += resolvedLinks.links.links.map { SearchResultSource(id: $0.source, name: $0.sourceName) }
        } else if let own = Self.ownSource(
            of: itemID, kind: kind, account: request.source, library: library, searchOrigin: searchOrigin)
        {
            sources = [own] + (kind == .artist ? own.alsoOn : [])
        }
        var seen: Set<String> = []
        var seenNames: Set<String> = []
        return sources.compactMap { source in
            guard let provider = Self.provider(for: source, library: library), seen.insert(source.id).inserted else {
                return nil
            }
            // One service reached two ways (its own account and a relay) is still one service to the listener:
            // an artist page listed Apple Music twice and Deezer twice.
            guard seenNames.insert(provider.name.lowercased()).inserted else { return nil }
            return provider
        }
    }

    /// Where an item is, as far as it says itself: where the search that opened it found it, else the service its id
    /// names, else the listener's library.
    private static func ownSource(
        of itemID: String, kind: Kind, account: LibrarySourceID, library: AllstarrProvider?,
        searchOrigin: SearchDetailDestination?
    ) -> SearchResultSource? {
        if let searchOrigin, searchOrigin.source == account, searchOrigin.hit.id == "\(kind.rawValue)-\(itemID)" {
            return searchOrigin.origin
        }
        if let providerID = externalProviderID(of: itemID, kind: kind) { return SearchResultSource(id: providerID) }
        guard !["ext-", "art_", "alb_"].contains(where: itemID.hasPrefix), let library else { return nil }
        return SearchResultSource(id: library.id, name: library.name)
    }

    private static func provider(for source: SearchResultSource, library: AllstarrProvider?) -> AllstarrProvider? {
        // Allstarr is the aggregator label on a canonical artist, not another contributing catalog.
        guard !source.id.isEmpty, source.id != "allstarr" else { return nil }
        if let library, library.id == source.id { return library }
        return serviceProvider(id: source.id, name: source.name)
    }

    /// The source this line names on an album's page, nil where it draws nothing.
    static func albumProvider(
        itemID: String, accounts: AccountManager?, searchOrigin: SearchDetailDestination?
    ) -> AllstarrProvider? {
        guard let accounts, accounts.currentMusicConnection?.isAllstarr == true else { return nil }
        let library = accounts.currentCapabilities?.library?.provider
        let account = LibrarySourceID(
            accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection)
        return ownSource(
            of: itemID, kind: .album, account: account, library: library, searchOrigin: searchOrigin
        ).flatMap { provider(for: $0, library: library) }
    }

    /// A service's mark and name as the services line shows them, from its id and the name the server gave.
    static func serviceProvider(id: String, name: String?) -> AllstarrProvider {
        let icon = URL(string: "allstarr/v1/providers")?.appendingPathComponent(id).appendingPathComponent("icon")
        return AllstarrProvider(
            id: id, name: name ?? ForYouFormatting.serviceProvider(id)?.name ?? id,
            iconURL: icon, glyphURL: icon?.appending(queryItems: [URLQueryItem(name: "variant", value: "glyph")]),
            isNamedByServer: false)
    }

    /// Older service IDs explicitly name their provider. allstarr's own opaque IDs are never decoded or guessed here.
    static func externalProviderID(of itemID: String, kind: Kind) -> String? {
        guard itemID.hasPrefix("ext-"), let marker = itemID.range(of: "-\(kind.rawValue)-") else { return nil }
        let start = itemID.index(itemID.startIndex, offsetBy: 4)
        guard marker.lowerBound > start else { return nil }
        let provider = String(itemID[start..<marker.lowerBound])
        return provider.isEmpty ? nil : provider
    }

    /// What a service item's page says when the service's own source failed: "JioSaavn didn't answer".
    static func didNotAnswer(itemID: String, kind: Kind) -> String {
        guard let provider = externalProviderID(of: itemID, kind: kind) else {
            return String(localized: "The service didn't answer")
        }
        return String(localized: "\(ForYouFormatting.serviceName(provider)) didn't answer")
    }

    /// What an item's page says while a slow answer is still on its way: "Still waiting for JioSaavn…".
    static func stillWaiting(itemID: String, kind: Kind) -> String {
        guard let provider = externalProviderID(of: itemID, kind: kind) else {
            return String(localized: "Still waiting for your server…")
        }
        return String(localized: "Still waiting for \(ForYouFormatting.serviceName(provider))…")
    }

    var body: some View {
        let providers = providers
        Group {
            if !providers.isEmpty {
                // One line: with their names where there is room, and else the marks alone. Eight services with names
                // took three lines above the artist's music.
                // Each opens the artist at that place alone, unless there is only the one.
                let opens = providers.count > 1 && open != nil
                Group {
                    if dynamicTypeSize.isAccessibilitySize || providers.count == 1 {
                        line(providers, opens: opens, showsNames: true)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) { labels(providers, opens: opens, showsNames: true) }
                            line(providers, opens: opens, showsNames: false)
                        }
                    }
                }
                .font(.caption)
                // The labels bring this much of their own to be touched by.
                .padding(.top, opens ? 8 - Self.touchPadding : 8)
                .modifier(
                    SpokenServices(
                        names: opens ? nil : providers.map(\.name).joined(separator: ", ")))
            }
        }
        .task(id: request) {
            let request = request
            // A library artist's own links, or those of the library artist a service artist is proven to be.
            let linksArtistID = tiedLibraryArtistID ?? (itemID.hasPrefix("ext-") ? nil : itemID)
            // A reread after an answer keeps the line as it is until the new links arrive.
            if resolvedLinks?.linksArtistID != linksArtistID || resolvedLinks?.request.source != request.source {
                resolvedLinks = nil
            }
            guard kind == .artist, only == nil, let linksArtistID,
                accounts?.currentMusicConnection?.isAllstarr == true,
                request.capabilities?.supports(.artistLinks) == true,
                let connection = accounts?.currentConnection
            else { return }
            do {
                let links = try await AllstarrService(connection: connection, capabilities: request.capabilities)
                    .artistLinks(libraryArtistID: linksArtistID)
                guard !Task.isCancelled, self.request == request, let links else { return }
                resolvedLinks = ResolvedLinks(request: request, linksArtistID: linksArtistID, links: links)
            } catch {
                // Keep the provenance already supplied by search when the supplemental read is unavailable.
            }
        }
    }

    /// Above and below a label that can be tapped, so that two lines of them are 36 points apart.
    private static let touchPadding: CGFloat = 8
    private static let namedMark: CGFloat = 20
    private static let loneMark: CGFloat = 28

    /// In as many rows as it takes.
    private func line(_ providers: [AllstarrProvider], opens: Bool, showsNames: Bool) -> some View {
        DetailFlow(spacing: showsNames ? 12 : 8, lineSpacing: opens ? 0 : 6, isCentered: alignment == .center) {
            labels(providers, opens: opens, showsNames: showsNames)
        }
    }

    private func labels(_ providers: [AllstarrProvider], opens: Bool, showsNames: Bool) -> some View {
        ForEach(providers, id: \.id) { provider in
            if opens {
                let artistID = artistID(at: provider)
                Button {
                    if let artistID { open?(provider, artistID) }
                } label: {
                    label(provider, showsName: showsNames)
                        // The line is as high with the marks alone: the services arrive one after the other, and what
                        // stands under them would move.
                        .padding(.vertical, Self.touchPadding - (showsNames ? 0 : (Self.loneMark - Self.namedMark) / 2))
                        .contentShape(.rect.inset(by: -4))
                }
                .buttonStyle(.plain)
                // Nothing dims while the server hasn't said yet where it leads.
                .allowsHitTesting(artistID != nil)
                .accessibilityLabel(provider.name)
                .accessibilityHint(String(localized: "Shows only what is there"))
            } else {
                label(provider, showsName: showsNames)
            }
        }
    }

    private func label(_ provider: AllstarrProvider, showsName: Bool) -> some View {
        HStack(spacing: 5) {
            SongProviderIcon(provider: provider, size: showsName ? Self.namedMark : Self.loneMark, style: iconStyle)
            if showsName { Text(provider.name).lineLimit(1) }
        }
    }
}

/// The services as one sentence, where none of them can be opened by itself.
private struct SpokenServices: ViewModifier {
    let names: String?

    func body(content: Content) -> some View {
        if let names {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(localized: "Services: \(names)"))
        } else {
            content
        }
    }
}

/// Lays its labels out along a line and starts a new line when the next one doesn't fit.
struct DetailFlow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat
    var isCentered = false

    /// The line is as wide as its longest row, and its place on the screen is rounded to whole pixels. Rounded down, that
    /// row no longer fitted and broke once more: there was a row more than room for it, over what stood beneath.
    private static let rounding: CGFloat = 0.5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(in: proposal.width ?? .infinity, subviews)
        return CGSize(
            width: lines.map(\.width).max() ?? 0,
            height: lines.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, lines.count - 1))
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(in: bounds.width, subviews) {
            var x = bounds.minX + (isCentered ? max(0, (bounds.width - line.width) / 2) : 0)
            for index in line.indices {
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (line.height - size.height) / 2), anchor: .topLeading,
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private func lines(in width: CGFloat, _ subviews: Subviews) -> [(indices: [Int], width: CGFloat, height: CGFloat)] {
        var lines: [(indices: [Int], width: CGFloat, height: CGFloat)] = []
        for index in subviews.indices {
            // A label wider than the whole line is held to it and truncates.
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            if var last = lines.last, last.width + spacing + size.width <= width + Self.rounding {
                last.indices.append(index)
                last.width += spacing + size.width
                last.height = max(last.height, size.height)
                lines[lines.count - 1] = last
            } else {
                lines.append(([index], size.width, size.height))
            }
        }
        return lines
    }
}

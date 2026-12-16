import DesignSystem
import SongbirdModels
import ServerKit
import SwiftUI

/// What allstarr adds to an artist's page beyond the media server: the rest of the page (singles and EPs, what the
/// artist appears on, similar artists, a biography) and the artist's upcoming concerts. Read only when the page is
/// open, and only from a server that announces each; Ticketmaster allows a limited number of lookups a day.
@MainActor
@Observable
final class ArtistExtrasModel {
    private(set) var page: AllstarrArtistPage?
    private(set) var concerts: AllstarrArtistConcerts?
    private var loadedKey: ArtistExtrasRequest?

    func load(_ request: ArtistExtrasRequest, connection: JellyfinConnection?, capabilities: AllstarrCapabilities?) async {
        if loadedKey?.artistID != request.artistID || loadedKey?.source != request.source {
            page = nil
            concerts = nil
        }
        loadedKey = request
        guard !request.isOffline, let connection, connection.isAllstarr else { return }
        let service = AllstarrService(connection: connection, capabilities: capabilities)
        async let pageTask: Void = loadPage(request, service: service)
        async let concertsTask: Void = loadConcerts(request, service: service)
        _ = await (pageTask, concertsTask)
    }

    private func loadPage(_ request: ArtistExtrasRequest, service: AllstarrService) async {
        // The library's part comes at once; the services' fill in once they answer, so an incomplete page is read
        // again a few times.
        for attempt in 0..<4 {
            guard let loaded = try? await service.artistPage(id: request.artistID) else { return }
            guard !Task.isCancelled, loadedKey == request else { return }
            if page != loaded { page = loaded }
            guard !loaded.complete, attempt < 3 else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
        }
    }

    private func loadConcerts(_ request: ArtistExtrasRequest, service: AllstarrService) async {
        guard let loaded = try? await service.artistConcerts(id: request.artistID) else { return }
        guard !Task.isCancelled, loadedKey == request else { return }
        concerts = loaded
    }
}

struct ArtistExtrasRequest: Hashable {
    let artistID: String
    let source: LibrarySourceID
    let isOffline: Bool
    let artistPages: Bool
    let concerts: Bool
}

// MARK: Shelves

/// Singles & EPs, Appears on, Similar artists and About, below the page's albums.
struct ArtistPageShelves: View {
    let page: AllstarrArtistPage
    @State private var showsWholeBio = false
    @Environment(\.onPhoneIndex) private var onPhone

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !page.singles.isEmpty {
                albumShelf(String(localized: "Singles & EPs"), albums: page.singles) { album in
                    album.year.map { String($0) } ?? ""
                }
            }
            if !page.appearsOn.isEmpty {
                // The lead artist alone: a soundtrack's full credit ran past the tile.
                albumShelf(String(localized: "Appears on"), albums: page.appearsOn) { album in
                    let lead = album.artist.components(separatedBy: ", ").first ?? album.artist
                    return [MediaTitleFormatting.artist(lead), album.year.map { String($0) }]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                }
            }
            if !page.similar.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeading(title: String(localized: "Similar artists"), size: .detail)
                        .padding(.horizontal, SongbirdSpacing.page)
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(page.similar) { artist in
                                NavigationLink(value: AnyHashable(artist)) {
                                    VStack(spacing: 6) {
                                        ArtworkImage(url: artist.artworkURL, item: artist.id, cornerRadius: 0, placeholder: .person)
                                            .frame(width: 104, height: 104)
                                            .clipShape(.circle)
                                        Text(MediaTitleFormatting.artist(artist.name))
                                            .font(.footnote.weight(.medium))
                                            .lineLimit(2)
                                            .multilineTextAlignment(.center)
                                            .frame(width: 104)
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(MediaTitleFormatting.artist(artist.name))
                            }
                        }
                        .padding(.horizontal, SongbirdSpacing.page)
                    }
                    .scrollIndicators(.hidden)
                }
            }
            if let bio = page.bio {
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeading(title: String(localized: "About"), size: .detail)
                    Text(bio)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(showsWholeBio ? nil : 4)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(showsWholeBio ? String(localized: "Less") : String(localized: "More")) {
                        withAnimation(.snappy) { showsWholeBio.toggle() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .accessibilityLabel(showsWholeBio ? Text("Show less of the biography") : Text("Show the whole biography"))
                }
                .padding(.horizontal, SongbirdSpacing.page)
            }
        }
    }

    private func albumShelf(
        _ title: String, albums: [AlbumSummary], caption: @escaping (AlbumSummary) -> String
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: title, size: .detail)
                .padding(.horizontal, SongbirdSpacing.page)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(albums) { album in
                        NavigationLink(value: AnyHashable(album)) {
                            AlbumShelfTile(title: MediaTitleFormatting.album(album.title), caption: caption(album)) {
                                ArtworkImage(url: album.artworkURL, item: album.id, cornerRadius: SongbirdRadius.cover, placeholder: .album)
                            }
                        }
                        .buttonStyle(.plain)
                        .albumContextMenu(album)
                        .accessibilityLabel("\(MediaTitleFormatting.album(album.title)), \(AlbumFormatting.artistAndYear(album))")
                        .prefetchExternalAlbum(id: album.id)
                        .offlineDimmed(onPhone.map { !$0.holds(album: album) } ?? false, opening: AnyHashable(album))
                    }
                }
                .padding(.horizontal, SongbirdSpacing.page)
            }
            .scrollIndicators(.hidden)
        }
    }
}

// MARK: Concerts

/// The artist's next date, nearby first, in the Latest release row's style. Opens every date.
struct ArtistOnTourRow: View {
    let artist: ArtistSummary
    let concerts: AllstarrArtistConcerts
    @Environment(BrowseRouter.self) private var router

    var body: some View {
        if let next = concerts.nearby.first ?? concerts.all.first {
            let count = concerts.nearby.count + concerts.other.count
            Button {
                router.show(ArtistConcertsPage(artist: artist, concerts: concerts))
            } label: {
                HStack(spacing: 12) {
                    ConcertDateTile(concert: next, size: 64)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(count == 1 ? String(localized: "On tour · 1 date") : String(localized: "On tour · \(count) dates"))
                            .font(.caption2.weight(.semibold))
                            .textCase(.uppercase)
                            .foregroundStyle(.secondary)
                        Text(ConcertFormatting.headline(next))
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text(ConcertFormatting.venueLine(next))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    RowChevron()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("Shows every date"))
        }
    }
}

struct ArtistConcertsPage: Hashable {
    let artist: ArtistSummary
    let concerts: AllstarrArtistConcerts
}

/// Every upcoming date of one artist, near the listener's place or everywhere. A date opens Ticketmaster's page.
struct ArtistConcertsView: View {
    let page: ArtistConcertsPage
    @State private var showsEverywhere = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        let concerts = page.concerts
        let hasNearby = !concerts.nearby.isEmpty
        let shown = hasNearby && !showsEverywhere ? concerts.nearby : concerts.all
        List {
            Text(MediaTitleFormatting.artist(page.artist.name))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .listRowSeparator(.hidden)
            if hasNearby, !concerts.other.isEmpty {
                Picker("Dates", selection: $showsEverywhere) {
                    Text("Near you").tag(false)
                    Text("Everywhere").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
            }
            ForEach(shown) { concert in
                Button {
                    if let url = concert.url { openURL(url) }
                } label: {
                    ConcertRow(concert: concert)
                }
                .buttonStyle(.plain)
                .disabled(concert.url == nil)
                .accessibilityHint(concert.url == nil ? Text("") : Text("Opens Ticketmaster"))
            }
            Section {
                EmptyView()
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Dates and tickets from Ticketmaster.")
                    if concerts.moreDates, let url = concerts.artistURL {
                        Link("See every date on Ticketmaster", destination: url)
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(Text("On tour"))
    }
}

struct ConcertRow: View {
    let concert: AllstarrConcert

    var body: some View {
        HStack(spacing: 12) {
            ConcertDateTile(concert: concert, size: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(concert.venue ?? concert.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(2)
                Text(ConcertFormatting.placeLine(concert))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if let chip = ConcertFormatting.status(concert) {
                Text(chip.text)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(chip.color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(chip.color.opacity(0.16), in: .capsule)
                    .fixedSize()
            }
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// A calendar leaf: the month above the day, or "TBA" while the date isn't announced.
struct ConcertDateTile: View {
    let concert: AllstarrConcert
    let size: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            if let day = ConcertFormatting.day(concert) {
                Text(day.formatted(.dateTime.month(.abbreviated)).uppercased())
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tint)
                Text(day.formatted(.dateTime.day()))
                    .font(.system(size: size * 0.4, weight: .bold))
            } else {
                Text("TBA")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
        }
        .environment(\.timeZone, ConcertFormatting.venueTimeZone)
        .frame(width: size, height: size)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.cover + 2))
        .accessibilityHidden(true)
    }
}

/// For You's shelf of followed artists playing near the listener. A card opens the artist's page, where the dates are.
struct ForYouConcertsShelf: View {
    let entries: [AllstarrFollowedConcerts.Entry]
    @ScaledMetric(relativeTo: .body) private var cardWidth: CGFloat = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title: String(localized: "Concerts near you"), size: .detail)
                .padding(.horizontal, SongbirdSpacing.page)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(entries) { entry in
                        if let next = entry.nearby.first {
                            NavigationLink(value: AnyHashable(entry.artist)) {
                                VStack(alignment: .leading, spacing: 6) {
                                    ArtworkImage(
                                        url: entry.artist.artworkURL, item: entry.artist.id,
                                        cornerRadius: SongbirdRadius.cover + 4, placeholder: .person
                                    )
                                    .frame(width: cardWidth, height: cardWidth)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(MediaTitleFormatting.artist(entry.artist.name))
                                            .font(.footnote.weight(.semibold))
                                            .lineLimit(1)
                                        Text([ConcertFormatting.dayLine(next), next.city].compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                .frame(width: cardWidth, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .padding(.horizontal, SongbirdSpacing.page)
            }
            .scrollIndicators(.hidden)
        }
    }
}

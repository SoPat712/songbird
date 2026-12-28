import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// The artist a page is about, as the review sheet's top card compares every candidate with it.
struct ArtistMatchSubject: Equatable {
    let name: String
    let artworkURL: URL?
    /// Where this artist is: "Your library", or the service's name on a service artist's page.
    let place: String
    let albumCount: Int?
    let songCount: Int?
    let genres: [String]
    let coverURLs: [URL?]
}

extension ArtistMatchSubject {
    /// `detail` can arrive late; until then the card has the name and picture.
    init(_ artist: ArtistSummary, detail: ArtistDetail?, place: String) {
        self.init(artist, detail: detail, place: place, covers: (detail?.albums ?? []).map(\.artworkURL))
    }

    private init(_ artist: ArtistSummary, detail: ArtistDetail?, place: String, covers: [URL?]) {
        let summary = detail?.summary ?? artist
        let albums = detail?.albums ?? []
        self.init(
            name: summary.name, artworkURL: summary.artworkURL, place: place,
            albumCount: summary.albumCount ?? (albums.isEmpty ? nil : albums.count), songCount: summary.songCount,
            genres: detail?.genres ?? [], coverURLs: Array(covers.prefix(4))
        )
    }

    init(library artist: ArtistSummary, detail: ArtistDetail?) {
        // The page also lists the releases of the services this artist is already joined with. Their covers stood here
        // as the library's own, and the same ones on a candidate looked like proof the comparison had missed.
        let albums = (detail?.albums ?? []).filter { !LibraryAdditionPresentation.isStreaming($0.id) }
        let songs = (detail?.topSongs ?? []).filter { !LibraryAdditionPresentation.isStreaming($0.id) }
        var seen: Set<URL> = []
        let covers = (albums.map(\.artworkURL) + songs.map(\.track.artworkURL)).compactMap { $0 }
            .filter { seen.insert($0).inserted }
        self.init(artist, detail: detail, place: String(localized: "Your library"), covers: covers)
    }
}

/// Words shared by the line and the sheet.
enum ArtistMatchFormatting {
    /// "38 albums · 412 songs · Hip-Hop/Rap", leaving out what isn't known.
    static func counts(albums: Int?, songs: Int?, genre: String?) -> String {
        [albums.map(AlbumFormatting.albumCount), songs.map(AlbumFormatting.songs), genre]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// What the two artists share, one line each, when the server said; nil when it said nothing about it.
    static func commonGround(_ facts: AllstarrArtistFacts) -> (lines: [String], found: Bool)? {
        guard facts.hasCommonGround else { return nil }
        var lines: [String] = []
        let shared = facts.sharedAlbums ?? []
        if let first = shared.first {
            lines.append(
                shared.count == 1
                    ? String(localized: "\(MediaTitleFormatting.album(first)) is in both")
                    : String(
                        AttributedString(
                            localized:
                                "\(MediaTitleFormatting.album(first)) and ^[\(shared.count - 1) more album](inflect: true) are in both"
                        ).characters))
        }
        if let songs = facts.matchedSongs, songs > 0 {
            lines.append(
                String(AttributedString(localized: "^[\(songs) of your songs](inflect: true) match").characters))
        }
        if let linked = facts.linked, linked.albumCount > 0 {
            let service = linked.sourceName ?? ForYouFormatting.serviceProvider(linked.source)?.name ?? linked.source
            lines.append(
                String(
                    AttributedString(
                        localized:
                            "Shares ^[\(linked.albumCount) album](inflect: true) with \(service), which is already linked"
                    ).characters))
        }
        if !lines.isEmpty { return (lines, true) }
        // Only what was compared is said to be missing: albums the server hadn't read yet aren't "not in common".
        switch (facts.sharedAlbums != nil, facts.matchedSongs != nil) {
        case (true, true): return ([String(localized: "No album or song in common")], false)
        case (true, false): return ([String(localized: "No album in common")], false)
        default: return ([String(localized: "None of your songs match")], false)
        }
    }
}

/// One line under the artist's services: the same-named artists' pictures, where they are, and Review.
struct ArtistMatchLine: View {
    let entries: [ArtistCouldBeEntry]
    let isServiceArtist: Bool
    let review: @MainActor () -> Void

    private var title: String {
        if isServiceArtist {
            return entries.count == 1
                ? String(localized: "This may be \(MediaTitleFormatting.artist(entries[0].name)) in your library")
                : String(localized: "\(entries.count) of your artists share this name")
        }
        return entries.count == 1
            ? String(localized: "Could be the same artist")
            : String(localized: "\(entries.count) possible matches")
    }

    private var places: String {
        if isServiceArtist { return String(localized: "In your library") }
        var seen: Set<String> = []
        return entries.compactMap { entry in
            let name = entry.sourceName ?? entry.sourceID.flatMap { ForYouFormatting.serviceProvider($0)?.name ?? $0 }
            guard let name, seen.insert(name).inserted else { return nil }
            return name
        }.formatted(.list(type: .and, width: .narrow))
    }

    var body: some View {
        MatchLine(
            artworkURLs: entries.map(\.artworkURL), placeholder: .person, title: title, places: places,
            hint: String(localized: "Opens a sheet to say which are the same artist"), review: review)
    }
}

/// Every same-named artist under the page's own, each with what tells them apart: picture, where it is, how much
/// music, a few covers and what the two share. Any number are picked, then answered together. Opening one's page
/// from here only looks; it never joins them. The answers given before are listed below, each with Undo: a wrong
/// "Not the Same" took the artist out of every list, and nothing brought it back.
struct ArtistMatchSheet: View {
    let subject: ArtistMatchSubject
    let entries: [ArtistCouldBeEntry]
    var answers: [ArtistMatchAnswer] = []
    let isServiceArtist: Bool
    let isChanging: Bool
    var isLoading = false
    /// The server didn't say who else there is.
    var loadFailed = false
    /// Sends the answer for the picked artists; returns what to tell the listener when any wasn't saved.
    let answer: @MainActor ([ArtistCouldBeEntry], Bool) async -> String?
    /// Takes one answer back; returns what to tell the listener when that wasn't saved.
    var undo: @MainActor (ArtistMatchAnswer) async -> String? = { _ in nil }
    let open: @MainActor (ArtistCouldBeEntry) -> Void
    /// Picked as the sheet opens; only test builds' screenshots use it.
    var initialSelection: Set<String> = []
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var failure: String?

    private var picked: [ArtistCouldBeEntry] { entries.filter { selected.contains($0.id) } }
    private var allSelected: Bool { !entries.isEmpty && entries.allSatisfy { selected.contains($0.id) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    subjectCard
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                    if !entries.isEmpty {
                        MatchCaption(text: Text("Select the ones that are the same artist. Tap › to look first."))
                        VStack(spacing: 0) {
                            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                                if index > 0 { Divider().padding(.leading, 112) }
                                row(entry)
                            }
                        }
                        .matchCard()
                        .padding(.horizontal, 16)
                    } else if isLoading {
                        LoadingDots()
                            .frame(maxWidth: .infinity, minHeight: 120)
                            .accessibilityLabel("Loading artists")
                    } else if answers.isEmpty {
                        MatchCaption(
                            text: loadFailed
                                ? Text("Check your connection and try again.")
                                : Text("No other artist of this name found."))
                    }
                    if !answers.isEmpty {
                        MatchCaption(text: Text("Your answers"))
                        VStack(spacing: 0) {
                            ForEach(Array(answers.enumerated()), id: \.element.id) { index, given in
                                if index > 0 { Divider().padding(.leading, 64) }
                                answerRow(given)
                            }
                        }
                        .matchCard()
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.bottom, 16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Same Artist?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
                if !entries.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button(allSelected ? "Deselect All" : "Select All") {
                            selected = allSelected ? [] : Set(entries.map(\.id))
                        }
                        .disabled(isChanging)
                    }
                }
            }
            // A bar, so the last row can be scrolled clear of the buttons.
            .safeAreaBar(edge: .bottom) {
                if !entries.isEmpty {
                    MatchAnswerButtons(
                        same: picked.isEmpty
                            ? String(localized: "Same Artist") : String(localized: "Same Artist · \(picked.count)"),
                        isDisabled: picked.isEmpty || isChanging, send: send)
                }
            }
            // The buttons bring their own fade.
            .scrollEdgeEffectHidden(true, for: .bottom)
        }
        .sheetShape(phone: [.large], pad: .form)
        .onChange(of: entries) { selected.formIntersection(entries.map(\.id)) }
        .onAppear { if selected.isEmpty { selected = initialSelection } }
        .alert(
            String(localized: "Couldn't save that"),
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
        ) {
            Button("OK", role: .cancel) { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    // MARK: - Parts

    private func answerRow(_ given: ArtistMatchAnswer) -> some View {
        let provider = given.sourceID.map { DetailServicesRow.serviceProvider(id: $0, name: given.sourceName) }
        return MatchSettledRow(
            artworkURL: given.artworkURL, placeholder: .person, provider: provider,
            place: provider?.name ?? given.sourceName ?? String(localized: "Your library"),
            details: given.isSame ? String(localized: "Same artist") : String(localized: "Not the same"),
            change: String(localized: "Undo"), isDisabled: isChanging
        ) {
            Task { @MainActor in failure = await undo(given) }
        }
    }

    private var subjectCard: some View {
        HStack(spacing: 14) {
            ArtworkImage(url: subject.artworkURL, cornerRadius: 30, placeholder: .person)
                .frame(width: 60, height: 60)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(subject.place.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(MediaTitleFormatting.artist(subject.name))
                    .font(.title3.weight(.bold))
                let counts = ArtistMatchFormatting.counts(
                    albums: subject.albumCount, songs: subject.songCount,
                    genre: MediaTitleFormatting.shownGenre(subject.genres.first)
                )
                if !counts.isEmpty {
                    Text(counts)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if !subject.coverURLs.isEmpty {
                    covers(subject.coverURLs, size: 30, more: nil)
                        .padding(.top, 7)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .matchCard()
        .accessibilityElement(children: .combine)
    }

    private func row(_ entry: ArtistCouldBeEntry) -> some View {
        let isOn = selected.contains(entry.id)
        let provider = entry.sourceID.map { DetailServicesRow.serviceProvider(id: $0, name: entry.sourceName) }
        let place = provider?.name ?? entry.sourceName ?? String(localized: "Your library")
        // Genres stay on the top card: beside a service's name they wrapped ("Hip-/Hop/Rap") and told no two apart.
        let counts = ArtistMatchFormatting.counts(
            albums: entry.facts.albumCount, songs: entry.facts.songCount, genre: nil)
        let common = ArtistMatchFormatting.commonGround(entry.facts)
        return HStack(alignment: .top, spacing: 0) {
            Button {
                if isOn { selected.remove(entry.id) } else { selected.insert(entry.id) }
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(isOn ? AnyShapeStyle(SongbirdColor.accent) : AnyShapeStyle(.tertiary))
                        .frame(width: 26)
                        .padding(.top, 13)
                    ArtworkImage(url: entry.artworkURL, cornerRadius: 26, placeholder: .person)
                        .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(MediaTitleFormatting.artist(entry.name))
                                .font(.headline)
                                .lineLimit(1)
                            HStack(spacing: 5) {
                                if let provider { SongProviderIcon(provider: provider, size: 16) }
                                Text(place)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        if !counts.isEmpty {
                            Text(counts)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if !entry.coverURLs.isEmpty {
                            let more = entry.facts.albumCount.map { $0 - min(4, entry.coverURLs.count) }
                            covers(entry.coverURLs, size: 34, more: more.flatMap { $0 > 0 ? $0 : nil })
                                .padding(.top, 6)
                        }
                        if let common {
                            ForEach(common.lines, id: \.self) { line in
                                Label {
                                    Text(line)
                                } icon: {
                                    Image(systemName: common.found ? "checkmark.circle.fill" : "minus.circle")
                                        .foregroundStyle(
                                            common.found ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                                }
                                .font(.footnote)
                                // Green only on the mark: green text on a light row is too faint to read.
                                .foregroundStyle(common.found ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                                .labelStyle(MatchHintStyle())
                            }
                            .padding(.top, 6)
                        } else if let reason = entry.reason {
                            Text(reason)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 12)
                .padding(.leading, 12)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(isChanging)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isOn ? [.isSelected, .isButton] : .isButton)
            .accessibilityHint(isOn ? "Deselects it" : "Selects it")
            Button {
                open(entry)
            } label: {
                RowChevron()
                    .frame(width: 40, height: 76)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open \(MediaTitleFormatting.artist(entry.name)) on \(place)")
        }
    }

    private func covers(_ urls: [URL?], size: CGFloat, more: Int?) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(urls.prefix(4).enumerated()), id: \.offset) { _, url in
                ArtworkImage(url: url, cornerRadius: 4, placeholder: .album)
                    .frame(width: size, height: size)
            }
            if let more {
                Text("+\(more)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 3)
            }
        }
        .accessibilityHidden(true)
    }

    private func send(_ same: Bool) {
        let picked = picked
        Task { @MainActor in
            failure = await answer(picked, same)
        }
    }
}

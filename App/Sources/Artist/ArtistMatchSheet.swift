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
        let summary = detail?.summary ?? artist
        let albums = detail?.albums ?? []
        self.init(
            name: summary.name, artworkURL: summary.artworkURL, place: place,
            albumCount: summary.albumCount ?? (albums.isEmpty ? nil : albums.count), songCount: summary.songCount,
            genres: detail?.genres ?? [], coverURLs: albums.prefix(4).map(\.artworkURL)
        )
    }

    init(library artist: ArtistSummary, detail: ArtistDetail?) {
        self.init(artist, detail: detail, place: String(localized: "Your library"))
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
        Button(action: review) {
            HStack(spacing: 12) {
                HStack(spacing: -10) {
                    ForEach(Array(entries.prefix(3).enumerated()), id: \.element.id) { index, entry in
                        ArtworkImage(url: entry.artworkURL, cornerRadius: 15, placeholder: .person)
                            .frame(width: 30, height: 30)
                            .padding(2)
                            .background(Color(.secondarySystemBackground), in: .circle)
                            .zIndex(Double(3 - index))
                    }
                }
                .padding(.leading, -2)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(places)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("Review")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SongbirdColor.accent)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 32)
                    .background(SongbirdColor.accent.opacity(0.14), in: .capsule)
            }
            .padding(.vertical, 12)
            .padding(.leading, 14)
            .padding(.trailing, 12)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.card))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title). \(places)")
        .accessibilityHint("Opens a sheet to say which are the same artist")
        .accessibilityAddTraits(.isButton)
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
    /// Sends the answer for the picked artists; returns what to tell the listener when any wasn't saved.
    let answer: @MainActor ([ArtistCouldBeEntry], Bool) async -> String?
    /// Takes one answer back; returns what to tell the listener when that wasn't saved.
    var undo: @MainActor (ArtistMatchAnswer) async -> String? = { _ in nil }
    let open: @MainActor (ArtistCouldBeEntry) -> Void
    /// Picked as the sheet opens; only test builds' screenshots use it.
    var initialSelection: Set<String> = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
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
                        caption(Text("Select the ones that are the same artist. Tap › to look first."))
                        VStack(spacing: 0) {
                            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                                if index > 0 { Divider().padding(.leading, 112) }
                                row(entry)
                            }
                        }
                        .background(
                            Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: SongbirdRadius.cardLarge)
                        )
                        .padding(.horizontal, 16)
                    } else if isLoading {
                        LoadingDots()
                            .frame(maxWidth: .infinity, minHeight: 120)
                            .accessibilityLabel("Loading artists")
                    } else if answers.isEmpty {
                        caption(Text("No other artist of this name found."))
                    }
                    if !answers.isEmpty {
                        caption(Text("Your answers"))
                        VStack(spacing: 0) {
                            ForEach(Array(answers.enumerated()), id: \.element.id) { index, given in
                                if index > 0 { Divider().padding(.leading, 64) }
                                answerRow(given)
                            }
                        }
                        .background(
                            Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: SongbirdRadius.cardLarge)
                        )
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
            .safeAreaInset(edge: .bottom) { if !entries.isEmpty { answerButtons } }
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

    private func caption(_ text: Text) -> some View {
        text
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 30)
            .padding(.top, 16)
            .padding(.bottom, 7)
    }

    private func answerRow(_ given: ArtistMatchAnswer) -> some View {
        let provider = given.sourceID.map { DetailServicesRow.serviceProvider(id: $0, name: given.sourceName) }
        let place = provider?.name ?? given.sourceName ?? String(localized: "Your library")
        return HStack(spacing: 12) {
            ArtworkImage(url: given.artworkURL, cornerRadius: 20, placeholder: .person)
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if let provider { SongProviderIcon(provider: provider, size: 16) }
                    Text(place)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                Text(given.isSame ? "Same artist" : "Not the same")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button {
                Task { @MainActor in failure = await undo(given) }
            } label: {
                Text("Undo")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SongbirdColor.accent)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 32)
                    .background(SongbirdColor.accent.opacity(0.14), in: .capsule)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(isChanging)
            .accessibilityLabel("Undo, \(place)")
        }
        .padding(.leading, 12)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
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
                    albums: subject.albumCount, songs: subject.songCount, genre: subject.genres.first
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
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: SongbirdRadius.cardLarge))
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
                                .labelStyle(ArtistMatchHintStyle())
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

    /// The two answers, kept at the bottom of the sheet, for the picked artists.
    private var answerButtons: some View {
        // Side by side, large words broke in the middle; one above the other they'd cover the artists at full size.
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Button {
                send(same: false)
            } label: {
                Text("Not the Same")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            Button {
                send(same: true)
            } label: {
                Text(
                    picked.isEmpty
                        ? String(localized: "Same Artist") : String(localized: "Same Artist · \(picked.count)")
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(SongbirdColor.accent)
        }
        .controlSize(.large)
        .font(.body.weight(.semibold))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .disabled(picked.isEmpty || isChanging)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private func send(same: Bool) {
        let picked = picked
        Task { @MainActor in
            failure = await answer(picked, same)
        }
    }
}

/// A hint's icon beside its first line, the text wrapping under itself.
private struct ArtistMatchHintStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            configuration.icon
            configuration.title
        }
    }
}

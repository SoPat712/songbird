import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// Every album of the page's title and artist that nothing settles, each with what tells them apart: where it is, how
/// many songs it has and which ones only one of the two holds. Any number are picked, then answered together. What
/// the songs settled is listed below with Not the Same, and what a person did with Undo, so neither is final.
struct AlbumMatchSheet: View {
    let subject: AlbumMatchSubject
    let entries: [AlbumMatchEntry]
    let proven: [AlbumMatchEntry]
    let answers: [AlbumMatches.Answer]
    let isChanging: Bool
    let isLoading: Bool
    let loadFailed: Bool
    /// Sends the answer for the picked albums; returns what to tell the listener when any wasn't saved.
    let answer: @MainActor ([AlbumMatchEntry], Bool) async -> String?
    /// Says an album the songs joined is another one.
    let refuse: @MainActor (AlbumMatchEntry) async -> String?
    /// Takes one answer back.
    let undo: @MainActor (AlbumMatchEntry) async -> String?
    let open: @MainActor (AlbumMatchEntry) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var failure: String?

    private var picked: [AlbumMatchEntry] { entries.filter { selected.contains($0.id) } }
    private var allSelected: Bool { !entries.isEmpty && entries.allSatisfy { selected.contains($0.id) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    subjectCard
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                    if !entries.isEmpty {
                        MatchCaption(text: Text("Select the ones that are the same album. Tap › to look first."))
                        group(entries, divider: 112) { row($0) }
                    } else if isLoading, proven.isEmpty, answers.isEmpty {
                        LoadingDots()
                            .frame(maxWidth: .infinity, minHeight: 120)
                            .accessibilityLabel("Loading albums")
                    } else if proven.isEmpty, answers.isEmpty {
                        MatchCaption(
                            text: loadFailed
                                ? Text("Check your connection and try again.")
                                : Text("No other album of this name found."))
                    }
                    if !proven.isEmpty {
                        MatchCaption(text: Text("Shown as this album"))
                        group(proven, divider: 64) { entry in
                            settledRow(
                                entry, details: entry.counts, change: String(localized: "Not the Same"), send: refuse)
                        }
                    }
                    if !answers.isEmpty {
                        MatchCaption(text: Text("Your answers"))
                        group(answers, divider: 64) { given in
                            settledRow(
                                given.entry,
                                details: given.isSame
                                    ? String(localized: "Same album") : String(localized: "Not the same"),
                                change: String(localized: "Undo"), send: undo)
                        }
                    }
                }
                .padding(.bottom, 16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Same Album?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
                if entries.count > 1 {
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
                        same: picked.count < 2
                            ? String(localized: "Same Album") : String(localized: "Same Album · \(picked.count)"),
                        isDisabled: picked.isEmpty || isChanging
                    ) { same in
                        let picked = picked
                        Task { @MainActor in failure = await answer(picked, same) }
                    }
                }
            }
            // The buttons bring their own fade.
            .scrollEdgeEffectHidden(true, for: .bottom)
        }
        .sheetShape(phone: [.large], pad: .form)
        .onChange(of: entries) { selected.formIntersection(entries.map(\.id)) }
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

    private func group<Item: Identifiable>(
        _ items: [Item], divider: CGFloat, @ViewBuilder row: @escaping (Item) -> some View
    ) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Divider().padding(.leading, divider) }
                row(item)
            }
        }
        .matchCard()
        .padding(.horizontal, 16)
    }

    private func settledRow(
        _ entry: AlbumMatchEntry, details: String, change: String,
        send: @escaping @MainActor (AlbumMatchEntry) async -> String?
    ) -> some View {
        MatchSettledRow(
            artworkURL: entry.album.artworkURL, placeholder: .album, provider: entry.album.provider,
            place: entry.place, details: details, change: change, isDisabled: isChanging
        ) {
            Task { @MainActor in failure = await send(entry) }
        }
    }

    private var subjectCard: some View {
        let counts = AlbumFormatting.yearAndSongs(subject.album)
        return HStack(spacing: 14) {
            ArtworkImage(url: subject.album.artworkURL, cornerRadius: SongbirdRadius.coverRow, placeholder: .album)
                .frame(width: 72, height: 72)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(subject.place.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(MediaTitleFormatting.album(subject.album.title))
                    .font(.title3.weight(.bold))
                Text(MediaTitleFormatting.artist(subject.album.artist))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if !counts.isEmpty {
                    Text(counts)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .matchCard()
        .accessibilityElement(children: .combine)
    }

    private func row(_ entry: AlbumMatchEntry) -> some View {
        let isOn = selected.contains(entry.id)
        let counts = entry.counts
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
                    ArtworkImage(
                        url: entry.album.artworkURL, cornerRadius: SongbirdRadius.coverRow, placeholder: .album
                    )
                    .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(MediaTitleFormatting.album(entry.album.title))
                            .font(.headline)
                            .lineLimit(2)
                        HStack(alignment: .top, spacing: 5) {
                            if let provider = entry.album.provider { SongProviderIcon(provider: provider, size: 16) }
                            Text([entry.place, counts].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if let reason = entry.album.reason {
                            Text(reason)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                        }
                        ForEach(entry.differences, id: \.self) { line in
                            Label {
                                Text(line)
                            } icon: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .font(.footnote)
                            .labelStyle(MatchHintStyle())
                            .padding(.top, 4)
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
            // An album known only by the server's own id has no page to look at.
            Button {
                open(entry)
            } label: {
                RowChevron()
                    .frame(width: 40, height: 76)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .opacity(entry.album.pageID == nil ? 0 : 1)
            .disabled(entry.album.pageID == nil)
            .accessibilityLabel("Open \(MediaTitleFormatting.album(entry.album.title)) on \(entry.place)")
        }
    }
}

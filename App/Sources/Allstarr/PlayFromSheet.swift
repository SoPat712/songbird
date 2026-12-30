import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// Which service a song plays from, for a song the server knows in several places: one row for each, and one that
/// leaves it to the server. Every version of a song, other recordings too, is in `WrongSongSheet`.
struct PlayFromSheet: View {
    let track: PlayableTrack
    let service: AllstarrService
    let source: ItemFactsConnectionID
    @Environment(AccountManager.self) private var accounts
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var review: AllstarrMatch?
    @State private var isLoading = true
    @State private var hasLoadError = false
    /// The row that was tapped, while its choice is on its way and once the server has it.
    @State private var saving: PlayFromChoice?
    @State private var saved: PlayFromChoice?
    @State private var feedback: AllstarrFeedback?
    @State private var writeTask: Task<Void, Never>?

    var body: some View {
        PlayFromContent(
            track: track, choices: review.map(PlayFromChoices.init), isLoading: isLoading, hasLoadError: hasLoadError,
            saving: saving, saved: saved, cancel: { dismiss() }, choose: choose, retry: { Task { await load() } }
        )
        #if DEBUG
        .debugRouteLoaded("play-from", when: !isLoading && !hasLoadError)
        #endif
        .task { await load() }
        .allstarrFeedback($feedback)
        .onDisappear { writeTask?.cancel() }
        .allstarrSheetTheme(artworkURL: track.artworkURL)
    }

    private func load() async {
        guard allstarrRequestIsCurrent(source, accounts: accounts) else { return }
        isLoading = true
        hasLoadError = false
        defer { if !Task.isCancelled { isLoading = false } }
        do {
            let loaded = try await service.match(itemId: track.id)
            try Task.checkCancellation()
            guard allstarrRequestIsCurrent(source, accounts: accounts) else { return }
            review = loaded
        } catch {
            guard !Task.isCancelled, allstarrRequestIsCurrent(source, accounts: accounts) else { return }
            hasLoadError = true
        }
    }

    private func choose(_ choice: PlayFromChoice) {
        guard saving == nil, saved == nil, let review, allstarrRequestIsCurrent(source, accounts: accounts) else {
            return
        }
        guard choice != PlayFromChoices(review).chosen else { return dismiss() }
        saving = choice
        // A task of its own, so closing the sheet doesn't stop it: the choice was made.
        let save = Task {
            let result: AllstarrMatch? =
                switch choice {
                case .automatic:
                    try await service.clearMatch(itemId: track.id, revision: review.revision)
                case .candidate(let id):
                    try await service.setMatch(itemId: track.id, candidateId: id, revision: review.revision)
                }
            guard result != nil else { throw AllstarrServiceError.unavailable }
            player.sourceChosen(forTrackID: track.id)
            Task { await factsStore?.refresh([track.id]) }
        }
        writeTask = Task {
            defer { saving = nil }
            do {
                try await save.value
                try Task.checkCancellation()
                guard allstarrRequestIsCurrent(source, accounts: accounts) else { return }
                saved = choice
                AccessibilityNotification.Announcement(
                    choice == .automatic
                        ? String(localized: "allstarr will choose the version for you.")
                        : String(localized: "Your choice is saved.")
                ).post()
                // The tick has moved to the row; it rests there a moment.
                try await Task.sleep(for: .milliseconds(reduceMotion ? 450 : 650))
                guard !Task.isCancelled else { return }
                dismiss()
            } catch is CancellationError {
                return
            } catch AllstarrServiceError.conflict {
                guard !Task.isCancelled else { return }
                await load()
                guard !Task.isCancelled else { return }
                feedback = AllstarrFeedback(
                    title: String(localized: "The versions changed"),
                    message: String(localized: "Pick again from the new list."))
            } catch {
                guard !Task.isCancelled, allstarrRequestIsCurrent(source, accounts: accounts) else { return }
                feedback = AllstarrFeedback(
                    title: String(localized: "Couldn't change the song"),
                    message: String(localized: "Your choice wasn't saved. Try again."))
            }
        }
    }
}

private struct PlayFromContent: View {
    let track: PlayableTrack
    /// Nil for a song the server has nothing on.
    let choices: PlayFromChoices?
    let isLoading: Bool
    let hasLoadError: Bool
    var saving: PlayFromChoice?
    var saved: PlayFromChoice?
    let cancel: @MainActor () -> Void
    let choose: @MainActor (PlayFromChoice) -> Void
    let retry: @MainActor () -> Void
    @Environment(\.allstarrSheetPalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var markSize: CGFloat = 24

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(
                        "Pick where “\(MediaTitleFormatting.song(track.title))” plays from. This only changes it for you."
                    )
                    .font(.subheadline)
                    .foregroundStyle(palette.primaryText.dimmed(0.65))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                    list
                }
                .padding(.bottom, 20)
            }
            .navigationTitle(
                String(localized: "Play From", comment: "Title of the sheet for choosing a song's source.")
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close, action: cancel)
                        .tint(.primary)
                        .accessibilityLabel("Close")
                }
            }
            .phoneLandscapeReadingWidth()
        }
    }

    @ViewBuilder private var list: some View {
        if isLoading {
            LoadingDots(color: palette.primaryText)
                .frame(maxWidth: .infinity, minHeight: 160)
                .accessibilityLabel("Loading song versions")
        } else if hasLoadError {
            ContentUnavailableView {
                Label("Couldn't load versions", systemImage: "music.note")
            } actions: {
                Button("Try Again", action: retry)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Try loading song versions again")
            }
        } else if let choices, !choices.places.isEmpty {
            VStack(spacing: 0) {
                row(
                    .automatic, name: String(localized: "Automatic", comment: "The server picks a song's source."),
                    detail: automaticDetail(choices), in: choices
                ) {
                    Image(systemName: "wand.and.sparkles")
                        .font(.system(size: markSize * 0.75, weight: .medium))
                }
                ForEach(choices.places) { place in
                    Rectangle()
                        .fill(palette.primaryText.opacity(0.12))
                        .frame(height: 0.5)
                        .padding(.leading, 14 + markSize + 14)
                    row(
                        .candidate(place.id), name: place.provider.name,
                        detail: MediaTitleFormatting.knownAlbum(place.album),
                        length: place.duration.map(AllstarrPresentation.duration), in: choices
                    ) {
                        SongProviderIcon(provider: place.provider, size: markSize)
                    }
                }
            }
            .allstarrGlassCard(cornerRadius: SongbirdRadius.card)
            .padding(.horizontal, 16)
        } else {
            Text("Your server has no other versions of this song yet.")
                .font(.subheadline)
                .foregroundStyle(palette.primaryText.dimmed(0.65))
                .padding(.horizontal, 20)
        }
    }

    private func row(
        _ choice: PlayFromChoice, name: String, detail: String?, length: String? = nil, in choices: PlayFromChoices,
        @ViewBuilder mark: () -> some View
    ) -> some View {
        let isChosen = (saved ?? choices.chosen) == choice
        let detail = [detail, length].compactMap(\.self).filter { !$0.isEmpty }
        return Button {
            choose(choice)
        } label: {
            HStack(spacing: 14) {
                mark()
                    .frame(width: markSize, height: markSize)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name)
                        .font(.body.weight(isChosen ? .semibold : .regular))
                    if !detail.isEmpty {
                        detailLine(detail)
                            .font(.footnote)
                            .foregroundStyle(palette.primaryText.dimmed(0.65))
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if saving == choice {
                    LoadingDots(size: .small, color: palette.primaryText)
                } else if isChosen {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.bold))
                        .transition(.opacity)
                }
            }
            .foregroundStyle(palette.primaryText)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(minHeight: 58)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(SongbirdMotion.quick, value: isChosen)
        // Not disabled while saving, which dimmed every row; another tap is ignored instead.
        .allowsHitTesting(saving == nil && saved == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: ([name] + detail).joined(separator: ", ")))
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    }

    private func automaticDetail(_ choices: PlayFromChoices) -> String {
        guard !choices.isPersonal, let current = choices.current else {
            return String(localized: "allstarr picks the source")
        }
        return String(localized: "Now from \(current.provider.name)", comment: "Where a song plays from by itself.")
    }

    /// The album it is on there and how long it is, which tell a single from the album and a clean cut from the full
    /// one. The tick takes some of the line's room: the album gives way to it and not the length, and no row gets
    /// higher by being chosen.
    @ViewBuilder
    private func detailLine(_ parts: [String]) -> some View {
        if let first = parts.first, parts.count > 1, !typeSize.isAccessibilitySize {
            HStack(spacing: 0) {
                Text(verbatim: first).lineLimit(1).truncationMode(.tail)
                Text(verbatim: " · " + parts.dropFirst().joined(separator: " · ")).fixedSize()
            }
        } else {
            Text(verbatim: parts.joined(separator: " · "))
        }
    }
}

#Preview("Play from") {
    func candidate(_ id: String, _ provider: String, _ album: String, _ duration: Double) -> AllstarrMatchCandidate {
        AllstarrMatchCandidate(
            id: id, title: "Two Moons Over Ohio", artist: "Juno Reyes", album: album, duration: duration, isrc: nil,
            provider: AllstarrProvider(id: provider.lowercased(), name: provider, iconURL: nil), isExternal: true,
            confidence: 0.98, reasons: [])
    }
    let places = [
        candidate("a", "Tidal", "Paper Moons", 252), candidate("b", "Deezer", "Paper Moons", 252),
        candidate("c", "Qobuz", "Two Moons Over Ohio", 249),
    ]
    return PlayFromContent(
        track: PlayableTrack(id: "song", title: "Two Moons Over Ohio", artist: "Juno Reyes"),
        choices: PlayFromChoices(
            AllstarrMatch(
                state: "matched", confidence: 0.98, authority: "automatic", current: places[0], candidates: places,
                revision: "1")),
        isLoading: false, hasLoadError: false, cancel: {}, choose: { _ in }, retry: {}
    )
    .allstarrSheetPreview()
}

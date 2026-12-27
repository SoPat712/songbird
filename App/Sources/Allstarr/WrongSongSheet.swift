import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct WrongSongSheet: View {
    let track: PlayableTrack
    let service: AllstarrService
    let source: ItemFactsConnectionID
    @Environment(AccountManager.self) private var accounts
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var review: AllstarrMatch?
    @State private var selectedID: String?
    @State private var isLoading = true
    @State private var isSaving = false
    /// The button whose save is on its way, and the one whose save the server confirmed.
    @State private var savingAction: WrongSongAction?
    @State private var savedAction: WrongSongAction?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasLoadError = false
    @State private var feedback: AllstarrFeedback?
    @State private var writeTask: Task<Void, Never>?

    var body: some View {
        WrongSongContent(
            track: track, review: review, selectedID: selectedID,
            isLoading: isLoading, isSaving: isSaving, hasLoadError: hasLoadError,
            savingAction: savingAction, savedAction: savedAction,
            cancel: { dismiss() }, select: { selectedID = $0 },
            use: { write(.use) }, reject: { write(.reject) }, clear: { write(.clear) },
            retry: { Task { await load() } }
        )
        #if DEBUG
        .debugRouteLoaded("wrong-song", when: !isLoading && !hasLoadError && review != nil)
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
        review = nil
        selectedID = nil
        defer { if !Task.isCancelled { isLoading = false } }
        do {
            let loaded = try await service.match(itemId: track.id)
            try Task.checkCancellation()
            guard allstarrRequestIsCurrent(source, accounts: accounts) else { return }
            review = loaded
            selectedID = loaded?.candidates.first { $0.id != loaded?.current?.id }?.id
        } catch {
            guard !Task.isCancelled, allstarrRequestIsCurrent(source, accounts: accounts) else { return }
            hasLoadError = true
        }
    }

    private func write(_ action: WrongSongAction) {
        guard !isSaving, !isLoading, !hasLoadError, let review,
            allstarrRequestIsCurrent(source, accounts: accounts)
        else { return }
        switch action {
        case .use:
            guard let selectedID,
                review.candidates.contains(where: {
                    $0.id == selectedID && $0.id != review.current?.id
                })
            else { return }
        case .reject:
            guard review.current != nil else { return }
        case .clear:
            break
        }
        isSaving = true
        savingAction = action
        // A task of its own, so closing the sheet doesn't stop it: the choice was made, and stopping the request lost
        // it without a word.
        let save = Task {
            let result: AllstarrMatch? =
                switch action {
                case .use:
                    try await service.setMatch(
                        itemId: track.id, candidateId: selectedID ?? "", revision: review.revision)
                case .reject:
                    try await service.rejectMatch(itemId: track.id, revision: review.revision)
                case .clear:
                    try await service.clearMatch(itemId: track.id, revision: review.revision)
                }
            guard result != nil else { throw AllstarrServiceError.unavailable }
            player.recordingChanged(forTrackID: track.id)
            Task { await factsStore?.refresh([track.id]) }
        }
        writeTask = Task {
            defer {
                isSaving = false
                savingAction = nil
            }
            do {
                try await save.value
                try Task.checkCancellation()
                guard allstarrRequestIsCurrent(source, accounts: accounts) else { return }
                // The list stays as it is so the pressed button keeps its place while its checkmark draws (0.35 s)
                // and rests a moment; then the sheet closes, as Wrong Lyrics does.
                savedAction = action
                AccessibilityNotification.Announcement(
                    action == .clear
                        ? String(localized: "allstarr will choose the version for you.")
                        : String(localized: "Your choice is saved for the next time this song plays.")
                ).post()
                try await Task.sleep(for: .milliseconds(reduceMotion ? 450 : 650))
                guard !Task.isCancelled, allstarrRequestIsCurrent(source, accounts: accounts) else { return }
                dismiss()
            } catch is CancellationError {
                return
            } catch AllstarrServiceError.conflict {
                guard !Task.isCancelled, allstarrRequestIsCurrent(source, accounts: accounts) else { return }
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

enum WrongSongAction: Equatable { case use, reject, clear }

private struct WrongSongContent: View {
    let track: PlayableTrack
    let review: AllstarrMatch?
    let selectedID: String?
    let isLoading: Bool
    let isSaving: Bool
    let hasLoadError: Bool
    var savingAction: WrongSongAction? = nil
    var savedAction: WrongSongAction? = nil
    let cancel: @MainActor () -> Void
    let select: @MainActor (String) -> Void
    let use: @MainActor () -> Void
    let reject: @MainActor () -> Void
    let clear: @MainActor () -> Void
    let retry: @MainActor () -> Void
    @Environment(\.allstarrSheetPalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @ScaledMetric(relativeTo: .body) private var candidateSize: CGFloat = 16
    @ScaledMetric(relativeTo: .body) private var secondaryButtonSize: CGFloat = 16

    private var candidates: [AllstarrMatchCandidate] {
        review?.candidates.filter { $0.id != review?.current?.id } ?? []
    }

    private var canChooseVersion: Bool {
        !isLoading && !hasLoadError && candidates.contains { $0.id == selectedID }
    }

    private var canRejectMatch: Bool {
        !isLoading && !hasLoadError && review?.current != nil
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(
                    String(localized: "Wrong Song?", comment: "Title of the sheet for choosing the correct recording.")
                )
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.hidden, for: .navigationBar)
                .scrollEdgeEffectStyle(.soft, for: .top)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .close, action: cancel)
                            .tint(.primary)
                            .accessibilityLabel("Cancel")
                    }
                }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if isLoading || hasLoadError || review != nil {
                        Text(
                            "Pick the version that should play for “\(MediaTitleFormatting.song(track.title))”. This only changes it for you."
                        )
                        .font(.subheadline)
                        .foregroundStyle(palette.primaryText.dimmed(0.65))
                        .padding(.horizontal, 20)
                        .padding(.top, 6)
                    }
                    if isLoading {
                        LoadingDots(color: palette.primaryText)
                            .frame(maxWidth: .infinity, minHeight: 120)
                            .accessibilityLabel("Loading song versions")
                    } else if hasLoadError {
                        ContentUnavailableView {
                            Label("Couldn't load versions", systemImage: "music.note")
                        } actions: {
                            Button("Try Again", action: retry)
                                .frame(minWidth: 44, minHeight: 44)
                                .accessibilityLabel("Try loading song versions again")
                        }
                    } else if review == nil {
                        // The server also has no match for a song it has only listed in a search.
                        Text(
                            track.id.hasPrefix("ext-")
                                ? "Your server has no other versions of this song yet."
                                : "This song is from your library, so there's nothing to change."
                        )
                        .font(.subheadline)
                        .foregroundStyle(palette.primaryText.dimmed(0.65))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 14)
                    } else {
                        sectionTitle(String(localized: "CURRENT VERSION"))
                            .padding(.top, 14)
                        candidateRow(review?.current, selected: false, isCurrent: true)
                            .padding(10)
                            .allstarrGlassCard(cornerRadius: SongbirdRadius.card)
                            .padding(.horizontal, 16)
                            .padding(.top, 6)
                        sectionTitle(String(localized: "OTHER VERSIONS"))
                            .padding(.top, 16)
                        VStack(spacing: 0) {
                            ForEach(candidates) { candidate in
                                Button {
                                    select(candidate.id)
                                } label: {
                                    candidateRow(candidate, selected: candidate.id == selectedID)
                                        .padding(.vertical, 9)
                                        .allstarrGlassCard(cornerRadius: SongbirdRadius.card)
                                        .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .disabled(isSaving)
                                .accessibilityLabel(candidateLabel(candidate))
                                .accessibilityAddTraits(candidate.id == selectedID ? .isSelected : [])
                            }
                            if candidates.isEmpty {
                                Text("No other versions found")
                                    .font(.subheadline)
                                    .foregroundStyle(palette.primaryText.dimmed(0.65))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 16)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                    }
                    if isPhoneLandscape { actions }
                }
            }
            if !isPhoneLandscape { actions }
        }
        .phoneLandscapeReadingWidth()
    }

    private var actions: some View {
        VStack(spacing: 10) {
            if canChooseVersion {
                Button(action: use) {
                    AllstarrSavingLabel(
                        title: String(localized: "Use This Version"), isSaving: savingAction == .use,
                        isSaved: savedAction == .use
                    )
                }
                .buttonStyle(AllstarrPrimaryButtonStyle())
                .padButtonWidth()
                // Not disabled while saving: the dimmed button read as a hang. A second tap is ignored instead.
                .allowsHitTesting(!isSaving)
                .accessibilityLabel(
                    savedAction == .use ? String(localized: "Version saved") : String(localized: "Use This Version"))
            }
            if review?.authority.lowercased() == "personal" {
                Button(action: clear) {
                    AllstarrSavingLabel(
                        title: String(localized: "Let allstarr Choose"), isSaving: savingAction == .clear,
                        isSaved: savedAction == .clear
                    )
                    .frame(minHeight: 44)
                    .padding(.horizontal, 16)
                    .contentShape(.rect)
                }
                .fontWeight(.semibold)
                .foregroundStyle(palette.primaryText.opacity(0.85))
                .frame(maxWidth: .infinity)
                .disabled(isLoading || hasLoadError)
                .allowsHitTesting(!isSaving)
                .accessibilityLabel("Let allstarr Choose")
            }
            if canRejectMatch {
                Button(role: .destructive, action: reject) {
                    AllstarrSavingLabel(
                        title: String(localized: "None of These Are Right"), isSaving: savingAction == .reject,
                        isSaved: savedAction == .reject
                    )
                    .frame(minHeight: 44)
                    .padding(.horizontal, 16)
                    .contentShape(.rect)
                }
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity)
                .allowsHitTesting(!isSaving)
                .accessibilityLabel("None of These Are Right")
            }
        }
        .font(.system(size: secondaryButtonSize))
        .padding(.horizontal, 16)
        .padding(.top, 12)
        // A phone's home bar keeps these off the edge; an iPad's sheet ends right under them.
        .padding(.bottom, ThisDevice.isPad ? 20 : 0)
        .accessibilityValue(
            savedAction != nil ? String(localized: "Saved") : isSaving ? String(localized: "Saving") : "")
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(palette.primaryText.dimmed(0.65))
            .padding(.horizontal, 16)
            .accessibilityAddTraits(.isHeader)
    }

    private func candidateRow(
        _ candidate: AllstarrMatchCandidate?, selected: Bool, isCurrent: Bool = false
    ) -> some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            ArtworkImage(
                // The song's own cover: for the version that plays now, and for one from the same album.
                url: isCurrent || (candidate?.album != nil && candidate?.album == track.album) ? track.artworkURL : nil,
                cornerRadius: SongbirdRadius.coverRow
            )
            .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 1) {
                Text(MediaTitleFormatting.song(candidate?.title ?? track.title))
                    .font(.system(size: candidateSize, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Text(candidateMetadata(candidate))
                    .font(.footnote)
                    .foregroundStyle(palette.primaryText.dimmed(0.65))
                if let candidate {
                    HStack(spacing: 4) {
                        SongProviderIcon(provider: candidate.provider)
                        Text(
                            [
                                candidate.provider.name,
                                matchQuality(candidate),
                            ]
                            .compactMap { $0 }.joined(separator: " · ")
                        )
                        .font(.caption)
                        .foregroundStyle(palette.primaryText.dimmed(0.5))
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if selected {
                Image(systemName: "checkmark")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(palette.primaryText)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
    }

    private func candidateMetadata(_ candidate: AllstarrMatchCandidate?) -> String {
        [
            MediaTitleFormatting.artist(candidate?.artist ?? track.artist),
            MediaTitleFormatting.knownAlbum(candidate?.album ?? track.album),
            (candidate?.duration ?? track.duration).map(AllstarrPresentation.duration),
        ]
        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func candidateLabel(_ candidate: AllstarrMatchCandidate) -> String {
        [
            MediaTitleFormatting.song(candidate.title ?? track.title), candidateMetadata(candidate),
            candidate.provider.name,
            matchQuality(candidate),
        ]
        .compactMap { $0 }.joined(separator: ", ")
    }

    /// How sure the server is, or that this is a different recording of the song, such as a remaster.
    private func matchQuality(_ candidate: AllstarrMatchCandidate) -> String? {
        if candidate.reasons.contains("isrc_conflict") { return String(localized: "Another recording") }
        return SongFormatting.confidence(candidate.confidence).map { String(localized: "\($0) match") }
    }
}

#Preview("Wrong song") {
    let provider = AllstarrProvider(id: "orbit", name: "Orbit", iconURL: nil)
    let current = AllstarrMatchCandidate(
        id: "live", title: "Two Moons Over Ohio (Live)", artist: "Juno Reyes", album: "Live at the Lantern",
        duration: 302, isrc: nil, provider: provider, isExternal: true, confidence: 0.71, reasons: [])
    let candidate = AllstarrMatchCandidate(
        id: "studio", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren", album: "Paper Moons",
        duration: 252, isrc: nil, provider: provider, isExternal: true, confidence: 0.98, reasons: [])
    WrongSongContent(
        track: PlayableTrack(id: "song", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren"),
        review: AllstarrMatch(
            state: "matched", confidence: 0.71, authority: "automatic", current: current, candidates: [candidate],
            revision: "1"),
        selectedID: "studio", isLoading: false, isSaving: false, hasLoadError: false,
        cancel: {}, select: { _ in }, use: {}, reject: {}, clear: {}, retry: {}
    )
    .allstarrSheetPreview()
}

#Preview("Wrong song · Your library") {
    WrongSongContent(
        track: PlayableTrack(id: "song", title: "Glad He's Gone", artist: "Tove Lo"),
        review: nil, selectedID: nil, isLoading: false, isSaving: false, hasLoadError: false,
        cancel: {}, select: { _ in }, use: {}, reject: {}, clear: {}, retry: {}
    )
    .allstarrSheetPreview()
}

#Preview("Wrong song · No other versions") {
    let provider = AllstarrProvider(id: "orbit", name: "Orbit", iconURL: nil)
    let current = AllstarrMatchCandidate(
        id: "studio", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren", album: "Paper Moons",
        duration: 252, isrc: nil, provider: provider, isExternal: true, confidence: 0.98, reasons: [])
    WrongSongContent(
        track: PlayableTrack(id: "ext-song", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren"),
        review: AllstarrMatch(
            state: "matched", confidence: 0.98, authority: "automatic", current: current, candidates: [], revision: "1"),
        selectedID: nil, isLoading: false, isSaving: false, hasLoadError: false,
        cancel: {}, select: { _ in }, use: {}, reject: {}, clear: {}, retry: {}
    )
    .allstarrSheetPreview()
}

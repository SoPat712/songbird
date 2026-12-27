import DesignSystem
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct WrongLyricsSheet: View {
    /// The song the sheet was opened for.
    let track: PlayableTrack
    let service: AllstarrService
    let source: ItemFactsConnectionID
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(NowPlayingLyricsLoader.self) private var lyricsLoader: NowPlayingLyricsLoader?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    /// Replaces `track` when the sheet moves on with playback.
    @State private var shownTrack: PlayableTrack?
    /// Decided once on appear: a sheet opened on the playing song moves to each next song.
    @State private var followsPlayback: Bool?
    @State private var openedAt = ContinuousClock.now
    @State private var snapshot: LyricsVersionsSnapshot?
    @State private var selectedID: String?
    @State private var isLoading = true
    @State private var isSaving = false
    /// Nil until the server confirms; false = selected version, true = automatic choice.
    @State private var savedClearedChoice: Bool?
    /// Which button's save is on its way: its label gives way to a turning ring at once, so nothing looks stuck.
    @State private var savingClearedChoice: Bool?
    @State private var hasLoadError = false
    @State private var reportedTrack: PlayableTrack?
    @State private var feedback: AllstarrFeedback?
    @State private var writeTask: Task<Void, Never>?
    @State private var lyricsTask: Task<Void, Never>?
    @State private var cachedLyrics: [String: LyricsVersionContent] = [:]
    @State private var completedLyricsIDs: Set<String> = []
    @State private var failedLyricsIDs: Set<String> = []
    @State private var loadID = UUID()

    /// Cards appear only after the sheet's slide-up, which lays out nothing heavier than placeholders.
    private static let presentationHold: Duration = .milliseconds(500)
    /// How long the order waits for each version's lyrics before it's published; later ones fill in place.
    private static let lyricsDeadline: Duration = .milliseconds(2_500)

    private var song: PlayableTrack { shownTrack ?? track }
    private var isCurrentSong: Bool { player.accountId == source.accountId && player.currentTrack?.id == song.id }
    private var loadsVersionLyrics: Bool {
        AllstarrPresentation.supportsLyricsVersions(
            isAllstarr: service.connection.isAllstarr, capabilities: service.capabilities)
    }

    var body: some View {
        let song = self.song
        let isCurrentSong = self.isCurrentSong
        // The player's position and clock are read inside the strip and the cards, so their frequent
        // updates don't rebuild the whole sheet.
        WrongLyricsContent(
            track: song, snapshot: snapshot, selectedID: $selectedID,
            position: 0, isCurrentSong: isCurrentSong,
            duration: isCurrentSong ? player.duration ?? song.duration : song.duration,
            isPlaying: isCurrentSong && player.isPlaying,
            canSeek: isCurrentSong, isLoading: isLoading, isSaving: isSaving,
            hasLoadError: hasLoadError, savedClearedChoice: savedClearedChoice,
            savingClearedChoice: savingClearedChoice,
            loadsVersionLyrics: loadsVersionLyrics, cachedLyrics: cachedLyrics,
            completedLyricsIDs: completedLyricsIDs, failedLyricsIDs: failedLyricsIDs,
            canReport: AllstarrPresentation.supports(
                .reports, isAllstarr: service.connection.isAllstarr, capabilities: service.capabilities),
            cancel: { dismiss() },
            back: { if self.isCurrentSong { player.seek(to: max(0, player.position - 10)) } },
            seek: { if self.isCurrentSong { player.seek(to: $0) } },
            togglePlayback: {
                guard player.accountId == source.accountId, allstarrRequestIsCurrent(source, accounts: accounts) else {
                    return
                }
                if self.isCurrentSong { player.togglePlayPause() } else { player.play([self.song]) }
            },
            use: { write(clear: false) }, clear: { write(clear: true) },
            report: { reportedTrack = self.song }, retry: { Task { await load() } }
        )
        #if DEBUG
        .debugRouteLoaded("wrong-lyrics", when: !isLoading && !hasLoadError && snapshot?.versions.isEmpty == false)
        #endif
        .task(id: song.id) { await load() }
        .onAppear {
            if followsPlayback == nil { followsPlayback = self.isCurrentSong }
        }
        .onChange(of: player.currentTrack?.id) { followPlayback() }
        .allstarrFeedback($feedback)
        .sheet(item: $reportedTrack) { reported in
            ReportProblemSheet(track: reported, service: service, source: source, kind: .wrongLyrics)
                .sheetShape(phone: [.large], cornerRadius: 22, pad: .fitted(about: 600))
                .darkSheet()
        }
        .onDisappear {
            writeTask?.cancel()
            lyricsTask?.cancel()
            loadID = UUID()
        }
        .allstarrSheetTheme(artworkURL: song.artworkURL)
    }

    private func followPlayback() {
        guard followsPlayback == true, player.accountId == source.accountId,
            let next = player.currentTrack, next.id != song.id
        else { return }
        shownTrack = next
        // Clear now so the new song's header never shows over the last song's versions; `.task(id:)` reloads.
        reset(for: UUID())
    }

    private func isCurrent(_ requestID: UUID) -> Bool {
        loadID == requestID && allstarrRequestIsCurrent(source, accounts: accounts)
    }

    /// Starts a load from empty, abandoning any earlier one and its late lyrics requests.
    private func reset(for requestID: UUID) {
        loadID = requestID
        writeTask?.cancel()
        writeTask = nil
        isSaving = false
        savedClearedChoice = nil
        savingClearedChoice = nil
        lyricsTask?.cancel()
        lyricsTask = nil
        // Only changed values are written, so a reload during the slide-up doesn't redraw the sheet.
        if snapshot != nil { snapshot = nil }
        if selectedID != nil { selectedID = nil }
        if !isLoading { isLoading = true }
        if hasLoadError { hasLoadError = false }
        if !cachedLyrics.isEmpty { cachedLyrics = [:] }
        if !completedLyricsIDs.isEmpty { completedLyricsIDs = [] }
        if !failedLyricsIDs.isEmpty { failedLyricsIDs = [] }
    }

    private func load() async {
        guard allstarrRequestIsCurrent(source, accounts: accounts) else { return }
        let song = self.song
        let requestID = UUID()
        reset(for: requestID)
        defer { if !Task.isCancelled, loadID == requestID { isLoading = false } }
        let settled = openedAt + Self.presentationHold
        let deadline = ContinuousClock.now + Self.lyricsDeadline
        do {
            var comparisonTrack = song
            if isCurrentSong { comparisonTrack.duration = player.duration ?? song.duration }
            let loaded = try await LyricsVersionsProviders.make(service: service).versions(for: comparisonTrack)
            try Task.checkCancellation()
            guard isCurrent(requestID) else { return }
            guard let loaded else {
                await Self.wait(until: settled)
                guard !Task.isCancelled, isCurrent(requestID) else { return }
                hasLoadError = true
                return
            }
            // Newer servers send every ready version's lyrics with the list. The version in use is already on
            // screen, so its card fills in at once instead of waiting on the server's slowest lookup.
            var seeded = loaded.inlineLyrics
            if isCurrentSong, lyricsLoader?.itemId == song.id, let current = lyricsLoader?.lyrics,
                let inUse = loaded.versions.first(where: { $0.id == loaded.chosenId || $0.sourceId == loaded.chosenId })
            {
                seeded[inUse.sourceId] = LyricsVersionContent(lyrics: current)
            }
            // Only versions that came without lyrics get a request each; ones the server found empty or is
            // still looking for have nothing to fetch.
            let requestedIDs = loadsVersionLyrics ? loaded.idsNeedingLyrics.filter { seeded[$0] == nil } : []
            guard !requestedIDs.isEmpty else {
                await Self.wait(until: settled)
                guard !Task.isCancelled, isCurrent(requestID) else { return }
                cachedLyrics = seeded
                completedLyricsIDs = Set(seeded.keys)
                present(loaded, songDuration: comparisonTrack.duration)
                return
            }
            // Finish the refresh when cards appear while late requests continue filling them.
            let (ready, continuation) = AsyncStream<Void>.makeStream()
            let loadingTask = Task { [songDuration = comparisonTrack.duration] in
                await loadVersionLyrics(
                    loaded, ids: requestedIDs, seeded: seeded, itemId: song.id, songDuration: songDuration,
                    requestID: requestID, settled: settled, deadline: deadline, ready: continuation
                )
            }
            lyricsTask = loadingTask
            await withTaskCancellationHandler {
                for await _ in ready {}
            } onCancel: {
                loadingTask.cancel()
            }
        } catch {
            guard !Task.isCancelled, isCurrent(requestID) else { return }
            await Self.wait(until: settled)
            guard !Task.isCancelled, isCurrent(requestID) else { return }
            hasLoadError = true
        }
    }

    /// Fetches every version's lyrics at once. The order is published once, when all have answered or the
    /// deadline passes (and never during the slide-up), so cards don't reshuffle under the listener's finger.
    private func loadVersionLyrics(
        _ loaded: LyricsVersionsSnapshot, ids: [String], seeded: [String: LyricsVersionContent], itemId: String,
        songDuration: TimeInterval?, requestID: UUID,
        settled: ContinuousClock.Instant, deadline: ContinuousClock.Instant,
        ready: AsyncStream<Void>.Continuation
    ) async {
        defer { ready.finish() }
        guard !Task.isCancelled, isCurrent(requestID) else { return }
        let service = service
        await withTaskGroup(of: LyricsVersionLoadResult.self) { group in
            var pendingIDs = Set(ids)
            for id in pendingIDs {
                group.addTask {
                    do {
                        let lyrics = try await service.lyrics(itemId: itemId, sourceId: id)
                        return .lyrics(id: id, content: lyrics.map(LyricsVersionContent.init(lyrics:)))
                    } catch {
                        return .failed(id: id)
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(until: deadline, clock: .continuous)
                return .deadline
            }
            // Answers before the order is published stay local, so nothing redraws while the sheet slides up.
            var contents = seeded
            var completed = Set(seeded.keys)
            var failed: Set<String> = []
            var hasPresented = false
            for await result in group {
                guard !Task.isCancelled, isCurrent(requestID) else {
                    group.cancelAll()
                    return
                }
                switch result {
                case .lyrics(let id, let content):
                    pendingIDs.remove(id)
                    if hasPresented {
                        cachedLyrics[id] = content
                        completedLyricsIDs.insert(id)
                    } else {
                        contents[id] = content
                        completed.insert(id)
                    }
                case .failed(let id):
                    pendingIDs.remove(id)
                    if hasPresented {
                        failedLyricsIDs.insert(id)
                        completedLyricsIDs.insert(id)
                    } else {
                        failed.insert(id)
                        completed.insert(id)
                    }
                case .deadline:
                    break
                }
                if !hasPresented, pendingIDs.isEmpty || result.isDeadline {
                    await Self.wait(until: settled)
                    guard !Task.isCancelled, isCurrent(requestID) else {
                        group.cancelAll()
                        return
                    }
                    cachedLyrics = contents
                    completedLyricsIDs = completed
                    failedLyricsIDs = failed
                    present(loaded, songDuration: songDuration)
                    hasPresented = true
                    ready.finish()
                }
                if pendingIDs.isEmpty {
                    group.cancelAll()
                    return
                }
            }
        }
    }

    private static func wait(until instant: ContinuousClock.Instant) async {
        guard instant > .now else { return }
        try? await Task.sleep(until: instant, clock: .continuous)
    }

    private func present(_ loaded: LyricsVersionsSnapshot, songDuration: TimeInterval?) {
        // Publish the order once; late results only fill their existing cards.
        let ranked = loaded.ranked(
            songDuration: songDuration, cachedLyrics: cachedLyrics, completedLyricsIDs: completedLyricsIDs
        )
        // The placeholders give way to the cards, and the page dots fade in, in one motion.
        withAnimation(reduceMotion ? SongbirdMotion.quick : SongbirdMotion.large) {
            snapshot = ranked
            selectedID = ranked.versions.first?.id
            isLoading = false
        }
    }

    private func write(clear: Bool) {
        guard !isLoading, !isSaving, let snapshot, allstarrRequestIsCurrent(source, accounts: accounts) else { return }
        let version = snapshot.versions.first { $0.id == selectedID }
        if !clear, version == nil { return }
        let song = self.song
        let previousChoice = snapshot.chosenId
        // The choice shows at once: the card reads "In use" and Now Playing switches to its lyrics while allstarr
        // saves it in the background. A save that fails puts the previous choice back.
        let lyricsBefore = isCurrentSong && lyricsLoader?.follows(song.id) == true ? lyricsLoader?.lyrics : nil
        if !clear, let version {
            withAnimation(SongbirdMotion.small) { self.snapshot?.chosenId = version.id }
            if isCurrentSong, let chosen = cachedLyrics[version.sourceId]?.lyrics ?? version.lyrics {
                lyricsLoader?.show(chosen, for: song.id)
            }
        }
        isSaving = true
        savingClearedChoice = clear
        let service = self.service
        // A task of its own, so neither closing the sheet nor the next song stops it: the choice was made and is on
        // screen, and stopping the request lost it without a word.
        let saving = Task {
            func save(_ revision: AllstarrLyricsRevision) async throws -> AllstarrLyricsSources? {
                if clear { return try await service.clearLyricsSource(itemId: song.id, revision: revision) }
                guard let version else { return nil }
                return try await service.pinLyricsSource(
                    itemId: song.id, sourceId: version.sourceId, revision: revision)
            }
            do {
                let result: AllstarrLyricsSources?
                do {
                    result = try await save(snapshot.revision)
                } catch AllstarrServiceError.conflict {
                    // The listener's own choice is safe to repeat against allstarr's latest revision.
                    let latest = try await service.lyricsSources(itemId: song.id)?.revision ?? snapshot.revision
                    result = try await save(latest)
                }
                guard let result else { throw AllstarrServiceError.unavailable }
                // Refreshes may outlive the short dismissal. The lyrics remembered from before the change go with
                // the song's sources, so what is on stage stays until allstarr answers for the new choice (before,
                // the credit still named the old source).
                Task { await factsStore?.refresh([song.id], dropsLyrics: true) }
                return result
            } catch {
                // The lyrics from before the choice come back too: the player kept showing the ones that weren't
                // saved until the next song.
                if let lyricsBefore { lyricsLoader?.show(lyricsBefore, for: song.id) }
                Task { await factsStore?.refresh([song.id]) }
                throw error
            }
        }
        writeTask = Task {
            defer {
                // Cancelled, the sheet has moved on to another song, whose own save this would end.
                if !Task.isCancelled {
                    isSaving = false
                    savingClearedChoice = nil
                }
            }
            do {
                let result = try await saving.value
                try Task.checkCancellation()
                guard allstarrRequestIsCurrent(source, accounts: accounts) else { return }
                if self.song.id == song.id {
                    self.snapshot?.revision = result.revision
                    if let chosen = result.chosen?.sourceId,
                        self.snapshot?.versions.contains(where: { $0.id == chosen }) == true
                    {
                        withAnimation(SongbirdMotion.small) { self.snapshot?.chosenId = chosen }
                    }
                }
                guard self.song.id == song.id else { return }
                // Only a confirmed save earns the checkmark. It draws itself (0.35 s) and rests a moment, then the sheet closes.
                savedClearedChoice = clear
                try await Task.sleep(for: .milliseconds(reduceMotion ? 450 : 650))
                guard !Task.isCancelled, self.song.id == song.id,
                    allstarrRequestIsCurrent(source, accounts: accounts)
                else { return }
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, allstarrRequestIsCurrent(source, accounts: accounts) else { return }
                if self.song.id == song.id {
                    withAnimation(SongbirdMotion.small) { self.snapshot?.chosenId = previousChoice }
                }
                feedback = AllstarrFeedback(
                    title: String(localized: "Couldn't update lyrics"),
                    message: String(localized: "Your choice wasn't saved. Try again.")
                )
            }
        }
    }
}

private enum LyricsVersionLoadResult: Sendable {
    case lyrics(id: String, content: LyricsVersionContent?)
    case failed(id: String)
    case deadline

    var isDeadline: Bool {
        if case .deadline = self { return true }
        return false
    }
}

struct WrongLyricsContent: View {
    let track: PlayableTrack
    let snapshot: LyricsVersionsSnapshot?
    @Binding var selectedID: String?
    /// Seconds into the song when it isn't the one playing, and in previews.
    let position: TimeInterval
    /// The shown song is the one playing: its time, progress and lyrics follow the player.
    var isCurrentSong = false
    let duration: TimeInterval?
    let isPlaying: Bool
    let canSeek: Bool
    let isLoading: Bool
    let isSaving: Bool
    let hasLoadError: Bool
    var savedClearedChoice: Bool? = nil
    var savingClearedChoice: Bool? = nil
    var loadsVersionLyrics = false
    var cachedLyrics: [String: LyricsVersionContent] = [:]
    var completedLyricsIDs: Set<String> = []
    var failedLyricsIDs: Set<String> = []
    let canReport: Bool
    let cancel: @MainActor () -> Void
    let back: @MainActor () -> Void
    var seek: @MainActor (TimeInterval) -> Void = { _ in }
    let togglePlayback: @MainActor () -> Void
    let use: @MainActor () -> Void
    let clear: @MainActor () -> Void
    let report: @MainActor () -> Void
    let retry: @MainActor () -> Void
    @State private var playbackHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var showsEmptyVersions = false
    @Environment(\.allstarrSheetPalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var cardHeight: CGFloat = 286
    @ScaledMetric(relativeTo: .body) private var secondaryButtonSize: CGFloat = 16

    private var allVersions: [LyricsVersion] { snapshot?.versions ?? [] }
    /// Cards for versions with something to show; the rest fold into one line under the dots.
    private var versions: [LyricsVersion] {
        showsEmptyVersions ? allVersions : allVersions.filter { !emptyIDs.contains($0.id) }
    }

    /// Versions with nothing to show: no lyrics came back (or none were found) and there's no preview. The
    /// version in use and the card on screen never fold.
    private var emptyIDs: Set<String> {
        Set(
            allVersions.filter { version in
                guard version.id != snapshot?.chosenId, version.id != selectedID,
                    loadState(of: version) != .loading
                else { return false }
                let lyrics = loadsVersionLyrics ? cachedLyrics[version.sourceId]?.lyrics : version.lyrics
                let hasLyrics =
                    lyrics?.lines.contains { $0.text.contains { !$0.isWhitespace } } ?? false
                let hasPreview = (version.preview ?? "").contains { !$0.isWhitespace }
                return !hasLyrics && !hasPreview
            }.map(\.id))
    }
    private var pager: LyricsVersionPager { LyricsVersionPager(providers: versions.map(\.providerName)) }
    private var selectedIndex: Int? { versions.firstIndex { $0.id == selectedID } }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let height = max(cardHeight, geometry.size.height - playbackHeight - footerHeight - 16)
                ScrollView {
                    VStack(spacing: 0) {
                        playbackHeader
                            .onGeometryChange(for: CGFloat.self) {
                                $0.size.height
                            } action: {
                                playbackHeight = $0
                            }
                        versionsContent(width: geometry.size.width, height: height)
                            .frame(height: height)
                            .padding(.top, 16)
                            // Cards that arrive or fold away ease in and out instead of popping.
                            .animation(
                                reduceMotion ? SongbirdMotion.quick : SongbirdMotion.large, value: versions.map(\.id))
                        VStack(spacing: 0) {
                            // The dots' row keeps its height while loading, so the cards don't resize when they arrive.
                            // A ZStack holds its frame even when empty; a Group with nothing in it took no space at all.
                            ZStack {
                                if let selectedIndex, pager.count > 0 {
                                    pageDots(current: selectedIndex)
                                        .accessibilityLabel(pager.pageLabel(at: selectedIndex) ?? "")
                                        .transition(
                                            reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85)))
                                }
                            }
                            .frame(height: 7)
                            .animation(reduceMotion ? SongbirdMotion.quick : SongbirdMotion.large, value: pager.count)
                            .animation(reduceMotion ? nil : SongbirdMotion.small, value: selectedIndex)
                            .padding(.top, 12)
                            // Reserved the same way, so the "had no lyrics" line appearing never moves the cards.
                            ZStack { foldedLine }
                                .frame(maxWidth: .infinity, minHeight: 30)
                                .padding(.top, 4)
                            actions
                                .padding(.top, 6)
                        }
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            footerHeight = $0
                        }
                    }
                    .frame(minHeight: geometry.size.height, alignment: .top)
                }
            }
            .phoneLandscapeReadingWidth()
            .onChange(of: track.id) { showsEmptyVersions = false }
            .navigationTitle(
                String(
                    localized: "Wrong Lyrics?", comment: "Title of the sheet for choosing the correct lyrics version.")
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

    private var playbackHeader: some View {
        VStack(spacing: 0) {
            Text(
                "Swipe to compare while the song plays. Your choice only affects you."
            )
            .font(.subheadline)
            .foregroundStyle(palette.primaryText.dimmed(0.65))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 2)
            playbackStrip
                .padding(.horizontal, 16)
                .padding(.top, 14)
            WrongLyricsProgress(
                track: track, duration: duration, position: position, isCurrentSong: isCurrentSong, seek: seek
            )
            .padding(.horizontal, 16)
            .padding(.top, 10)
        }
    }

    private var playbackStrip: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            ArtworkImage(url: track.artworkURL, cornerRadius: SongbirdRadius.coverRow)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(MediaTitleFormatting.song(track.title))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                WrongLyricsSongTime(
                    artist: track.artist, duration: duration, position: position, isCurrentSong: isCurrentSong)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 12) {
                Button(action: back) {
                    Image(systemName: "gobackward.10")
                        .font(.title2)
                        .foregroundStyle(palette.primaryText)
                        .frame(width: 44, height: 44)
                        .accessibilityHidden(true)
                }
                .disabled(!canSeek)
                .accessibilityLabel("Back 10 seconds")
                .buttonStyle(NowPlayingGlyphButtonStyle())
                Button(action: togglePlayback) {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.body)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .foregroundStyle(palette.background)
                        .frame(width: 40, height: 40)
                        .background(palette.primaryText, in: .circle)
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                        .accessibilityHidden(true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    isPlaying
                        ? String(localized: "Pause")
                        : String(localized: "Play \(MediaTitleFormatting.song(track.title))"))
            }
        }
        // Inset everything from the card's edge so the cover and the play button never touch it.
        .padding(10)
        .allstarrGlassCard(cornerRadius: SongbirdRadius.cardLarge)
    }

    /// Always the same height, so the cards don't resize when versions fold.
    @ViewBuilder
    private var foldedLine: some View {
        let count = emptyIDs.count
        if !showsEmptyVersions, count > 0, !isLoading {
            Button {
                withAnimation(reduceMotion ? SongbirdMotion.quick : SongbirdMotion.list) { showsEmptyVersions = true }
            } label: {
                HStack(spacing: 4) {
                    Text(AttributedString(localized: "^[\(count) more source](inflect: true) had no lyrics"))
                    Text("· Show").fontWeight(.semibold)
                }
                .font(.footnote)
                .foregroundStyle(palette.primaryText.dimmed(0.65))
                .frame(minHeight: 30)
                // A 44 pt target without moving the footer's visible content.
                .contentShape(Rectangle().inset(by: -7))
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                Text(AttributedString(localized: "^[\(count) more source](inflect: true) had no lyrics"))
            )
            .accessibilityHint("Shows them as cards")
            .transition(.opacity)
        }
    }

    private func pageDots(current: Int) -> some View {
        HStack(spacing: 7) {
            ForEach(0..<pager.count, id: \.self) { index in
                Capsule()
                    .fill(palette.primaryText.opacity(index == current ? 1 : 0.3))
                    .frame(width: index == current ? 18 : 7, height: 7)
            }
        }
        .accessibilityElement()
    }

    private func loadState(of version: LyricsVersion) -> LyricsVersionCard.Load {
        guard loadsVersionLyrics, !version.isUnavailable, !version.isPending else { return .notRequested }
        if failedLyricsIDs.contains(version.sourceId) { return .failed }
        return completedLyricsIDs.contains(version.sourceId) ? .loaded : .loading
    }

    @ViewBuilder
    private func versionsContent(width: CGFloat, height: CGFloat) -> some View {
        let cardWidth = min(420, max(0, width - 62))
        if isLoading {
            // Plain shapes in a plain row: this is what draws while the sheet slides up.
            HStack(alignment: .top, spacing: 10) {
                ForEach(0..<2, id: \.self) { _ in
                    LyricsVersionPlaceholder()
                        .frame(width: cardWidth, height: height)
                }
            }
            .padding(.horizontal, 16)
            .frame(width: width, height: height, alignment: .leading)
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading lyrics versions")
            .transition(.opacity)
        } else if hasLoadError {
            ContentUnavailableView {
                Label("Couldn't load lyrics versions", systemImage: "quote.bubble")
            } actions: {
                Button("Try Again", action: retry)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Try loading lyrics versions again")
            }
        } else if versions.isEmpty {
            ContentUnavailableView(
                "No lyrics for this song", systemImage: "quote.bubble")
        } else {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(Array(versions.enumerated()), id: \.element.id) { index, version in
                        LyricsVersionCard(
                            version: loadsVersionLyrics ? version.withLyrics(cachedLyrics[version.sourceId]) : version,
                            title: version.title,
                            isInUse: version.id == snapshot?.chosenId, position: position,
                            load: loadState(of: version),
                            isSelected: version.id == selectedID,
                            isCurrentSong: isCurrentSong
                        )
                        .frame(width: cardWidth)
                        .frame(height: height)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                        .id(version.id)
                        .accessibilityValue(pager.pageLabel(at: index) ?? "")
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollIndicators(.hidden)
            // A fast flick travels across several versions and settles on one; the phone's default stops after one.
            .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
            .scrollPosition(id: $selectedID)
            .frame(height: height)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 12)))
        }
    }

    private var actions: some View {
        VStack(spacing: 6) {
            let inUse = selectedID != nil && selectedID == snapshot?.chosenId
            let title =
                selectedIndex.flatMap { pager.buttonTitle(at: $0, isInUse: inUse) }
                ?? String(localized: "Use This Version")
            Button(action: use) {
                ZStack {
                    Text(title).opacity(savingClearedChoice == false || savedClearedChoice == false ? 0 : 1)
                    AllstarrSaveMark(
                        isSaving: savingClearedChoice == false && savedClearedChoice == nil,
                        isSaved: savedClearedChoice == false)
                }
                .animation(SongbirdMotion.quickOut, value: savingClearedChoice)
            }
            .buttonStyle(AllstarrPrimaryButtonStyle())
            .padButtonWidth()
            // Not disabled while saving: the dimmed button read as a hang. A second tap is ignored instead.
            .disabled(selectedIndex == nil || isLoading || hasLoadError)
            .allowsHitTesting(!isSaving)
            .accessibilityLabel(savedClearedChoice == false ? String(localized: "Lyrics saved") : title)
            Button(action: clear) {
                ZStack {
                    Text("Let allstarr Choose").opacity(
                        savingClearedChoice == true || savedClearedChoice == true ? 0 : 1)
                    AllstarrSaveMark(
                        isSaving: savingClearedChoice == true && savedClearedChoice == nil,
                        isSaved: savedClearedChoice == true)
                }
                .animation(SongbirdMotion.quickOut, value: savingClearedChoice)
            }
            .fontWeight(.semibold)
            .foregroundStyle(palette.primaryText.opacity(0.85))
            .frame(maxWidth: .infinity, minHeight: 44)
            .disabled(snapshot == nil || isLoading || hasLoadError)
            .allowsHitTesting(!isSaving)
            .accessibilityLabel("Let allstarr Choose")
            if canReport {
                Button("None of These Match", role: .destructive, action: report)
                    .foregroundStyle(palette.primaryText.dimmed(0.6))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .disabled(isSaving)
                    .accessibilityLabel("None of These Match")
            }
        }
        .font(.system(size: secondaryButtonSize))
        .padding(.horizontal, 16)
        // A phone's home bar keeps these off the edge; an iPad's sheet ends right under them.
        .padding(.bottom, ThisDevice.isPad ? 20 : 0)
        .accessibilityValue(
            savedClearedChoice != nil ? String(localized: "Saved") : isSaving ? String(localized: "Saving") : "")
    }
}

/// The artist and elapsed time. Kept apart so the player's ten-a-second position updates redraw only this line.
private struct WrongLyricsSongTime: View {
    let artist: String
    let duration: TimeInterval?
    let position: TimeInterval
    let isCurrentSong: Bool
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.allstarrSheetPalette) private var palette

    var body: some View {
        let elapsed = isCurrentSong ? player?.position ?? position : position
        Text(
            duration.map {
                String(
                    localized:
                        "\(MediaTitleFormatting.artist(artist)) · \(AllstarrPresentation.duration(elapsed)) of \(AllstarrPresentation.duration($0))"
                )
            } ?? String(localized: "\(MediaTitleFormatting.artist(artist)) · \(AllstarrPresentation.duration(elapsed))")
        )
        .font(.footnote)
        .foregroundStyle(palette.primaryText.dimmed(0.65))
    }
}

/// The song's progress, kept apart from the sheet for the same reason as `WrongLyricsSongTime`. The playing song's is
/// the player's own bar, so any part of the song can be compared; its times show under it while a finger drags it.
private struct WrongLyricsProgress: View {
    let track: PlayableTrack
    let duration: TimeInterval?
    let position: TimeInterval
    let isCurrentSong: Bool
    let seek: @MainActor (TimeInterval) -> Void
    @Environment(\.allstarrSheetPalette) private var palette

    var body: some View {
        if isCurrentSong {
            NowPlayingScrubber(
                position: nil, duration: duration, quality: nil, color: palette.primaryText, onSeek: seek,
                track: track, showsTimes: false, showsQuality: false
            )
            // The bar keeps room for a finger under it, which the cards' own margin already gives.
            .frame(height: 6, alignment: .top)
        } else {
            GeometryReader { geometry in
                let progress = duration.flatMap { $0.isFinite && $0 > 0 ? min(1, max(0, position / $0)) : nil } ?? 0
                Capsule()
                    .fill(palette.primaryText.opacity(0.15))
                    .overlay(alignment: .leading) {
                        Capsule().fill(palette.primaryText).frame(width: geometry.size.width * progress)
                    }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
        }
    }
}

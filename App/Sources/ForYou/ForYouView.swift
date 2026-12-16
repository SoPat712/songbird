import SongbirdModels
import DesignSystem
import Player
import ServerKit
import SwiftUI

struct ForYouView: View {
    @Environment(AccountManager.self) private var accounts
    @Environment(BrowseRouter.self) private var router
    @Environment(PlayerController.self) private var player
    @Environment(ItemFactsStore.self) private var itemFacts: ItemFactsStore?
    @State private var model: ForYouModel
    @State private var releaseActions = ForYouReleaseActions()
    @State private var listening = ListeningModel()
    @State private var mixMessage: String?
    @State private var observedLibraryRevision: UUID?
    @State private var downloads = DownloadManager.shared
    /// Followed artists playing near the listener, read when For You opens (Ticketmaster allows a few lookups a day).
    @State private var concerts: (source: ForYouSourceID, entries: [AllstarrFollowedConcerts.Entry])?

    init(model: ForYouModel = ForYouModel()) {
        _model = State(initialValue: model)
    }

    var body: some View {
        let source = currentSource
        let connection = accounts.currentMusicConnection?.jellyfin.flatMap { $0.isAllstarr ? $0 : nil }
        let isCurrent = model.source == source
            || (model.source != nil && model.source?.home.accountID == source.home.accountID)
        let listeningRequest = ListeningStatsRequest(period: .month)
        // Offline mode, or a server that doesn't answer: For You stays this page, drawn from what it last saved,
        // and only what is on the phone is in full color.
        let isOffline = OfflinePages.isOffline(accounts: accounts, downloads: downloads)
        let onPhone = isOffline ? OnPhoneLibrary.shared.index(accountID: source.home.accountID) : nil
        ForYouContent(
            mixes: isCurrent ? model.mixes : [],
            releases: isCurrent ? model.releases : [],
            showsMixes: source.supportsMixes,
            showsReleases: source.supportsReleases,
            isLoading: !isCurrent || model.isLoading,
            isLoadingMixes: !isCurrent || model.isInitialLoadingMixes,
            isLoadingReleases: !isCurrent || model.isInitialLoadingReleases,
            mixesFailed: isCurrent && model.mixesFailed,
            releasesFailed: isCurrent && model.releasesFailed,
            openingMixID: isCurrent ? model.openingMixID : nil,
            resolvingReleaseID: releaseActions.resolvingID,
            listening: source.supportsListening ? ForYouListeningCard(
                source: source.home,
                summary: listening.source == source ? listening.stats[listeningRequest] : nil,
                isLoading: listening.source != source || listening.loadingStats.contains(listeningRequest),
                showsStats: source.supportsStats, showsTaste: source.supportsTaste
            ) : nil,
            refresh: {
                guard source == currentSource, model.source == source else { return }
                // Offline, a pull looks for the server again; For You loads by itself once it answers.
                if isOffline {
                    await OfflinePages.lookForServer(accounts: accounts, downloads: downloads)
                    return
                }
                // The models are main-actor objects, so the two refreshes can run side by side.
                let forYou = model
                let summary = listening
                async let sections: Void = forYou.refresh()
                async let stats: Void = summary.loadStats(listeningRequest)
                await sections
                await stats
            },
            openMix: { mix in
                guard source == currentSource, model.source == source else { return }
                Task {
                    do {
                        if let mix = try await model.openMix(mix), !Task.isCancelled, source == currentSource {
                            router.show(mix)
                        }
                    } catch {
                        guard !Task.isCancelled, source == currentSource, !(error is CancellationError) else { return }
                        mixMessage = error is ForYouMixError
                            ? String(localized: "There aren't any playable songs in this mix yet. Try again later.")
                            : String(localized: "Couldn't open this mix. Try again.")
                    }
                }
            },
            openRelease: { release in
                Task {
                    await releaseActions.perform(
                        release, intent: .open, source: source, connection: connection,
                        router: router, player: player, isCurrentSource: { source == currentSource }
                    )
                }
            },
            seeAllReleases: {
                guard source == currentSource, model.source == source else { return }
                router.show(AllstarrReleasesDestination(source: source.home, releases: model.releases))
            },
            seeAllMixes: { title, mixes in
                guard source == currentSource, model.source == source else { return }
                router.show(MadeForYouDestination(
                    source: source.home,
                    storedMixes: mixes.map { HomeStoredMix(summary: $0.summary, coverURLs: [$0.coverURL].compactMap { $0 }) },
                    title: title
                ))
            },
            savedMixSongs: isCurrent && isOffline ? model.savedMixSongs : [:],
            unsavedSections: isCurrent && isOffline ? model.unsavedSections : [],
            concerts: !isOffline && concerts?.source == source ? concerts?.entries ?? [] : []
        )
        .environment(\.onPhoneIndex, onPhone)
        .task(id: ForYouLoad(source: source, isOffline: isOffline)) {
            mixMessage = nil
            await AccountResponseCache.shared.use(accounts)
            await SavedPages.use(accounts)
            guard !Task.isCancelled else { return }
            await model.load(
                connection: connection, source: source, isOffline: isOffline,
                isCurrentSource: { source == currentSource }
            )
        }
        .task(id: ForYouLoad(source: source, isOffline: isOffline)) {
            guard !isOffline, let connection, source.capabilities?.supports(.concerts) == true else { return }
            let service = AllstarrService(connection: connection, capabilities: source.capabilities)
            // Artists not looked up lately are looked up during the read; while some are left, read once more.
            for attempt in 0..<2 {
                guard let found = try? await service.followedConcerts(lookups: 10),
                      !Task.isCancelled, source == currentSource else { return }
                concerts = (source, found.nearby)
                guard found.pending > 0, attempt == 0 else { return }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
        .task(id: source) {
            // The listening card's last 30 days, shared with Your listening through the response cache.
            await AccountResponseCache.shared.use(accounts)
            guard !Task.isCancelled, source == currentSource else { return }
            listening.use(connection: connection, source: source)
            await listening.loadStats(listeningRequest)
        }
        .onChange(of: source) {
            mixMessage = nil
            model.cancelActions()
        }
        .task(id: itemFacts?.libraryRevision) {
            let revision = itemFacts?.libraryRevision
            let previous = observedLibraryRevision
            observedLibraryRevision = revision
            guard let previous, previous != revision, model.source == source else { return }
            await model.refreshAfterCurrentRequest()
        }
        // As Home does: a picture that changed on the server shows without a pull to refresh.
        .task(id: ArtworkPipeline.shared.coverReplacements) {
            guard ArtworkPipeline.shared.coverReplacements > 0 else { return }
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            guard model.source == source else { return }
            await model.refreshAfterCurrentRequest()
        }
        .onDisappear { model.cancelActions() }
        .modifier(ForYouReleasePresentation(
            actions: releaseActions, source: source, connection: connection,
            isCurrentSource: { source == currentSource }
        ))
        .alert("Couldn't open mix", isPresented: Binding(
            get: { mixMessage != nil && model.source == currentSource },
            set: { if !$0 { mixMessage = nil } }
        )) {
            Button("OK", role: .cancel) { mixMessage = nil }
                .accessibilityLabel("Dismiss mix message")
        } message: {
            Text(mixMessage ?? "")
        }
    }

    private var currentSource: ForYouSourceID {
        accounts.currentForYouSource
    }
}

/// What For You loads for: the server it asks, and whether it may ask it.
struct ForYouLoad: Hashable {
    let source: ForYouSourceID
    let isOffline: Bool
}

struct ForYouContent: View {
    let mixes: [ForYouStoredMix]
    let releases: [AllstarrRelease]
    var showsMixes = true
    var showsReleases = true
    var isLoading = false
    var isLoadingMixes: Bool?
    var isLoadingReleases: Bool?
    var mixesFailed = false
    var releasesFailed = false
    var openingMixID: String?
    var resolvingReleaseID: String?
    /// The listener's stats, Recap and taste; nil when the server offers none of them.
    var listening: ForYouListeningCard?
    let refresh: @MainActor () async -> Void
    let openMix: @MainActor (ForYouStoredMix) -> Void
    let openRelease: @MainActor (AllstarrRelease) -> Void
    let seeAllReleases: @MainActor () -> Void
    /// Opens a section's mixes as one list, under the section's name.
    var seeAllMixes: @MainActor (String, [ForYouStoredMix]) -> Void = { _, _ in }
    /// Offline, the songs saved for each mix, by the mix's id.
    var savedMixSongs: [String: [String]] = [:]
    /// Offline, the sections nothing was saved for: each keeps its place, drawn empty and still.
    var unsavedSections: Set<ForYouSavedSection> = []
    /// Followed artists playing near the listener; the shelf shows only when there are any.
    var concerts: [AllstarrFollowedConcerts.Entry] = []
    @Environment(\.onPhoneIndex) private var onPhone
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape

    var body: some View {
        let split = ForYouFormatting.splitMixes(mixes)
        let sections = (
            daily: split.daily,
            madeForYou: MixPresentation.madeForYou(
                split.madeForYou,
                // Loading counts as showing, so Just Dropped doesn't leave the stacks when the releases arrive.
                showsNewReleases: showsReleases && (!releases.isEmpty || (isLoadingReleases ?? isLoading))
            ) { $0.summary },
            yourServices: split.yourServices
        )
        let empty = emptySections(daily: sections.daily, madeForYou: sections.madeForYou)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, SongbirdSpacing.page)

                if showsMixes {
                    if !empty.contains(.daily) {
                        dailyMixes(sections.daily)
                            .padding(.top, 16)
                            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: mixes)
                            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isLoadingMixes)
                    }
                }
                if !concerts.isEmpty {
                    ForYouConcertsShelf(entries: concerts)
                        .padding(.top, 24)
                        .transition(.opacity)
                }
                // The listener's own numbers come right after the daily mixes: at the bottom, under every shelf,
                // they were easy to miss.
                if let listening {
                    ForYouListeningSection(card: listening)
                        .padding(.top, showsMixes ? 24 : 16)
                }
                if showsMixes {
                    if !empty.contains(.madeForYou) {
                        madeForYou(sections.madeForYou)
                            .padding(.top, 18)
                            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: mixes)
                            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isLoadingMixes)
                    }
                    if !sections.yourServices.isEmpty || (isLoadingMixes ?? isLoading) || mixesFailed {
                        fromYourServices(sections.yourServices)
                            .padding(.top, 18)
                            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: mixes)
                            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isLoadingMixes)
                    }
                }
                if showsReleases, !empty.contains(.releases) {
                    newReleases
                        .padding(.top, showsMixes ? 18 : 16)
                        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: releases)
                        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isLoadingReleases)
                }
                if !empty.isEmpty {
                    emptyNotes(empty)
                        .padding(.top, 24)
                        .transition(.opacity)
                }
                if !showsMixes, !showsReleases, listening == nil {
                    ContentUnavailableView(
                        "For You isn't available",
                        systemImage: "sparkles",
                        description: Text("Your server doesn't offer personal mixes or followed releases.")
                    )
                    .padding(.top, 44)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
            .phoneLandscapeReadingWidth()
        }
        .modifier(RootTabTitle(title: "For You"))
        .refreshesItself { await refresh() }
        .background(Color(.systemBackground))
        .navigationTitle("For You")
        .hiddenNavigationTitle()
        .toolbar(.visible, for: .navigationBar)
        .tint(SongbirdColor.accent)
    }

    /// A section with nothing in it yet: its name and why, as one line at the bottom, where a whole empty
    /// shelf used to push the sections that have something further down.
    enum EmptySection: CaseIterable {
        case daily, madeForYou, releases

        var title: String {
            switch self {
            case .daily: String(localized: "Your daily mixes")
            case .madeForYou: String(localized: "Made for you")
            case .releases: String(localized: "New releases")
            }
        }

        var detail: String {
            switch self {
            case .daily: String(localized: "Keep listening and they'll appear here.")
            case .madeForYou: String(localized: "Your personal mixes appear as you listen.")
            case .releases: String(localized: "You're all caught up.")
            }
        }
    }

    /// The sections that finished loading with nothing in them. Loading, failed and offline-unsaved sections keep
    /// their own place and shape.
    private func emptySections(daily: [ForYouStoredMix], madeForYou: [ForYouStoredMix]) -> [EmptySection] {
        let mixesSettled = showsMixes && !(isLoadingMixes ?? isLoading) && !mixesFailed && !unsavedSections.contains(.mixes)
        let releasesSettled = showsReleases && !(isLoadingReleases ?? isLoading) && !releasesFailed
            && !unsavedSections.contains(.releases)
        return EmptySection.allCases.filter { section in
            switch section {
            case .daily: mixesSettled && daily.isEmpty
            case .madeForYou: mixesSettled && madeForYou.isEmpty
            case .releases: releasesSettled && releases.isEmpty
            }
        }
    }

    private func emptyNotes(_ sections: [EmptySection]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(sections, id: \.self) { section in
                Text("\(Text(section.title).fontWeight(.semibold).foregroundStyle(.primary)) · \(section.detail)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, SongbirdSpacing.page)
        .accessibilityElement(children: .combine)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The same chip as Home's Made for you, so allstarr's sections read the same on both tabs.
            AllstarrBrandChip()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dailyMixes(_ daily: [ForYouStoredMix]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "Your daily mixes"), opens: daily.isEmpty ? nil : { title in seeAllMixes(title, daily) })
                .padding(.horizontal, SongbirdSpacing.page)
            if daily.isEmpty, unsavedSections.contains(.mixes) {
                ForYouCarouselSkeleton(artworkSize: 150, cornerRadius: SongbirdRadius.cover, isStill: true)
            } else if !daily.isEmpty || (isLoadingMixes ?? isLoading) || !mixesFailed {
                PlaceholderReveal(isPlaceholder: daily.isEmpty && (isLoadingMixes ?? isLoading), alignment: .leading) {
                    if !daily.isEmpty {
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(Array(daily.enumerated()), id: \.element.id) { index, mix in
                                    ForYouDailyMixCard(mix: mix, isLoading: openingMixID == mix.id) { openMix(mix) }
                                        .offlineDimmed(isUnavailable(mix)) { openMix(mix) }
                                        .revealSlot(index)
                                        .transition(.opacity)
                                }
                            }
                            .padding(.horizontal, SongbirdSpacing.page)
                        }
                        .scrollIndicators(.hidden)
                        .transition(.opacity)
                    } else if !(isLoadingMixes ?? isLoading), !mixesFailed {
                        ForYouSectionMessage(
                            title: String(localized: "A daily mix starts with you"),
                            detail: String(localized: "Keep listening and your daily mixes will appear here.")
                        )
                        .padding(.horizontal, SongbirdSpacing.page)
                        .revealSlot(0)
                    }
                } placeholder: {
                    ForYouCarouselSkeleton(artworkSize: 150, cornerRadius: SongbirdRadius.cover)
                }
            }
            if mixesFailed {
                ForYouSectionMessage(
                    title: String(localized: "Couldn't load mixes"), detail: String(localized: "Check your connection and try again."), retry: refresh
                )
                .padding(.horizontal, SongbirdSpacing.page)
            }
        }
    }

    private func madeForYou(_ personal: [ForYouStoredMix]) -> some View {
        let shape = ForYouMixPages.shape(isPhoneLandscape: isPhoneLandscape)
        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "Made for you"), opens: personal.isEmpty ? nil : { title in seeAllMixes(title, personal) })
                .padding(.horizontal, SongbirdSpacing.page)
            if personal.isEmpty, unsavedSections.contains(.mixes) {
                ForYouMixGridSkeleton(
                    columns: dynamicTypeSize.isAccessibilitySize ? 1 : shape.columns, rows: shape.rows, isStill: true
                )
                .padding(.horizontal, SongbirdSpacing.page)
            } else if !personal.isEmpty || (isLoadingMixes ?? isLoading) || !mixesFailed {
                PlaceholderReveal(isPlaceholder: personal.isEmpty && (isLoadingMixes ?? isLoading), alignment: .leading) {
                    if !personal.isEmpty {
                        ForYouMixPages(
                            mixes: personal, openingMixID: openingMixID, open: openMix, isUnavailable: isUnavailable
                        )
                            .transition(.opacity)
                    } else if !(isLoadingMixes ?? isLoading), !mixesFailed {
                        ForYouSectionMessage(
                            title: String(localized: "More music, made for you"),
                            detail: String(localized: "Your personal mixes will appear as you listen.")
                        )
                        .padding(.horizontal, SongbirdSpacing.page)
                        .revealSlot(0)
                    }
                } placeholder: {
                    ForYouMixGridSkeleton(
                        columns: dynamicTypeSize.isAccessibilitySize ? 1 : shape.columns, rows: shape.rows
                    )
                    .padding(.horizontal, SongbirdSpacing.page)
                }
            }
        }
    }

    private func fromYourServices(_ feeds: [ForYouStoredMix]) -> some View {
        let columns = dynamicTypeSize.isAccessibilitySize ? 1 : ForYouMixPages.shape(isPhoneLandscape: isPhoneLandscape).columns
        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "From your services"), opens: feeds.isEmpty ? nil : { title in seeAllMixes(title, feeds) })
                .padding(.horizontal, SongbirdSpacing.page)
            if !feeds.isEmpty || (isLoadingMixes ?? isLoading) {
                PlaceholderReveal(isPlaceholder: feeds.isEmpty && (isLoadingMixes ?? isLoading), alignment: .leading) {
                    if !feeds.isEmpty {
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(Array(feeds.enumerated()), id: \.element.id) { index, mix in
                                    ForYouMixTile(mix: mix, isLoading: openingMixID == mix.id) { openMix(mix) }
                                        .offlineDimmed(isUnavailable(mix)) { openMix(mix) }
                                        .containerRelativeFrame(.horizontal) { length, _ in
                                            (length - 2 * SongbirdSpacing.page - 12 * CGFloat(columns - 1)) / CGFloat(columns)
                                        }
                                        .revealSlot(index)
                                        .transition(.opacity)
                                }
                            }
                            .padding(.horizontal, SongbirdSpacing.page)
                        }
                        .scrollIndicators(.hidden)
                        .transition(.opacity)
                    }
                } placeholder: {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(0..<3, id: \.self) { index in
                                ForYouMixGridSkeleton(columns: 1, rows: 1)
                                    .containerRelativeFrame(.horizontal) { length, _ in
                                        (length - 2 * SongbirdSpacing.page - 12 * CGFloat(columns - 1)) / CGFloat(columns)
                                    }
                                    .revealSlot(index)
                            }
                        }
                        .padding(.horizontal, SongbirdSpacing.page)
                    }
                    .scrollIndicators(.hidden)
                }
            }
            if mixesFailed {
                ForYouSectionMessage(
                    title: String(localized: "Couldn't load mixes"), detail: String(localized: "Check your connection and try again."), retry: refresh
                )
                .padding(.horizontal, SongbirdSpacing.page)
            }
        }
    }

    private var newReleases: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(String(localized: "New releases"), opens: releases.isEmpty ? nil : { _ in seeAllReleases() })
                .padding(.horizontal, SongbirdSpacing.page)
            if releases.isEmpty, unsavedSections.contains(.releases) {
                ForYouCarouselSkeleton(artworkSize: 120, cornerRadius: SongbirdRadius.cover, isStill: true)
            } else if !releases.isEmpty || (isLoadingReleases ?? isLoading) || !releasesFailed {
                PlaceholderReveal(isPlaceholder: releases.isEmpty && (isLoadingReleases ?? isLoading), alignment: .leading) {
                    if !releases.isEmpty {
                        ScrollView(.horizontal) {
                            HStack(alignment: .top, spacing: 12) {
                                ForEach(Array(releases.enumerated()), id: \.element.id) { index, release in
                                    ForYouReleaseCard(release: release, isLoading: resolvingReleaseID == release.id) {
                                        openRelease(release)
                                    }
                                    // Offline a release is its album: in color with a song of it on the phone,
                                    // and its page opens either way.
                                    .offlineDimmed(
                                        onPhone.map { !$0.holds(album: release.album) } ?? false,
                                        opening: AnyHashable(release.album)
                                    )
                                    .revealSlot(index)
                                    .transition(.opacity)
                                }
                            }
                            .padding(.horizontal, SongbirdSpacing.page)
                        }
                        .scrollIndicators(.hidden)
                        .transition(.opacity)
                    } else if !(isLoadingReleases ?? isLoading), !releasesFailed {
                        ForYouSectionMessage(
                            title: String(localized: "You're all caught up"),
                            detail: String(localized: "New music from artists you follow will appear here.")
                        )
                        .padding(.horizontal, SongbirdSpacing.page)
                        .revealSlot(0)
                    }
                } placeholder: {
                    ForYouCarouselSkeleton(artworkSize: 120, cornerRadius: SongbirdRadius.cover)
                }
            }
            if releasesFailed {
                ForYouSectionMessage(
                    title: String(localized: "Couldn't load new releases"), detail: String(localized: "Check your connection and try again."), retry: refresh
                )
                .padding(.horizontal, SongbirdSpacing.page)
            }
        }
    }

    /// Offline, a mix is in full color when its playlist was downloaded, or when one of the songs saved for it is
    /// on the phone.
    private func isUnavailable(_ mix: ForYouStoredMix) -> Bool {
        guard let onPhone else { return false }
        return !onPhone.holds(playlistID: mix.summary.playlistId) && !onPhone.holds(anyOf: savedMixSongs[mix.id] ?? [])
    }

    /// A section's name. Where the section has a whole list to show, the name opens it and carries Home's arrow
    /// (every section here needs a way to see all, like Home's Made for you).
    private func sectionTitle(_ title: String, opens: (@MainActor (String) -> Void)? = nil) -> some View {
        var action: (@MainActor () -> Void)?
        if let opens { action = { opens(title) } }
        return SectionHeading(title: title, opens: action)
    }
}

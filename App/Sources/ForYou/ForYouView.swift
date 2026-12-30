import DesignSystem
import Player
import ServerKit
import SongbirdModels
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
    @State private var observedLibraryRevision: LibraryRevision?
    @State private var downloads = DownloadManager.shared

    init(model: ForYouModel = ForYouModel()) {
        _model = State(initialValue: model)
    }

    var body: some View {
        let source = currentSource
        let connection = accounts.currentMusicConnection?.jellyfin.flatMap { $0.isAllstarr ? $0 : nil }
        let isCurrent =
            model.source == source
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
            followsNobody: isCurrent && model.didLoadReleases && model.followedArtists.isEmpty,
            openingMixID: isCurrent ? model.openingMixID : nil,
            resolvingReleaseID: releaseActions.resolvingID,
            listening: source.supportsListening
                ? ForYouListeningCard(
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
                        mixMessage =
                            error is ForYouMixError
                            ? String(localized: "There aren't any playable songs in this mix yet. Try again later.")
                            : String(localized: "Couldn't open this mix. Try again.")
                    }
                }
            },
            openRelease: { release in
                Task {
                    await releaseActions.perform(
                        release, intent: .open, source: source, connection: connection, isOffline: isOffline,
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
                router.show(
                    MadeForYouDestination(
                        source: source.home,
                        storedMixes: mixes.map {
                            HomeStoredMix(summary: $0.summary, coverURLs: [$0.coverURL].compactMap { $0 })
                        },
                        title: title
                    ))
            },
            savedMixSongs: isCurrent && isOffline ? model.savedMixSongs : [:],
            unsavedSections: isCurrent && isOffline ? model.unsavedSections : []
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
            // The listening card's last 30 days, shared with Your listening through the response cache.
            await AccountResponseCache.shared.use(accounts)
            guard !Task.isCancelled, source == currentSource else { return }
            listening.use(connection: connection, source: source)
            await listening.loadStats(listeningRequest)
        }
        #if DEBUG
        // The `for-you-releases` route opens New releases from here, for a screenshot.
        .onChange(of: isCurrent && model.didLoadReleases) { _, isLoaded in
            guard isLoaded, UITestSupport.route?.name == "for-you-releases", !UITestRouteSession.shared.isFinished
            else { return }
            router.show(AllstarrReleasesDestination(source: source.home, releases: model.releases))
        }
        #endif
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
        .modifier(
            ForYouReleasePresentation(
                actions: releaseActions, source: source, connection: connection,
                isCurrentSource: { source == currentSource }
            )
        )
        .alert(
            "Couldn't open mix",
            isPresented: Binding(
                get: { mixMessage != nil && model.source == currentSource },
                set: { if !$0 { mixMessage = nil } }
            )
        ) {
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
    /// "All caught up" is for someone who follows artists.
    var followsNobody = false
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
    @Environment(\.onPhoneIndex) private var onPhone
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin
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
                // A wide page has the room for the chip beside its first section's name.
                let namesItself = showsMixes && !empty.contains(.daily) && marksDailyMixes
                if !namesItself {
                    header
                        .padding(.horizontal, pageMargin)
                }

                if showsMixes {
                    if !empty.contains(.daily) {
                        dailyMixes(sections.daily)
                            .padding(.top, namesItself ? 0 : 16)
                            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: mixes)
                            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isLoadingMixes)
                    }
                }
                // The listener's own numbers come right after the daily mixes: at the bottom, under every shelf,
                // they were easy to miss.
                if let listening {
                    ForYouListeningSection(card: listening)
                        .padding(.top, showsMixes ? 24 : 16)
                }
                if showsMixes {
                    // The error stands once, under the daily mixes: every shelf of mixes comes with the same answer.
                    if !empty.contains(.madeForYou), !(mixesFailed && sections.madeForYou.isEmpty) {
                        madeForYou(sections.madeForYou)
                            .padding(.top, 18)
                            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: mixes)
                            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isLoadingMixes)
                    }
                    if !sections.yourServices.isEmpty || (isLoadingMixes ?? isLoading) {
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
        let mixesSettled =
            showsMixes && !(isLoadingMixes ?? isLoading) && !mixesFailed && !unsavedSections.contains(.mixes)
        let releasesSettled =
            showsReleases && !(isLoadingReleases ?? isLoading) && !releasesFailed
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
                let detail =
                    section == .releases && followsNobody
                    ? String(localized: "Follow artists to see their new releases here.") : section.detail
                Text("\(Text(section.title).fontWeight(.semibold).foregroundStyle(.primary)) · \(detail)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, pageMargin)
        .accessibilityElement(children: .combine)
    }

    /// allstarr's chip stands at the end of the daily mixes' name, as it does beside Home's Made for you on a phone.
    private var marksDailyMixes: Bool { widePage != nil && !dynamicTypeSize.isAccessibilitySize }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The same chip as Home's Made for you, so allstarr's sections read the same on both tabs.
            AllstarrBrandChip()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dailyMixes(_ daily: [ForYouStoredMix]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                sectionTitle(
                    String(localized: "Your daily mixes"),
                    opens: daily.isEmpty ? nil : { @MainActor title in seeAllMixes(title, daily) }
                )
                if marksDailyMixes {
                    Spacer(minLength: 0)
                    AllstarrBrandChip()
                }
            }
            .padding(.horizontal, pageMargin)
            if daily.isEmpty, unsavedSections.contains(.mixes) {
                ForYouCarouselSkeleton(cover: .featured, cornerRadius: SongbirdRadius.cover, isStill: true)
            } else if !daily.isEmpty || (isLoadingMixes ?? isLoading) || !mixesFailed {
                PlaceholderReveal(isPlaceholder: daily.isEmpty && (isLoadingMixes ?? isLoading), alignment: .leading) {
                    if !daily.isEmpty {
                        ScrollView(.horizontal) {
                            ShelfStack(spacing: 12) {
                                let cover = widePage.map {
                                    ForYouDailyMixCard.cover(on: $0, count: daily.count, textSize: dynamicTypeSize)
                                }
                                ForEach(Array(daily.enumerated()), id: \.element.id) { index, mix in
                                    ForYouDailyMixCard(mix: mix, isLoading: openingMixID == mix.id, cover: cover) {
                                        openMix(mix)
                                    }
                                    .offlineDimmed(isUnavailable(mix)) { openMix(mix) }
                                    .revealSlot(index)
                                    .transition(.opacity)
                                }
                            }
                            .padding(.horizontal, pageMargin)
                        }
                        .scrollIndicators(.hidden)
                        .transition(.opacity)
                    } else if !(isLoadingMixes ?? isLoading), !mixesFailed {
                        ForYouSectionMessage(
                            title: String(localized: "A daily mix starts with you"),
                            detail: String(localized: "Keep listening and your daily mixes will appear here.")
                        )
                        .padding(.horizontal, pageMargin)
                        .revealSlot(0)
                    }
                } placeholder: {
                    ForYouCarouselSkeleton(cover: .featured, cornerRadius: SongbirdRadius.cover)
                }
            }
            if mixesFailed {
                ForYouSectionMessage(
                    title: String(localized: "Couldn't load mixes"),
                    detail: String(localized: "Check your connection and try again."), retry: refresh
                )
                .padding(.horizontal, pageMargin)
            }
        }
    }

    private func madeForYou(_ personal: [ForYouStoredMix]) -> some View {
        let shape =
            widePage.map { WidePage.stackShape(count: personal.count, columns: ForYouMixPages.columns(on: $0)) }
            ?? ForYouMixPages.shape(isPhoneLandscape: isPhoneLandscape)
        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle(
                String(localized: "Made for you"),
                opens: personal.isEmpty ? nil : { @MainActor title in seeAllMixes(title, personal) }
            )
            .padding(.horizontal, pageMargin)
            if personal.isEmpty, unsavedSections.contains(.mixes) {
                ForYouMixGridSkeleton(
                    columns: dynamicTypeSize.isAccessibilitySize ? 1 : shape.columns, rows: shape.rows, isStill: true
                )
                .padding(.horizontal, pageMargin)
            } else if !personal.isEmpty || (isLoadingMixes ?? isLoading) || !mixesFailed {
                PlaceholderReveal(isPlaceholder: personal.isEmpty && (isLoadingMixes ?? isLoading), alignment: .leading)
                {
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
                        .padding(.horizontal, pageMargin)
                        .revealSlot(0)
                    }
                } placeholder: {
                    ForYouMixGridSkeleton(
                        columns: dynamicTypeSize.isAccessibilitySize ? 1 : shape.columns, rows: shape.rows
                    )
                    .padding(.horizontal, pageMargin)
                }
            }
        }
    }

    private func fromYourServices(_ feeds: [ForYouStoredMix]) -> some View {
        // Two feeds share a wide page's row; more get the width a mix has.
        let wideColumns = widePage.map { page in
            let most = ForYouMixPages.columns(on: page)
            return feeds.isEmpty ? most : min(most, max(2, feeds.count))
        }
        let columns =
            dynamicTypeSize.isAccessibilitySize
            ? 1 : wideColumns ?? ForYouMixPages.shape(isPhoneLandscape: isPhoneLandscape).columns
        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle(
                String(localized: "From your services"),
                opens: feeds.isEmpty ? nil : { @MainActor title in seeAllMixes(title, feeds) }
            )
            .padding(.horizontal, pageMargin)
            if !feeds.isEmpty || (isLoadingMixes ?? isLoading) {
                PlaceholderReveal(isPlaceholder: feeds.isEmpty && (isLoadingMixes ?? isLoading), alignment: .leading) {
                    if !feeds.isEmpty {
                        ScrollView(.horizontal) {
                            ShelfStack(spacing: 12) {
                                ForEach(Array(feeds.enumerated()), id: \.element.id) { index, mix in
                                    ForYouMixTile(mix: mix, isLoading: openingMixID == mix.id) { openMix(mix) }
                                        .offlineDimmed(isUnavailable(mix)) { openMix(mix) }
                                        .containerRelativeFrame(.horizontal) { length, _ in
                                            (length - 2 * pageMargin - 12 * CGFloat(columns - 1))
                                                / CGFloat(columns)
                                        }
                                        .revealSlot(index)
                                        .transition(.opacity)
                                }
                            }
                            .padding(.horizontal, pageMargin)
                        }
                        .scrollIndicators(.hidden)
                        .transition(.opacity)
                    }
                } placeholder: {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(0..<max(3, columns), id: \.self) { index in
                                ForYouMixGridSkeleton(columns: 1, rows: 1)
                                    .containerRelativeFrame(.horizontal) { length, _ in
                                        (length - 2 * pageMargin - 12 * CGFloat(columns - 1))
                                            / CGFloat(columns)
                                    }
                                    .revealSlot(index)
                            }
                        }
                        .padding(.horizontal, pageMargin)
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
    }

    private var newReleases: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(
                String(localized: "New releases"), opens: releases.isEmpty ? nil : { @MainActor _ in seeAllReleases() }
            )
            .padding(.horizontal, pageMargin)
            if releases.isEmpty, unsavedSections.contains(.releases) {
                ForYouCarouselSkeleton(cover: .regular, cornerRadius: SongbirdRadius.cover, isStill: true)
            } else if !releases.isEmpty || (isLoadingReleases ?? isLoading) || !releasesFailed {
                PlaceholderReveal(
                    isPlaceholder: releases.isEmpty && (isLoadingReleases ?? isLoading), alignment: .leading
                ) {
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
                            .padding(.horizontal, pageMargin)
                        }
                        .scrollIndicators(.hidden)
                        .transition(.opacity)
                    } else if !(isLoadingReleases ?? isLoading), !releasesFailed {
                        ForYouSectionMessage(
                            title: String(localized: "You're all caught up"),
                            detail: String(localized: "New music from artists you follow will appear here.")
                        )
                        .padding(.horizontal, pageMargin)
                        .revealSlot(0)
                    }
                } placeholder: {
                    ForYouCarouselSkeleton(cover: .regular, cornerRadius: SongbirdRadius.cover)
                }
            }
            if releasesFailed {
                ForYouSectionMessage(
                    title: String(localized: "Couldn't load new releases"),
                    detail: String(localized: "Check your connection and try again."), retry: refresh
                )
                .padding(.horizontal, pageMargin)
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

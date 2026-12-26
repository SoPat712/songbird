import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct ForYouReleasesView: View {
    let releases: [AllstarrRelease]
    @Environment(AccountManager.self) private var accounts
    @Environment(BrowseRouter.self) private var router
    @Environment(PlayerController.self) private var player
    @State private var model = ForYouModel(includesMixes: false)
    @State private var releaseActions = ForYouReleaseActions()
    @State private var showsFollowing = false

    var body: some View {
        let source = currentSource
        let connection = accounts.currentMusicConnection?.jellyfin.flatMap { $0.isAllstarr ? $0 : nil }
        let isCurrent = model.source == source
        let showsInitialReleases = model.source == nil && source.supportsReleases && !releases.isEmpty
        // Offline the list is the one last saved, and the server isn't asked.
        let isOffline = OfflinePages.isOffline(accounts: accounts)
        ForYouReleasesContent(
            releases: isCurrent ? model.releases : (showsInitialReleases ? releases : []),
            followedArtistCount: isCurrent && model.didLoadReleases ? model.followedArtists.count : nil,
            isLoading: isCurrent ? model.isInitialLoadingReleases : !showsInitialReleases,
            hasError: isCurrent && model.releasesFailed,
            isAvailable: source.supportsReleases,
            resolvingReleaseID: releaseActions.resolvingID,
            open: { release in perform(release, intent: .open, source: source, connection: connection) },
            play: { release in perform(release, intent: .play, source: source, connection: connection) },
            showFollowing: {
                guard source == currentSource, source.supportsReleases else { return }
                showsFollowing = true
            },
            refresh: {
                guard source == currentSource, model.source == source else { return }
                if isOffline {
                    await OfflinePages.lookForServer(accounts: accounts)
                } else {
                    await model.refresh()
                }
            }
        )
        .environment(\.onPhoneIndex, isOffline ? OnPhoneLibrary.shared.index(accountID: source.home.accountID) : nil)
        .task(id: ForYouLoad(source: source, isOffline: isOffline)) {
            showsFollowing = false
            await model.load(
                connection: connection, source: source, initialReleases: releases, isOffline: isOffline,
                isCurrentSource: { source == currentSource }
            )
        }
        .onChange(of: source) {
            showsFollowing = false
            model.cancelActions()
        }
        .onDisappear { model.cancelActions() }
        .sheet(isPresented: $showsFollowing) {
            ForYouFollowingView(
                model: model, source: source, connection: connection,
                isCurrentSource: { source == currentSource }
            )
        }
        .modifier(
            ForYouReleasePresentation(
                actions: releaseActions, source: source, connection: connection,
                isCurrentSource: { source == currentSource }
            ))
    }

    private var currentSource: ForYouSourceID {
        accounts.currentForYouSource
    }

    private func perform(
        _ release: AllstarrRelease, intent: ForYouReleaseIntent,
        source: ForYouSourceID, connection: JellyfinConnection?
    ) {
        Task {
            await releaseActions.perform(
                release, intent: intent, source: source, connection: connection,
                isOffline: OfflinePages.isOffline(accounts: accounts), router: router, player: player,
                isCurrentSource: { source == currentSource }
            )
        }
    }
}

enum ForYouReleaseFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case albums = "Albums"
    case singles = "Singles & EPs"

    var title: String {
        switch self {
        case .all: String(localized: "All", comment: "Browse or filter label.")
        case .albums: String(localized: "Albums", comment: "Browse or filter label.")
        case .singles: String(localized: "Singles & EPs", comment: "Browse or filter label.")
        }
    }

    var id: Self { self }

    func includes(_ release: AllstarrRelease) -> Bool {
        let kind = ForYouFormatting.key(release.kind)
        switch self {
        case .all: return true
        case .albums: return kind == "album"
        case .singles: return kind == "single" || kind == "ep"
        }
    }
}

struct ForYouReleasesContent: View {
    let releases: [AllstarrRelease]
    var followedArtistCount: Int?
    var isLoading = false
    var hasError = false
    var isAvailable = true
    var resolvingReleaseID: String?
    var now = Date.now
    let open: @MainActor (AllstarrRelease) -> Void
    let play: @MainActor (AllstarrRelease) -> Void
    let showFollowing: @MainActor () -> Void
    let refresh: @MainActor () async -> Void
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.onPhoneIndex) private var onPhone
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin
    @State private var filter = ForYouReleaseFilter.all

    var body: some View {
        let filtered = ForYouFormatting.newestFirst(releases.filter { filter.includes($0) }, timeZone: timeZone)
        let thisWeek = filtered.filter { isThisWeek($0) }
        let earlier = filtered.filter { !isThisWeek($0) }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                    .padding(.horizontal, pageMargin)
                if isAvailable {
                    filters
                    PlaceholderReveal(isPlaceholder: filtered.isEmpty && isLoading, alignment: .leading, spacing: 14) {
                        if !filtered.isEmpty {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                if !thisWeek.isEmpty {
                                    releaseSection(
                                        String(
                                            localized: "THIS WEEK", comment: "Grouping new releases by release date."),
                                        releases: thisWeek, isNew: true, firstSlot: 0)
                                }
                                if !earlier.isEmpty {
                                    // With nothing from this week there is one group, which needs no label.
                                    releaseSection(
                                        thisWeek.isEmpty
                                            ? nil
                                            : String(
                                                localized: "EARLIER", comment: "Grouping new releases by release date."),
                                        releases: earlier, isNew: false,
                                        firstSlot: thisWeek.isEmpty ? 0 : thisWeek.count + 1
                                    )
                                    .padding(.top, thisWeek.isEmpty ? 0 : 20)
                                }
                            }
                            .padding(.horizontal, pageMargin)
                            .transition(.opacity)
                        } else if !isLoading, !hasError {
                            ContentUnavailableView(
                                emptyTitle, systemImage: "music.note",
                                description: Text(emptyDescription)
                            )
                            .padding(.top, 24)
                            .revealSlot(0)
                            .transition(.opacity)
                        }
                        if hasError {
                            ForYouSectionMessage(
                                title: releases.isEmpty
                                    ? String(localized: "Couldn't load new releases")
                                    : String(localized: "Couldn't update new releases"),
                                detail: String(localized: "Check your connection and try again."), retry: refresh
                            )
                            .padding(.horizontal, pageMargin)
                            .padding(.top, 12)
                            .revealSlot(0)
                            .transition(.opacity)
                        }
                    } placeholder: {
                        loadingRows
                    }
                    // Filters and refreshes move the releases into place instead of swapping the list at once.
                    .animation(reduceMotion ? nil : SongbirdMotion.list, value: filtered.map(\.id))
                } else {
                    ContentUnavailableView(
                        "New releases aren't available", systemImage: "music.note",
                        description: Text("Your server doesn't offer releases from artists you follow.")
                    )
                    .padding(.top, 24)
                }
            }
            .padding(.top, 2)
            .padding(.bottom, 24)
            .phoneLandscapeReadingWidth()
        }
        .refreshesItself { await refresh() }
        .background(Color(.systemBackground))
        .navigationTitle("New releases")
        .hiddenNavigationTitle()
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            if isAvailable {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: showFollowing) {
                        Text("Following")
                            .font(.body)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Artists you follow")
                }
            }
        }
        .tint(SongbirdColor.accent)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("New releases")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text(followingDescription)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .contentTransition(.numericText(value: Double(followedArtistCount ?? 0)))
                .animation(reduceMotion ? nil : SongbirdMotion.list, value: followedArtistCount)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var followingDescription: String {
        guard let followedArtistCount, followedArtistCount > 0 else {
            return String(localized: "From artists you follow")
        }
        return String(
            AttributedString(localized: "From ^[\(followedArtistCount) artist](inflect: true) you follow").characters)
    }

    private var filters: some View {
        FilterChips(options: ForYouReleaseFilter.allCases, selection: $filter, margin: 20) { $0.title }
    }

    private func releaseSection(_ title: String?, releases: [AllstarrRelease], isNew: Bool, firstSlot: Int) -> some View
    {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 2)
                    .accessibilityAddTraits(.isHeader)
                    .revealSlot(firstSlot)
            }
            let rows = ForEach(Array(releases.enumerated()), id: \.element.id) { index, release in
                ForYouReleaseRow(
                    release: release, isNew: isNew, isLoading: resolvingReleaseID == release.id,
                    open: { open(release) }, play: { play(release) }
                )
                .offlineDimmed(
                    onPhone.map { !$0.holds(album: release.album) } ?? false, opening: AnyHashable(release.album)
                )
                .revealSlot(firstSlot + 1 + index)
                .transition(.opacity)
            }
            if widePage == nil { rows } else { OpeningRows { rows } }
        }
    }

    /// A section heading and some rows, placed like the releases that replace them.
    private var loadingRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("THIS WEEK", comment: "Grouping new releases by release date.")
                .font(.footnote.weight(.semibold))
                .redacted(reason: .placeholder)
                .padding(.bottom, 2)
                .revealSlot(0)
            let rows = ForEach(0..<(widePage == nil ? 4 : 12), id: \.self) { index in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: SongbirdRadius.cover)
                        .fill(Color(.tertiarySystemFill))
                        .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("New release title").font(.headline)
                        Text("Artist · Album · Release date").font(.footnote)
                    }
                    .redacted(reason: .placeholder)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 8)
                .revealSlot(index + 1)
            }
            if widePage == nil { rows } else { OpeningRows { rows } }
        }
        .padding(.horizontal, pageMargin)
        .shimmering()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading new releases")
    }

    private var emptyTitle: String {
        if followedArtistCount == 0 { return String(localized: "Follow your favorite artists") }
        if releases.isEmpty { return String(localized: "You're all caught up") }
        return filter == .albums ? String(localized: "No albums") : String(localized: "No singles or EPs")
    }

    private var emptyDescription: String {
        if followedArtistCount == 0 { return String(localized: "Follow artists to see their new releases here.") }
        if releases.isEmpty { return String(localized: "New music from artists you follow will appear here.") }
        return String(localized: "Try another filter to see more releases.")
    }

    private func isThisWeek(_ release: AllstarrRelease) -> Bool {
        ForYouFormatting.isThisWeek(release, now: now, calendar: calendar, timeZone: timeZone)
    }
}

struct ForYouReleaseRow: View {
    let release: AllstarrRelease
    let isNew: Bool
    let isLoading: Bool
    let open: @MainActor () -> Void
    let play: @MainActor () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 16
    @ScaledMetric(relativeTo: .subheadline) private var playSize: CGFloat = 14

    var body: some View {
        HStack(spacing: 8) {
            Button(action: open) {
                HStack(spacing: 12) {
                    ArtworkImage(url: release.coverURL, cornerRadius: SongbirdRadius.cover, placeholder: .album)
                        .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if isNew {
                                Circle()
                                    .fill(SongbirdColor.accent)
                                    .frame(width: 8, height: 8)
                                    .accessibilityHidden(true)
                            }
                            Text(MediaTitleFormatting.album(release.title))
                                .font(.system(size: titleSize, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                        Text(metadata)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(isLoading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                "\(isNew ? String(localized: "New, ", comment: "Prefix identifying a new release in an accessibility label.") : "")\(MediaTitleFormatting.album(release.title)), \(metadata)"
            )
            .accessibilityValue(isLoading ? String(localized: "Loading") : "")
            .accessibilityHint("Open release")
            // A release is an album like any other the app lists.
            .albumContextMenu(release.album)

            Button(action: play) {
                Group {
                    if isLoading {
                        LoadingDots(size: .small)
                    } else {
                        Image(systemName: "play.fill")
                            .font(.system(size: playSize))
                            .accessibilityHidden(true)
                    }
                }
                .foregroundStyle(SongbirdColor.accent)
                .frame(width: 36, height: 36)
                .background(Color(.secondarySystemBackground), in: .circle)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .disabled(isLoading)
            .accessibilityLabel("Play \(MediaTitleFormatting.album(release.title))")
            .accessibilityValue(isLoading ? String(localized: "Loading") : "")
            .accessibilityHint("Play songs available in your library")
        }
        .padding(.vertical, 8)
        .prefetchExternalAlbum(id: release.albumId)
    }

    private var metadata: String {
        [
            MediaTitleFormatting.artist(release.artist.name), ForYouFormatting.kind(release),
            ForYouFormatting.date(release, locale: locale, timeZone: timeZone),
        ].compactMap { $0 }.joined(separator: " · ")
    }
}

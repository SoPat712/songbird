import DesignSystem
import Foundation
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct DownloadsSettingsView: View {
    @Environment(AccountManager.self) private var accounts
    @State private var downloads = DownloadManager.shared
    @State private var drafts: [UUID: DownloadSettings] = [:]
    @State private var pendingUpdate: Task<Void, Never>?
    /// The server's totals for the listener's library, where it gives them: what the whole of it would take.
    @State private var librarySize: AllstarrLibrarySize?
    @State private var libraryDownload = LibraryDownload.idle

    /// Where "Download Whole Library" stands: its songs are listed from the server first, so the question says how
    /// many there are and about what they take.
    private enum LibraryDownload: Equatable {
        case idle
        case listing
        /// `missing` of the library's songs aren't on this device yet; `bytes` is about what those take.
        case asking(songs: [PlayableTrack], missing: Int, bytes: Int64)
        case empty
        case complete
        case failed
    }

    var body: some View {
        DownloadsSettingsContent(
            quality: setting(\.quality),
            qualities: DownloadQuality.offered(for: accounts.currentCapabilities),
            qualityTitle: { [capabilities = accounts.currentCapabilities] in $0.title(for: capabilities) },
            qualityNote: { [capabilities = accounts.currentCapabilities, librarySize] in
                let bytes = DownloadSizeEstimate.perSong(quality: $0, capabilities: capabilities, library: librarySize)
                return String(localized: "About \(DownloadsSettingsFormatting.bytes(bytes)) a song")
            },
            downloadsSavedSongs: setting(\.automaticallyDownloadSavedSongs),
            allowsCellular: setting(\.allowsCellular),
            collections: downloads.collections,
            storage: downloads.storage,
            queue: DownloadsQueueStatus(downloads),
            hasDownloads: !downloads.items.isEmpty || !downloads.collections.isEmpty,
            libraryNote: libraryNote,
            isListingLibrary: libraryDownload == .listing,
            canDownloadLibrary: accounts.currentAccountId != nil && downloads.accountId == accounts.currentAccountId
                && !downloads.isOffline,
            downloadLibrary: listLibrary,
            retryFailed: { await downloads.retryFailed() },
            remove: { collection in
                if collection.kind == .savedSongs { showsFavoritesOff() }
                Task { await downloads.remove(collection) }
            },
            removeAll: {
                showsFavoritesOff()
                Task { await downloads.removeAll() }
            }
        )
        .alert(libraryQuestion.title, isPresented: asksAboutLibrary, presenting: libraryQuestion) { question in
            if let songs = question.songs {
                Button("Download") {
                    let quality = setting(\.quality).wrappedValue
                    Task { await downloads.download(songs: songs, quality: quality) }
                }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { question in
            Text(question.message)
        }
        .task(id: accounts.currentAccountId) {
            librarySize = nil
            if accounts.currentCapabilities?.supports(.librarySize) == true, let connection = accounts.currentConnection
            {
                let size = try? await AllstarrLibrarySize.read(connection: connection)
                if !Task.isCancelled { librarySize = size }
            }
        }
        .task(id: accounts.currentAccountId) {
            await downloads.activate(
                accountId: accounts.currentAccountId,
                musicConnection: accounts.currentMusicConnection
            )
            guard !Task.isCancelled, let accountId = accounts.currentAccountId,
                downloads.accountId == accountId
            else { return }
            if drafts[accountId] == nil { drafts[accountId] = downloads.settings }
            #if DEBUG
            UITestRouteSession.shared.loaded("settings-downloads")
            #endif
        }
        .refreshable { await downloads.refresh() }
    }

    /// Under "Download Whole Library": how many songs that is and about what they take at the chosen quality, where
    /// the server says; elsewhere the songs are counted when the listener asks.
    private var libraryNote: String {
        let quality = setting(\.quality).wrappedValue
        let capabilities = accounts.currentCapabilities
        guard let librarySize, librarySize.tracks > 0 else {
            return String(localized: "Every song in your library, at \(quality.title(for: capabilities))")
        }
        let bytes = DownloadSizeEstimate.estimate(for: librarySize, quality: quality).bytes
        return String(
            localized:
                "\(Self.songs(librarySize.tracks)) · about \(DownloadsSettingsFormatting.bytes(bytes)) at \(quality.title(for: capabilities))"
        )
    }

    /// "1 song", "2,227 songs". A string made outside a `Text` doesn't get the automatic plural, and showed its
    /// markup instead.
    fileprivate static func songs(_ count: Int) -> String {
        count == 1 ? String(localized: "1 song") : String(localized: "\(count.formatted()) songs")
    }

    private struct LibraryQuestion {
        var title = ""
        var message = ""
        /// The songs to queue on "Download"; nil when there is only something to tell.
        var songs: [PlayableTrack]?
    }

    private var libraryQuestion: LibraryQuestion {
        switch libraryDownload {
        case .idle, .listing:
            return LibraryQuestion()
        case .empty:
            return LibraryQuestion(
                title: String(localized: "Nothing to download"),
                message: String(localized: "Your library has no songs yet.")
            )
        case .complete:
            return LibraryQuestion(
                title: String(localized: "Nothing to download"),
                message: String(localized: "Your whole library is already on this \(ThisDevice.name).")
            )
        case .failed:
            return LibraryQuestion(
                title: String(localized: "Couldn't list your library"),
                message: String(localized: "The server didn't answer. Try again in a moment.")
            )
        case .asking(let songs, let missing, let bytes):
            let quality = setting(\.quality).wrappedValue
            let size = DownloadsSettingsFormatting.bytes(bytes)
            let free = DownloadsSettingsFormatting.bytes(downloads.storage.freeBytes)
            let name = quality.title(for: accounts.currentCapabilities)
            if downloads.storage.freeBytes > 0, bytes > downloads.storage.freeBytes {
                return LibraryQuestion(
                    title: String(localized: "Your library doesn't fit at this quality"),
                    message: String(
                        localized:
                            "\(Self.songs(missing)) need about \(size). This \(ThisDevice.name) has \(free) free. Choose a smaller quality."
                    )
                )
            }
            return LibraryQuestion(
                title: String(localized: "Download \(Self.songs(missing))?"),
                message: String(
                    localized:
                        "About \(size) at \(name). This \(ThisDevice.name) has \(free) free. Songs already downloaded stay as they are."
                ),
                songs: songs
            )
        }
    }

    private var asksAboutLibrary: Binding<Bool> {
        Binding(
            get: {
                switch libraryDownload {
                case .asking, .empty, .complete, .failed: true
                case .idle, .listing: false
                }
            },
            set: { if !$0 { libraryDownload = .idle } }
        )
    }

    /// Lists the library's songs from the server, then asks with their count and about what they take.
    private func listLibrary() {
        guard libraryDownload == .idle else { return }
        libraryDownload = .listing
        let quality = setting(\.quality).wrappedValue
        let capabilities = accounts.currentCapabilities
        Task {
            do {
                let songs = try await downloads.librarySongs()
                // Songs already here take no more room and aren't fetched again.
                let missing = songs.filter { !downloads.isDownloaded($0.id) }
                guard !missing.isEmpty else {
                    libraryDownload = songs.isEmpty ? .empty : .complete
                    return
                }
                let estimate = DownloadSizeEstimate.estimate(
                    for: missing, quality: quality, capabilities: capabilities)
                libraryDownload = .asking(songs: songs, missing: missing.count, bytes: estimate.bytes)
            } catch {
                libraryDownload = .failed
            }
        }
    }

    /// The switch for favorites goes off with them (`DownloadManager.remove`); this page's own copy of the settings
    /// follows, or the next change made here would turn it on again.
    private func showsFavoritesOff() {
        guard let accountId = accounts.currentAccountId else { return }
        drafts[accountId]?.automaticallyDownloadSavedSongs = false
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<DownloadSettings, Value>) -> Binding<Value> {
        Binding(
            get: {
                if let accountId = accounts.currentAccountId, let draft = drafts[accountId] {
                    return draft[keyPath: keyPath]
                }
                let settings =
                    downloads.accountId == accounts.currentAccountId ? downloads.settings : DownloadSettings()
                return settings[keyPath: keyPath]
            },
            set: { value in
                guard let accountId = accounts.currentAccountId, downloads.accountId == accountId else { return }
                var settings = drafts[accountId] ?? downloads.settings
                settings[keyPath: keyPath] = value
                drafts[accountId] = settings
                let previous = pendingUpdate
                pendingUpdate = Task {
                    await previous?.value
                    guard downloads.accountId == accountId else { return }
                    await downloads.update(settings: settings)
                }
            }
        )
    }
}

/// What the download queue is doing: how much is left, what it waits for, and what it gave up on.
struct DownloadsQueueStatus: Equatable {
    var left = 0
    var failed = 0
    var hold: DownloadHold?
    var isOffline = false

    init(left: Int = 0, failed: Int = 0, hold: DownloadHold? = nil, isOffline: Bool = false) {
        self.left = left
        self.failed = failed
        self.hold = hold
        self.isOffline = isOffline
    }

    @MainActor
    init(_ downloads: DownloadManager) {
        for item in downloads.items {
            switch item.state {
            case .queued, .downloading: left += 1
            case .failed: failed += 1
            case .downloaded: break
            }
        }
        hold = downloads.hold
        isOffline = downloads.isOffline
    }

    var isEmpty: Bool { left == 0 && failed == 0 }

    @MainActor var progress: (title: String, detail: String, symbol: String) {
        let songs = DownloadsSettingsView.songs(left)
        let left = String(localized: "\(songs) left", comment: "How many songs are still to be downloaded.")
        if isOffline { return (String(localized: "Paused while offline"), left, "wifi.slash") }
        switch hold {
        case .needsWiFi:
            return (String(localized: "Waiting for Wi-Fi"), left, "wifi")
        case .needsSpace:
            return (
                String(localized: "Not enough space"),
                String(localized: "\(songs) left. They go on when this \(ThisDevice.name) has room."),
                "internaldrive"
            )
        case .needsSignIn:
            return (
                String(localized: "Sign in again"),
                String(localized: "\(songs) left. The server no longer accepts this account's sign-in."),
                "person.crop.circle.badge.exclamationmark"
            )
        case nil:
            return (String(localized: "Downloading"), left, "arrow.down.circle")
        }
    }

    /// The same in one line, for the iPad's sidebar.
    @MainActor var line: String {
        guard hold == nil, !isOffline else { return progress.title }
        return String(localized: "Downloading \(DownloadsSettingsView.songs(left))")
    }
}

/// The queue in a line or two, above the settings: a long download otherwise said nothing about how far it was, why
/// it stood still, or which songs were given up on.
private struct DownloadsQueueCard: View {
    let status: DownloadsQueueStatus
    let retryFailed: @MainActor () async -> Void

    var body: some View {
        SettingsCard {
            if status.left > 0 {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 0) {
                        SettingsRowText(text: status.progress.title)
                        Text(status.progress.detail)
                            .font(.footnote)
                            .foregroundStyle(.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentTransition(.numericText(countsDown: true))
                    }
                    Spacer(minLength: 0)
                    Image(systemName: status.progress.symbol)
                        .font(.title3)
                        .foregroundStyle(.secondaryText)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
            if status.left > 0, status.failed > 0 { SettingsDivider() }
            if status.failed > 0 {
                HStack(spacing: 12) {
                    SettingsRowText(
                        text: String(
                            localized: "\(DownloadsSettingsView.songs(status.failed)) couldn't be downloaded"))
                    Spacer(minLength: 0)
                    TryAgainButton(spokenLabel: String(localized: "Try downloading them again"), retry: retryFailed)
                        .font(.subheadline.weight(.semibold))
                        // A row's other taps would otherwise reach the button too.
                        .buttonStyle(.borderless)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            }
        }
    }
}

private struct DownloadsSettingsContent: View {
    @Binding var quality: DownloadQuality
    /// The qualities this account's server can be asked for.
    let qualities: [DownloadQuality]
    /// Each quality's name on this account's server, which says the bitrate that server makes it at.
    let qualityTitle: (DownloadQuality) -> String
    /// About what a song takes at each quality, under its name in the list.
    let qualityNote: (DownloadQuality) -> String
    @Binding var downloadsSavedSongs: Bool
    @Binding var allowsCellular: Bool
    let collections: [DownloadCollection]
    let storage: DownloadStorage
    let queue: DownloadsQueueStatus
    let hasDownloads: Bool
    /// What "Download Whole Library" would bring, in a line.
    let libraryNote: String
    /// The library's songs are being listed from the server.
    let isListingLibrary: Bool
    let canDownloadLibrary: Bool
    let downloadLibrary: () -> Void
    let retryFailed: @MainActor () async -> Void
    let remove: (DownloadCollection) -> Void
    let removeAll: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        List {
            BrowseContentTitle(title: String(localized: "Downloads"))
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 18, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            StorageBarCard(
                headline: String(
                    localized: "\(DownloadsSettingsFormatting.bytes(storage.totalBytes)) on this \(ThisDevice.name)"),
                segments: [
                    StorageBarCard.Segment(
                        title: String(localized: "Songbird"), bytes: storage.totalBytes, color: SongbirdColor.accent)
                ],
                freeBytes: storage.freeBytes, capacityBytes: storage.capacityBytes
            )
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: otherAccountsBytes > 0 ? 6 : 18, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            if otherAccountsBytes > 0 {
                Text("\(DownloadsSettingsFormatting.bytes(otherAccountsBytes)) belong to your other accounts.")
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .listRowInsets(EdgeInsets(top: 0, leading: 32, bottom: 18, trailing: 32))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if !queue.isEmpty {
                DownloadsQueueCard(status: queue, retryFailed: retryFailed)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 18, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            preferences
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 18, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            Text(ThisDevice.onThis)
                .font(.subheadline.bold())
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
                .listRowInsets(EdgeInsets(top: 0, leading: 32, bottom: 6, trailing: 32))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            if collections.isEmpty {
                Text("No downloads yet")
                    .font(.subheadline)
                    .foregroundStyle(.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                    .padding(.horizontal, 14)
                    .settingsSurface()
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(Array(collections.enumerated()), id: \.element.id) { index, collection in
                    DownloadsCollectionRow(collection: collection)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .frame(minHeight: 58)
                        .overlay(alignment: .bottom) {
                            if index < collections.count - 1 { SettingsDivider() }
                        }
                        .modifier(
                            DownloadsCollectionSurface(
                                isFirst: index == 0, isLast: index == collections.count - 1
                            )
                        )
                        // A long swipe only shows the button: the songs of a playlist or of the favorites can't be
                        // fetched again until the server is in reach.
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                remove(collection)
                            } label: {
                                Label("Remove", systemImage: "trash")
                            }
                            .accessibilityLabel("Remove the download of \(collection.displayTitle)")
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }

            // It asks first, since it removes every download. With nothing downloaded it is left out: a dimmed red
            // row reads as broken.
            if hasDownloads {
                SettingsCard {
                    SettingsDestructiveRow(
                        title: String(localized: "Remove All Downloads"),
                        question: String(localized: "Remove all downloads?"),
                        message: downloadsSavedSongs
                            ? String(
                                localized:
                                    "Your library on the server isn't affected. New favorites are no longer downloaded by themselves."
                            )
                            : String(localized: "Your library on the server isn't affected."),
                        isDisabled: false, action: { removeAll() }
                    )
                }
                .listRowInsets(EdgeInsets(top: 18, leading: 16, bottom: 20, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        // Removed downloads leave the list, and new ones join it, instead of popping.
        .animation(reduceMotion ? nil : SongbirdMotion.list, value: collections.map(\.id))
        .animation(reduceMotion ? nil : SongbirdMotion.list, value: queue)
        .listRowSpacing(0)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollContentBackground(.hidden)
        .phoneLandscapeReadingWidth()
        .padReadingWidth()
        .settingsTheme()
        .navigationTitle("Downloads")
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    /// What the other accounts' downloads take: the bar and Settings count them, and this list doesn't show them.
    private var otherAccountsBytes: Int64 { max(0, storage.totalBytes - storage.accountBytes) }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsCard {
                let layout =
                    dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    SettingsRowText(text: String(localized: "Download quality"))
                        .accessibilityHidden(true)
                    if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    Menu {
                        // Checked rows with a second line: a menu shows one under a toggle's name, not under a
                        // picker's choice.
                        ForEach(qualities, id: \.self) { choice in
                            Toggle(isOn: Binding(get: { quality == choice }, set: { if $0 { quality = choice } })) {
                                Text(qualityTitle(choice))
                                Text(qualityNote(choice))
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(qualityTitle(quality))
                                .foregroundStyle(.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.white.dimmed(0.35))
                                .accessibilityHidden(true)
                        }
                    }
                    .font(.subheadline)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Download quality")
                    .accessibilityValue(qualityTitle(quality))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .frame(minHeight: 46)

                SettingsDivider()

                Toggle(isOn: $downloadsSavedSongs) {
                    VStack(alignment: .leading, spacing: 0) {
                        SettingsRowText(text: String(localized: "Download favorites"))
                        Text("Every song you favorite lands on this \(ThisDevice.name)")
                            .font(.footnote)
                            .foregroundStyle(.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(minHeight: 60)
                .accessibilityLabel("Download favorites")
                .accessibilityHint("Every song you favorite lands on this \(ThisDevice.name)")

                SettingsDivider()

                Toggle(isOn: $allowsCellular) {
                    SettingsRowText(text: ThisDevice.downloadsOverCellular)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .frame(minHeight: 46)
                .accessibilityLabel(ThisDevice.downloadsOverCellular)
            }

            SettingsCard {
                Button(action: downloadLibrary) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 0) {
                            SettingsRowText(text: String(localized: "Download Whole Library"))
                            Text(libraryNote)
                                .font(.footnote)
                                .foregroundStyle(.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        if isListingLibrary {
                            LoadingDots(size: .small)
                                .accessibilityLabel("Listing your songs")
                        } else {
                            Image(systemName: "arrow.down.circle")
                                .font(.title3)
                                .foregroundStyle(SongbirdColor.accent)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!canDownloadLibrary || isListingLibrary)
                .accessibilityLabel("Download Whole Library")
                .accessibilityHint(libraryNote)
            }
            .padding(.top, 12)
        }
    }
}

private struct DownloadsCollectionSurface: ViewModifier {
    let isFirst: Bool
    let isLast: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.allstarrSheetPalette) private var palette

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: isFirst ? SongbirdRadius.card : 0,
            bottomLeadingRadius: isLast ? SongbirdRadius.card : 0,
            bottomTrailingRadius: isLast ? SongbirdRadius.card : 0,
            topTrailingRadius: isFirst ? SongbirdRadius.card : 0
        )
    }

    func body(content: Content) -> some View {
        content
            .background {
                shape
                    .fill(reduceTransparency ? palette.background : Color.white.opacity(0.07))
                    .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.5) }
            }
            .clipShape(shape)
    }
}

private struct DownloadsCollectionRow: View {
    let collection: DownloadCollection
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var sizeFont: CGFloat = 14

    var body: some View {
        HStack(spacing: 12) {
            artwork
                .frame(width: 40, height: 40)
                .clipShape(.rect(cornerRadius: SongbirdRadius.coverRow))
                .accessibilityHidden(true)

            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                VStack(alignment: .leading, spacing: 0) {
                    Text(collection.displayTitle)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(DownloadsSettingsFormatting.bytes(collection.bytes))
                    .font(.system(size: sizeFont))
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(collection.displayTitle)
        .accessibilityValue("\(subtitle), \(DownloadsSettingsFormatting.bytes(collection.bytes))")
    }

    private var subtitle: String {
        switch collection.kind {
        case .album:
            let prefix = "Album · "
            if collection.subtitle.hasPrefix(prefix) {
                return prefix + MediaTitleFormatting.artist(String(collection.subtitle.dropFirst(prefix.count)))
            }
            return MediaTitleFormatting.artist(collection.subtitle)
        case .songs:
            return MediaTitleFormatting.artist(collection.subtitle)
        // Counted here: the stored line has no singular and can't be translated.
        case .playlist where !collection.itemIds.isEmpty:
            let songs = String(
                AttributedString(localized: "^[\(collection.itemIds.count) song](inflect: true)").characters)
            return String(localized: "Playlist · \(songs)")
        case .playlist, .savedSongs: break
        }
        if !collection.subtitle.isEmpty { return collection.subtitle }
        return String(AttributedString(localized: "^[\(collection.tracks.count) song](inflect: true)").characters)
    }

    @ViewBuilder
    private var artwork: some View {
        if collection.kind == .savedSongs {
            let urls = Array(MixPresentation.albumCovers(collection.tracks).prefix(4))
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(0..<2) { row in
                    GridRow {
                        ForEach(0..<2) { column in
                            let index = row * 2 + column
                            ArtworkImage(url: index < urls.count ? urls[index] : nil, cornerRadius: 0)
                                .frame(width: 20, height: 20)
                        }
                    }
                }
            }
        } else {
            ArtworkImage(
                url: collection.artworkURL, cornerRadius: SongbirdRadius.coverRow,
                placeholder: collection.kind == .album ? .album : .music)
        }
    }
}

extension DownloadCollection {
    fileprivate var displayTitle: String {
        switch kind {
        case .album: MediaTitleFormatting.album(title)
        case .songs: MediaTitleFormatting.song(title)
        case .playlist: title
        // The stored title is the engine's own name for the list, not the one shown elsewhere.
        case .savedSongs: String(localized: "Favorites")
        }
    }
}

@MainActor
private enum DownloadsSettingsPreview {
    static var storage: DownloadStorage {
        var storage = DownloadStorage()
        storage.accountBytes = 12_400_000_000
        storage.totalBytes = 12_400_000_000
        storage.freeBytes = 86_000_000_000
        storage.capacityBytes = 128_000_000_000
        return storage
    }

    static var collections: [DownloadCollection] {
        [
            DownloadCollection(
                itemId: "saved", kind: .savedSongs, title: "Favorites", subtitle: "1,284 songs",
                artworkURL: nil, tracks: [], bytes: 9_800_000_000
            ),
            DownloadCollection(
                itemId: "paper-moons", kind: .album, title: "Paper Moons", subtitle: "Album · Juno Reyes",
                artworkURL: nil, tracks: [], bytes: 412_000_000
            ),
            DownloadCollection(
                itemId: "night-drives", kind: .playlist, title: "Night Drives", subtitle: "Playlist · 32 songs",
                artworkURL: nil, tracks: [], bytes: 1_100_000_000
            ),
        ]
    }

    static var content: some View { content(queue: DownloadsQueueStatus()) }

    static func content(queue: DownloadsQueueStatus) -> some View {
        DownloadsSettingsContent(
            quality: .constant(.original),
            qualities: DownloadQuality.allCases,
            qualityTitle: \.title,
            qualityNote: {
                "About \(DownloadsSettingsFormatting.bytes(DownloadSizeEstimate.perSong(quality: $0, capabilities: nil))) a song"
            },
            downloadsSavedSongs: .constant(true),
            allowsCellular: .constant(false),
            collections: collections,
            storage: storage,
            queue: queue,
            hasDownloads: true,
            libraryNote: "1,472 songs · about 3.5 GB at Small · 96 kbps",
            isListingLibrary: false,
            canDownloadLibrary: true,
            downloadLibrary: {},
            retryFailed: {},
            remove: { _ in },
            removeAll: {}
        )
    }
}

#if DEBUG
/// `fixture-downloads`, and `fixture-downloads:full` with no room left: the page without an account.
struct DownloadsFixtureScreen: View {
    let query: String

    var body: some View {
        NavigationStack {
            if query == "full" {
                DownloadsSettingsPreview.content(
                    queue: DownloadsQueueStatus(left: 212, failed: 3, hold: .needsSpace))
            } else if query == "signin" {
                DownloadsSettingsPreview.content(queue: DownloadsQueueStatus(left: 12, hold: .needsSignIn))
            } else {
                DownloadsSettingsPreview.content
            }
        }
    }
}
#endif

#Preview("Downloads") {
    NavigationStack { DownloadsSettingsPreview.content }
}

#Preview("Downloads, no room left") {
    NavigationStack {
        DownloadsSettingsPreview.content(queue: DownloadsQueueStatus(left: 212, failed: 3, hold: .needsSpace))
    }
}

#Preview("Accessible downloads") {
    NavigationStack { DownloadsSettingsPreview.content }
        .environment(\.dynamicTypeSize, .accessibility3)
}

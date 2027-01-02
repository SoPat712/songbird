import DesignSystem
import PlaybackEngine
import Player
import SafariServices
import ServerKit
import SongbirdModels
import SwiftUI

/// The avatar's full-height sheet: the account once, then Settings.
struct YouSheet: View {
    @Environment(AccountManager.self) private var accounts
    @Environment(SignOutPresentation.self) private var signOut
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var signOut = signOut
        NavigationStack {
            SettingsView { dismiss() }
                .sheetCloseBar { dismiss() }
        }
        // One song-colored background for the whole sheet, so pushing a page keeps its motion.
        .settingsSheetTheme()
        .additionNoticeInSheet()
        .modifier(SignOutFailureAlert(failedAccount: $signOut.failedAccount, isEnabled: true))
        .padSheetShape(.wide)
        .onAppear {
            signOut.isShowingAccounts = true
            if signOut.failedAccount == nil {
                signOut.failedAccount = accounts.accounts.first { accounts.signOutFailures[$0.id] != nil }
            }
        }
        .onDisappear { signOut.isShowingAccounts = false }
    }
}

struct SettingsView: View {
    let close: @MainActor () -> Void
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(LyricsSweepTuning.lineTimedKey) private var sweepsLineTimed = false
    @State private var downloads = DownloadManager.shared
    @State private var shownReachability = ServerReachability.unknown
    @State private var offlineModeDraft: Bool?
    @State private var pendingOfflineUpdate: Task<Void, Never>?
    @State private var musicLibraries: [MusicLibrary]?
    @State private var cacheBytes: Int64?
    #if DEBUG
    @State private var debugShowsDestination = false
    #endif

    var body: some View {
        let isAllstarr = accounts.currentCapabilities != nil || accounts.currentAccount?.isAllstarr == true
        let followingSource = ForYouSourceID(
            accountID: accounts.currentAccountId, connection: accounts.currentConnection,
            capabilities: accounts.currentCapabilities
        )
        SettingsContent(
            account: accounts.currentAccount,
            accountImageURL: accounts.currentAccountId.flatMap { accounts.userImageURL(for: $0, size: 192) },
            musicLibraries: musicLibraries,
            supportsMusicFolders: accounts.musicFeatures.showsMusicFolders,
            supportsLyrics: accounts.musicFeatures.showsLyrics,
            usesLrclib: accounts.canUseLrclib
                ? Binding {
                    LrclibLyrics.shared.isOn
                } set: {
                    LrclibLyrics.shared.switchOn($0)
                } : nil,
            supportsSimilarTracks: accounts.musicFeatures.showsRadio,
            hasHiddenPlaylists: !accounts.hiddenPlaylists.playlists(for: accounts.currentAccountId).isEmpty,
            homeSource: HomeSourceID(
                accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection,
                capabilities: accounts.currentCapabilities, musicCapabilities: accounts.currentMusicCapabilities),
            canChangeOfflineMode: downloads.accountId != nil && downloads.accountId == accounts.currentAccountId,
            isAllstarrConnected: isAllstarr,
            status: AccountConnectionStatus(
                offlineMode: offlineMode.wrappedValue,
                reachability: downloads.accountId == accounts.currentAccountId ? shownReachability : .unknown
            ),
            sections: YouSheetSections(
                isAllstarr: isAllstarr, supportsReleases: followingSource.supportsReleases,
                supportsLibraryAdditions: accounts.currentCapabilities?.supports(.libraryAdditions) == true,
                supportsStats: followingSource.supportsStats, supportsTaste: followingSource.supportsTaste
            ),
            dashboard: accounts.currentConnection.flatMap {
                AllstarrDashboard(connection: $0, capabilities: accounts.currentCapabilities)
            },
            preferences: accounts.currentConnection.flatMap {
                AllstarrPreferencesClient(connection: $0, capabilities: accounts.currentCapabilities)
            },
            historyImports: accounts.currentConnection.flatMap {
                AllstarrHistoryImports(connection: $0, capabilities: accounts.currentCapabilities)
            },
            showsListeningHistory: followingSource.home.supportsHistory,
            libraryRequestsValue: libraryRequestsValue,
            quality: player.qualitySettings.onWiFi,
            loudnessValue: {
                switch player.playbackSettings.normalization {
                case .off: String(localized: "Off", comment: "Volume normalization disabled.")
                case .track: String(localized: "By song")
                case .album: String(localized: "By album")
                }
            }(),
            crossfadeValue: SettingsFormatting.crossfade(player.playbackSettings.crossfadeSeconds),
            preset: player.equalizerState.isEnabled ? player.equalizerState.curve.preset : nil,
            downloadBytes: downloads.storage.totalBytes,
            cacheBytes: cacheBytes,
            offlineMode: offlineMode,
            isAutoplayOn: Binding(
                get: { player.queue.isAutoplayOn },
                set: { player.setAutoplay($0) }
            ),
            opensInLyrics: Binding(
                get: { player.opensNowPlayingInLyrics },
                set: { player.update(opensNowPlayingInLyrics: $0) }
            ),
            sweepsLineTimed: $sweepsLineTimed,
            close: close
        )
        // Measured again on coming back from Storage, where the cache may have been cleared.
        .onAppear {
            Task {
                let usage = await StorageUsage.measure()
                withAnimation(.smooth) { cacheBytes = usage.cacheBytes + usage.keptBytes }
            }
        }
        .onChange(of: downloads.reachability.phase, initial: true) { _, phase in
            shownReachability = AccountConnectionStatus.shownReachability(phase, previous: shownReachability)
        }
        .onChange(of: accounts.currentAccountId) {
            offlineModeDraft = nil
            musicLibraries = nil
        }
        .task(id: accounts.currentAccountId) {
            if let id = accounts.currentAccountId { await accounts.loadUserImage(for: id) }
        }
        .task(id: accounts.currentLibrarySource) {
            await loadMusicLibraries()
        }
        .task(id: accounts.currentAccountId) {
            player.observeScrobbling(accounts: accounts)
            await downloads.activate(
                accountId: accounts.currentAccountId,
                musicConnection: accounts.currentMusicConnection
            )
            // The launch check may have finished before the download manager started its own.
            if let id = accounts.currentAccountId, downloads.reachability.phase == .unknown {
                downloads.useReachability(accounts.currentReachability, accountId: id)
            }
            #if DEBUG
            UITestRouteSession.shared.loaded("you")
            #endif
        }
        #if DEBUG
        .navigationDestination(isPresented: $debugShowsDestination) {
            switch UITestSupport.route?.name {
            case "accounts": AccountsView(close: close)
            case "settings-server": AccountServerView().debugRouteLoaded("settings-server")
            // `settings-playback:mini` opens the Mini player page, `:tuning` the test-build tuning.
            case "settings-playback":
                PlaybackSettingsView(
                    page: UITestSupport.route?.query == "mini"
                        ? .miniPlayer
                        : UITestSupport.route?.query == "tuning" ? .testTuning : .quality
                )
                .debugRouteLoaded("settings-playback")
            case "settings-eq": EqualizerView().debugRouteLoaded("settings-eq")
            case "settings-swipes": SongSwipeSettingsView().debugRouteLoaded("settings-swipes")
            case "settings-downloads": DownloadsSettingsView()
            case "settings-storage": StorageSettingsView()
            case "settings-scrobbling": ScrobblingView()
            case "settings-library-requests": LibraryRequestsView()
            default: EmptyView()
            }
        }
        .task {
            guard let name = UITestSupport.route?.name, name == "accounts" || name.hasPrefix("settings-") else {
                return
            }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            debugShowsDestination = true
        }
        #endif
    }

    /// How many adds and requests are still on their way, for the Library requests row; empty when none are or
    /// the list hasn't loaded.
    private var libraryRequestsValue: String {
        let open = factsStore?.libraryAdditions?.filter(\.isOpen).count ?? 0
        return open > 0
            ? String(localized: "\(open) in progress", comment: "Library adds and requests still on their way.") : ""
    }

    /// Lists the server's music libraries for the Library row, which shows only when there's a choice.
    private func loadMusicLibraries() async {
        guard accounts.musicFeatures.showsMusicFolders else {
            musicLibraries = nil
            return
        }
        guard let accountId = accounts.currentAccountId, let connection = accounts.currentMusicConnection,
            let libraries = try? await connection.musicLibrary.musicLibraries(),
            !Task.isCancelled, accounts.currentAccountId == accountId
        else { return }
        // The Library row may join the card now, so it eases in rather than popping.
        withAnimation(reduceMotion ? nil : .smooth) { musicLibraries = libraries }
        _ = await accounts.reconcileMusicLibraries(with: libraries, for: accountId)
    }

    /// Offline mode lives only here; the draft holds the switch still while it saves.
    private var offlineMode: Binding<Bool> {
        Binding(
            get: {
                offlineModeDraft ?? (downloads.accountId == accounts.currentAccountId && downloads.settings.offlineMode)
            },
            set: { value in
                guard let accountId = accounts.currentAccountId, downloads.accountId == accountId else { return }
                offlineModeDraft = value
                let previous = pendingOfflineUpdate
                pendingOfflineUpdate = Task {
                    await previous?.value
                    guard downloads.accountId == accountId else { return }
                    var settings = downloads.settings
                    settings.offlineMode = value
                    await downloads.update(settings: settings)
                    // Saved now, so the switch follows the stored setting again.
                    if offlineModeDraft == value { offlineModeDraft = nil }
                }
                if !value { showChecking() }
            }
        )
    }

    /// Out of Offline mode the server is looked for, and what was last known of it says nothing: opened in Offline
    /// mode, the app never reached it. A server that is there answers well within these seconds.
    private func showChecking() {
        shownReachability = .checking
        Task {
            try? await Task.sleep(for: .seconds(6))
            if shownReachability == .checking { shownReachability = downloads.reachability.phase }
        }
    }
}

private struct SettingsContent: View {
    let account: Account?
    var accountImageURL: URL? = nil
    var musicLibraries: [MusicLibrary]? = nil
    var supportsMusicFolders = true
    var supportsLyrics = true
    /// Nil with allstarr, which looks for lyrics by itself.
    var usesLrclib: Binding<Bool>? = nil
    var supportsSimilarTracks = true
    var hasHiddenPlaylists = false
    /// What the account's Home can show.
    var homeSource: HomeSourceID? = nil
    /// False until this account's downloads are set up, when the Offline mode switch couldn't save.
    var canChangeOfflineMode = true
    let isAllstarrConnected: Bool
    let status: AccountConnectionStatus
    let sections: YouSheetSections
    /// allstarr's web dashboard, when it advertises one.
    var dashboard: AllstarrDashboard? = nil
    /// The listener's allstarr preferences, when the server offers them.
    var preferences: AllstarrPreferencesClient? = nil
    /// Listening history imports, when allstarr advertises them.
    var historyImports: AllstarrHistoryImports? = nil
    /// History remains available even when the server does not share aggregate stats.
    var showsListeningHistory = false
    /// The Library requests row's value: how many are still on their way.
    var libraryRequestsValue = ""
    let quality: StreamingQuality
    var loudnessValue = ""
    var crossfadeValue = ""
    /// Nil while the equalizer is off.
    let preset: EqualizerSettings.Preset?
    let downloadBytes: Int64
    /// The song cache, covers and saved screens; nil until measured.
    var cacheBytes: Int64? = nil
    @Binding var offlineMode: Bool
    @Binding var isAutoplayOn: Bool
    @Binding var opensInLyrics: Bool
    @Binding var sweepsLineTimed: Bool
    let close: @MainActor () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPadDevice) private var isPadDevice
    @AppStorage(NowPlayingBeatLevels.settingKey) private var colorsMoveWithMusic = true
    @AppStorage(LyricsUpNextCard.settingKey) private var showsUpNextOverLyrics = true
    @AppStorage(LyricsCardSetting.isOnKey) private var lyricsOnLockScreen = false
    @AppStorage(LyricsCardSetting.onlyInCarKey) private var lyricsOnlyInCar = false
    /// The same switch as the translate button on the lyrics.
    @AppStorage("lyricsShowsTranslations") private var translatesLyrics = false
    /// An iPad's sheet has room for two columns, each as wide as this page is on a phone. It starts with them, so the
    /// page doesn't rearrange itself while the sheet opens.
    @State private var hasTwoColumns = ThisDevice.isPad
    /// The size a pinch on the lyrics sets, too.
    @State private var lyricsSize = NowPlayingSidewaysSettings.saved(isPad: ThisDevice.isPad).layout.lyricsSize

    // Every row pushes with a closure link: value links never reached their destination in this sheet's stack.
    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                BrowseContentTitle(title: String(localized: "Settings"))
                // Grouped by what a setting changes. Your listening, Your taste and Following are
                // pages about the listener, not settings, and live in the For You tab.
                if hasTwoColumns, !dynamicTypeSize.isAccessibilitySize {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(spacing: 18) {
                            accountAndSound
                            streamingWhenOffered
                        }
                        VStack(spacing: 18) {
                            nowPlaying
                            deviceAndServer
                        }
                    }
                } else {
                    accountAndSound
                    nowPlaying
                    streamingWhenOffered
                    deviceAndServer
                }
            }
            .settingsColumnsFit($hasTwoColumns)
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
        }
        .phoneLandscapeReadingWidth()
        .settingsTheme()
        .navigationTitle("Settings")
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    @ViewBuilder private var accountAndSound: some View {
        if let account { accountCard(account) }
        quickCard
        sound
        playback
    }

    @ViewBuilder private var streamingWhenOffered: some View {
        if sections.showsYourMusic, showsStreaming { streaming }
    }

    @ViewBuilder private var deviceAndServer: some View {
        onThisDevice
            .modifier(KaraokeSettingsSection())
        if let dashboard {
            AllstarrDashboardSection(
                dashboard: dashboard, historyImports: historyImports, showsListening: showsListeningRow
            )
        } else if let historyImports {
            SettingsSection(title: "allstarr") {
                ListeningImportsSettingsRow(client: historyImports)
                if showsListeningRow {
                    SettingsDivider()
                    ListeningSettingsRow()
                }
            }
        }
        aboutSongbird
    }

    private var aboutSongbird: some View {
        SettingsSection(title: String(localized: "Songbird")) {
            NavigationLink {
                SourceLicensesView()
            } label: {
                SettingsValueRow(
                    title: String(localized: "Source code & licenses"), value: "", showsDisclosure: true,
                    symbol: "chevron.left.forwardslash.chevron.right"
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Source code & licenses")
            SettingsDivider()
            NavigationLink {
                TipJarView()
            } label: {
                SettingsValueRow(
                    title: String(localized: "Tip jar"), value: "", showsDisclosure: true, symbol: "heart")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Tip jar")
            SettingsDivider()
            webRow(
                String(localized: "Support"), symbol: "questionmark.circle",
                address: "https://projects.joshpatra.me/songbird/support/")
            SettingsDivider()
            webRow(
                String(localized: "Report a Bug"), value: String(localized: "GitHub Issues"),
                symbol: "ladybug", address: "https://github.com/SoPat712/songbird/issues")
            SettingsDivider()
            webRow(
                String(localized: "Privacy policy"), symbol: "hand.raised",
                address: "https://projects.joshpatra.me/songbird/privacy/")
            SettingsDivider()
            SettingsValueRow(title: String(localized: "Version"), value: Self.version, symbol: "info.circle")
                .accessibilityElement(children: .combine)
        }
    }

    /// A row that opens a page of Songbird's site or project in the browser.
    @ViewBuilder
    private func webRow(_ title: String, value: String = "", symbol: String, address: String) -> some View {
        if let url = URL(string: address) {
            Link(destination: url) {
                SettingsValueRow(title: title, value: value, showsDisclosure: true, symbol: symbol)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(value)
            .accessibilityHint("Opens in your browser.")
        }
    }

    /// "1.0.0 (12)": the version and build a bug report needs.
    private static var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        guard let build = info?["CFBundleVersion"] as? String else { return version }
        return "\(version) (\(build))"
    }

    private var quickCard: some View {
        SettingsCard {
            Toggle(isOn: $offlineMode) {
                HStack(spacing: 12) {
                    SettingsSymbol(name: "wifi.slash")
                    SettingsRowText(text: String(localized: "Offline mode"))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 46)
            // Until this account's downloads are set up the switch can't save, and a tap was ignored.
            .disabled(!canChangeOfflineMode)
            .accessibilityLabel("Offline mode")
            SettingsDivider()
            LowDataSettingsRows()
            if showsMusicLibrary {
                let library = MusicLibraryChoices.name(account?.musicLibraries ?? [])
                SettingsDivider()
                NavigationLink {
                    MusicLibrarySettingsView(libraries: musicLibraries ?? [])
                } label: {
                    SettingsValueRow(
                        title: String(localized: "Library"), value: library, showsDisclosure: true,
                        symbol: "books.vertical"
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Library")
                .accessibilityValue(library)
            }
            if let homeSource {
                SettingsDivider()
                NavigationLink {
                    HomeEditor(
                        available: homeSource.visibleSections, accountID: homeSource.accountID,
                        rowFill: .white.opacity(0.07)
                    )
                    .settingsTheme()
                } label: {
                    SettingsValueRow(
                        title: String(localized: "Edit Home"), value: "", showsDisclosure: true, symbol: "house")
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// The choice shows only when the server shares more than one music library, or some are chosen. The page
    /// also lists hidden playlists, so it shows while there are some.
    private var showsMusicLibrary: Bool {
        (supportsMusicFolders && ((musicLibraries?.count ?? 0) > 1 || account?.musicLibraries.isEmpty == false))
            || hasHiddenPlaylists
    }

    private func pageRow(
        _ title: String, value: String, symbol: String, page: PlaybackSettingsPage
    ) -> some View {
        NavigationLink {
            PlaybackSettingsView(page: page)
        } label: {
            SettingsValueRow(title: title, value: value, showsDisclosure: true, symbol: symbol)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    private var sound: some View {
        SettingsSection(title: String(localized: "Sound")) {
            pageRow(
                String(localized: "Streaming quality"), value: SettingsFormatting.qualityName(quality),
                symbol: "waveform", page: .quality
            )
            SettingsDivider()
            pageRow(String(localized: "Loudness"), value: loudnessValue, symbol: "speaker.wave.2", page: .loudness)
            SettingsDivider()
            NavigationLink {
                EqualizerView()
            } label: {
                SettingsValueRow(
                    title: String(localized: "Equalizer"),
                    value: equalizerValue,
                    showsDisclosure: true,
                    symbol: "slider.vertical.3"
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Equalizer")
            .accessibilityValue(equalizerValue)
        }
    }

    private var equalizerValue: String {
        preset.map(SettingsFormatting.presetName) ?? String(localized: "Off", comment: "Equalizer turned off.")
    }

    private var playback: some View {
        SettingsSection(title: String(localized: "Playback")) {
            pageRow(
                String(localized: "Crossfade"), value: crossfadeValue, symbol: "arrow.left.arrow.right",
                page: .betweenSongs)
            SettingsDivider()
            NavigationLink {
                SongSwipeSettingsView()
            } label: {
                SettingsValueRow(
                    title: SongSwipeSettingsView.title, value: "", showsDisclosure: true, symbol: "hand.draw"
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(SongSwipeSettingsView.title)
            if supportsSimilarTracks {
                SettingsDivider()
                settingsToggle(String(localized: "Autoplay similar songs"), symbol: "infinity", isOn: $isAutoplayOn)
            }
            SettingsDivider()
            SiriSettingsRow()
            SettingsDivider()
            if sections.showsScrobblingInPlayback {
                NavigationLink {
                    ScrobblingView()
                } label: {
                    SettingsValueRow(
                        title: String(localized: "Scrobbling"), value: "", showsDisclosure: true,
                        symbol: "waveform.path"
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Scrobbling")
            } else {
                // allstarr scrobbles on the server, so there's nothing to connect in the app.
                SettingsValueRow(
                    title: String(localized: "Scrobbling"), value: "allstarr",
                    symbol: "waveform.path"
                )
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var nowPlaying: some View {
        SettingsSection(
            title: supportsLyrics || usesLrclib != nil
                ? String(localized: "Now Playing & lyrics") : String(localized: "Now Playing")
        ) {
            if supportsLyrics {
                settingsToggle(
                    String(localized: "Open Now Playing in lyrics"), symbol: "quote.bubble", isOn: $opensInLyrics)
                SettingsDivider()
                // On every server with lyrics: lines are translated on the phone where the server has no translation,
                // and the lyrics' Translate button, which changes the same setting, shows on every server.
                settingsToggle(String(localized: "Translate lyrics"), symbol: "translate", isOn: $translatesLyrics)
                    .accessibilityHint(
                        "Shows a translation under lyrics in another language."
                    )
                SettingsDivider()
                if isPadDevice {
                    lyricsSizeRow
                    SettingsDivider()
                }
                settingsToggle(
                    String(localized: "Up next card with Skip"), symbol: "list.bullet", isOn: $showsUpNextOverLyrics
                )
                .accessibilityHint("Shows the next song over the lyrics near the end of this one.")
                SettingsDivider()
            }
            settingsToggle(
                String(localized: "Colors move with the music"), symbol: "sparkles", isOn: $colorsMoveWithMusic
            )
            .accessibilityHint("They stay still while Reduce Motion is on.")
            if supportsLyrics {
                SettingsDivider()
                lyricsCardRow
            }
            SettingsDivider()
            pageRow(
                String(localized: "Mini player"), value: "", symbol: "rectangle.bottomthird.inset.filled",
                page: .miniPlayer)
            #if DEBUG
            SettingsDivider()
            pageRow(String(localized: "Test tuning"), value: "", symbol: "slider.horizontal.3", page: .testTuning)
            #endif
            if supportsLyrics {
                SettingsDivider()
                settingsToggle(
                    String(localized: "Sweep line-timed lyrics"),
                    symbol: "highlighter", isOn: $sweepsLineTimed
                )
                .accessibilityHint("Fills each line in as it plays.")
            }
            // Also on a server without lyrics of its own, where this is the only way to any.
            if let usesLrclib {
                SettingsDivider()
                lrclibRow(usesLrclib)
            }
        }
    }

    private func lrclibRow(_ isOn: Binding<Bool>) -> some View {
        let title = String(localized: "Lyrics from LRCLIB")
        let explanation = String(
            localized: "Sends lrclib.net the title, artist, album and length of songs without timed lyrics.")
        return Toggle(isOn: isOn) {
            HStack(spacing: 12) {
                SettingsSymbol(name: "text.magnifyingglass")
                VStack(alignment: .leading, spacing: 0) {
                    SettingsRowText(text: title)
                    Text(explanation)
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 46)
        .accessibilityLabel(title)
        .accessibilityHint(explanation)
    }

    /// An iPad has no CarPlay, so a switch says it all there.
    @ViewBuilder private var lyricsCardRow: some View {
        let title = String(localized: "Lyrics on the Lock Screen")
        let setting = Binding {
            LyricsCardSetting(isOn: lyricsOnLockScreen, onlyInCar: lyricsOnlyInCar)
        } set: { chosen in
            lyricsOnLockScreen = chosen.isOn
            lyricsOnlyInCar = chosen.onlyInCar
            LyricsActivityBridge.current?.settingChanged()
        }
        if isPadDevice {
            settingsToggle(
                title, symbol: "lock.fill",
                isOn: Binding {
                    setting.wrappedValue.isOn
                } set: {
                    setting.wrappedValue = $0 ? .always : .off
                }
            )
            .accessibilityHint("Shows the line being sung.")
        } else {
            SettingsRowMenu {
                Picker(title, selection: setting) {
                    ForEach(LyricsCardSetting.allCases, id: \.self) { Text($0.name).tag($0) }
                }
            } label: {
                SettingsValueRow(title: title, value: setting.wrappedValue.name, opensMenu: true, symbol: "lock.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(setting.wrappedValue.name)
            .accessibilityHint("Shows the line being sung, in the Dynamic Island and in the car too.")
        }
    }

    private var lyricsSizeRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                SettingsSymbol(name: "textformat.size")
                SettingsRowText(text: String(localized: "Lyrics size"))
                Spacer(minLength: 8)
                SettingsRowText(text: lyricsSizeText)
                    .foregroundStyle(.secondaryText)
                    .monospacedDigit()
            }
            .accessibilityHidden(true)
            Slider(value: $lyricsSize, in: NowPlayingSidewaysSettings.lyricsSizes, step: 0.05) {
                Text("Lyrics size")
            } minimumValueLabel: {
                Text(verbatim: "A").font(.footnote.weight(.semibold))
            } maximumValueLabel: {
                Text(verbatim: "A").font(.title3.weight(.semibold))
            }
            .frame(minHeight: 44)
            .accessibilityValue(lyricsSizeText)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .onChange(of: lyricsSize) {
            var saved = NowPlayingSidewaysSettings.saved(isPad: ThisDevice.isPad)
            saved.resizeLyrics(to: lyricsSize)
            saved.save()
        }
    }

    private var lyricsSizeText: String {
        Double(lyricsSize).formatted(.percent.precision(.fractionLength(0)))
    }

    /// Whether allstarr offers anything for songs it streams from a service.
    private var showsStreaming: Bool {
        preferences != nil || sections.showsLibraryRequests || (showsListeningRow && !hasAllstarrSection)
    }

    /// A server that keeps history without the stats For You shows still needs a way to that history.
    private var showsListeningRow: Bool { !sections.showsListening && showsListeningHistory }

    /// Your listening is allstarr's, so it sits in allstarr's group; without that group it stays with the songs.
    private var hasAllstarrSection: Bool { dashboard != nil || historyImports != nil }

    private var streaming: some View {
        SettingsSection(title: String(localized: "Streaming songs")) {
            if let preferences {
                HeartActionRow(preferences: preferences)
            }
            if sections.showsLibraryRequests {
                if preferences != nil { SettingsDivider() }
                NavigationLink {
                    LibraryRequestsView()
                } label: {
                    SettingsValueRow(
                        title: String(localized: "Library requests"), value: libraryRequestsValue,
                        showsDisclosure: true, symbol: "tray.and.arrow.down"
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Library requests")
                .accessibilityValue(libraryRequestsValue)
            }
            if showsListeningRow, !hasAllstarrSection {
                if preferences != nil || sections.showsLibraryRequests { SettingsDivider() }
                ListeningSettingsRow()
            }
        }
    }

    private var onThisDevice: some View {
        SettingsSection(title: isPadDevice ? String(localized: "On this iPad") : String(localized: "On this iPhone")) {
            NavigationLink {
                DownloadsSettingsView()
            } label: {
                SettingsValueRow(
                    title: String(localized: "Downloads"),
                    value: DownloadsSettingsFormatting.bytes(downloadBytes),
                    showsDisclosure: true,
                    symbol: "arrow.down"
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Downloads")
            .accessibilityValue(DownloadsSettingsFormatting.bytes(downloadBytes))
            SettingsDivider()
            NavigationLink {
                StorageSettingsView()
            } label: {
                SettingsValueRow(
                    title: String(localized: "Storage"), value: storageValue, showsDisclosure: true,
                    symbol: "internaldrive"
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Storage")
            .accessibilityValue(storageValue)
        }
    }

    /// Everything Songbird keeps on this device, as the Storage page's headline counts it.
    private var storageValue: String {
        cacheBytes.map { DownloadsSettingsFormatting.bytes(downloadBytes + $0) } ?? ""
    }

    private func settingsToggle(_ title: String, symbol: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 12) {
                SettingsSymbol(name: symbol)
                SettingsRowText(text: title)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 46)
        .accessibilityLabel(title)
    }

    private func accountCard(_ account: Account) -> some View {
        let isInsecure = account.addresses.contains(where: TransportSecurityPolicy.requiresInsecureHTTPApproval)
        return NavigationLink {
            AccountsView(close: close)
        } label: {
            HStack(spacing: 12) {
                let layout =
                    dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                    : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    InitialAvatar(
                        name: account.userName, imageURL: accountImageURL, size: 52, color: .white.opacity(0.12))
                    accountDetails(account, isInsecure: isInsecure)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.white.dimmed(0.35))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsSurface()
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(account.userName)
        .accessibilityValue(
            [
                account.displayAddress,
                isAllstarrConnected ? String(localized: "allstarr connected") : nil,
                isInsecure ? String(localized: "Not secure") : nil,
                status.title,
            ].compactMap { $0 }.joined(separator: ", ")
        )
        .accessibilityHint("Switch, add or sign out of accounts")
    }

    private func accountDetails(_ account: Account, isInsecure: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let nameLayout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            nameLayout {
                Text(account.userName)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if isAllstarrConnected {
                    Text("allstarr")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondaryText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .settingsSurface(cornerRadius: SongbirdRadius.card, usesGlass: false)
                        .fixedSize()
                }
            }
            Text(account.displayAddress)
                .font(.footnote)
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if isInsecure {
                InsecureAccountBadge()
            }
            AccountStatusLine(status: status)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AccountStatusLine: View {
    let status: AccountConnectionStatus
    @ScaledMetric(relativeTo: .footnote) private var dotSize: CGFloat = 7

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: dotSize, height: dotSize)
            Text(status.title)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .foregroundStyle(.secondaryText)
    }

    private var color: Color {
        switch status {
        case .checking: .white.opacity(0.35)
        case .online: Color(.systemGreen)
        case .offlineMode: Color(.systemOrange)
        case .unreachable: Color(.systemRed)
        }
    }
}

#Preview {
    NavigationStack {
        SettingsContent(
            account: Account(
                serverId: "preview", serverName: "Music", userId: "family", userName: "family",
                addresses: [URL(string: "https://jfm.example.test")!], isAllstarr: true
            ),
            isAllstarrConnected: true,
            status: .online,
            sections: YouSheetSections(
                isAllstarr: true, supportsReleases: true, supportsStats: true, supportsTaste: true),
            quality: .original,
            preset: .flat,
            downloadBytes: 12_400_000_000,
            offlineMode: .constant(false),
            isAutoplayOn: .constant(true),
            opensInLyrics: .constant(true),
            sweepsLineTimed: .constant(false),
            close: {}
        )
    }
}

#Preview("Settings account · Accessibility") {
    NavigationStack {
        SettingsContent(
            account: Account(
                serverId: "preview", serverName: "Music", userId: "family", userName: "allstarr-tester",
                addresses: [URL(string: "http://music.example.com")!], isAllstarr: true,
                allowsInsecureHTTP: true, insecureHTTPHosts: ["music.example.com"]
            ),
            isAllstarrConnected: true,
            status: .unreachable,
            sections: YouSheetSections(isAllstarr: true, supportsReleases: true),
            quality: .original,
            preset: .flat,
            downloadBytes: 12_400_000_000,
            offlineMode: .constant(false),
            isAutoplayOn: .constant(true),
            opensInLyrics: .constant(true),
            sweepsLineTimed: .constant(false),
            close: {}
        )
    }
    .dynamicTypeSize(.accessibility5)
    .preferredColorScheme(.dark)
}

#Preview("Settings · Jellyfin") {
    NavigationStack {
        SettingsContent(
            account: Account(
                serverId: "preview", serverName: "Music", userId: "guest", userName: "guest",
                addresses: [URL(string: "https://music.example.test")!]
            ),
            usesLrclib: .constant(true),
            isAllstarrConnected: false,
            status: .offlineMode,
            sections: YouSheetSections(isAllstarr: false, supportsReleases: false),
            quality: .original,
            preset: .flat,
            downloadBytes: 0,
            offlineMode: .constant(true),
            isAutoplayOn: .constant(true),
            opensInLyrics: .constant(true),
            sweepsLineTimed: .constant(false),
            close: {}
        )
    }
}

#if DEBUG
/// fixture-settings: the page for a Jellyfin server without allstarr, whose rows allstarr's own replace.
struct SettingsFixtureScreen: View {
    @State private var usesLrclib = false

    var body: some View {
        NavigationStack {
            SettingsContent(
                account: Account(
                    serverId: "preview", serverName: "Music", userId: "guest", userName: "guest",
                    addresses: [URL(string: "https://music.example.test")!]),
                usesLrclib: $usesLrclib, isAllstarrConnected: false, status: .online,
                sections: YouSheetSections(isAllstarr: false, supportsReleases: false), quality: .original,
                preset: .flat, downloadBytes: 0, offlineMode: .constant(false), isAutoplayOn: .constant(true),
                opensInLyrics: .constant(true), sweepsLineTimed: .constant(false), close: {})
        }
    }
}
#endif

/// The stats page, from Settings, for a server whose For You doesn't show them.
private struct ListeningSettingsRow: View {
    var body: some View {
        NavigationLink {
            ListeningPageView(page: .stats, context: .settings).keepsPhoneLayout()
        } label: {
            SettingsValueRow(
                title: String(localized: "Your listening"), value: "", showsDisclosure: true,
                symbol: "chart.bar.xaxis"
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Your listening")
    }
}

/// Opens allstarr's web dashboard in an in-app browser at its own address. Everyone signs in there, with the
/// dashboard's own sign-in, which works in the in-app browser and is kept between visits.
private struct AllstarrDashboardSection: View {
    let dashboard: AllstarrDashboard
    var historyImports: AllstarrHistoryImports? = nil
    var showsListening = false
    @State private var openedURL: URL?

    var body: some View {
        // No words under the group: no other group on this page explains itself.
        SettingsSection(title: "allstarr") {
            Button(action: open) {
                SettingsValueRow(
                    title: String(localized: "Open Dashboard"), value: dashboard.url?.host() ?? "",
                    showsDisclosure: true, symbol: "safari"
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open Dashboard")
            if let historyImports {
                SettingsDivider()
                ListeningImportsSettingsRow(client: historyImports)
            }
            if showsListening {
                SettingsDivider()
                ListeningSettingsRow()
            }
        }
        .sheet(item: Binding(get: { openedURL.map(OpenedDashboard.init) }, set: { openedURL = $0?.url })) { opened in
            if let browser = InAppBrowser(url: opened.url) {
                browser.ignoresSafeArea().padSheetShape(.wide)
            }
        }
    }

    private func open() {
        if let url = dashboard.url, InAppBrowser.canOpen(url) { openedURL = url }
    }

    private struct OpenedDashboard: Identifiable {
        let url: URL
        var id: URL { url }
    }
}

/// Safari inside Songbird, keeping its own sign-ins between visits.
private struct InAppBrowser: UIViewControllerRepresentable {
    let url: URL

    init?(url: URL) {
        guard Self.canOpen(url) else { return nil }
        self.url = url
    }

    static func canOpen(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.preferredControlTintColor = UIColor(SongbirdColor.accent)
        controller.dismissButtonStyle = .done
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

/// What favoriting a song that only streams does: a menu of allstarr's three choices, saved on the server.
private struct HeartActionRow: View {
    let preferences: AllstarrPreferencesClient
    @State private var action: AllstarrHeartAction?
    @State private var isSaving = false
    @State private var isLoading = false
    @State private var loadFailed = false
    @State private var saveFailed = false

    var body: some View {
        Group {
            if action != nil {
                SettingsRowMenu {
                    Picker(
                        "When you favorite a streaming song", selection: Binding(get: { action ?? .keep }, set: save)
                    ) {
                        ForEach(AllstarrHeartAction.allCases, id: \.self) { choice in
                            Text(Self.title(choice)).tag(choice)
                        }
                    }
                } label: {
                    row
                }
            } else {
                Button {
                    Task { await load() }
                } label: {
                    row
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(isLoading || isSaving)
        .accessibilityLabel("Favoriting streaming songs")
        .accessibilityValue(value)
        .task {
            if action == nil { await load() }
        }
        // Going back to the earlier choice silently would look as if the tap hadn't registered.
        .alert("Couldn't change this setting", isPresented: $saveFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check your connection and try again.")
        }
    }

    private var value: String {
        action.map(Self.title) ?? (loadFailed ? String(localized: "Couldn't load") : "")
    }

    private var row: some View {
        SettingsValueRow(
            title: String(localized: "Favoriting streaming songs"),
            value: value, opensMenu: true, symbol: "star"
        )
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let loaded = try await preferences.load()
            guard !Task.isCancelled else { return }
            action = loaded.heartAction ?? .keep
            loadFailed = false
        } catch {
            if !Task.isCancelled { loadFailed = true }
        }
    }

    private func save(_ choice: AllstarrHeartAction) {
        let previous = action
        action = choice
        isSaving = true
        Task {
            // A failed save shows the choice the server still has.
            if let saved = try? await preferences.setHeartAction(choice) {
                action = saved.heartAction ?? choice
            } else {
                action = previous
                saveFailed = true
            }
            isSaving = false
        }
    }

    static func title(_ action: AllstarrHeartAction) -> String {
        switch action {
        case .heart: String(localized: "Favorite only")
        case .keep: String(localized: "Keep a copy")
        case .addToLibrary: String(localized: "Add to library")
        }
    }
}

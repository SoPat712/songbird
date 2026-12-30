import DesignSystem
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

enum OfflineDestination {
    /// Home, the Library pages and For You stay themselves offline, drawn from what they last saved, under the
    /// offline notice. Search searches the songs on this iPhone under the same notice, which says why its results
    /// are fewer.
    case home, library, forYou, search
    /// A page that can't be drawn from saved data yet gives way to the music on this iPhone.
    case downloads
}

extension View {
    /// What a tab's root does while offline. Home and the Library pages keep showing, from what they saved, with the
    /// "You're offline" notice above them; a page that asks for `.downloads` is replaced by the
    /// current account's downloaded music.
    func offlineContent(_ destination: OfflineDestination) -> some View {
        modifier(OfflineContentModifier(destination: destination))
    }
}

private struct OfflineContentModifier: ViewModifier {
    let destination: OfflineDestination
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var downloads = DownloadManager.shared
    /// A Retry in progress. The offline page stays put until the server answers, with only its banner saying
    /// so, instead of flashing the online page while the check runs and then flashing back when it fails.
    @State private var isRetrying = false
    /// The account whose download settings have been read, so a change of its Offline mode switch is the
    /// listener's and not another account's settings arriving.
    @State private var settledAccount: UUID?

    func body(content: Content) -> some View {
        Group {
            switch destination {
            case .home, .library, .forYou, .search:
                savedPage(content)
            case .downloads:
                Group {
                    if isRetrying || showsOfflineContent {
                        offlinePage
                            .transition(.opacity)
                    } else {
                        content
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: isRetrying || showsOfflineContent)
            }
        }
        .task(id: source) {
            await downloads.activate(
                accountId: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection)
            if let accountID = accounts.currentAccountId, downloads.reachability.phase == .unknown {
                downloads.useReachability(accounts.currentReachability, accountId: accountID)
            }
            // The account's download settings have been read: its Offline mode switch is known from here on, and
            // is remembered for the next launch, which has to decide before it can read them.
            if let accountID = accounts.currentAccountId, downloads.accountId == accountID, !Task.isCancelled {
                settledAccount = accountID
                OfflineModeMemory.shared.remember(downloads.settings.offlineMode, for: accountID)
            }
        }
        .onChange(of: downloads.settings.offlineMode) {
            guard let accountID = accounts.currentAccountId, settledAccount == accountID,
                downloads.accountId == accountID
            else { return }
            OfflineModeMemory.shared.remember(downloads.settings.offlineMode, for: accountID)
        }
        .onChange(of: downloads.isOffline) { pauseUnavailableSong() }
        .onChange(of: player.currentTrack?.id) { pauseUnavailableSong() }
    }

    /// The page itself, which draws from what it saved while offline, with the notice above it. A phone on its
    /// side has no room for the notice; the server is still looked for by itself.
    private func savedPage(_ content: Content) -> some View {
        let showsNotice =
            (isRetrying || OfflinePages.isOffline(accounts: accounts, downloads: downloads)) && !isPhoneLandscape
        return
            content
            .safeAreaInset(edge: .top, spacing: 0) {
                if showsNotice {
                    OfflineBanner(
                        songCount: OnPhoneLibrary.shared.listedTracks(accountID: accounts.currentAccountId).count,
                        isRetrying: isRetrying, showsSavedPage: true, isChosen: offlineModeIsOn, retry: retry,
                        turnOff: turnOffOfflineMode
                    )
                    .padding(.horizontal, pageMargin)
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                    .background(destination == .home ? HomeContent.pageBackground : Color(.systemBackground))
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: showsNotice)
    }

    /// One offline page whether or not Retry is checking: Retry changes only the banner.
    @ViewBuilder
    private var offlinePage: some View {
        if downloads.downloadedItems.isEmpty && !downloads.settings.offlineMode {
            // Nothing downloaded: the page shimmers the whole time it's offline, as Songbird keeps looking for the
            // server (on every network change and every 30 s), and fills in when it answers.
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    OfflineBanner(songCount: 0, isRetrying: isRetrying, waitsForServer: true, retry: retry)
                        .padding(.horizontal, pageMargin)
                    ShimmerSkeleton(layout: .rows, count: 8, wideCount: 14)
                        .padding(.horizontal, pageMargin)
                }
                .padding(.top, 8)
            }
            .scrollDisabled(!dynamicTypeSize.isAccessibilitySize)
            .scrollBounceBehavior(.basedOnSize)
        } else {
            OnDeviceView(
                offlineRetry: isPhoneLandscape ? { @MainActor in retry() } : nil, offlineIsRetrying: isRetrying
            )
            .safeAreaInset(edge: .top, spacing: 0) {
                if !isPhoneLandscape {
                    OfflineBanner(
                        songCount: downloads.downloadedItems.count, isRetrying: isRetrying,
                        isChosen: offlineModeIsOn, retry: retry, turnOff: turnOffOfflineMode
                    )
                    .padding(.horizontal, pageMargin)
                    .padding(.bottom, 18)
                    .background(Color(.systemBackground))
                }
            }
        }
    }

    private var source: String {
        (accounts.currentAccountId?.uuidString ?? "") + "|"
            + (accounts.currentMusicConnection?.baseURL.absoluteString ?? "")
    }

    /// Whether the listener's own switch keeps the app offline, as far as is known this early in a launch. Then
    /// there is no server to look for, and the notice offers no Retry.
    private var offlineModeIsOn: Bool {
        guard let accountID = accounts.currentAccountId else { return false }
        if downloads.accountId == accountID, OfflineModeMemory.shared.isConfirmed(for: accountID) {
            return downloads.settings.offlineMode
        }
        return OfflineModeMemory.shared.isOn(for: accountID)
    }

    private var showsOfflineContent: Bool {
        downloads.accountId == accounts.currentAccountId
            && (downloads.settings.offlineMode
                || ((accounts.currentServerKind == .subsonic || accounts.currentReachability != .checking)
                    && downloads.isOffline))
    }

    private func retry() {
        guard !isRetrying else { return }
        isRetrying = true
        Task {
            let started = ContinuousClock.now
            await retryConnection()
            // The refresh can return before the server has answered; wait for the answer so the page changes once.
            for _ in 0..<100 where accounts.currentReachability == .checking {
                try? await Task.sleep(for: .milliseconds(100))
            }
            // A very quick answer still shows the motion briefly instead of a flicker.
            let elapsed = started.duration(to: .now)
            if elapsed < .milliseconds(600) { try? await Task.sleep(for: .milliseconds(600) - elapsed) }
            isRetrying = false
        }
    }

    /// The notice's own way out of Offline mode: the same as the switch in Settings, and then
    /// the server is looked for at once, with the notice saying so until it answers.
    private func turnOffOfflineMode() {
        guard let accountID = accounts.currentAccountId, downloads.accountId == accountID,
            downloads.settings.offlineMode, !isRetrying
        else { return }
        Task {
            var settings = downloads.settings
            settings.offlineMode = false
            await downloads.update(settings: settings)
            guard accounts.currentAccountId == accountID else { return }
            retry()
        }
    }

    private func retryConnection() async {
        // In Offline mode Retry asks nothing: the switch in Settings is what brings the server back.
        guard !downloads.settings.offlineMode || downloads.accountId != accounts.currentAccountId else { return }
        guard let account = accounts.currentAccount else { return }
        await accounts.refresh(account, waitForCapabilityRefresh: false)
        guard accounts.currentAccountId == account.id else { return }
        await downloads.activate(accountId: account.id, musicConnection: accounts.currentMusicConnection)
        downloads.useReachability(accounts.currentReachability, accountId: account.id)
    }

    /// In Offline mode a song that isn't on the phone is passed over for the queue's next one that is; with none,
    /// the player pauses. A server that merely didn't answer a check (often a phone on the move) may still stream,
    /// and the player waits for the connection by itself; pausing here left skipped songs sitting at 0:00.
    private func pauseUnavailableSong() {
        guard downloads.settings.offlineMode, downloads.accountId == accounts.currentAccountId,
            let track = player.currentTrack, !player.playsWithoutConnection(track)
        else { return }
        if !(player.isPlaying && player.playOnFromThePhone()) { player.pause() }
    }
}

struct OfflineBanner: View {
    let songCount: Int
    var isRetrying = false
    /// Nothing is downloaded, so the page below shimmers until the server answers.
    var waitsForServer = false
    /// The page below is itself, drawn from what it saved, not a list of the music on this iPhone.
    var showsSavedPage = false
    /// The listener switched Offline mode on. Nothing is being looked for, so the notice says so and has no Retry;
    /// the switch in Settings brings the server back, or the notice's own Turn Off.
    var isChosen = false
    let retry: @MainActor () -> Void
    /// Switches Offline mode off, where the notice offers that.
    var turnOff: (@MainActor () -> Void)?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Image(systemName: "wifi.slash")
                .font(.title3)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
                .background(Color(.systemBackground), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(isChosen ? "Offline mode is on" : "You're offline")
                    .font(.subheadline.bold())
                // The words stay put through a check: changing them (and the button's) each time re-laid the whole
                // notice out, again and again while offline. Only the button's arrow turns.
                Group {
                    if waitsForServer {
                        Text("Waiting for your server")
                    } else if showsSavedPage {
                        Text("On this \(ThisDevice.name) · ^[\(songCount) song](inflect: true)")
                    } else {
                        Text("Showing music on this \(ThisDevice.name) · ^[\(songCount) song](inflect: true)")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !isChosen {
                Button(action: retry) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise")
                            .symbolEffect(
                                .rotate.clockwise.byLayer, options: .repeat(.continuous),
                                isActive: isRetrying && !reduceMotion)
                        Text("Try Again")
                    }
                    // With Reduce Motion nothing turns, so the button dims while it checks.
                    .opacity(isRetrying && reduceMotion ? 0.5 : 1)
                    .modifier(OfflineBannerButtonLabel())
                }
                .buttonStyle(.plain)
                .disabled(isRetrying)
                .padding(.vertical, -6)
                // Starts with the words on the button, which is what Voice Control listens for.
                .accessibilityLabel("Try Again")
                .accessibilityValue(isRetrying ? Text("Checking") : Text(verbatim: ""))
                .accessibilityHint("Looks for your server")
            } else if let turnOff {
                Button(action: turnOff) {
                    Text("Turn Off")
                        .modifier(OfflineBannerButtonLabel())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -6)
                .accessibilityLabel("Turn Off Offline Mode")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: SongbirdRadius.card))
        .accessibilityElement(children: .contain)
    }
}

/// The notice's one button: a small capsule with a 44 pt target.
private struct OfflineBannerButtonLabel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.footnote.bold())
            .foregroundStyle(SongbirdColor.accent)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(Color(.systemBackground), in: .capsule)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
    }
}

#Preview("Offline · Accessibility") {
    OfflineBanner(songCount: 1_341, retry: {})
        .padding(16)
        .environment(\.dynamicTypeSize, .accessibility5)
}

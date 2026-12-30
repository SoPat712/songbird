import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct KaraokeSettingsSection: ViewModifier {
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.lyricsKaraokeControls) private var karaokeControls
    @State private var store: KaraokeModelStore?
    @State private var handLoaded: KaraokeModelSetup.HandLoaded?

    func body(content: Content) -> some View {
        Group {
            content
                .task(id: source) { await refresh() }
                .task { handLoaded = await KaraokeModelSetup.handLoadedModel() }
            if let store, store.isVisible || handLoaded != nil {
                KaraokeModelSettingsContent(
                    state: store.state, sizeBytes: store.manifest?.sizeBytes ?? store.installed?.manifest.sizeBytes,
                    installedBytes: store.installed?.manifest.sizeBytes, isPaused: store.isPaused,
                    turnsOnNextLaunch: store.turnsOnNextLaunch,
                    canDownload: store.isLoaded && !store.isChangingDownload && store.manifest != nil
                        && store.supportsDownload,
                    isChanging: store.isChangingDownload,
                    offersDownload: KaraokeModelSettingsContent.offersDownload(
                        isVisible: store.isVisible, state: store.state, handLoaded: handLoaded != nil
                    ),
                    handLoaded: handLoaded,
                    allowsCellular: Binding(
                        get: { store.allowsCellular },
                        set: { value in Task { await store.setAllowsCellular(value) } }
                    ),
                    download: { Task { await store.download() } },
                    retry: {
                        Task {
                            if store.manifest != nil { await store.download() } else { await refresh() }
                        }
                    },
                    pause: { Task { await store.pause() } },
                    cancel: { Task { await store.cancel() } },
                    delete: {
                        // A hand-loaded test model plays ahead of the downloaded one, so removing the download
                        // leaves karaoke as it is. Otherwise removing the separator restores the original audio
                        // without rebuilding the playing graph, and the mic goes with it.
                        if handLoaded == nil {
                            karaokeControls?.modelWasRemoved()
                            player?.karaoke = nil
                            player?.setKaraokeModel(at: nil)
                        }
                        Task { await store.delete() }
                    }
                )
            }
        }
    }

    private var source: Source {
        Source(
            accountID: accounts?.currentAccountId, serverID: accounts?.currentAccount?.serverId,
            baseURL: accounts?.currentConnection?.baseURL,
            credentialGeneration: accounts?.currentConnection?.credentialGeneration,
            capabilities: accounts?.currentCapabilities
        )
    }

    private func refresh() async {
        guard let account = accounts?.currentAccount else {
            store = nil
            return
        }
        let current = KaraokeModelStores.shared.store(accountID: account.id, serverID: account.serverId)
        store = current
        if let connection = accounts?.currentConnection {
            await current.refresh(
                service: AllstarrService(connection: connection, capabilities: accounts?.currentCapabilities))
        } else {
            await current.refresh(service: nil)
        }
    }

    private struct Source: Hashable {
        let accountID: UUID?
        let serverID: String?
        let baseURL: URL?
        let credentialGeneration: UUID?
        let capabilities: AllstarrCapabilities?
    }
}

private struct KaraokeModelSettingsContent: View {
    let state: KaraokeModelDownloadState
    let sizeBytes: Int64?
    let installedBytes: Int64?
    let isPaused: Bool
    let turnsOnNextLaunch: Bool
    let canDownload: Bool
    let isChanging: Bool
    /// False when the server offers no model and none is installed: only a hand-loaded one is there to show.
    var offersDownload = true
    /// A test build's model copied onto the phone by hand, which plays ahead of any download.
    var handLoaded: KaraokeModelSetup.HandLoaded? = nil
    @Binding var allowsCellular: Bool
    let download: () -> Void
    let retry: () -> Void
    let pause: () -> Void
    let cancel: () -> Void
    let delete: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(KaraokeControlsState.preloadKey) private var preloads = false

    /// Whether the server's model gets its row. A hand-loaded model plays ahead of any download, so with one on the
    /// phone there is nothing to download; a download already under way, or a model already installed, still shows,
    /// so it can be followed or removed.
    static func offersDownload(isVisible: Bool, state: KaraokeModelDownloadState, handLoaded: Bool) -> Bool {
        guard isVisible else { return false }
        guard handLoaded else { return true }
        switch state {
        case .downloading, .verifying, .installing, .ready: return true
        case .notDownloaded, .failed, .updateAvailable: return false
        }
    }

    var body: some View {
        SettingsSection(title: String(localized: "Karaoke")) {
            if offersDownload { modelRow }
            if let handLoaded {
                if offersDownload { SettingsDivider() }
                SettingsValueRow(
                    title: String(localized: "Test model, copied on by hand"),
                    value: String(localized: "In use · \(bytes(handLoaded.bytes))"), symbol: "hammer"
                )
                .accessibilityElement(children: .combine)
            }
            if installedBytes != nil || handLoaded != nil {
                SettingsDivider()
                preloadRow
            }
            if let removableBytes {
                SettingsDivider()
                SettingsDestructiveRow(
                    title: String(localized: "Remove Model"), value: bytes(removableBytes),
                    question: String(localized: "Remove the karaoke model?"),
                    message: String(localized: "Karaoke stops working until the model is downloaded again."),
                    isDisabled: isChanging,
                    spokenLabel: String(localized: "Remove karaoke model, \(bytes(removableBytes))"),
                    action: { delete() }
                )
            }
            if offersDownload {
                SettingsDivider()
                Toggle(isOn: $allowsCellular) {
                    HStack(spacing: 12) {
                        SettingsSymbol(name: "antenna.radiowaves.left.and.right")
                        SettingsRowText(text: ThisDevice.downloadsOverCellular)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .frame(minHeight: 46)
                .disabled(isChanging)
                .accessibilityLabel(ThisDevice.downloadsOverCellular)
            }
        }
        .tint(SongbirdColor.accent)
    }

    /// Loading the model early makes the first tap of the microphone instant, at the cost of running it on the GPU
    /// each time the lyrics first open; off by default.
    private var preloadRow: some View {
        Toggle(isOn: $preloads) {
            HStack(spacing: 12) {
                SettingsSymbol(name: "bolt")
                VStack(alignment: .leading, spacing: 2) {
                    SettingsRowText(text: String(localized: "Load ahead of time"))
                    Text("Karaoke starts at once, but uses more battery each time you open Songbird")
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 46)
    }

    /// The model, what state it is in, and the one thing to do about it at the row's end, as an App Store row has it.
    private var modelRow: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        return HStack(spacing: 12) {
            SettingsSymbol(name: "mic")
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    SettingsRowText(text: String(localized: "Karaoke model"))
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if case .downloading(let progress) = state {
                        ProgressView(value: progress.fraction)
                            .progressViewStyle(.linear)
                            .padding(.top, 4)
                            .accessibilityLabel("Karaoke model download")
                            .accessibilityValue(progressText(progress))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                control
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 46)
    }

    private var detail: String {
        let size = sizeBytes.map(bytes)
        switch state {
        case .notDownloaded:
            if isPaused {
                return [String(localized: "Download paused"), size].compactMap { $0 }.joined(separator: " · ")
            }
            // The size on its own line: beside the button the two didn't fit one, and "· 80 MB" wrapped alone.
            return [String(localized: "Removes or lowers the vocals"), size].compactMap { $0 }.joined(separator: "\n")
        case .downloading(let progress):
            return progressText(progress)
        case .verifying:
            return String(localized: "Verifying…")
        case .installing:
            return String(localized: "Installing…")
        case .ready:
            let installed = [String(localized: "Installed"), (installedBytes ?? sizeBytes).map(bytes)]
                .compactMap { $0 }.joined(separator: " · ")
            return turnsOnNextLaunch
                ? String(localized: "\(installed) · turns on next time you open Songbird") : installed
        case .failed(let message):
            return message
        case .updateAvailable:
            return [String(localized: "Update available"), size].compactMap { $0 }.joined(separator: " · ")
        }
    }

    @ViewBuilder private var control: some View {
        switch state {
        case .notDownloaded:
            pill(
                isPaused ? String(localized: "Resume") : String(localized: "Download"), enabled: canDownload,
                perform: download)
        case .downloading:
            HStack(spacing: 0) {
                roundButton("pause.fill", label: String(localized: "Pause"), perform: pause)
                roundButton("xmark", label: String(localized: "Cancel"), perform: cancel)
            }
        case .verifying, .installing:
            LoadingDots(size: .small)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
        case .ready:
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(SongbirdColor.accent)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
        case .failed:
            pill(String(localized: "Try Again"), perform: retry)
        case .updateAvailable:
            pill(String(localized: "Update"), enabled: canDownload, perform: download)
        }
    }

    /// The installed model can go whenever nothing is being moved into its place.
    private var removableBytes: Int64? {
        switch state {
        case .downloading, .verifying, .installing: nil
        case .notDownloaded, .ready, .failed, .updateAvailable: installedBytes
        }
    }

    private func pill(_ title: String, enabled: Bool = true, perform: @escaping () -> Void) -> some View {
        let isOn = enabled && !isChanging
        return Button(action: perform) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(SongbirdColor.onAccent)
                .lineLimit(1)
                // At the largest text it was wider than a small iPhone and pushed the whole page past its edges.
                .minimumScaleFactor(0.6)
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                .padding(.horizontal, 16)
                .frame(minHeight: 34)
                .background(SongbirdColor.accent, in: .capsule)
                .frame(minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!isOn)
        .opacity(isOn ? 1 : 0.45)
        .accessibilityLabel(title)
    }

    private func roundButton(_ symbol: String, label: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(.white.opacity(0.14), in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
                .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .disabled(isChanging)
        .accessibilityLabel(label)
    }

    private func progressText(_ progress: KaraokeModelProgress) -> String {
        let done = (Double(progress.bytes) / 1_000_000).formatted(.number.precision(.fractionLength(0...1)))
        let total = (Double(progress.total) / 1_000_000).formatted(.number.precision(.fractionLength(0...1)))
        return String(localized: "\(done) of \(total) MB")
    }

    private func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .decimal)
    }
}

#Preview("Karaoke download") {
    KaraokeModelSettingsContent(
        state: .downloading(KaraokeModelProgress(bytes: 32_000_000, total: 79_965_006)),
        sizeBytes: 79_965_006, installedBytes: nil, isPaused: false, turnsOnNextLaunch: false, canDownload: true,
        isChanging: false,
        allowsCellular: .constant(false), download: {}, retry: {}, pause: {}, cancel: {}, delete: {}
    )
    .padding(16)
    .settingsSheetTheme()
}

#Preview("Karaoke ready") {
    KaraokeModelSettingsContent(
        state: .ready(version: "htdemucs-ane-1"), sizeBytes: 79_965_006, installedBytes: 79_965_006,
        isPaused: false, turnsOnNextLaunch: true, canDownload: true, isChanging: false,
        allowsCellular: .constant(false), download: {}, retry: {}, pause: {}, cancel: {}, delete: {}
    )
    .padding(16)
    .settingsSheetTheme()
}

#Preview("Karaoke not downloaded, hand-loaded") {
    KaraokeModelSettingsContent(
        state: .notDownloaded, sizeBytes: 79_965_006, installedBytes: nil, isPaused: false, turnsOnNextLaunch: false,
        canDownload: true, isChanging: false, handLoaded: .init(bytes: 84_200_000),
        allowsCellular: .constant(false), download: {}, retry: {}, pause: {}, cancel: {}, delete: {}
    )
    .padding(16)
    .settingsSheetTheme()
}

import AVFAudio
import AVKit
import Casting
import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

struct PlayOnButton: View {
    let color: Color
    var track: PlayableTrack? = nil
    var palette: ArtworkPalette? = nil
    /// Compact placements show only the glyph, tinted while casting; the label still names the device.
    var showsDeviceName = true
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(CastController.self) private var cast: CastController?
    @State private var showsPlayOn = false

    /// Where the audio goes, so the button shows that device: AirPods, a HomePod, the car.
    private var route: PlayOnAudioRoute { PlayOnAudioRouteWatch.shared.route }
    private var remoteDeviceName: String? { player?.remoteDeviceName ?? cast?.connectedDevice?.name }
    private var label: String {
        if let deviceName = remoteDeviceName {
            return String(localized: "Playing on \(deviceName)")
        }
        return String(localized: "Play on another device")
    }

    var body: some View {
        Button {
            showsPlayOn = true
        } label: {
            HStack(spacing: 6) {
                // A Cast session keeps the AirPlay glyph, tinted; the phone's own speaker shows it too, as Apple Music does.
                Image(systemName: remoteDeviceName == nil ? route.buttonSymbol : "airplay.audio")
                    .contentTransition(.symbolEffect(.replace))
                if showsDeviceName, let remoteDeviceName {
                    Text("Playing on \(remoteDeviceName)")
                        .font(.caption2.weight(.semibold))
                        .lineLimit(2)
                        .frame(maxWidth: 100)
                }
            }
            .foregroundStyle(remoteDeviceName == nil ? color : SongbirdColor.accent)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
            .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(remoteDeviceName == nil && !route.isBuiltIn ? route.name : "")
        .onAppear { PlayOnAudioRouteWatch.shared.refresh() }
        // On an iPad the devices open from the button itself, in the system's colors, as a menu would.
        .popover(isPresented: ThisDevice.isPad ? $showsPlayOn : .constant(false)) {
            playOn(palette: nil, isPopover: true)
        }
        .sheet(isPresented: ThisDevice.isPad ? .constant(false) : $showsPlayOn) {
            playOn(palette: palette, isPopover: false)
        }
        #if DEBUG
        // The main-tab cluster's button opens the sheet for the tour.
        .task { if !showsDeviceName, UITestSupport.route?.name == "play-on" { showsPlayOn = true } }
        #endif
    }

    private func playOn(palette: ArtworkPalette?, isPopover: Bool) -> some View {
        PlayOnSheet(track: track ?? player?.currentTrack, palette: palette, isPopover: isPopover)
            #if DEBUG
        .onAppear { UITestRouteSession.shared.loaded("play-on") }
            #endif
    }
}

private struct PlayOnPresentation: ViewModifier {
    let isPopover: Bool
    let artworkURL: URL?
    let isPlaying: Bool
    /// The heights the sheet rests at on a phone.
    let detents: Set<PresentationDetent>

    func body(content: Content) -> some View {
        if isPopover {
            content.fittedPopover(width: 400, about: 420)
        } else {
            content
                .sheetShape(phone: detents, cornerRadius: 36, pad: .fitted(about: 460), padCornerRadius: 36)
                // The playing cover's colors, as the sleep timer and the sheets for a song have them.
                .modifier(
                    SongTintedTheme(
                        artworkURL: artworkURL, fallbackPalette: SongTintedTheme.songbirdPalette, isPlaying: isPlaying)
                )
        }
    }
}

struct PlayOnSheet: View {
    let track: PlayableTrack?
    var palette: ArtworkPalette? = nil
    /// Opened from its button on an iPad, where a tap beside it closes it and it needs no ✕.
    var isPopover = false
    @Environment(CastController.self) private var cast: CastController?
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var audioRoute = PlayOnAudioRoute.current

    private var foreground: Color { palette?.primaryText ?? .primary }
    /// Marks the device that plays. White on a cover's colors, which the accent may not go with, as in the sleep timer.
    private var mark: Color { isPopover ? SongbirdColor.accent : foreground }
    /// A Cast device streams from the server itself, so offline a connection could only fail.
    private var isOffline: Bool { accounts.map { OfflinePages.isOffline(accounts: $0) } ?? false }
    private var isLocal: Bool { cast?.connectedDevice == nil }
    private var devices: [CastController.Device] {
        var devices = cast?.devices ?? []
        for device in [cast?.connectingDevice, cast?.connectedDevice].compactMap({ $0 }) {
            if !devices.contains(where: { $0.id == device.id }) { devices.insert(device, at: 0) }
        }
        return devices
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                VStack(alignment: .leading, spacing: 12) {
                    Text("AirPlay & Bluetooth")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    localRoute
                    airPlayRoutes
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Google Cast")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    if devices.isEmpty, cast?.isLocalNetworkDenied == true {
                        localNetworkOff
                    } else if devices.isEmpty {
                        HStack(spacing: 12) {
                            if cast != nil {
                                LoadingDots(size: .small, color: foreground).accessibilityLabel(
                                    "Looking for Cast devices")
                            }
                            Text(
                                cast == nil
                                    ? String(localized: "No Cast devices found")
                                    : String(localized: "Looking for Cast devices…")
                            )
                            .font(.subheadline)
                            .foregroundStyle(foreground.dimmed(SongTintedTheme.grayText))
                        }
                        .frame(minHeight: 44)
                    } else {
                        ForEach(devices) { device in
                            castDevice(device)
                                .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 8)))
                        }
                    }
                }
                // Devices found on the network join the list instead of popping in.
                .animation(reduceMotion ? nil : SongbirdMotion.list, value: devices.map(\.id))
                Text(
                    isOffline
                        ? LocalizedStringKey(
                            "You're offline. Cast needs your server."
                        )
                        : LocalizedStringKey(
                            "Cast devices must be able to reach your server."
                        )
                )
                .font(.footnote)
                .foregroundStyle(foreground.dimmed(SongTintedTheme.grayText))
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(isPopover ? 18 : 24)
            .padding(.top, isPopover ? 0 : 12)
            .phoneLandscapeReadingWidth()
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .reportsSheetHeight()
        .foregroundStyle(foreground)
        .modifier(
            PlayOnPresentation(
                isPopover: isPopover, artworkURL: track?.artworkURL, isPlaying: player?.isPlaying ?? false,
                detents: dynamicTypeSize.isAccessibilitySize || isPhoneLandscape ? [.large] : [.height(620), .large]
            )
        )
        .onAppear {
            audioRoute = .current
            cast?.beginDiscovery()
        }
        .onDisappear { cast?.endDiscovery() }
        .onChange(of: scenePhase) { if scenePhase == .active { cast?.lookAgain() } }
        .alert(
            cast?.failure?.title ?? String(localized: "Couldn't connect"),
            isPresented: Binding(
                get: { cast?.failure != nil },
                set: { if !$0 { cast?.dismissFailure() } }
            ),
            presenting: cast?.failure
        ) { _ in
            Button("OK", role: .cancel) { cast?.dismissFailure() }
        } message: { failure in
            Text(failure.message)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)
        ) { _ in
            audioRoute = .current
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            ArtworkImage(url: track?.artworkURL, cornerRadius: SongbirdRadius.coverRow)
                .frame(width: 60, height: 60)
            VStack(alignment: .leading, spacing: 3) {
                Text("Play on")
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                if let track {
                    Text(MediaTitleFormatting.song(track.title))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text(MediaTitleFormatting.artist(track.artist))
                        .font(.caption)
                        .foregroundStyle(foreground.dimmed(SongTintedTheme.grayText))
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if !isPopover { SheetCloseButton { dismiss() } }
        }
    }

    private var localRoute: some View {
        Button {
            cast?.disconnect()
        } label: {
            routeLabel(
                name: audioRoute.name,
                subtitle: isLocal ? String(localized: "Current audio output") : nil,
                symbol: audioRoute.symbol,
                selected: isLocal
            )
            .padding(12)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isLocal ? .isSelected : [])
        .accessibilityHint(isLocal ? "" : String(localized: "Stop casting and play through this audio output"))
        .background(rowBackground(selected: isLocal))
    }

    private var airPlayRoutes: some View {
        ZStack {
            routeLabel(
                name: String(localized: "Other AirPlay & Bluetooth devices…"),
                subtitle: nil,
                symbol: "airplay.audio",
                selected: false
            )
            .padding(12)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .overlay {
            FullRowAirPlayPicker(label: String(localized: "Other AirPlay & Bluetooth devices…")) {
                cast?.disconnect()
            }
        }
        .background(rowBackground(selected: false))
    }

    /// Looking for devices finds nothing while iOS keeps Songbird off the local network, and only Settings changes it.
    private var localNetworkOff: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Allow Local Network for Songbird in Settings to find Cast devices.")
                .font(.subheadline)
                .foregroundStyle(foreground.dimmed(SongTintedTheme.grayText))
                .fixedSize(horizontal: false, vertical: true)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } label: {
                Text("Open Settings")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(mark)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private func castDevice(_ device: CastController.Device) -> some View {
        let selected = cast?.connectedDevice?.id == device.id
        let connecting = cast?.connectingDevice?.id == device.id
        return VStack(spacing: 0) {
            Button {
                cast?.connect(to: device)
            } label: {
                routeLabel(
                    name: device.name,
                    subtitle: connecting ? String(localized: "Connecting…") : device.model,
                    symbol: castSymbol(for: device),
                    selected: selected,
                    connecting: connecting
                )
                .padding(12)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(selected || cast?.connectingDevice != nil || isOffline)
            .accessibilityAddTraits(selected ? .isSelected : [])
            if selected {
                Divider().overlay(foreground.opacity(0.1)).padding(.horizontal, 12)
                Button("Disconnect") { cast?.disconnect() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(mark)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .buttonStyle(.plain)
                    .accessibilityLabel("Disconnect from \(device.name)")
            }
        }
        .background(rowBackground(selected: selected))
    }

    private func routeLabel(
        name: String, subtitle: String?, symbol: String, selected: Bool, connecting: Bool = false
    ) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // The icon and the mark take a line of their own above the name: beside it, at the largest sizes
                // they left so little room that "This iPhone" broke mid-word.
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        routeSymbol(symbol)
                        Spacer(minLength: 0)
                        routeMark(selected: selected, connecting: connecting)
                    }
                    routeNames(name: name, subtitle: subtitle, selected: selected)
                }
            } else {
                HStack(spacing: 14) {
                    routeSymbol(symbol)
                    routeNames(name: name, subtitle: subtitle, selected: selected)
                    Spacer(minLength: 0)
                    routeMark(selected: selected, connecting: connecting)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func routeSymbol(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.title3)
            .frame(width: 44, height: 44)
            .glassEffect(.regular, in: .circle)
            .accessibilityHidden(true)
    }

    private func routeNames(name: String, subtitle: String?, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name)
                .font(.body.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle, !subtitle.isEmpty {
                // A row's fill is lighter than the sheet, and the chosen one's lighter still: the gray has to be
                // stronger there to stay readable.
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(foreground.dimmed(selected ? 0.92 : 0.84))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func routeMark(selected: Bool, connecting: Bool) -> some View {
        if connecting {
            LoadingDots(size: .small)
                .accessibilityLabel("Connecting")
        } else if selected {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(mark)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(foreground.dimmed(0.45))
                .accessibilityHidden(true)
        }
    }

    private func rowBackground(selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: SongbirdRadius.card)
            .fill(selected ? mark.opacity(isPopover ? 0.1 : 0.18) : foreground.opacity(isPopover ? 0.045 : 0.1))
            .overlay {
                RoundedRectangle(cornerRadius: SongbirdRadius.card)
                    .strokeBorder(selected ? mark : .clear, lineWidth: 1.5)
            }
    }

    private func castSymbol(for device: CastController.Device) -> String {
        if device.isGroup { return "hifispeaker.2.fill" }
        let model = device.model?.lowercased() ?? ""
        return model.contains("audio") || model.contains("speaker") || model.contains("home") || model.contains("nest")
            ? "hifispeaker.fill" : "tv"
    }
}

/// Where the audio goes, known without asking. The system's answer comes from another process, and every Play On button
/// waited for it on the main thread as it was made, in the player's opening too. Only the very first one still does.
@MainActor
@Observable
final class PlayOnAudioRouteWatch {
    static let shared = PlayOnAudioRouteWatch()

    private(set) var route = PlayOnAudioRoute.current
    @ObservationIgnored private var asking: Task<Void, Never>?

    private init() {
        // Lasts as long as the app.
        _ = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil
        ) { _ in
            Task { @MainActor in Self.shared.refresh() }
        }
    }

    /// Asks again away from the main thread. A button does so as it shows: a change while the app slept may have
    /// passed unannounced.
    func refresh() {
        // The newest question has the newest answer.
        asking?.cancel()
        asking = Task {
            let outputs = await Task.detached { PlayOnAudioRoute.outputs }.value
            guard !Task.isCancelled else { return }
            let current = PlayOnAudioRoute(outputs: outputs)
            if current != route { route = current }
        }
    }
}

@MainActor
struct PlayOnAudioRoute: Equatable {
    struct Output: Sendable {
        let port: AVAudioSession.Port
        let name: String
    }

    let name: String
    let symbol: String
    let isBuiltIn: Bool

    /// The Now Playing button's glyph: the device itself, or AirPlay while the phone plays on its own speaker.
    var buttonSymbol: String { isBuiltIn ? "airplay.audio" : symbol }

    static var current: Self { Self(outputs: outputs) }

    /// What the audio comes out of now. Waits for another process.
    nonisolated static var outputs: [Output] {
        AVAudioSession.sharedInstance().currentRoute.outputs.map { Output(port: $0.portType, name: $0.portName) }
    }

    init(outputs: [Output]) {
        let builtIn: Set<AVAudioSession.Port> = [.builtInSpeaker, .builtInReceiver]
        if outputs.allSatisfy({ builtIn.contains($0.port) }) {
            let isTablet = UIDevice.current.userInterfaceIdiom == .pad
            name = isTablet ? String(localized: "This iPad") : String(localized: "This iPhone")
            symbol = isTablet ? "ipad" : "iphone"
            isBuiltIn = true
        } else {
            name = outputs.map(\.name).joined(separator: ", ")
            symbol = Self.symbol(port: outputs.first?.port, name: outputs.first?.name ?? "")
            isBuiltIn = false
        }
    }

    /// iOS names the device but not its kind, so the name decides between AirPods models, HomePods and speakers.
    static func symbol(port: AVAudioSession.Port?, name: String) -> String {
        let name = name.lowercased()
        let candidate: String =
            switch port {
            case .some(.carAudio): "car"
            case .some(.headphones),
                .some(.usbAudio) where name.contains("headphone"):
                "headphones"
            case .some(.HDMI): "tv"
            case .some(.airPlay):
                name.contains("homepod mini")
                    ? "homepod.mini"
                    : name.contains("homepod")
                        ? "homepod"
                        : name.contains("apple tv")
                            ? "appletv"
                            : name.contains("tv")
                                ? "tv"
                                : "hifispeaker"
            case .some(.bluetoothA2DP), .some(.bluetoothHFP), .some(.bluetoothLE):
                name.contains("airpods max")
                    ? "airpods.max"
                    : name.contains("airpods pro")
                        ? "airpods.pro"
                        : name.contains("airpods")
                            ? "airpods"
                            : name.contains("beats")
                                ? "beats.headphones"
                                : ["speaker", "soundlink", "boom", "jbl", "sonos", "flip", "charge", "bose home"]
                                    .contains(where: name.contains)
                                    ? "hifispeaker"
                                    : "headphones"
            default: "hifispeaker"
            }
        // A glyph this iOS doesn't have would draw nothing.
        return UIImage(systemName: candidate) == nil ? "headphones" : candidate
    }
}

private struct FullRowAirPlayPicker: UIViewRepresentable {
    let label: String
    let onRouteChanged: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onRouteChanged: onRouteChanged) }

    func makeUIView(context: Context) -> FullRowRoutePickerView {
        let picker = FullRowRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = .clear
        picker.activeTintColor = .clear
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIView(_ picker: FullRowRoutePickerView, context: Context) {
        picker.routeLabel = label
        context.coordinator.onRouteChanged = onRouteChanged
        picker.setNeedsLayout()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: FullRowRoutePickerView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency AVRoutePickerViewDelegate {
        var onRouteChanged: @MainActor () -> Void
        private var initialRouteIDs: [String] = []

        init(onRouteChanged: @escaping @MainActor () -> Void) {
            self.onRouteChanged = onRouteChanged
        }

        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            initialRouteIDs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.uid)
        }

        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            let routeIDs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.uid)
            if routeIDs != initialRouteIDs { onRouteChanged() }
        }
    }
}

private final class FullRowRoutePickerView: AVRoutePickerView {
    var routeLabel = ""

    override func layoutSubviews() {
        super.layoutSubviews()
        // Keep the system route control as the touch and accessibility target for the entire row.
        for case let control as UIControl in subviews {
            control.frame = bounds
            control.accessibilityLabel = routeLabel
        }
    }
}

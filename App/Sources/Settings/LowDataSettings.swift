import DesignSystem
import Network
import Observation
import ServerKit
import SongbirdModels
import SwiftUI

/// Low data mode as Settings shows it: Songbird's own switch, whether iOS's Low Data Mode is on for the connection in
/// use, and the stream quality the mode uses. It keeps `DataSaver`, which the rest of the app asks, up to date.
@MainActor
@Observable
final class LowDataModel {
    static let shared = LowDataModel()

    var isSwitchedOn: Bool {
        didSet { DataSaver.isSwitchedOn = isSwitchedOn }
    }
    var quality: StreamingQuality {
        didSet { DataSaver.quality = quality.rawValue }
    }
    /// iOS's Low Data Mode is on for the Wi-Fi network or the cellular plan in use.
    private(set) var systemIsOn = false

    var isOn: Bool { isSwitchedOn || systemIsOn }

    /// The qualities the mode can stream at: the listener's own choice still wins when it is smaller.
    static let qualities: [StreamingQuality] = [.normal, .low, .smallest]

    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        isSwitchedOn = DataSaver.isSwitchedOn
        quality = StreamingQuality(rawValue: DataSaver.quality) ?? .low
        monitor.pathUpdateHandler = { [weak self] path in
            let constrained = path.isConstrained
            DataSaver.systemIsOn = constrained
            Task { @MainActor [weak self] in
                guard let self, self.systemIsOn != constrained else { return }
                self.systemIsOn = constrained
            }
        }
        monitor.start(queue: DispatchQueue(label: "me.joshpatra.songbird.low-data"))
    }
}

/// Low data mode's rows in Settings: the switch with a line that says what it does, or that iOS turned it on, and
/// while it is on the quality songs stream at.
struct LowDataSettingsRows: View {
    @State private var model = LowDataModel.shared

    var body: some View {
        Toggle(isOn: Binding(get: { model.isSwitchedOn }, set: { model.isSwitchedOn = $0 })) {
            HStack(spacing: 12) {
                SettingsSymbol(name: "arrow.down.forward.and.arrow.up.backward")
                VStack(alignment: .leading, spacing: 0) {
                    SettingsRowText(text: String(localized: "Low data mode"))
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 60)
        .accessibilityLabel("Low data mode")
        .accessibilityHint(note)

        if model.isOn {
            SettingsDivider()
            SettingsRowMenu {
                Picker(
                    "Quality in low data mode", selection: Binding(get: { model.quality }, set: { model.quality = $0 })
                ) {
                    ForEach(LowDataModel.qualities, id: \.self) { quality in
                        Text(SettingsFormatting.qualityDescription(quality)).tag(quality)
                    }
                }
            } label: {
                SettingsValueRow(
                    title: String(localized: "Streams at"), value: SettingsFormatting.qualityDescription(model.quality),
                    opensMenu: true, symbol: "waveform"
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Quality in low data mode")
            .accessibilityValue(SettingsFormatting.qualityDescription(model.quality))
        }
    }

    private var note: String {
        if model.systemIsOn, !model.isSwitchedOn {
            return String(localized: "On now: iOS Low Data Mode is on for this connection")
        }
        return String(localized: "Smaller streams and covers, nothing loaded ahead")
    }
}

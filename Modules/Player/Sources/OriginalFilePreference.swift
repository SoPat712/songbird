import ServerKit

/// The networks on which service songs should use their original file.
public enum OriginalFilePreference: String, CaseIterable, Sendable {
    case always
    case wiFiOnly
    case never
}

public extension StreamingQualitySettings {
    /// A single selection backed by the existing per-network preferences.
    var originalFilePreference: OriginalFilePreference {
        get {
            if preferOriginalOnCellular { return .always }
            return preferOriginalOnWiFi ? .wiFiOnly : .never
        }
        set {
            preferOriginalOnWiFi = newValue != .never
            preferOriginalOnCellular = newValue == .always
        }
    }
}

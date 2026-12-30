import Foundation

/// When the line being sung also shows outside the app (`LyricsActivityBridge`): Settings › Lyrics on the Lock Screen.
/// iOS shows the same card on the phone and in the car, so whoever reads along in the player and wants it only for the
/// drive has it start and end with CarPlay.
enum LyricsCardSetting: CaseIterable, Sendable {
    case off, inCar, always

    /// A switch until the car got its own choice: whoever had it on keeps it on everywhere.
    static let isOnKey = "nowPlaying.lyricsOnLockScreen"
    static let onlyInCarKey = "nowPlaying.lyricsOnlyInCar"

    init(isOn: Bool, onlyInCar: Bool) {
        self = !isOn ? .off : onlyInCar ? .inCar : .always
    }

    /// Also reads a launch argument's "YES" or "NO"; unset is off.
    static func saved(in defaults: UserDefaults = .standard) -> Self {
        Self(isOn: defaults.bool(forKey: isOnKey), onlyInCar: defaults.bool(forKey: onlyInCarKey))
    }

    var isOn: Bool { self != .off }
    var onlyInCar: Bool { self == .inCar }

    func shows(isInCar: Bool) -> Bool {
        switch self {
        case .off: false
        case .inCar: isInCar
        case .always: true
        }
    }

    var name: String {
        switch self {
        case .off: String(localized: "Off", comment: "Lyrics on the Lock Screen are never shown.")
        case .inCar:
            String(
                localized: "With CarPlay", comment: "Lyrics on the Lock Screen show only while CarPlay is connected.")
        case .always: String(localized: "Always", comment: "Lyrics on the Lock Screen show with every song.")
        }
    }
}

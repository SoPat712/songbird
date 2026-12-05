import SwiftUI
import UIKit
import WatchKit

/// The iPhone's volume on the Digital Crown: WatchKit's companion volume control. It takes the crown while
/// `isFocused` (Now Playing on screen) and gives it back for scrolling elsewhere.
struct VolumeControl: WKInterfaceObjectRepresentable {
    var isFocused: Bool

    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl {
        let control = WKInterfaceVolumeControl(origin: .companion)
        control.setTintColor(UIColor(red: 0x9D / 255, green: 0x8C / 255, blue: 1, alpha: 1))
        return control
    }

    func updateWKInterfaceObject(_ control: WKInterfaceVolumeControl, context: Context) {
        // Focus moves after the control is on screen; asking during the same update does nothing.
        let isFocused = isFocused
        Task { @MainActor in
            if isFocused { control.focus() } else { control.resignFocus() }
        }
    }
}

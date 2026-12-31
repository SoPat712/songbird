import SwiftUI
import UIKit

/// Holding a line of lyrics that scroll. UIKit's own long press leaves the scrolling, the taps around the line and the
/// pinch for the text's size as they are.
struct LyricsLineHold: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let action: @MainActor () -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer { UILongPressGestureRecognizer() }

    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        if recognizer.state == .began { action() }
    }
}

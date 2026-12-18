import SwiftUI
import UIKit

/// Says when a finger is on a view and when the last one has left, without ever recognizing, delaying or cancelling
/// anything: buttons, their touch-and-hold menus and scrolling behave as if it weren't there. Attach with `.gesture`.
///
/// Search's results tracked the finger with a SwiftUI `DragGesture(minimumDistance: 0)` run simultaneously, and that
/// kept a song row's tap alive beside its menu: a hold of half a second to about 0.8 s opened the menu and played
/// the song as well (seen on a test phone with a 0.7 s touch). Now Playing has its own observer of
/// this kind, which also says where the touch began (`NowPlayingTouchObserver`).
struct PassiveTouchObserver: UIGestureRecognizerRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> PassiveTouchRecognizer {
        let recognizer = PassiveTouchRecognizer(target: nil, action: nil)
        recognizer.delegate = context.coordinator
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.onChange = onChange
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: PassiveTouchRecognizer, context: Context) {
        recognizer.onChange = onChange
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool { true }
    }
}

@MainActor
final class PassiveTouchRecognizer: UIGestureRecognizer {
    var onChange: @MainActor (Bool) -> Void = { _ in }
    private var activeTouches = Set<UITouch>()

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        let wasEmpty = activeTouches.isEmpty
        activeTouches.formUnion(touches)
        if wasEmpty { onChange(true) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        finish(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        finish(touches)
    }

    override func reset() {
        super.reset()
        if !activeTouches.isEmpty {
            activeTouches.removeAll()
            onChange(false)
        }
    }

    private func finish(_ touches: Set<UITouch>) {
        activeTouches.subtract(touches)
        if activeTouches.isEmpty {
            onChange(false)
            // Observing touches must never recognize or delay a tap, a hold or a scroll.
            state = .failed
        }
    }
}

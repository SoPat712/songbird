#if canImport(UIKit)
import UIKit

/// Takes the whole player down under a finger that comes at a slant. iOS's own pull does that only for one that goes
/// almost straight down: at 60 degrees the page stood still until the finger was gone.
@MainActor
final class NowPlayingSlantedPull {
    private weak var player: UIView?
    private var grip = CGPoint.zero
    private var dimming: UIView?
    /// Counts the pulls, so that the end of an earlier one's way back doesn't tidy up under the next.
    private var pull = 0

    var isActive: Bool { player != nil }

    /// `point` is where the finger came down, in `page`.
    func begin(in page: UIView, at point: CGPoint) {
        guard let player = Self.presentedView(holding: page) else { return }
        pull += 1
        self.player = player
        // Caught on its way back, the page goes on from where it shows.
        let shown = player.layer.presentation()?.affineTransform() ?? player.transform
        player.layer.removeAllAnimations()
        player.transform = shown
        grip = page.convert(point, to: player)
        player.clipsToBounds = true
        player.layer.cornerCurve = .continuous
        guard dimming == nil, let container = player.superview else { return }
        let dimming = UIView(frame: container.bounds)
        dimming.backgroundColor = .black
        dimming.alpha = Self.dimmest
        dimming.isUserInteractionEnabled = false
        container.insertSubview(dimming, belowSubview: player)
        self.dimming = dimming
    }

    func move(_ way: CGPoint) {
        guard let player else { return }
        let layout = Self.layout(way, grip: grip, size: player.bounds.size)
        player.transform = layout.transform
        player.layer.cornerRadius = layout.cornerRadius
        dimming?.alpha = Self.dimmest * layout.scale
    }

    /// Lets go: `close` starts the player's own way into the small one, which this only has to give the page back to.
    func end(closes: Bool, velocity: CGPoint, close: () -> Void) {
        guard let player else {
            if closes { close() }
            return
        }
        self.player = nil
        let pull = pull
        let left = max(40, player.transform.ty)
        if closes { close() }
        UIView.animate(
            springDuration: closes ? 0.3 : 0.4, bounce: closes ? 0 : 0.12,
            initialSpringVelocity: closes ? 0 : min(8, max(-8, -velocity.y / left)), delay: 0,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            player.transform = .identity
            self.dimming?.alpha = 0
        } completion: { _ in
            guard self.pull == pull else { return }
            player.layer.cornerRadius = 0
            player.clipsToBounds = false
            self.dimming?.removeFromSuperview()
            self.dimming = nil
        }
    }

    private static let dimmest: CGFloat = 0.3
    private nonisolated static let roundest: CGFloat = 48

    struct Layout: Equatable {
        let scale: CGFloat
        let transform: CGAffineTransform
        let cornerRadius: CGFloat
    }

    /// The point under the finger stays under it while the page grows smaller around it.
    nonisolated static func layout(_ way: CGPoint, grip: CGPoint, size: CGSize) -> Layout {
        // Above where it began there is nothing to pull: the page gives a little.
        let down = way.y > 0 ? way.y : way.y * 0.15
        let share = max(0, min(1, down / max(1, size.height)))
        let scale = 1 - 0.6 * share
        let across = way.x * min(1, max(0, down) / 60)
        return Layout(
            scale: scale,
            transform: CGAffineTransform(
                a: scale, b: 0, c: 0, d: scale,
                tx: across + (1 - scale) * (grip.x - size.width / 2),
                ty: down + (1 - scale) * (grip.y - size.height / 2)),
            cornerRadius: min(roundest, max(0, down)))
    }

    private static func presentedView(holding page: UIView) -> UIView? {
        var responder: UIResponder? = page
        while let current = responder {
            if let controller = current as? UIViewController, controller.parent == nil,
                controller.presentingViewController != nil, !controller.isBeingPresented, !controller.isBeingDismissed
            {
                return controller.view
            }
            responder = current.next
        }
        return nil
    }
}
#endif

import CoreGraphics
import Foundation
import QuartzCore

struct NowPlayingPanePresentation: Sendable {
    var isMounted = false
    var opacity = 0.0
    var scale: CGFloat = 1
    var offset: CGFloat = 0
    var shift: CGFloat = 0
    var rise: CGFloat = 0

    static let visible = NowPlayingPanePresentation(isMounted: true, opacity: 1)

    /// The same place and look, mounted or not.
    func isAt(_ other: NowPlayingPanePresentation) -> Bool {
        opacity == other.opacity && scale == other.scale && offset == other.offset && shift == other.shift
            && rise == other.rise
    }

    func transform(height: CGFloat) -> CGAffineTransform {
        CGAffineTransform(scaleX: scale, y: scale)
            .concatenating(CGAffineTransform(translationX: shift, y: offset + height * rise))
    }
}

enum NowPlayingRisePane: Equatable, Sendable {
    case lyrics, queue

    var anchor: CGPoint {
        CGPoint(x: 0.5, y: self == .lyrics ? 0.3 : 0.5)
    }

    func presentation(isVisible: Bool) -> NowPlayingPanePresentation {
        NowPlayingPanePresentation(
            isMounted: true, opacity: isVisible ? 1 : 0,
            scale: self == .lyrics && !isVisible ? 0.93 : 1,
            rise: self == .queue && !isVisible ? 1 : 0
        )
    }
}

enum NowPlayingPaneSpring {
    static func animation(keyPath: String) -> CASpringAnimation {
        let spring = CASpringAnimation(keyPath: keyPath)
        let frequency = 2 * CGFloat.pi / 0.42
        let stiffness = frequency * frequency
        spring.mass = 1
        spring.stiffness = stiffness
        spring.damping = 2 * sqrt(stiffness)
        spring.duration = spring.settlingDuration
        return spring
    }
}

struct NowPlayingCoverTransition: Equatable, Sendable {
    let id = UUID()
    let isCompact: Bool

    var duration: CFTimeInterval { isCompact ? 0.38 : 0.35 }
    var timing: CAMediaTimingFunction {
        isCompact
            ? CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)
            : CAMediaTimingFunction(controlPoints: 0.3, 0, 0.2, 1)
    }
}

struct NowPlayingCoverGeometry: Equatable, Sendable {
    let coverSide: CGFloat
    let compactHeader: CGRect
    let expandedHeader: CGRect
    let expandedCover: CGPoint
    let compactCover: CGPoint

    /// The cover's side beside the title in lyrics and Up next. 68 pt, up from 56, closer to Apple Music.
    static let compactSide: CGFloat = 68
    /// Its corner radius at that size.
    /// A cover on a tile (`SongbirdRadius.cover`), written out: this file is also compiled into the macOS tests,
    /// which can't import the design module.
    static let compactCornerRadius: CGFloat = 10
    /// Where the title starts beside it: the 24 pt inset, the cover and a 12 pt gap.
    static let compactHeaderLeading: CGFloat = 24 + compactSide + 12

    init(width: CGFloat, stageHeight: CGFloat, compactHeight: CGFloat, expandedHeight: CGFloat) {
        coverSide = min(330, max(1, width - 60))
        let headerHeight = max(Self.compactSide, compactHeight)
        let blockHeight = 34 + coverSide + 26 + expandedHeight
        let inset = max(0, (stageHeight - blockHeight - 30) / 2)
        expandedCover = CGPoint(x: (width - coverSide) / 2, y: inset + 34)
        compactCover = CGPoint(x: 24, y: (headerHeight - Self.compactSide) / 2)
        compactHeader = CGRect(
            x: Self.compactHeaderLeading, y: 0, width: max(1, width - Self.compactHeaderLeading - 24),
            height: headerHeight
        )
        expandedHeader = CGRect(
            x: 28, y: inset + 34 + coverSide + 26, width: max(1, width - 56), height: expandedHeight)
    }
}

/// Owns the cover's explicit animation independently of SwiftUI transactions and header task timing.
@MainActor
struct NowPlayingCoverMotion {
    private var isCompact: Bool?

    mutating func update(
        layer: CALayer, geometry: NowPlayingCoverGeometry, isCompact: Bool,
        transition: NowPlayingCoverTransition?
    ) {
        let changesMode = self.isCompact != isCompact
        let moves = self.isCompact != nil && changesMode && transition?.isCompact == isCompact
        self.isCompact = isCompact
        let current = layer.presentation() ?? layer
        let fromPosition = current.position
        let fromTransform = current.transform
        let position = isCompact ? geometry.compactCover : geometry.expandedCover
        let scale = isCompact ? NowPlayingCoverGeometry.compactSide / geometry.coverSide : 1
        let transform = CATransform3DMakeScale(scale, scale, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.position = position
        layer.transform = transform
        CATransaction.commit()
        if moves, let transition {
            let movement = CABasicAnimation(keyPath: "position")
            #if os(macOS)
            movement.fromValue = NSValue(point: fromPosition)
            movement.toValue = NSValue(point: position)
            #else
            movement.fromValue = NSValue(cgPoint: fromPosition)
            movement.toValue = NSValue(cgPoint: position)
            #endif
            let growth = CABasicAnimation(keyPath: "transform")
            growth.fromValue = NSValue(caTransform3D: fromTransform)
            growth.toValue = NSValue(caTransform3D: transform)
            let group = CAAnimationGroup()
            group.duration = transition.duration
            movement.duration = group.duration
            growth.duration = group.duration
            group.animations = [movement, growth]
            group.timingFunction = transition.timing
            layer.add(group, forKey: "cover")
        } else if changesMode {
            layer.removeAnimation(forKey: "cover")
        }
    }
}

#if canImport(UIKit)
import SwiftUI
import UIKit

/// Keeps each portrait pane mounted while its container's layer runs the mode switch.
@MainActor
struct NowPlayingPaneHost<Content: View>: UIViewControllerRepresentable {
    let pane: NowPlayingRisePane
    let presentation: NowPlayingPanePresentation
    let height: CGFloat
    let riseID: UUID?
    let coverTransition: NowPlayingCoverTransition?
    let isInteractive: Bool
    let content: Content

    init(
        pane: NowPlayingRisePane, presentation: NowPlayingPanePresentation, height: CGFloat,
        riseID: UUID?, coverTransition: NowPlayingCoverTransition? = nil,
        isInteractive: Bool, @ViewBuilder content: () -> Content
    ) {
        self.pane = pane
        self.presentation = presentation
        self.height = height
        self.riseID = riseID
        self.coverTransition = coverTransition
        self.isInteractive = isInteractive
        self.content = content()
    }

    func makeUIViewController(context: Context) -> NowPlayingPaneHostController {
        let initial: NowPlayingPanePresentation
        if riseID != nil || (pane == .queue && coverTransition != nil) {
            initial = pane.presentation(isVisible: false)
        } else if coverTransition?.isCompact == true, presentation.opacity > 0 {
            initial = NowPlayingPanePresentation(isMounted: true, offset: 28)
        } else {
            initial = presentation
        }
        return NowPlayingPaneHostController(
            content: hosted(context.environment),
            presentation: initial,
            height: height, anchor: height > 0 ? pane.anchor : CGPoint(x: 0.5, y: 0.5)
        )
    }

    func updateUIViewController(_ controller: NowPlayingPaneHostController, context: Context) {
        controller.host.rootView = hosted(context.environment)
        controller.view.isUserInteractionEnabled = isInteractive
        controller.view.accessibilityElementsHidden = !isInteractive
        controller.update(
            presentation: presentation, height: height,
            anchor: height > 0 ? pane.anchor : CGPoint(x: 0.5, y: 0.5), riseID: riseID,
            coverTransition: coverTransition, slidesWithCover: pane == .queue,
            animate: { changes in context.animate(changes: changes) },
            animatesChanges: !context.transaction.disablesAnimations && context.transaction.animation != nil
        )
    }

    private func hosted(_ environment: EnvironmentValues) -> AnyView {
        // Hosting controllers start a new tree; forward the inherited objects and values together.
        AnyView(content.environment(\.self, environment))
    }
}

@MainActor
final class NowPlayingPaneHostController: UIViewController {
    let host: UIHostingController<AnyView>
    private let surface = UIView()
    private var anchor: CGPoint
    private var riseID: UUID?
    private var coverTransition: NowPlayingCoverTransition?

    init(content: AnyView, presentation: NowPlayingPanePresentation, height: CGFloat, anchor: CGPoint) {
        host = UIHostingController(rootView: content)
        self.anchor = anchor
        super.init(nibName: nil, bundle: nil)
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        view.backgroundColor = .clear
        view.addSubview(surface)
        addChild(host)
        surface.addSubview(host.view)
        host.didMove(toParent: self)
        setModel(transform: presentation.transform(height: height), opacity: Float(presentation.opacity))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = CGRect(origin: .zero, size: view.bounds.size)
        let position = CGPoint(
            x: view.bounds.minX + view.bounds.width * anchor.x,
            y: view.bounds.minY + view.bounds.height * anchor.y
        )
        guard
            surface.bounds != bounds || surface.layer.anchorPoint != anchor
                || surface.layer.position != position || host.view.frame != bounds
        else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.bounds = bounds
        surface.layer.anchorPoint = anchor
        surface.layer.position = position
        if host.view.frame != bounds { host.view.frame = bounds }
        CATransaction.commit()
    }

    func update(
        presentation: NowPlayingPanePresentation, height: CGFloat, anchor: CGPoint, riseID: UUID?,
        coverTransition: NowPlayingCoverTransition?, slidesWithCover: Bool = false,
        animate: (_ changes: () -> Void) -> Void, animatesChanges: Bool
    ) {
        let animatesRise = riseID != nil && riseID != self.riseID
        let stopsRise = riseID == nil && self.riseID != nil
        self.riseID = riseID
        let animatesCover = coverTransition != nil && coverTransition != self.coverTransition
        self.coverTransition = coverTransition
        if anchor != self.anchor {
            self.anchor = anchor
            view.setNeedsLayout()
        }
        let transform = presentation.transform(height: height)
        let opacity = Float(presentation.opacity)
        let layer = surface.layer
        guard animatesCover || stopsRise || surface.transform != transform || layer.opacity != opacity else { return }
        // Read before replacing either animation or model values, including on a mid-spring reversal.
        let current = layer.presentation() ?? layer
        let fromTransform = current.transform
        let fromOpacity = current.opacity
        layer.removeAllAnimations()
        // Up next comes and goes with the cover the way it does with the lyrics: sliding up from under the stage
        // and back down, on the same spring (it used to fade in after the cover).
        let slides = animatesRise || (animatesCover && slidesWithCover)
        if animatesCover, let coverTransition, !slides {
            setModel(transform: transform, opacity: opacity)
            let entering = coverTransition.isCompact && opacity > 0
            let movement = CABasicAnimation(keyPath: "transform")
            movement.fromValue = NSValue(
                caTransform3D: entering && fromOpacity == 0
                    ? CATransform3DMakeTranslation(0, 28, 0) : fromTransform)
            movement.toValue = NSValue(caTransform3D: CATransform3DMakeAffineTransform(transform))
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = fromOpacity
            fade.toValue = opacity
            let group = CAAnimationGroup()
            group.duration = entering ? coverTransition.duration : 0.2
            movement.duration = group.duration
            fade.duration = group.duration
            group.animations = [movement, fade]
            group.timingFunction = entering ? coverTransition.timing : CAMediaTimingFunction(name: .easeOut)
            group.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + (entering ? 0.12 : 0)
            group.fillMode = .backwards
            layer.add(group, forKey: "cover")
        } else if slides {
            setModel(transform: transform, opacity: opacity)
            let movement = NowPlayingPaneSpring.animation(keyPath: "transform")
            movement.fromValue = NSValue(caTransform3D: fromTransform)
            movement.toValue = NSValue(caTransform3D: CATransform3DMakeAffineTransform(transform))
            let fade = NowPlayingPaneSpring.animation(keyPath: "opacity")
            fade.fromValue = fromOpacity
            fade.toValue = opacity
            let group = CAAnimationGroup()
            group.animations = [movement, fade]
            group.duration = movement.duration
            #if DEBUG
            // `-SongbirdDebugSlowPanes 8`: the slide runs that many times slower, so a screenshot catches it midway.
            let slowed = UserDefaults.standard.float(forKey: "SongbirdDebugSlowPanes")
            if slowed > 1 {
                group.speed = 1 / slowed
                group.duration = movement.duration
            }
            #endif
            layer.add(group, forKey: "rise")
        } else if animatesChanges {
            // Preserve the cover transition's SwiftUI curve without animating a SwiftUI view effect.
            setModel(transform: CATransform3DGetAffineTransform(fromTransform), opacity: fromOpacity)
            animate {
                surface.transform = transform
                surface.alpha = CGFloat(opacity)
            }
        } else {
            setModel(transform: transform, opacity: opacity)
        }
    }

    private func setModel(transform: CGAffineTransform, opacity: Float) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.transform = transform
        surface.alpha = CGFloat(opacity)
        CATransaction.commit()
    }
}

/// Hosts the portrait header at fixed sizes; only its layers move during a cover switch.
@MainActor
struct NowPlayingCoverHost<Cover: View, Compact: View, Expanded: View>: UIViewControllerRepresentable {
    let geometry: NowPlayingCoverGeometry
    let isCompact: Bool
    let compactOpacity: Double
    let expandedOpacity: Double
    let transition: NowPlayingCoverTransition?
    let cover: Cover
    let compact: Compact
    let expanded: Expanded

    func makeUIViewController(context: Context) -> NowPlayingCoverHostController {
        NowPlayingCoverHostController(
            cover: hosted(cover, context.environment), compact: hosted(compact, context.environment),
            expanded: hosted(expanded, context.environment)
        )
    }

    func updateUIViewController(_ controller: NowPlayingCoverHostController, context: Context) {
        controller.cover.rootView = hosted(cover, context.environment)
        controller.compact.rootView = hosted(compact, context.environment)
        controller.expanded.rootView = hosted(expanded, context.environment)
        controller.update(
            geometry: geometry, isCompact: isCompact, compactOpacity: compactOpacity, expandedOpacity: expandedOpacity,
            transition: transition
        )
    }

    private func hosted<V: View>(_ content: V, _ environment: EnvironmentValues) -> AnyView {
        AnyView(content.environment(\.self, environment))
    }
}

@MainActor
final class NowPlayingCoverHostController: UIViewController {
    let cover: UIHostingController<AnyView>
    let compact: UIHostingController<AnyView>
    let expanded: UIHostingController<AnyView>
    // SwiftUI owns its hosting view's layer. Animate a separate UIKit surface so content updates cannot
    // overwrite the cover's transform or remove the return-to-cover animation.
    private let coverSurface = UIView()
    private var coverMotion = NowPlayingCoverMotion()
    private var geometry: NowPlayingCoverGeometry?

    init(cover: AnyView, compact: AnyView, expanded: AnyView) {
        self.cover = UIHostingController(rootView: cover)
        self.compact = UIHostingController(rootView: compact)
        self.expanded = UIHostingController(rootView: expanded)
        super.init(nibName: nil, bundle: nil)
        view = NowPlayingHeaderSurface()
        view.clipsToBounds = true
        for host in [self.expanded, self.compact, self.cover] {
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            host.view.autoresizingMask = []
            addChild(host)
            if host === self.cover {
                view.addSubview(coverSurface)
                coverSurface.addSubview(host.view)
            } else {
                view.addSubview(host.view)
            }
            host.didMove(toParent: self)
        }
        coverSurface.layer.anchorPoint = .zero
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(
        geometry: NowPlayingCoverGeometry, isCompact: Bool,
        compactOpacity: Double, expandedOpacity: Double, transition: NowPlayingCoverTransition?
    ) {
        let resized = self.geometry != geometry
        self.geometry = geometry
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if resized {
            coverSurface.bounds = CGRect(x: 0, y: 0, width: geometry.coverSide, height: geometry.coverSide)
            cover.view.frame = coverSurface.bounds
            compact.view.frame = geometry.compactHeader
            expanded.view.frame = geometry.expandedHeader
        }
        CATransaction.commit()
        coverMotion.update(layer: coverSurface.layer, geometry: geometry, isCompact: isCompact, transition: transition)
        fade(compact.view, to: Float(compactOpacity), animated: transition != nil)
        fade(expanded.view, to: Float(expandedOpacity), animated: transition != nil)
        compact.view.isUserInteractionEnabled = isCompact && compactOpacity > 0
        compact.view.accessibilityElementsHidden = !isCompact || compactOpacity == 0
        expanded.view.isUserInteractionEnabled = !isCompact && expandedOpacity > 0
        expanded.view.accessibilityElementsHidden = isCompact || expandedOpacity == 0
    }

    private func fade(_ view: UIView, to opacity: Float, animated: Bool) {
        let layer = view.layer
        guard layer.opacity != opacity else { return }
        let from = layer.presentation()?.opacity ?? layer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = opacity
        CATransaction.commit()
        layer.removeAnimation(forKey: "fade")
        if animated {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = from
            fade.toValue = opacity
            fade.duration = 0.15
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fade, forKey: "fade")
        }
    }
}

@MainActor
private final class NowPlayingHeaderSurface: UIView {
    // Empty header space belongs to the lyrics and queue underneath it.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}
#endif

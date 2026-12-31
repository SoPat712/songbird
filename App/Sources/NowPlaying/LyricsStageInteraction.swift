import DesignSystem
import LyricsKit
import PlaybackEngine
import Player
import SwiftUI
import UIKit
import os

// Taps, long presses, the pointer and VoiceOver on the lyrics stage: a UIKit view over the drawn lines.

struct LyricsStageInteraction: UIViewRepresentable {
    let scene: LyricsStageScene
    let isEnabled: Bool
    let isTabletLayout: Bool
    let onPanBegan: @MainActor (LyricsControlsPolicy.ScrollDirection) -> Void
    let onPanEnded: @MainActor () -> Void
    let onTap: @MainActor (CGPoint) -> Void
    let onAccessibilityFocus: @MainActor (Int) -> Void
    let onAccessibilityScroll: @MainActor (UIAccessibilityScrollDirection) -> Bool
    let onAccessibilityActivate: @MainActor (Int) -> Bool
    /// A line was held, by its place in the lyrics; nil where holding one does nothing.
    let onHoldLine: (@MainActor (Int) -> Void)?

    func makeUIView(context: Context) -> LyricsStageInteractionView { LyricsStageInteractionView(frame: .zero) }

    func updateUIView(_ view: LyricsStageInteractionView, context: Context) {
        view.onPanBegan = onPanBegan
        view.onPanEnded = onPanEnded
        view.onTap = onTap
        view.onAccessibilityFocus = onAccessibilityFocus
        view.onAccessibilityScroll = onAccessibilityScroll
        view.onAccessibilityActivate = onAccessibilityActivate
        view.onHoldLine = onHoldLine
        view.isUserInteractionEnabled = isEnabled
        view.accessibilityElementsHidden = !isEnabled
        view.hoverIsEnabled = isEnabled && isTabletLayout
        view.configure(scene)
    }

    static func dismantleUIView(_ view: LyricsStageInteractionView, coordinator: ()) {
        if view.scene?.interactionView === view { view.scene?.interactionView = nil }
        view.hoverIsEnabled = false
        view.scene = nil
    }
}

@MainActor
final class LyricsStageInteractionView: UIView, UIGestureRecognizerDelegate, UIPointerInteractionDelegate {
    struct Element {
        let row: Int
        let value: LyricsStageAccessibilityElement
        var isVisible = false
    }

    weak var scene: LyricsStageScene?
    var onPanBegan: (@MainActor (LyricsControlsPolicy.ScrollDirection) -> Void)?
    var onPanEnded: (@MainActor () -> Void)?
    var onTap: (@MainActor (CGPoint) -> Void)?
    var onAccessibilityFocus: (@MainActor (Int) -> Void)?
    var onAccessibilityScroll: (@MainActor (UIAccessibilityScrollDirection) -> Bool)?
    var onAccessibilityActivate: (@MainActor (Int) -> Bool)?
    var onHoldLine: (@MainActor (Int) -> Void)?
    var hoverIsEnabled = false {
        didSet {
            guard hoverIsEnabled != oldValue else { return }
            pointerInteraction.isEnabled = hoverIsEnabled
            if !hoverIsEnabled {
                hoveredRow = nil
                pointerRegion = nil
                pointerLocation = nil
            }
        }
    }
    private var elements: [Element] = []
    private var labelRevision = -1
    private var selectedLine: Int?
    private let pointerPreview = UIView(frame: .zero)
    private lazy var pointerInteraction = UIPointerInteraction(delegate: self)
    private var hoveredRow: Int?
    private var pointerRegion: UIPointerRegion?
    private var pointerLocation: CGPoint?
    private var pointerUpdateIsPending = false
    private lazy var hold = UILongPressGestureRecognizer(target: self, action: #selector(hold(_:)))

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isAccessibilityElement = false
        pointerPreview.isUserInteractionEnabled = false
        pointerPreview.isAccessibilityElement = false
        addSubview(pointerPreview)
        pointerInteraction.isEnabled = false
        addInteraction(pointerInteraction)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        // A mouse's wheel and a trackpad scroll the lines as a finger does.
        pan.allowedScrollTypesMask = .all
        addGestureRecognizer(pan)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
        tap.require(toFail: pan)
        addGestureRecognizer(tap)
        addGestureRecognizer(hold)
    }

    required init?(coder: NSCoder) { return nil }

    func configure(_ scene: LyricsStageScene) {
        if self.scene !== scene {
            self.scene?.interactionView = nil
            self.scene = scene
            labelRevision = -1
            selectedLine = nil
            hoveredRow = nil
            pointerRegion = nil
            pointerLocation = nil
            pointerUpdateIsPending = false
            pointerInteraction.invalidate()
            scene.interactionView = self
            elements = scene.entries.compactMap { entry in
                guard entry.row != nil || entry.order == scene.entries.count - 1 else { return nil }
                let element = LyricsStageAccessibilityElement(accessibilityContainer: self)
                element.row = entry.order
                element.owner = self
                element.accessibilityTraits = entry.row?.line.start == nil ? .staticText : .button
                element.accessibilityElementsHidden = true
                element.accessibilityHint = entry.row?.line.start == nil ? nil : String(localized: "Play from here")
                if let line = entry.row?.index, onHoldLine != nil {
                    element.accessibilityCustomActions = [
                        UIAccessibilityCustomAction(name: String(localized: "Share as a Picture")) { [weak self] _ in
                            self?.onHoldLine?(line)
                            return true
                        }
                    ]
                }
                return Element(row: entry.order, value: element)
            }
            accessibilityElements = elements.map(\.value)
        }
        updateLabels(current: scene.currentRow.flatMap { scene.entries[$0].row?.index })
        updateFrames()
    }

    func updateLabels(current: Int?) {
        guard let scene else { return }
        let labelsChanged = labelRevision != scene.accessibilityRevision
        guard labelsChanged || selectedLine != current else { return }
        for element in elements {
            let entry = scene.entries[element.row]
            if let row = entry.row {
                if labelsChanged {
                    element.value.accessibilityLabel = row.accessibilityLabel(
                        translation: scene.presentation.translations[row.index])
                }
                if labelsChanged || row.index == current || row.index == selectedLine {
                    element.value.accessibilityTraits =
                        row.line.start == nil
                        ? .staticText
                        : row.index == current ? [.button, .selected] : .button
                }
            } else if labelsChanged {
                element.value.accessibilityLabel = scene.creditsLabel
            }
        }
        labelRevision = scene.accessibilityRevision
        selectedLine = current
    }

    func updateFrames() {
        guard let scene else { return }
        for index in elements.indices {
            let frame = scene.model.frame(at: elements[index].row)
            let visible = frame.intersects(bounds)
            guard visible || elements[index].isVisible else { continue }
            let target = frame.insetBy(dx: 0, dy: -max(0, 44 - frame.height) / 2)
            if elements[index].value.accessibilityFrameInContainerSpace != target {
                elements[index].value.accessibilityFrameInContainerSpace = target
            }
            elements[index].value.accessibilityElementsHidden = !visible
            elements[index].isVisible = visible
        }
        if let hoveredRow {
            let frame = scene.model.frame(at: hoveredRow)
            if pointerPreview.frame != frame { pointerPreview.frame = frame }
        }
        // A stationary pointer can cross rows while lyrics move; only that boundary needs a new region.
        if hoverIsEnabled, let pointerLocation, !pointerUpdateIsPending, pointerRow(at: pointerLocation) != hoveredRow {
            pointerUpdateIsPending = true
            pointerInteraction.invalidate()
        }
    }

    func pointerInteraction(
        _ interaction: UIPointerInteraction, regionFor request: UIPointerRegionRequest, defaultRegion: UIPointerRegion
    ) -> UIPointerRegion? {
        pointerLocation = bounds.contains(request.location) ? request.location : nil
        pointerUpdateIsPending = false
        guard hoverIsEnabled, let scene, let row = pointerRow(at: request.location) else {
            hoveredRow = nil
            pointerRegion = nil
            return nil
        }
        let frame = scene.model.frame(at: row)
        if hoveredRow != row || pointerRegion?.rect != frame {
            hoveredRow = row
            pointerPreview.frame = frame
            pointerRegion = UIPointerRegion(rect: frame, identifier: row)
        }
        return pointerRegion
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        guard hoverIsEnabled, hoveredRow != nil else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        let preview = UITargetedPreview(view: pointerPreview, parameters: parameters)
        return UIPointerStyle(effect: .highlight(preview))
    }

    func pointerInteraction(
        _ interaction: UIPointerInteraction, willExit region: UIPointerRegion,
        animator: any UIPointerInteractionAnimating
    ) {
        if region.identifier == hoveredRow.map(AnyHashable.init) {
            hoveredRow = nil
            pointerRegion = nil
            pointerLocation = nil
        }
    }

    private func pointerRow(at point: CGPoint) -> Int? {
        guard bounds.contains(point), let scene, let row = scene.model.hitTest(point),
            scene.entries[row].row?.line.start != nil, scene.model.frame(at: row).contains(point)
        else { return nil }
        return row
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let scrolled = onAccessibilityScroll?(direction) ?? false
        if scrolled { UIAccessibility.post(notification: .pageScrolled, argument: nil) }
        return scrolled
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // A finger that stopped the coasting lines often rests on them to read.
        if gestureRecognizer === hold { return !caughtMomentum && heldLine != nil }
        // A view is asked about the pans of the views around it as well: the player's pull to the side has rules of
        // its own, and refusing it here left the lyrics the one place it couldn't start.
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, pan.view === self else { return true }
        let velocity = pan.velocity(in: self)
        // A wheel has no speed yet at its first step, and only a trackpad scrolls sideways as well.
        if pan.numberOfTouches == 0 { return abs(velocity.y) >= abs(velocity.x) }
        return abs(velocity.y) > abs(velocity.x)
    }

    /// The pull under way comes from a wheel or a trackpad, not from a finger.
    private var isWheel = false

    @objc private func pan(_ recognizer: UIPanGestureRecognizer) {
        let time = PlaybackTimingAnchor.currentHostTime
        switch recognizer.state {
        case .began:
            isWheel = recognizer.numberOfTouches == 0
            // A finger moving up brings later lines in. A wheel's first step has a length before it has a speed.
            let speed = recognizer.velocity(in: self).y
            let way = isWheel && speed == 0 ? recognizer.translation(in: self).y : speed
            onPanBegan?(way < 0 ? .forward : .back)
        case .changed:
            scene?.model.pan(translation: recognizer.translation(in: self).y, at: time)
        case .ended:
            // One step of a wheel begins and ends without a change between.
            if isWheel { scene?.model.pan(translation: recognizer.translation(in: self).y, at: time) }
            scene?.model.endPan(velocity: recognizer.velocity(in: self).y, at: time)
            onPanEnded?()
        case .cancelled, .failed:
            scene?.model.endPan(velocity: 0, at: time)
            onPanEnded?()
        default:
            break
        }
    }

    /// A touch that lands while the lyrics coast from a throw stops them, and is not also a tap on the line under
    /// it (stopping the scroll jumped the song to that line).
    private var caughtMomentum = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        if let model = scene?.model, model.isCoasting {
            model.catchMomentum(at: PlaybackTimingAnchor.currentHostTime)
            caughtMomentum = true
        } else {
            caughtMomentum = false
        }
    }

    @objc private func tap(_ recognizer: UITapGestureRecognizer) {
        guard !caughtMomentum else {
            caughtMomentum = false
            return
        }
        onTap?(recognizer.location(in: self))
    }

    private var heldLine: Int? {
        guard onHoldLine != nil, let scene, let row = scene.model.hitTest(hold.location(in: self)) else { return nil }
        return scene.entries[row].row?.index
    }

    @objc private func hold(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, let heldLine else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onHoldLine?(heldLine)
    }
}

@MainActor
final class LyricsStageAccessibilityElement: UIAccessibilityElement {
    weak var owner: LyricsStageInteractionView?
    var row = 0

    override func accessibilityActivate() -> Bool {
        owner?.onAccessibilityActivate?(row) ?? false
    }

    override func accessibilityElementDidBecomeFocused() {
        super.accessibilityElementDidBecomeFocused()
        owner?.onAccessibilityFocus?(row)
    }
}

#Preview("Lyrics stage") {
    LyricsStage(
        lyrics: Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 0, start: 0, end: 5, text: "Drove all night with the windows down"),
                LyricLine(id: 1, start: 5, end: 10, text: "Two moons over Ohio", singer: "Juno"),
                LyricLine(id: 2, start: 10, end: 15, text: "I never learned the names of stars", singer: "Ada"),
                LyricLine(id: 3, start: 15, end: 20, text: "but I learned yours", singer: "Ada"),
            ]), position: 6, onSeek: { _ in }
    )
    .background(Color(red: 0.35, green: 0.09, blue: 0.19))
}

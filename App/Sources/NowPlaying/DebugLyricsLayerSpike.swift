#if DEBUG
import LyricsKit
import QuartzCore
import SwiftUI
import UIKit

/// `fixture-lyrics-layers`: the long fixture's lines as Core Animation layers. A line change commits its springs, fades
/// and blur crossfades once; the render server plays them, so the main thread does no per-frame work. A spike to measure
/// whether that holds 120 Hz on the phone. `-SongbirdDebugMainLoad` keeps the main thread busy to show the motion doesn't
/// depend on it.
struct DebugLyricsLayerSpike: View {
    let lyrics: Lyrics

    var body: some View {
        GeometryReader { geometry in
            LyricsLayerSpikeRepresentable(
                lines: lyrics.lines.map(\.text), columnWidth: max(1, geometry.size.width - 48)
            )
            .padding(.horizontal, 24)
        }
        .background(Color(red: 0.32, green: 0.05, blue: 0.16).ignoresSafeArea())
        .onAppear { DebugHitchProbe.startIfRequested() }
    }
}

private struct LyricsLayerSpikeRepresentable: UIViewRepresentable {
    let lines: [String]
    let columnWidth: CGFloat

    func makeUIView(context: Context) -> LyricsLayerSpikeView { LyricsLayerSpikeView(lines: lines) }

    func updateUIView(_ view: LyricsLayerSpikeView, context: Context) { view.prepare(columnWidth: columnWidth) }
}

@MainActor
final class LyricsLayerSpikeView: UIView {
    private struct Row {
        let container = CALayer()
        /// Index 0 is sharp; index n is blurred by n × 1.25 pt, today's step per line of distance.
        var levels: [CALayer] = []
        var height: CGFloat = 0
        var targetY: CGFloat = 0
    }

    private static let blurStep: CGFloat = 1.25
    private static let levelCount = 5
    private static let spacing: CGFloat = 26
    private static let drawingRoom: CGFloat = 16
    private static let activeScale: CGFloat = 33.0 / 30.0
    private let lines: [String]
    private var rows: [Row] = []
    private var columnWidth: CGFloat = 0
    private var current = 0
    private var timer: Task<Void, Never>?
    private var load: Task<Void, Never>?

    init(lines: [String]) {
        // Twenty lines are enough to fill the screen and keep the spike's images small.
        self.lines = Array(lines.prefix(20))
        super.init(frame: .zero)
        layer.masksToBounds = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func prepare(columnWidth: CGFloat) {
        guard columnWidth != self.columnWidth, columnWidth > 1 else { return }
        self.columnWidth = columnWidth
        rows.forEach { $0.container.removeFromSuperlayer() }
        rows = []
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard rows.isEmpty, columnWidth > 1, bounds.height > 0 else { return }
        build()
    }

    private func build() {
        rows.forEach { $0.container.removeFromSuperlayer() }
        rows = lines.map { makeRow($0) }
        current = 0
        layoutTargets()
        for index in rows.indices {
            CATransaction.performWithoutAnimation {
                rows[index].container.position = CGPoint(x: 0, y: rows[index].targetY)
                applyAppearance(index, animated: false)
            }
        }
        start()
    }

    private func makeRow(_ text: String) -> Row {
        var row = Row()
        row.container.anchorPoint = CGPoint(x: 0, y: 0)
        let scale = window?.screen.scale ?? 3
        for level in 0..<Self.levelCount {
            let radius = CGFloat(level) * Self.blurStep
            let content = Text(text)
                .font(.system(size: 30, weight: .heavy))
                .tracking(-0.3)
                .foregroundStyle(.white)
                .frame(width: columnWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(Self.drawingRoom)
                .blur(radius: radius)
            let renderer = ImageRenderer(content: content)
            // Blurred copies don't need full resolution.
            renderer.scale = level == 0 ? scale : max(1, scale / 2)
            guard let image = renderer.cgImage else { continue }
            let size = CGSize(
                width: CGFloat(image.width) / renderer.scale, height: CGFloat(image.height) / renderer.scale)
            let sublayer = CALayer()
            sublayer.contents = image
            sublayer.contentsScale = renderer.scale
            sublayer.frame = CGRect(origin: CGPoint(x: -Self.drawingRoom, y: -Self.drawingRoom), size: size)
            sublayer.opacity = level == 0 ? 1 : 0
            row.container.addSublayer(sublayer)
            row.levels.append(sublayer)
            row.height = size.height - 2 * Self.drawingRoom
        }
        row.container.bounds = CGRect(x: 0, y: 0, width: columnWidth, height: row.height)
        layer.addSublayer(row.container)
        return row
    }

    private func layoutTargets() {
        let anchor = bounds.height * 0.3
        var y = anchor
        for index in current..<rows.count {
            rows[index].targetY = y
            y += rows[index].height + Self.spacing
        }
        y = anchor
        for index in stride(from: current - 1, through: 0, by: -1) {
            y -= rows[index].height + Self.spacing
            rows[index].targetY = y
        }
    }

    private func start() {
        timer?.cancel()
        timer = Task { @MainActor [weak self] in
            for index in 1..<20 {
                do { try await Task.sleep(for: .milliseconds(2_200)) } catch { return }
                guard let self else { return }
                DebugHitchProbe.mark("line \(index)")
                self.advance(to: index)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugMainLoad"), load == nil {
            // 30 ms of main-thread work every 100 ms: a SwiftUI-driven renderer would drop frames under this.
            load = Task { @MainActor in
                while !Task.isCancelled {
                    let end = CACurrentMediaTime() + 0.03
                    while CACurrentMediaTime() < end {}
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
    }

    private func advance(to index: Int) {
        let previous = current
        current = index
        let oldTargets = rows.map(\.targetY)
        layoutTargets()
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        let firstVisible = max(0, index - 2)
        let stiffness = pow(2 * Double.pi / LyricsLineTransition.response, 2)
        let damping = 2 * LyricsLineTransition.dampingFraction * stiffness.squareRoot()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for row in rows.indices {
            // Additive: each new wave adds onto any still running, so rapid changes keep their velocity.
            let delta = oldTargets[row] - rows[row].targetY
            rows[row].container.position.y = rows[row].targetY
            if delta != 0 {
                let spring = CASpringAnimation(keyPath: "position.y")
                spring.isAdditive = true
                spring.fromValue = delta
                spring.toValue = 0
                spring.mass = 1
                spring.stiffness = stiffness
                spring.damping = damping
                spring.duration = spring.settlingDuration
                spring.beginTime =
                    now + LyricsLineTransition.delay(forRow: row, currentRow: index, firstVisibleRow: firstVisible)
                spring.fillMode = .backwards
                rows[row].container.add(spring, forKey: nil)
            }
            if row == index || row == previous || abs(row - index) <= Self.levelCount {
                applyAppearance(row, animated: true)
            }
        }
        CATransaction.commit()
    }

    private func applyAppearance(_ row: Int, animated: Bool) {
        let distance = abs(row - current)
        let level = min(distance, Self.levelCount - 1)
        let opacity: Float = row == current ? 1 : 0.5
        let scale: CGFloat = row == current ? Self.activeScale : 1
        let container = rows[row].container
        set(container, key: "opacity", to: opacity, duration: 0.25, animated: animated)
        for (index, sublayer) in rows[row].levels.enumerated() {
            set(
                sublayer, key: "opacity", to: index == level ? 1 : 0, duration: LyricsLineTransition.duration,
                animated: animated)
        }
        let transform = CATransform3DMakeScale(scale, scale, 1)
        if animated, !CATransform3DEqualToTransform(container.transform, transform) {
            let spring = CASpringAnimation(keyPath: "transform")
            spring.fromValue = container.presentation()?.transform ?? container.transform
            spring.toValue = transform
            spring.stiffness = pow(2 * Double.pi / LyricsLineTransition.response, 2)
            spring.damping = 2 * spring.stiffness.squareRoot()
            spring.duration = spring.settlingDuration
            container.add(spring, forKey: "scale")
        }
        container.transform = transform
    }

    private func set(_ target: CALayer, key: String, to value: Float, duration: TimeInterval, animated: Bool) {
        let from = target.presentation()?.opacity ?? target.opacity
        target.opacity = value
        guard animated, from != value else { return }
        let fade = CABasicAnimation(keyPath: key)
        fade.fromValue = from
        fade.toValue = value
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        target.add(fade, forKey: key)
    }
}

extension CATransaction {
    fileprivate static func performWithoutAnimation(_ body: () -> Void) {
        begin()
        setDisableActions(true)
        body()
        commit()
    }
}
#endif

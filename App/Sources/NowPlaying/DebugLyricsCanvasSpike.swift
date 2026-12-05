#if DEBUG
import LyricsKit
import QuartzCore
import SwiftUI

/// `fixture-lyrics-canvas`: the long fixture's lines on one Canvas, moved, blurred and faded per frame by a spring
/// wave, with no SwiftUI rebuild at a line change. A spike to measure whether a line change fits one 120 Hz frame.
struct DebugLyricsCanvasSpike: View {
    let lyrics: Lyrics
    @State private var model = LyricsCanvasSpikeModel()

    var body: some View {
        GeometryReader { geometry in
            let columnWidth = max(1, geometry.size.width - 48)
            TimelineView(.animation) { timeline in
                Canvas { context, size in
                    // The timeline's date makes this closure run every frame; the model reads host time itself.
                    _ = timeline.date
                    model.draw(in: &context, size: size, lineCount: lyrics.lines.count, now: CACurrentMediaTime())
                } symbols: {
                    ForEach(lyrics.lines.indices, id: \.self) { index in
                        Text(lyrics.lines[index].text)
                            .font(.system(size: 33, weight: .heavy))
                            .tracking(-0.3)
                            .foregroundStyle(.white)
                            .frame(width: columnWidth, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .tag(index)
                    }
                }
            }
            .padding(.horizontal, 24)
        }
        .background(Color(red: 0.32, green: 0.05, blue: 0.16).ignoresSafeArea())
        .onAppear { DebugHitchProbe.startIfRequested() }
        .task {
            for index in lyrics.lines.indices {
                do { try await Task.sleep(for: .milliseconds(index == 0 ? 2_000 : 2_200)) } catch { return }
                DebugHitchProbe.mark("line \(index)")
                model.setCurrent(index, at: CACurrentMediaTime())
            }
        }
    }
}

/// Per-line positions follow a critically damped spring after each change, delayed row by row like the wave.
/// A plain class: drawing reads and updates it without invalidating any view.
final class LyricsCanvasSpikeModel {
    private var current = 0
    private var changeTime: CFTimeInterval = 0
    private var heights: [CGFloat] = []
    private var fromY: [CGFloat] = []
    private var fromBlur: [CGFloat] = []
    private var fromOpacity: [Double] = []
    private let spacing: CGFloat = 26

    func setCurrent(_ index: Int, at time: CFTimeInterval) {
        guard !heights.isEmpty else {
            current = index
            changeTime = time
            return
        }
        // Freeze where every line is now, then spring each one toward its new target.
        fromY = heights.indices.map { y(of: $0, at: time) }
        fromBlur = heights.indices.map { blur(of: $0, at: time) }
        fromOpacity = heights.indices.map { opacity(of: $0, at: time) }
        current = index
        changeTime = time
    }

    func draw(in context: inout GraphicsContext, size: CGSize, lineCount: Int, now: CFTimeInterval) {
        if heights.count != lineCount {
            heights = (0..<lineCount).map { context.resolveSymbol(id: $0)?.size.height ?? 40 }
            fromY = heights.indices.map { targetY(of: $0) }
            fromBlur = heights.indices.map { targetBlur(of: $0) }
            fromOpacity = heights.indices.map { targetOpacity(of: $0) }
            changeTime = now
        }
        let anchor = size.height * 0.3
        for index in heights.indices {
            let y = anchor + y(of: index, at: now)
            guard y > -heights[index] - 40, y < size.height + 40, let symbol = context.resolveSymbol(id: index) else {
                continue
            }
            let blur = blur(of: index, at: now)
            let opacity = opacity(of: index, at: now)
            context.drawLayer { layer in
                layer.opacity = opacity
                if blur > 0.05 { layer.addFilter(.blur(radius: blur)) }
                layer.draw(symbol, at: CGPoint(x: 0, y: y), anchor: .topLeading)
            }
        }
    }

    private func progress(of index: Int, at time: CFTimeInterval) -> Double {
        let delay = LyricsLineTransition.delay(forRow: index, currentRow: current, firstVisibleRow: max(0, current - 2))
        let elapsed = time - changeTime - delay
        guard elapsed > 0 else { return 0 }
        // Critically damped spring with SwiftUI's response convention.
        let omega = 2 * Double.pi / LyricsLineTransition.response
        return 1 - (1 + omega * elapsed) * exp(-omega * elapsed)
    }

    private func y(of index: Int, at time: CFTimeInterval) -> CGFloat {
        guard fromY.indices.contains(index) else { return targetY(of: index) }
        return fromY[index] + (targetY(of: index) - fromY[index]) * progress(of: index, at: time)
    }

    private func blur(of index: Int, at time: CFTimeInterval) -> CGFloat {
        guard fromBlur.indices.contains(index) else { return targetBlur(of: index) }
        return fromBlur[index] + (targetBlur(of: index) - fromBlur[index]) * progress(of: index, at: time)
    }

    private func opacity(of index: Int, at time: CFTimeInterval) -> Double {
        guard fromOpacity.indices.contains(index) else { return targetOpacity(of: index) }
        return fromOpacity[index] + (targetOpacity(of: index) - fromOpacity[index]) * progress(of: index, at: time)
    }

    private func targetY(of index: Int) -> CGFloat {
        guard heights.indices.contains(current) else { return 0 }
        if index >= current {
            return heights[current..<index].reduce(0) { $0 + $1 + spacing }
        }
        return -heights[index..<current].reduce(0) { $0 + $1 + spacing }
    }

    private func targetBlur(of index: Int) -> CGFloat { CGFloat(min(abs(index - current), 4)) * 1.25 }

    private func targetOpacity(of index: Int) -> Double { index == current ? 1 : 0.3 }
}
#endif

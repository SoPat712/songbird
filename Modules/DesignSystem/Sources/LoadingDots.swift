import Foundation
import SwiftUI

/// The staggered breathing motion shared by loading dots.
public enum LoadingDotsMotion {
    /// Returns a dot's progress through a 1.5-second breath, staggered by 0.2 seconds.
    public static func progress(dot: Int, elapsed: TimeInterval) -> Double {
        let phase = max(0, elapsed - 0.2 * Double(dot)) * 2 * .pi / 1.5
        return (1 - cos(phase)) / 2
    }
}

/// Three breathing dots for indeterminate loading states.
public struct LoadingDots: View {
    /// The dot diameter for a content slot, an inline control, or a pending download.
    public enum Size {
        /// A 12-point dot that follows Dynamic Type.
        case regular
        /// An 8-point dot that follows Dynamic Type.
        case small
        /// A fixed 3.5-point dot for the download-pending accessory.
        case mini
    }

    private let size: Size
    private let color: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .body) private var regularDiameter: CGFloat = 12
    @ScaledMetric(relativeTo: .body) private var smallDiameter: CGFloat = 8
    @State private var startedAt = Date()

    /// Creates loading dots with the chosen size and foreground color.
    public init(size: Size = .regular, color: Color = SongbirdColor.accent) {
        self.size = size
        self.color = color
    }

    private var diameter: CGFloat {
        switch size {
        case .regular: regularDiameter
        case .small: smallDiameter
        case .mini: 3.5
        }
    }

    /// The loading cue, held still when Reduce Motion is enabled.
    public var body: some View {
        FrameTimeline(paused: reduceMotion || scenePhase != .active) { date in
            let elapsed = date.timeIntervalSince(startedAt)
            HStack(spacing: 0.9 * diameter) {
                ForEach(0..<3) { index in
                    let progress = LoadingDotsMotion.progress(dot: index, elapsed: elapsed)
                    let showsGlow = !reduceMotion && colorSchemeContrast != .increased
                    Circle()
                        .fill(color)
                        .frame(width: diameter, height: diameter)
                        .opacity(reduceMotion ? 0.7 : 0.3 + 0.7 * progress)
                        .scaleEffect(reduceMotion ? 1 : 0.88 + 0.24 * progress)
                        .offset(y: reduceMotion ? 0 : -0.25 * diameter * progress)
                        .shadow(
                            color: showsGlow ? color.opacity(0.55 * progress) : .clear,
                            radius: showsGlow ? 0.8 * diameter : 0
                        )
                }
            }
            .frame(width: 4.8 * diameter, height: 1.5 * diameter, alignment: .bottom)
        }
        // VoiceOver hears a system progress indicator, so call sites label and hide it as they did the spinner.
        .accessibilityRepresentation { ProgressView() }
        .onAppear { startedAt = Date() }
    }
}

#Preview("Loading sizes") {
    VStack(spacing: 32) {
        LoadingDots()
        LoadingDots(size: .small)
        LoadingDots(size: .mini)
    }
    .padding(40)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(red: 0x0B / 255, green: 0x0B / 255, blue: 0x0D / 255))
    .preferredColorScheme(.dark)
}

#Preview("Loading button") {
    LoadingDots(size: .small, color: SongbirdColor.onAccent)
        .padding(.horizontal, 32)
        .frame(minHeight: 54)
        .background(SongbirdColor.accent, in: .capsule)
        .padding(40)
        .preferredColorScheme(.dark)
}

#Preview("Loading on stage") {
    LoadingDots(color: .white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.3, green: 0.04, blue: 0.08))
        .preferredColorScheme(.dark)
}

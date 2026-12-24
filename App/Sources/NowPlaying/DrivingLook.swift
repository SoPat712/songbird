import DesignSystem
import SongbirdModels
import SwiftUI

extension Color {
    /// Driving Mode's near-black page, dark enough for a car at night.
    static let drivingBackground = Color(red: 7 / 255, green: 8 / 255, blue: 10 / 255)
}

/// Driving Mode in the colors of the album that plays.
struct DrivingColors: Equatable {
    /// Behind the page, at its top.
    var deep: Color
    /// Play, the progress and the shortcuts' symbols.
    var bright: Color
    /// Symbols and words on `bright`.
    var onBright: Color

    /// For a song without a cover, and until the first one has loaded.
    static let plain = DrivingColors(
        deep: ArtworkPalette.nowPlayingFallback.background, bright: SongbirdColor.accent,
        onBright: SongbirdColor.onAccent)
}

extension DrivingColors {
    init(_ palette: ArtworkPalette) {
        self.init(
            deep: palette.nowPlaying.background, bright: palette.bright,
            onBright: Color(red: 0.06, green: 0.065, blue: 0.08))
    }
}

extension EnvironmentValues {
    @Entry var drivingColors = DrivingColors.plain
}

/// The album's deep color at the top, near-black at the bottom. It stands still: nothing here may draw the eye.
struct DrivingBackdrop: View {
    @Environment(\.drivingColors) private var colors

    var body: some View {
        GeometryReader { geometry in
            RadialGradient(
                stops: [
                    .init(color: colors.deep, location: 0),
                    .init(color: colors.deep.mix(with: .drivingBackground, by: 0.5), location: 0.5),
                    .init(color: .drivingBackground, location: 1),
                ],
                center: UnitPoint(x: 0.12, y: 0), startRadius: 0,
                endRadius: max(geometry.size.width, geometry.size.height) * 0.86)
        }
        .background(Color.drivingBackground)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// The cover behind the song's name, fading into the backdrop.
struct DrivingCover: View {
    let url: URL?
    let isSideways: Bool

    var body: some View {
        // The picture's hairline border would show along the screen's edges.
        ArtworkImage(url: url, cornerRadius: 0)
            .padding(-1)
            .overlay {
                if !isSideways {
                    // For the clock on a light cover.
                    LinearGradient(
                        colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.28))
                }
            }
            .mask {
                if isSideways {
                    Self.fade(from: .leading, to: .trailing, start: 0.38)
                        .mask { Self.fade(from: .top, to: .bottom, start: 0.38, end: 0.9) }
                } else {
                    Self.fade(from: .top, to: .bottom, start: 0.42)
                }
            }
            .accessibilityHidden(true)
    }

    /// Eased at both ends, so no edge shows where it begins.
    private static func fade(
        from start: UnitPoint, to end: UnitPoint, start first: Double, end last: Double = 1
    ) -> LinearGradient {
        let steps = 10
        let stops = (0...steps).map { step in
            let share = Double(step) / Double(steps)
            let eased = share * share * (3 - 2 * share)
            return Gradient.Stop(color: .black.opacity(1 - eased), location: first + (last - first) * share)
        }
        return LinearGradient(stops: stops, startPoint: start, endPoint: end)
    }
}

struct DrivingButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .brightness(configuration.isPressed ? 0.06 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// "Done" and "Back": large, and readable on a light cover too.
struct DrivingPillLabel: View {
    let title: LocalizedStringKey
    var isOnCover = false

    var body: some View {
        Text(title)
            .font(.body.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .frame(minWidth: 44, minHeight: 50)
            .background(isOnCover ? Color.drivingBackground.opacity(0.62) : .white.opacity(0.17), in: .capsule)
    }
}

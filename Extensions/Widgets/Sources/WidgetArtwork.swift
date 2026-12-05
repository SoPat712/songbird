import CoreGraphics
import SwiftUI
import WidgetKit

private struct WidgetArtworkImagesKey: EnvironmentKey {
    static let defaultValue: [String: CGImage] = [:]
}

extension EnvironmentValues {
    var widgetArtworkImages: [String: CGImage] {
        get { self[WidgetArtworkImagesKey.self] }
        set { self[WidgetArtworkImagesKey.self] = newValue }
    }
}

/// Rendering is synchronous; providers preload local JPEGs off the main thread.
struct WidgetArtwork: View {
    let file: String?
    let itemID: String
    var symbol = "music.note"

    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.widgetArtworkImages) private var images

    var body: some View {
        GeometryReader { geometry in
            Group {
                if let file, let artwork = images[file] {
                    Image(decorative: artwork, scale: 1)
                        .resizable()
                        .widgetAccentedRenderingMode(.accentedDesaturated)
                        .scaledToFill()
                } else if let style = PreviewArtworkStyle(itemID: itemID) {
                    previewArtwork(style, size: geometry.size)
                } else {
                    ZStack {
                        Color.primary.opacity(0.12)
                        Image(systemName: symbol)
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func previewArtwork(_ style: PreviewArtworkStyle, size: CGSize) -> some View {
        if renderingMode == .fullColor {
            ZStack {
                style.background
                Circle()
                    .fill(style.foreground)
                    .frame(width: size.width * 0.65, height: size.width * 0.65)
                    .position(x: size.width * style.x, y: size.height * style.y)
                if style == .paper {
                    Circle()
                        .fill(Color(red: 0.48, green: 0.12, blue: 0.24))
                        .frame(width: size.width * 0.65, height: size.width * 0.65)
                        .position(x: size.width * 0.3, y: size.height * 0.9)
                }
            }
        } else {
            ZStack {
                Color.primary.opacity(0.16)
                Circle()
                    .fill(.primary.opacity(0.35))
                    .frame(width: size.width * 0.65, height: size.width * 0.65)
                    .position(x: size.width * style.x, y: size.height * style.y)
            }
            .widgetAccentable()
        }
    }
}

private enum PreviewArtworkStyle: Equatable {
    case paper, northern, ember, halcyon, longLost, waves

    init?(itemID: String) {
        guard itemID.hasPrefix("widget-preview-") else { return nil }
        switch itemID {
        case "widget-preview-paper": self = .paper
        case "widget-preview-northern": self = .northern
        case "widget-preview-ember": self = .ember
        case "widget-preview-halcyon": self = .halcyon
        case "widget-preview-longlost": self = .longLost
        default: self = .waves
        }
    }

    var background: Color {
        switch self {
        case .paper: Color(red: 0.91, green: 0.36, blue: 0.46)
        case .northern: Color(red: 0.04, green: 0.11, blue: 0.23)
        case .ember: Color(red: 0.48, green: 0.06, blue: 0.14)
        case .halcyon: Color(red: 0.96, green: 0.70, blue: 0.24)
        case .longLost: Color(red: 0.14, green: 0.20, blue: 0.17)
        case .waves: Color(red: 0.05, green: 0.23, blue: 0.36)
        }
    }

    var foreground: Color {
        switch self {
        case .paper: Color(red: 1, green: 0.95, blue: 0.89)
        case .northern: Color(red: 0.24, green: 0.86, blue: 0.59)
        case .ember: Color(red: 1, green: 0.54, blue: 0.24)
        case .halcyon: Color(red: 0.12, green: 0.16, blue: 0.27)
        case .longLost: Color(red: 0.18, green: 0.27, blue: 0.22)
        case .waves: Color(red: 0.16, green: 0.50, blue: 0.65)
        }
    }

    var x: CGFloat { self == .halcyon ? 0.34 : 0.68 }
    var y: CGFloat { self == .northern ? 0.7 : 0.32 }
}

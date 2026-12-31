import SwiftUI

#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

#if !canImport(UIKit)
/// The Mac compiles this module only for its unit tests. These stand in for the UIKit system colors its views
/// name and AppKit spells differently or doesn't have; nothing drawn with them is ever seen.
extension NSColor {
    static var separator: NSColor { .separatorColor }
    static var systemGray4: NSColor { .systemGray }
    static var systemBackground: NSColor { .windowBackgroundColor }
    static var secondarySystemBackground: NSColor { .underPageBackgroundColor }
}
#endif

/// Songbird's design tokens. The accent colors controls only; artwork owns the stage.
public enum SongbirdColor {
    /// Violet: #5B3FE0 in light mode, #9D8CFF in dark mode.
    public static let accent = adaptive(light: (0x5B, 0x3F, 0xE0), dark: (0x9D, 0x8C, 0xFF))

    /// Text and icons placed on an accent fill.
    public static let onAccent = adaptive(light: (0xFF, 0xFF, 0xFF), dark: (0x0B, 0x0B, 0x0D))

    /// Accent fill paired with white labels: #5B3FE0 in light mode, #6E5CF0 in dark mode.
    public static let accentFill = adaptive(light: (0x5B, 0x3F, 0xE0), dark: (0x6E, 0x5C, 0xF0))

    /// A soft accent tint for secondary buttons and icon tiles.
    public static let accentTint = accent.opacity(0.13)

    /// A color with a light and a dark value, each as red, green and blue out of 255. UIKit makes it on the
    /// phone; AppKit where the module's unit tests run, on the Mac.
    private static func adaptive(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        #if canImport(UIKit)
        Color(
            uiColor: UIColor { traits in
                let value = traits.userInterfaceStyle == .dark ? dark : light
                return UIColor(red: value.0 / 255, green: value.1 / 255, blue: value.2 / 255, alpha: 1)
            })
        #else
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
                return NSColor(red: value.0 / 255, green: value.1 / 255, blue: value.2 / 255, alpha: 1)
            })
        #endif
    }
}

/// See-through text or a see-through symbol that comes closer to solid with Increase Contrast. System styles such as
/// `.secondary` do that by themselves; a color with an opacity doesn't.
public struct DimmedColor: ShapeStyle {
    let color: Color
    let opacity: Double

    public func resolve(in environment: EnvironmentValues) -> Color {
        color.opacity(
            environment.colorSchemeContrast == .increased
                ? Self.increased(opacity) : Self.lifted(opacity, by: environment.dimmedColorLift))
    }

    static func increased(_ opacity: Double) -> Double { lifted(opacity, by: 0.6) }

    /// `opacity`, brought closer to solid by a share of what is missing.
    static func lifted(_ opacity: Double, by share: Double) -> Double { opacity + (1 - opacity) * share }
}

extension Color {
    public func dimmed(_ opacity: Double) -> DimmedColor { DimmedColor(color: self, opacity: opacity) }
}

extension EnvironmentValues {
    /// How much closer to solid a `DimmedColor` comes on this page: 0 as it is, 1 solid.
    @Entry public var dimmedColorLift = 0.0
    /// How strong `secondaryText` is on a page in colors of its own; nil leaves it to the system.
    @Entry public var secondaryTextOpacity: Double?
}

/// `.secondary` for text inside a view with a color of its own. There it is that color made see-through, which stays as
/// faint with Increase Contrast; over the system's own text color it doesn't. On a page that sets
/// `secondaryTextOpacity` it is the page's own color at that strength: set as the second of three foreground styles
/// alone, 0.6 came out as 0.5 on a text that asks for it itself.
public struct SecondaryText: ShapeStyle {
    public func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
        let isIncreased = environment.colorSchemeContrast == .increased
        guard let opacity = environment.secondaryTextOpacity ?? (isIncreased ? 0.6 : nil) else {
            return AnyShapeStyle(.secondary)
        }
        return AnyShapeStyle(.primary.opacity(isIncreased ? DimmedColor.increased(opacity) : opacity))
    }
}

extension ShapeStyle where Self == SecondaryText {
    public static var secondaryText: SecondaryText { SecondaryText() }
}

/// How long a change that plays once takes. These five are the timings the app used most
/// before they had names; what moves on its own (lyrics, the scrubber, the background) runs on Core Animation and
/// is not timed here. Every use still gives way to Reduce Motion at its own site.
public enum SongbirdMotion {
    /// A control answering a touch: a press, a toggle, a label trading places with another.
    public static let quick = Animation.easeInOut(duration: 0.2)
    /// The same length for something arriving, which should settle and not ease in.
    public static let quickOut = Animation.easeOut(duration: 0.2)
    /// Rows entering, leaving or changing order in a list; a count changing.
    public static let list = Animation.snappy(duration: 0.3)
    /// A small part of a row or a header changing its shape.
    public static let small = Animation.snappy(duration: 0.25)
    /// A page-sized change: a section opening, a header moving.
    public static let large = Animation.smooth(duration: 0.35)
}

public enum SongbirdSpacing {
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 8
    public static let m: CGFloat = 12
    public static let l: CGFloat = 16
    public static let xl: CGFloat = 20
    public static let xxl: CGFloat = 24

    /// The side margin of a page: content starts and ends this far from the screen's edges on every browse
    /// screen, so content doesn't step sideways between tabs.
    public static let page: CGFloat = 16
}

/// Corner sizes: one small set for the whole app.
/// A shape takes the size of its kind and never a number of its own; a pill is a capsule and an artist is a circle.
/// Before this the app set a corner in 266 places with 24 different values.
public enum SongbirdRadius {
    /// A cover beside a row's text, up to about 64 points wide: song rows, the mini player, small tiles of an icon.
    public static let coverRow: CGFloat = 7
    /// A cover on a tile, a shelf or a header.
    public static let cover: CGFloat = 10
    /// The big cover on a phone: Now Playing, a release's sheet, Driving Mode.
    public static let coverHero: CGFloat = 14
    /// The big cover on a tablet.
    public static let coverHeroLarge: CGFloat = 18
    /// A small mark: a badge, a text bar in a skeleton.
    public static let mark: CGFloat = 4
    /// A chip or a small tinted label.
    public static let chip: CGFloat = 6
    /// A field, a button that isn't a capsule, a single row with a surface of its own.
    public static let control: CGFloat = 12
    /// A card: a surface that holds several rows or a block of content.
    public static let card: CGFloat = 16
    /// A small card with a picture of its own that starts music: Home's Play now.
    public static let playCard: CGFloat = 18
    /// A large card that stands alone: a mix, a recap, a hero.
    public static let cardLarge: CGFloat = 24
    /// The player's floating glass panel.
    public static let panel: CGFloat = 28
    /// A sheet's own glass surface.
    public static let sheet: CGFloat = 36
}

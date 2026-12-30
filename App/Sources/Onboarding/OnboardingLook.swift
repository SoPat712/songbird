import Ambience
import DesignSystem
import SwiftUI

/// The setup's colors. No song plays yet, so its pages stand in Songbird's own violet, magenta and blue, which move
/// as a song's do.
struct OnboardingLook {
    let isDark: Bool

    init(_ colorScheme: ColorScheme) { isDark = colorScheme == .dark }

    private static let night = Color(red: 0x1A / 255, green: 0x13 / 255, blue: 0x38 / 255)

    /// What shows until the field is there, and in its place with Reduce Transparency.
    var ground: Color { isDark ? Self.night : Color(red: 0xF1 / 255, green: 0xED / 255, blue: 1) }
    /// Words that explain, and what stands in an empty field.
    var soft: Color { isDark ? .white.opacity(0.72) : Self.night.opacity(0.72) }
    /// `soft` with Increase Contrast.
    var strongSoft: Color { isDark ? .white.opacity(0.9) : Self.night.opacity(0.9) }
    var faint: Color { isDark ? .white.opacity(0.5) : Self.night.opacity(0.5) }
    var line: Color { isDark ? .white.opacity(0.16) : Self.night.opacity(0.13) }
    var box: Color { isDark ? .white.opacity(0.1) : .white.opacity(0.55) }
    /// In place of `box` with Reduce Transparency.
    var solidBox: Color { isDark ? Color(red: 0.2, green: 0.16, blue: 0.36) : .white }
    var boxEdge: Color { isDark ? .white.opacity(0.15) : .white.opacity(0.8) }
    /// The page's first button is the one light thing on a dark page and the one dark thing on a light one.
    var button: Color { isDark ? .white : SongbirdColor.accent }
    var onButton: Color { isDark ? Self.night : .white }
}

/// The moving colors behind the whole setup.
struct OnboardingBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// Quieter than they come out: the field makes room for white words by deepening colors, which strengthens them.
    private static let night = AmbientPicture(name: "setup-dark", corners: (0x7C68E4, 0xA960CD, 0x1A1338, 0x3A50BE))
    /// No dark corner: under the white it would come out gray.
    private static let day = AmbientPicture(name: "setup-light", corners: (0x6A4DFF, 0xC850F0, 0x8F5CFF, 0x3F78FF))
    private static let palette = ArtworkPalette(
        background: OnboardingLook(.dark).ground, primaryText: .white, secondaryText: .white.opacity(0.7), isDark: true)

    var body: some View {
        let look = OnboardingLook(colorScheme)
        ZStack {
            look.ground
            if !reduceTransparency {
                AmbientBackground(picture: look.isDark ? Self.night : Self.day, palette: Self.palette)
                    .id(look.isDark)
                // The field keeps its colors deep, for white words. White over it makes them pastel for dark ones.
                if !look.isDark { Color.white.opacity(0.72) }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// A page of the setup: the colors behind the pages show through it.
    func onboardingPage() -> some View { modifier(OnboardingPage()) }
}

private struct OnboardingPage: ViewModifier {
    func body(content: Content) -> some View {
        content
            .containerBackground(.clear, for: .navigation)
    }
}

/// The tone of words that explain. A style of its own, since `.secondary` on a text fades a page's second level again.
struct OnboardingSoftStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        let look = OnboardingLook(environment.colorScheme)
        return environment.colorSchemeContrast == .increased ? look.strongSoft : look.soft
    }
}

extension ShapeStyle where Self == OnboardingSoftStyle {
    static var onboardingSoft: OnboardingSoftStyle { OnboardingSoftStyle() }
}

extension EnvironmentValues {
    /// This sheet lies over the setup, not over Settings.
    @Entry fileprivate(set) var isOverOnboarding = false
}

extension View {
    /// A sheet of the setup in the setup's colors. The forms in it take part with `onboardingForm` and
    /// `onboardingRows`, since Settings opens the same ones in the system's look.
    func onboardingSheet() -> some View {
        presentationBackground { OnboardingBackdrop() }
            .environment(\.isOverOnboarding, true)
    }

    func onboardingForm() -> some View { modifier(OnboardingForm()) }

    /// The ground of a form's rows.
    func onboardingRows() -> some View { modifier(OnboardingRows()) }

    /// Buttons in the sheet's bar, which would vanish in the accent color on the setup's violet.
    func onboardingBarTint() -> some View { modifier(OnboardingBarTint()) }

    /// The color of a form's words by what they do.
    func formTone(_ tone: FormTone) -> some View { modifier(FormToneColor(tone: tone)) }
}

enum FormTone {
    /// A row that does something.
    case acts
    /// A row that removes something, or what went wrong.
    case warns
    /// A value or an explanation. In Settings the form colors it by itself.
    case explains
}

private struct OnboardingForm: ViewModifier {
    @Environment(\.isOverOnboarding) private var isOverOnboarding

    func body(content: Content) -> some View {
        if isOverOnboarding {
            content
                .scrollContentBackground(.hidden)
                .containerBackground(.clear, for: .navigation)
                .tint(.primary)
        } else {
            content
        }
    }
}

private struct OnboardingRows: ViewModifier {
    @Environment(\.isOverOnboarding) private var isOverOnboarding
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let look = OnboardingLook(colorScheme)
        content
            .listRowBackground(isOverOnboarding ? (reduceTransparency ? look.solidBox : look.box) : nil)
            .listRowSeparatorTint(isOverOnboarding ? look.line : nil)
    }
}

private struct OnboardingBarTint: ViewModifier {
    @Environment(\.isOverOnboarding) private var isOverOnboarding

    func body(content: Content) -> some View { content.tint(isOverOnboarding ? Color.primary : SongbirdColor.accent) }
}

/// Said outright: opened from Settings, a form takes that page's white text, and a row that removes something is red.
private struct FormToneColor: ViewModifier {
    let tone: FormTone
    @Environment(\.isOverOnboarding) private var isOverOnboarding
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if let color {
            content.foregroundStyle(color)
        } else {
            content
        }
    }

    private var color: Color? {
        switch tone {
        case .acts: isOverOnboarding ? .primary : SongbirdColor.accent
        case .warns: isOverOnboarding ? InsecureConnectionStyle.red : Color(.systemRed)
        case .explains: isOverOnboarding ? OnboardingLook(colorScheme).soft : nil
        }
    }
}

/// The page's title and what it is about. An iPad's page stands in the middle, under the app's icon.
struct OnboardingHeading: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?

    var body: some View {
        VStack(alignment: ThisDevice.isPad ? .center : .leading, spacing: SongbirdSpacing.s) {
            if ThisDevice.isPad {
                OnboardingIcon(side: 72)
                    .padding(.bottom, SongbirdSpacing.s)
            }
            Text(title)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail)
                    .foregroundStyle(.onboardingSoft)
            }
        }
        .multilineTextAlignment(ThisDevice.isPad ? .center : .leading)
        .frame(maxWidth: .infinity, alignment: ThisDevice.isPad ? .center : .leading)
    }
}

/// The app's own icon as iOS holds it, so a new icon shows here by itself.
struct OnboardingIcon: View {
    let side: CGFloat

    private static let image: UIImage? = {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let files = primary?["CFBundleIconFiles"] as? [String] ?? []
        return (files + ["AppIcon"]).compactMap { UIImage(named: $0) }
            .max { $0.size.width * $0.scale < $1.size.width * $1.scale }
    }()

    var body: some View {
        if let image = Self.image {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: side, height: side)
                .clipShape(.rect(cornerRadius: side * 0.225, style: .continuous))
                .shadow(color: .black.opacity(0.3), radius: side * 0.15, y: side * 0.08)
                .accessibilityHidden(true)
        }
    }
}

/// Rows that belong together, on one pane with a thin line between each two.
struct OnboardingBox<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id {
                        Rectangle()
                            .fill(OnboardingLook(colorScheme).line)
                            .frame(height: 0.7)
                            .padding(.leading, OnboardingPane.margin)
                            .accessibilityHidden(true)
                    }
                    row
                }
            }
        }
        .modifier(OnboardingPane())
    }
}

/// The pane a box, a field or a note stands on: the colors behind show through it.
struct OnboardingPane: ViewModifier {
    static let margin: CGFloat = 16

    var corner: CGFloat = 18
    /// Something the listener has to know about their connection.
    var warns = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let look = OnboardingLook(colorScheme)
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        content
            .background {
                if reduceTransparency {
                    shape.fill(look.solidBox)
                } else if warns {
                    // Red words need a calmer ground than the moving colors.
                    shape.fill(look.isDark ? .black.opacity(0.5) : .white.opacity(0.8))
                } else {
                    shape.fill(look.box)
                }
            }
            .overlay {
                shape.strokeBorder(
                    warns
                        ? InsecureConnectionStyle.red.opacity(0.55)
                        : contrast == .increased ? Color.primary.opacity(0.5) : look.boxEdge,
                    lineWidth: warns || contrast == .increased ? 1 : 0.8
                )
                .allowsHitTesting(false)
            }
            .clipShape(shape)
    }
}

/// A line to type into: what it is for as a small symbol, then the text.
struct OnboardingField<Field: View>: View {
    let symbol: String
    var symbolColor: Color?
    let startTyping: @MainActor () -> Void
    @ViewBuilder let field: Field
    @ScaledMetric(relativeTo: .body) private var symbolWidth: CGFloat = 22

    var body: some View {
        HStack(spacing: SongbirdSpacing.m) {
            Image(systemName: symbol)
                .foregroundStyle(symbolColor.map(AnyShapeStyle.init) ?? AnyShapeStyle(.onboardingSoft))
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .frame(width: min(symbolWidth, 40))
                .accessibilityHidden(true)
            field
        }
        .padding(.horizontal, OnboardingPane.margin)
        .frame(minHeight: 52)
        .wholeBoxStartsTyping(startTyping)
    }
}

/// Why something didn't work. Its words are in the text's own color: red ones don't read well on violet.
struct OnboardingError: View {
    let message: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(InsecureConnectionStyle.red)
                .accessibilityHidden(true)
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, OnboardingPane.margin)
        .padding(.vertical, SongbirdSpacing.m)
        .modifier(OnboardingPane(warns: true))
        .accessibilityElement(children: .combine)
    }
}

/// The page's first button.
struct OnboardingButtonStyle: ButtonStyle {
    /// It shows that it works on it, and stays bright although it can't be pressed.
    var isBusy = false

    func makeBody(configuration: Configuration) -> some View {
        OnboardingButtonLabel(configuration: configuration, isBusy: isBusy)
    }
}

private struct OnboardingButtonLabel: View {
    let configuration: ButtonStyleConfiguration
    let isBusy: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let look = OnboardingLook(colorScheme)
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, SongbirdSpacing.l)
            .padding(.vertical, SongbirdSpacing.s)
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(look.onButton)
            .background(look.button, in: .capsule)
            .contentShape(.capsule)
            .opacity(!isEnabled && !isBusy ? 0.45 : configuration.isPressed ? 0.85 : 1)
    }
}

/// The other way to go on, or the way back.
struct OnboardingGlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, SongbirdSpacing.l)
            .padding(.vertical, SongbirdSpacing.s)
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(Color.primary)
            .contentShape(.capsule)
            .glassEffect(.regular.interactive(), in: .capsule)
    }
}

extension ButtonStyle where Self == OnboardingButtonStyle {
    static var onboarding: OnboardingButtonStyle { OnboardingButtonStyle() }
    static func onboarding(isBusy: Bool) -> OnboardingButtonStyle { OnboardingButtonStyle(isBusy: isBusy) }
}

extension ButtonStyle where Self == OnboardingGlassButtonStyle {
    static var onboardingGlass: OnboardingGlassButtonStyle { OnboardingGlassButtonStyle() }
}

/// Where the listener is in the first pages.
struct OnboardingDots: View {
    let current: Int
    private let count = 3
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isOverOnboardingWords) private var isOverWords

    var body: some View {
        let look = OnboardingLook(colorScheme)
        HStack(spacing: 7) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index == current ? Color.primary : look.faint)
                    .frame(width: index == current ? 18 : 7, height: 7)
            }
        }
        // They have no ground of their own, and stood on a line of the text there.
        .opacity(isOverWords ? 0 : 1)
        .animation(SongbirdMotion.quick, value: isOverWords)
        .accessibilityElement()
        .accessibilityLabel("Page \(current + 1) of \(count)")
    }
}

/// The color behind a wide page's cover, title and buttons: the cover's hue, pale on a light page and deep on a dark
/// one. A cover's own color, as strong as it is on a phone's narrow header, filled a third of a tablet's screen with
/// pink or yellow. The bars and the status bar reach over the header and the songs at once, so what is behind them has
/// to be as light as the page.
struct CoverWash: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    /// Behind a page's header. From the cover's color, each part from 0 to 1.
    init(red: Double, green: Double, blue: Double, isDark: Bool) {
        self.init(
            red: red, green: green, blue: blue, lightness: isDark ? 0.17 : 0.91, mostSaturation: isDark ? 0.6 : 0.5,
            share: isDark ? 0.5 : 0.8)
    }

    /// Behind white words on the cover itself: deep enough for them on any cover, and plainly of its color.
    static func panel(red: Double, green: Double, blue: Double) -> Self {
        Self(red: red, green: green, blue: blue, lightness: 0.24, mostSaturation: 0.75, share: 0.8)
    }

    private init(
        red: Double, green: Double, blue: Double, lightness: Double, mostSaturation: Double, share: Double
    ) {
        let highest = max(red, green, blue)
        let lowest = min(red, green, blue)
        let sum = highest + lowest
        // HSL's saturation. The nearly black color of a dark cover counts as much as a bright one's.
        let room = sum <= 1 ? sum : 2 - sum
        let saturation = room > 0 ? (highest - lowest) / room : 0

        let reach = min(mostSaturation, saturation) * share * min(lightness, 1 - lightness)

        /// Where a part stood between the lowest and the highest, it stands again: that is the hue.
        func washed(_ part: Double) -> Double {
            guard highest > lowest else { return lightness }
            return lightness + ((part - lowest) / (highest - lowest) * 2 - 1) * reach
        }
        self.red = washed(red)
        self.green = washed(green)
        self.blue = washed(blue)
    }
}

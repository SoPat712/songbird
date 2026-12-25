/// The color behind a wide page's cover, title and buttons: the cover's hue, pale on a light page and deep on a dark
/// one. A cover's own color, as strong as it is on a phone's narrow header, filled a third of a tablet's screen with
/// pink or yellow. The bars and the status bar reach over the header and the songs at once, so what is behind them has
/// to be as light as the page.
struct CoverWash: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    /// From the cover's color, each part from 0 to 1.
    init(red: Double, green: Double, blue: Double, isDark: Bool) {
        let highest = max(red, green, blue)
        let lowest = min(red, green, blue)
        let sum = highest + lowest
        // HSL's saturation. The nearly black color of a dark cover counts as much as a bright one's.
        let room = sum <= 1 ? sum : 2 - sum
        let saturation = room > 0 ? (highest - lowest) / room : 0

        let lightness = isDark ? 0.17 : 0.91
        let strength = isDark ? min(0.6, saturation) * 0.5 : min(0.5, saturation) * 0.8
        let reach = strength * min(lightness, 1 - lightness)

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

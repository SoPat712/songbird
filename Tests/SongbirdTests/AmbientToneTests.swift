import Testing

/// A flat cover gets two drifting tones of its own color; a cover with broad shapes or a second color gets none.
struct AmbientToneTests {
    private typealias RGB = AmbientColorTreatment.RGB

    @Test func aCoverOfOneColorGetsALighterAndADarkerTone() {
        let pink = RGB(red: 0.42, green: 0.08, blue: 0.2)
        let grid = (0..<(48 * 48)).map { index in
            // Fine lettering: a few scattered pixels a little off the ground color.
            index % 37 == 0 ? RGB(red: 0.36, green: 0.06, blue: 0.17) : pink
        }
        let tones = AmbientTones.tones(grid, side: 48)
        #expect(tones.count == 2)
        #expect(tones.first.map { $0.luminance > pink.luminance } == true)
        #expect(tones.last.map { $0.luminance < pink.luminance } == true)
        #expect(tones.first.map { abs($0.luminance - 0.14) < 0.01 } == true)
    }

    @Test func aCoverWithTwoBroadAreasGetsNone() {
        let red = RGB(red: 0.45, green: 0.05, blue: 0.08)
        let blue = RGB(red: 0.05, green: 0.08, blue: 0.4)
        let grid = (0..<(48 * 48)).map { index in index % 48 < 24 ? red : blue }
        #expect(AmbientTones.tones(grid, side: 48).isEmpty)
    }
}

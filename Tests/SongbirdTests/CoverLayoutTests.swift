import CoreGraphics
import Testing

@Suite("Cover layouts") struct CoverLayoutTests {
    /// The width beside the margins on the narrowest and the widest upright phone and on one between.
    @Test(arguments: [343, 370, 408] as [CGFloat])
    func anUprightPhoneShowsTwoThreeOrFourAcross(width: CGFloat) {
        #expect(CoverLayout.list.columnCount(width: width, isAccessibilitySize: false) == 1)
        #expect(CoverLayout.large.columnCount(width: width, isAccessibilitySize: false) == 2)
        #expect(CoverLayout.medium.columnCount(width: width, isAccessibilitySize: false) == 3)
        #expect(CoverLayout.small.columnCount(width: width, isAccessibilitySize: false) == 4)
    }

    @Test func aWiderScreenShowsMoreCoversOfAboutTheSameSize() {
        let sideways = CoverLayout.allCases.map { $0.columnCount(width: 750, isAccessibilitySize: false) }
        #expect(sideways == [1, 4, 5, 7])
        let tablet = CoverLayout.allCases.map { $0.columnCount(width: 1_000, isAccessibilitySize: false) }
        #expect(tablet == [1, 5, 6, 9])
    }

    @Test(arguments: [343, 370, 408] as [CGFloat])
    func accessibilityTextHasTwoAcrossAtMostOnAPhone(width: CGFloat) {
        #expect(CoverLayout.large.columnCount(width: width, isAccessibilitySize: true) == 1)
        #expect(CoverLayout.medium.columnCount(width: width, isAccessibilitySize: true) == 2)
        #expect(CoverLayout.small.columnCount(width: width, isAccessibilitySize: true) == 2)
    }

    /// Before the page has been measured.
    @Test func noWidthYetHasTheFewestColumns() {
        #expect(CoverLayout.allCases.map { $0.columnCount(width: 0, isAccessibilitySize: false) } == [1, 2, 3, 4])
        #expect(CoverLayout.small.columnCount(width: -32, isAccessibilitySize: false) == 4)
    }

    @Test func theSmallestCoversAreNotOfferedWithAccessibilityText() {
        #expect(CoverLayout.choices(isAccessibilitySize: false) == [.list, .large, .medium, .small])
        #expect(CoverLayout.choices(isAccessibilitySize: true) == [.list, .large, .medium])
        for layout in CoverLayout.allCases {
            #expect(layout.drawn(isAccessibilitySize: false) == layout)
            #expect(CoverLayout.choices(isAccessibilitySize: true).contains(layout.drawn(isAccessibilitySize: true)))
        }
    }

    @Test func placeholdersFillWholeRows() {
        for layout in CoverLayout.allCases {
            let columns = layout.columnCount(width: 370, isAccessibilitySize: false)
            #expect(layout.placeholderCount(width: 370, isAccessibilitySize: false).isMultiple(of: columns))
        }
    }

    /// The stored choices are part of the listener's settings.
    @Test func theStoredNamesStay() {
        #expect(CoverLayout.allCases.map(\.rawValue) == ["list", "large", "medium", "small"])
    }
}

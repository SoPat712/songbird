import Foundation
import Testing

struct SongRowFormattingTests {
    @Test func theDurationFollowsTheSubtitleAfterADot() {
        // The spaces around the dot are no-break spaces: the length never wraps away from it.
        #expect(SongRowFormatting.subtitle("Juno Reyes", duration: 201) == "Juno Reyes\u{00A0}·\u{00A0}3:21")
        #expect(!SongRowFormatting.subtitle("Juno Reyes · Two Moons", duration: 201).hasSuffix(" · 3:21"))
    }

    @Test func aLineBreaksAfterADotAndNeverBeforeIt() {
        #expect("Various Artists · 2001".breakingAfterDots == "Various Artists\u{00A0}· 2001")
        #expect(
            SongRowFormatting.subtitle("Juno Reyes · Two Moons", duration: 201)
                == "Juno Reyes\u{00A0}· Two Moons\u{00A0}·\u{00A0}3:21")
        #expect(SongRowFormatting.subtitle("Juno Reyes · Two Moons", duration: nil) == "Juno Reyes\u{00A0}· Two Moons")
    }

    @Test func aRowWithoutASubtitleShowsTheLengthAlone() {
        #expect(SongRowFormatting.subtitle("", duration: 58) == "0:58")
    }

    @Test func anUnknownLengthLeavesTheSubtitleAlone() {
        #expect(SongRowFormatting.subtitle("Ada Mirren", duration: nil) == "Ada Mirren")
        #expect(SongRowFormatting.subtitle("Ada Mirren", duration: 0) == "Ada Mirren")
        #expect(SongRowFormatting.subtitle("Ada Mirren", duration: .nan) == "Ada Mirren")
    }
}

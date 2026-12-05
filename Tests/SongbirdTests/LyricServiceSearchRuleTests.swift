import Testing

struct LyricServiceSearchRuleTests {
    @Test func aLineOfThreeWordsIsAskedAtOnce() {
        #expect(LyricServiceSearchRule.pause(for: "something in the") == .zero)
        #expect(LyricServiceSearchRule.pause(for: "Something in the way that you walk") == .zero)
    }

    @Test func aShorterLineWaitsOutASecondWithoutTyping() {
        // With the search's own 300 ms pause that makes one second.
        #expect(LyricServiceSearchRule.pause(for: "some") == .milliseconds(700))
        #expect(LyricServiceSearchRule.pause(for: "paper  boats") == .milliseconds(700))
    }
}

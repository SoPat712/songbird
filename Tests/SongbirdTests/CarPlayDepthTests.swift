import CarPlayContent
import Testing

struct CarPlayDepthTests {
    @Test func aShallowStackIsLeftAlone() {
        for depth in 0...4 { #expect(CarPlayDepth.popIndex(depth: depth) == nil) }
        #expect(CarPlayDepth.popIndex(depth: 3, adding: 2) == nil)
    }

    @Test func aFullStackGivesUpItsLastPage() {
        #expect(CarPlayDepth.popIndex(depth: 5) == 3)
    }

    @Test func roomForTwoKeepsThreePages() {
        #expect(CarPlayDepth.popIndex(depth: 5, adding: 2) == 2)
        #expect(CarPlayDepth.popIndex(depth: 4, adding: 2) == 2)
    }

    @Test func theTabBarAlwaysStays() {
        #expect(CarPlayDepth.popIndex(depth: 1, adding: 9) == nil)
        #expect(CarPlayDepth.popIndex(depth: 5, adding: 9) == 0)
    }

    @Test func whatIsKeptAndAddedFits() {
        for depth in 2...8 {
            for adding in 1...3 {
                guard let index = CarPlayDepth.popIndex(depth: depth, adding: adding) else { continue }
                #expect(index + 1 + adding <= CarPlayDepth.maximum)
            }
        }
    }
}

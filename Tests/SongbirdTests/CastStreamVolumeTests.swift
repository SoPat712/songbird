import Testing

@testable import Casting

struct CastStreamVolumeTests {
    @Test(arguments: [Float(0), 0.25, 0.5, 0.75, 1])
    func preservesValidStreamLevels(volume: Float) {
        #expect(CastStreamVolume.clamped(volume) == volume)
    }

    @Test func clampsOutOfRangeValues() {
        #expect(CastStreamVolume.clamped(-0.25) == 0)
        #expect(CastStreamVolume.clamped(1.25) == 1)
        #expect(CastStreamVolume.clamped(-Float.greatestFiniteMagnitude) == 0)
        #expect(CastStreamVolume.clamped(Float.greatestFiniteMagnitude) == 1)
    }

    @Test func invalidInputsProduceFiniteLevels() {
        #expect(CastStreamVolume.clamped(.nan) == 0)
        #expect(CastStreamVolume.clamped(-.infinity) == 0)
        #expect(CastStreamVolume.clamped(.infinity) == 1)
    }
}

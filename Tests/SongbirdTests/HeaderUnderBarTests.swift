import CoreGraphics
import Testing

/// An artist's header on a phone: 416 points high, the bar of buttons ending at 116 with their middle at 84.
struct HeaderUnderBarTests {
    private func part(scrolled: CGFloat, pictureTop: CGFloat = 0, pictureHeight: CGFloat? = nil) -> HeaderUnderBar {
        HeaderUnderBar(
            scrolled: scrolled, topInset: 116, height: 416, pictureEnds: 0.75, pictureTop: pictureTop,
            pictureHeight: pictureHeight)
    }

    @Test func theButtonsStandOnThePartOfThePictureBehindThem() {
        #expect(part(scrolled: 0) == .picture(eighth: 1))
        #expect(part(scrolled: 20) == .picture(eighth: 2))
        #expect(part(scrolled: 227) == .picture(eighth: 5))
    }

    @Test func aPagePulledDownKeepsWhatItHadAtRest() {
        #expect(part(scrolled: -120) == .picture(eighth: 1))
    }

    @Test func aPictureThatBeginsLowerOrIsTallerHasAnotherPartThere() {
        #expect(part(scrolled: 0, pictureTop: 59) == .picture(eighth: 0))
        #expect(part(scrolled: 0, pictureTop: 100) == .picture(eighth: 0))
        #expect(part(scrolled: 227, pictureHeight: 620) == .picture(eighth: 4))
    }

    @Test func theFootOfTheHeaderComesBeforeThePage() {
        #expect(part(scrolled: 228) == .foot)
        #expect(part(scrolled: 331) == .foot)
    }

    @Test func pastTheHeaderTheyStandOnThePage() {
        #expect(part(scrolled: 332) == .page)
        #expect(part(scrolled: 5_000) == .page)
    }
}

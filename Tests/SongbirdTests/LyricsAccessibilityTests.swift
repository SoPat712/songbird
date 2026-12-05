import LyricsKit
import Testing

struct LyricsAccessibilityTests {
    @Test func browsingDefersCurrentLinesUntilExplicitFollow() {
        var following = LyricsFollowingState()
        let result1 = following.shouldAnnounce(0, voiceOverIsRunning: true, isVisible: true)
        #expect(result1)

        following.beginBrowsing()
        let result2 = following.shouldAnnounce(1, voiceOverIsRunning: true, isVisible: true)
        #expect(!result2)
        let result3 = following.resumeAutomatically(accessibilityInteractionIsActive: true)
        #expect(!result3)
        #expect(following.isBrowsing)
        let result4 = following.shouldAnnounce(2, voiceOverIsRunning: true, isVisible: true)
        #expect(!result4)

        following.followPlayback()
        #expect(!following.isBrowsing)
        let result5 = following.shouldAnnounce(2, voiceOverIsRunning: true, isVisible: true)
        #expect(result5)
        let result6 = following.shouldAnnounce(2, voiceOverIsRunning: true, isVisible: true)
        #expect(!result6)
    }

    @Test func touchTimeoutResumesScrollingWithoutRestoringSpeech() {
        var following = LyricsFollowingState()
        following.beginBrowsing()
        let result7 = following.resumeAutomatically(accessibilityInteractionIsActive: false)
        #expect(result7)
        #expect(!following.isBrowsing)
        let result8 = following.shouldAnnounce(1, voiceOverIsRunning: true, isVisible: true)
        #expect(!result8)

        following.followPlayback()
        let result9 = following.shouldAnnounce(1, voiceOverIsRunning: true, isVisible: true)
        #expect(result9)
    }

    @Test func newLyricsPreserveBrowsingAndResetLineIdentity() {
        var following = LyricsFollowingState()
        let result10 = following.shouldAnnounce(0, voiceOverIsRunning: true, isVisible: true)
        #expect(result10)
        following.beginBrowsing()
        following.resetAnnouncements()
        #expect(following.isBrowsing)
        let result11 = following.shouldAnnounce(0, voiceOverIsRunning: true, isVisible: true)
        #expect(!result11)

        following.followPlayback()
        let result12 = following.shouldAnnounce(0, voiceOverIsRunning: true, isVisible: true)
        #expect(result12)
    }

    @Test func silenceAndRepeatedFollowDoNotRepeatTheSameLine() {
        var following = LyricsFollowingState()
        let result13 = following.shouldAnnounce(0, voiceOverIsRunning: true, isVisible: true)
        #expect(result13)
        let result14 = following.shouldAnnounce(nil, voiceOverIsRunning: true, isVisible: true)
        #expect(!result14)
        following.beginBrowsing()
        following.followPlayback()
        let result15 = following.shouldAnnounce(0, voiceOverIsRunning: true, isVisible: true)
        #expect(!result15)
        let result16 = following.shouldAnnounce(1, voiceOverIsRunning: true, isVisible: true)
        #expect(result16)
        let result17 = following.shouldAnnounce(0, voiceOverIsRunning: true, isVisible: true)
        #expect(result17)
    }

    @Test func hiddenOrUnspokenLinesAreNotConsumed() {
        var following = LyricsFollowingState()
        let result18 = following.shouldAnnounce(0, voiceOverIsRunning: false, isVisible: true)
        #expect(!result18)
        let result19 = following.shouldAnnounce(0, voiceOverIsRunning: true, isVisible: false)
        #expect(!result19)
        let result20 = following.shouldAnnounce(0, voiceOverIsRunning: true, isVisible: true)
        #expect(result20)
    }

    @Test(arguments: [0.22, 0.3, 0.32, 0.5, 0.85, 1])
    func increasedContrastKeepsInactiveLyricsReadable(normalOpacity: Double) {
        let increased = LyricsContrastStyle(isIncreased: true)
        #expect(increased.lineOpacity(normalOpacity) >= 0.6)
        #expect(!increased.allowsBlur)

        let standard = LyricsContrastStyle(isIncreased: false)
        #expect(standard.lineOpacity(normalOpacity) == normalOpacity)
        #expect(standard.allowsBlur)
    }

    @Test(arguments: [0.5, 1])
    func unsungWordsRetainContrastAfterBackgroundVocalDimming(normalOpacity: Double) {
        let increased = LyricsContrastStyle(isIncreased: true)
        let fullOpacity = increased.lineOpacity(normalOpacity)
        let unsungOpacity = increased.unsungWordOpacity(fullOpacity: fullOpacity)
        #expect(fullOpacity * unsungOpacity >= 0.55 - 0.000001)
        #expect(unsungOpacity <= 1)
        #expect(LyricsContrastStyle(isIncreased: false).unsungWordOpacity(fullOpacity: normalOpacity) == 0.32)
    }
}

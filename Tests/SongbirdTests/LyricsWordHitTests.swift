import Foundation
import Testing

struct LyricsWordHitTests {
    private let frames = [
        LyricsWordHit.Frame(start: 12, rect: CGRect(x: 20, y: 10, width: 40, height: 30)),
        LyricsWordHit.Frame(start: 13, rect: CGRect(x: 68, y: 10, width: 30, height: 30)),
    ]

    @Test func tapInsideWordUsesItsStart() {
        let start = LyricsWordHit.start(at: CGPoint(x: 80, y: 25), frames: frames, lineStart: 10)

        #expect(start == 13)
    }

    @Test(arguments: [
        CGPoint(x: 14.1, y: 25), CGPoint(x: 40, y: 4.1),
        CGPoint(x: 40, y: 45.9), CGPoint(x: 65.9, y: 45.9),
    ])
    func tapWithinSixPointSlopUsesWordStart(point: CGPoint) {
        let start = LyricsWordHit.start(at: point, frames: [frames[0]], lineStart: 10)

        #expect(start == 12)
    }

    @Test func overlappingSlopUsesNearestWordBounds() {
        let nearerFirst = LyricsWordHit.start(at: CGPoint(x: 63, y: 25), frames: frames, lineStart: 10)
        let nearerSecond = LyricsWordHit.start(at: CGPoint(x: 65, y: 25), frames: frames, lineStart: 10)

        #expect(nearerFirst == 12)
        #expect(nearerSecond == 13)
    }

    @Test func tapInsideWideWordWinsOverNeighboringSlop() {
        let frames = [
            LyricsWordHit.Frame(start: 12, rect: CGRect(x: 20, y: 10, width: 100, height: 30)),
            LyricsWordHit.Frame(start: 13, rect: CGRect(x: 122, y: 10, width: 10, height: 30)),
        ]
        let start = LyricsWordHit.start(at: CGPoint(x: 119, y: 25), frames: frames, lineStart: 10)

        #expect(start == 12)
    }

    @Test(arguments: [CGPoint(x: 0, y: 25), CGPoint(x: 13, y: 25), CGPoint(x: 40, y: 47)])
    func tapOutsideWordSlopUsesLineStart(point: CGPoint) {
        let start = LyricsWordHit.start(at: point, frames: frames, lineStart: 10)

        #expect(start == 10)
    }

    @Test func emptyFramesUseLineStart() {
        let start = LyricsWordHit.start(at: CGPoint(x: 40, y: 25), frames: [], lineStart: 10)

        #expect(start == 10)
    }

    /// A tap on the last words of the line above the one being sung starts that line over; the same tap on
    /// the line being sung, or on one still to come, seeks to the word.
    @Test func aLineAlreadySungStartsOverWhereverItIsTapped() {
        let frames = [
            LyricsWordHit.Frame(start: 10, rect: CGRect(x: 0, y: 0, width: 60, height: 30)),
            LyricsWordHit.Frame(start: 12.5, rect: CGRect(x: 70, y: 0, width: 60, height: 30)),
        ]
        let lastWord = CGPoint(x: 100, y: 15)
        #expect(LyricsWordHit.seekTime(at: lastWord, frames: frames, lineStart: 10, playingLineStart: 13) == 10)
        #expect(LyricsWordHit.seekTime(at: lastWord, frames: frames, lineStart: 10, playingLineStart: 10) == 12.5)
        #expect(LyricsWordHit.seekTime(at: lastWord, frames: frames, lineStart: 10, playingLineStart: 4) == 12.5)
        #expect(LyricsWordHit.seekTime(at: lastWord, frames: frames, lineStart: 10, playingLineStart: nil) == 12.5)
    }
}

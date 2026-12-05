import SongbirdModels
import Foundation
import Testing

struct PlaybackFailureAnnouncementTests {
    @Test func aFailureIsAnnouncedOnlyOnceByIdentity() {
        var announcements = PlaybackFailureAnnouncements()
        let id = UUID()
        let message = "Couldn't play this song. Skipped to the next song."
        announcements.receive(id: id, message: message)
        announcements.receive(id: id, message: message)
        #expect(announcements.nextAnnouncement(isAllowed: true) == message)
        announcements.announcementFinished(message)
        announcements.receive(id: id, message: message)
        #expect(announcements.nextAnnouncement(isAllowed: true) == nil)

        announcements.receive(id: UUID(), message: message)
        #expect(announcements.nextAnnouncement(isAllowed: true) == message)
    }

    @Test func browsingDefersEveryDistinctFailureInOrder() {
        var announcements = PlaybackFailureAnnouncements()
        let messages = [
            "Couldn't play the first song. Skipped to the next song.",
            "Couldn't play the next song. Skipped to the next song.",
            "Couldn't play three songs. Check your connection.",
        ]
        for message in messages {
            announcements.receive(id: UUID(), message: message)
            #expect(announcements.nextAnnouncement(isAllowed: false) == nil)
        }

        for message in messages {
            #expect(announcements.nextAnnouncement(isAllowed: true) == message)
            #expect(announcements.nextAnnouncement(isAllowed: true) == nil)
            announcements.announcementFinished(message)
        }
        #expect(announcements.nextAnnouncement(isAllowed: true) == nil)
    }

    @Test func unrelatedSpeechCannotAdvancePendingFailures() {
        var announcements = PlaybackFailureAnnouncements()
        announcements.receive(id: UUID(), message: "First failure")
        announcements.receive(id: UUID(), message: "Second failure")
        #expect(!announcements.isAnnouncing)
        #expect(announcements.nextAnnouncement(isAllowed: true) == "First failure")
        #expect(announcements.isAnnouncing)
        announcements.announcementFinished("A lyric line")
        #expect(announcements.isAnnouncing)
        #expect(announcements.nextAnnouncement(isAllowed: true) == nil)

        announcements.announcementFinished("First failure")
        #expect(!announcements.isAnnouncing)
        #expect(announcements.nextAnnouncement(isAllowed: false) == nil)
        #expect(announcements.nextAnnouncement(isAllowed: true) == "Second failure")
    }

    @Test func identicalMessagesFromDistinctPendingFailuresRemainSeparateEvents() {
        var announcements = PlaybackFailureAnnouncements()
        let message = "Couldn't play this song."
        announcements.receive(id: UUID(), message: message)
        announcements.receive(id: UUID(), message: message)
        #expect(announcements.nextAnnouncement(isAllowed: true) == message)
        announcements.announcementFinished(message)
        #expect(announcements.nextAnnouncement(isAllowed: true) == message)
        announcements.announcementFinished(message)
        #expect(announcements.nextAnnouncement(isAllowed: true) == nil)
    }
}

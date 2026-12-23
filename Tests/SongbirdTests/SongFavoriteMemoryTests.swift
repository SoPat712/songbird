import Foundation
import Testing

@MainActor
struct SongFavoriteMemoryTests {
    @Test func remembersTheLastAnswerForTheAccount() {
        let memory = SongFavoriteMemory()
        let account = UUID()
        #expect(memory.songs(of: account)["a"] == nil)
        memory.note(true, songID: "a", accountID: account)
        #expect(memory.songs(of: account)["a"] == true)
        memory.note(false, songID: "a", accountID: account)
        #expect(memory.songs(of: account)["a"] == false)
        #expect(memory.songs(of: account)["b"] == nil)
    }

    @Test func anotherAccountKnowsNothing() {
        let memory = SongFavoriteMemory()
        let first = UUID()
        let second = UUID()
        memory.note(true, songID: "a", accountID: first)
        #expect(memory.songs(of: second)["a"] == nil)
        #expect(memory.songs(of: nil)["a"] == nil)
        memory.note(false, songID: "a", accountID: second)
        #expect(memory.songs(of: second)["a"] == false)
        #expect(memory.songs(of: first)["a"] == nil)
    }

    @Test func staysSmall() {
        let memory = SongFavoriteMemory(limit: 3)
        let account = UUID()
        for id in ["a", "b", "c"] { memory.note(true, songID: id, accountID: account) }
        // A new answer for a song it has makes no room.
        memory.note(false, songID: "a", accountID: account)
        #expect(memory.songs(of: account)["c"] == true)
        memory.note(true, songID: "d", accountID: account)
        #expect(memory.songs(of: account)["d"] == true)
        #expect(memory.songs(of: account)["c"] == nil)
    }
}

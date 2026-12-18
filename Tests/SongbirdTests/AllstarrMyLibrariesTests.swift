import Foundation
import SongbirdModels
import Testing

@testable import ServerKit

struct AllstarrMyLibrariesTests {
    private static let mine = MusicLibrary(id: "aaaa1111", name: "Mine")
    private static let shared = MusicLibrary(id: "bbbb2222", name: "Shared")
    private static let other = MusicLibrary(id: "cccc3333", name: "Someone else's")

    private func server(
        _ selected: [String]?, available: [MusicLibrary] = [mine, shared, other], revision: Int? = nil
    ) -> AllstarrMyLibraries {
        AllstarrMyLibraries(selected: selected, available: available, revision: revision)
    }

    @Test func theRevisionTellsEveryLibraryFromAChoiceNeverMade() throws {
        struct Preferences: Decodable { let libraries: AllstarrMyLibraries? }
        let body = #"{"heartAction":"keep","libraries":{"selected":null,"available":[],"revision":4}}"#
        #expect(try JSONDecoder().decode(Preferences.self, from: Data(body.utf8)).libraries?.revision == 4)

        // Never saved on the server: the phone's earlier choice goes up.
        #expect(
            MusicLibrarySync.plan(phone: [Self.mine], server: server(nil, revision: 0), state: nil)
                == .upload(["aaaa1111"])
        )
        // Saved as every library in another app since the phone last looked: the phone takes it.
        #expect(
            MusicLibrarySync.plan(phone: [Self.mine], server: server(nil, revision: 4), state: .synced, lastRevision: 3)
                == .adopt([])
        )
        // The same on the first comparison: the server's is a choice somebody made.
        #expect(MusicLibrarySync.plan(phone: [Self.mine], server: server(nil, revision: 2), state: nil) == .adopt([]))
        #expect(
            MusicLibrarySync.plan(
                phone: [Self.mine], server: server(["bbbb2222"], revision: 5), state: .synced, lastRevision: 4)
                == .adopt([Self.shared])
        )
    }

    @Test func aServerWhoseRevisionWentBackwardsHasLostSavesAndThePhonesChoiceGoesUp() {
        // A rollback to nothing.
        #expect(
            MusicLibrarySync.plan(phone: [Self.mine], server: server(nil, revision: 0), state: .synced, lastRevision: 2)
                == .upload(["aaaa1111"])
        )
        // A restore to an older choice.
        #expect(
            MusicLibrarySync.plan(
                phone: [Self.mine], server: server(["bbbb2222"], revision: 1), state: .synced, lastRevision: 3)
                == .upload(["aaaa1111"])
        )
        // The phone's latest was every library.
        #expect(
            MusicLibrarySync.plan(phone: [], server: server(["bbbb2222"], revision: 1), state: .synced, lastRevision: 3)
                == .upload(nil)
        )
    }

    @Test func preferencesDecodeTheChoiceAndWhatCanBeChosen() throws {
        let body = #"""
            {"heartAction":"keep","libraries":{"selected":["bbbb2222"],"available":[
              {"id":"aaaa1111","name":"Mine"},{"id":"bbbb2222","name":"Shared"}]}}
            """#
        struct Preferences: Decodable { let libraries: AllstarrMyLibraries? }
        let libraries = try #require(JSONDecoder().decode(Preferences.self, from: Data(body.utf8)).libraries)

        #expect(libraries.selected == ["bbbb2222"])
        #expect(libraries.available == [Self.mine, Self.shared])
        #expect(libraries.chosen == [Self.shared])
    }

    @Test func everyLibraryIsNoChoiceAndUnreadableLibrariesAreNil() throws {
        struct Preferences: Decodable { let libraries: AllstarrMyLibraries? }
        let all = #"{"heartAction":"keep","libraries":{"selected":null,"available":[{"id":"aaaa1111","name":"Mine"}]}}"#
        let unreadable = #"{"heartAction":"keep","libraries":null}"#

        #expect(try JSONDecoder().decode(Preferences.self, from: Data(all.utf8)).libraries?.chosen == [])
        #expect(try JSONDecoder().decode(Preferences.self, from: Data(unreadable.utf8)).libraries == nil)
    }

    @Test func aChangeSendsAnExplicitNullForEveryLibrary() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let all = AllstarrMyLibrariesClient.Change(libraries: .init(selected: nil))
        let some = AllstarrMyLibrariesClient.Change(libraries: .init(selected: ["aaaa1111"]))

        #expect(String(decoding: try encoder.encode(all), as: UTF8.self) == #"{"libraries":{"selected":null}}"#)
        #expect(
            String(decoding: try encoder.encode(some), as: UTF8.self) == #"{"libraries":{"selected":["aaaa1111"]}}"#)
    }

    @Test func aChoiceMadeOnThePhoneFirstIsSentUpOnce() {
        // The server has kept no choice yet and the phone already has one.
        #expect(MusicLibrarySync.plan(phone: [Self.mine], server: server(nil), state: nil) == .upload(["aaaa1111"]))
        // With nothing chosen on either side there is nothing to send.
        #expect(MusicLibrarySync.plan(phone: [], server: server(nil), state: nil) == .none)
        // A choice the server already holds wins the first comparison.
        #expect(
            MusicLibrarySync.plan(phone: [Self.mine], server: server(["bbbb2222"]), state: nil) == .adopt([Self.shared])
        )
    }

    @Test func afterTheFirstComparisonAChoiceTheServerHoldsLeads() {
        // A server holding no choice never clears the phone's: it may have lost it. The phone's goes up again.
        #expect(MusicLibrarySync.plan(phone: [Self.mine], server: server(nil), state: .synced) == .upload(["aaaa1111"]))
        #expect(
            MusicLibrarySync.plan(phone: [Self.mine], server: server(["aaaa1111", "bbbb2222"]), state: .synced)
                == .adopt([Self.mine, Self.shared])
        )
        #expect(MusicLibrarySync.plan(phone: [Self.mine], server: server(["aaaa1111"]), state: .synced) == .none)
    }

    @Test func aChangeTheServerHasNotTakenYetIsSentAgain() {
        #expect(
            MusicLibrarySync.plan(phone: [Self.shared], server: server(["aaaa1111"]), state: .pending)
                == .upload(["bbbb2222"])
        )
        // Back to every library on the phone.
        #expect(MusicLibrarySync.plan(phone: [], server: server(["aaaa1111"]), state: .pending) == .upload(nil))
        #expect(MusicLibrarySync.plan(phone: [Self.mine], server: server(["aaaa1111"]), state: .pending) == .none)
    }

    @Test func librariesTheServerDoesNotOfferAreNeverSent() {
        let offered = [Self.mine, Self.shared]
        // The household setting leaves one of the phone's libraries out: only the offered one goes up.
        #expect(
            MusicLibrarySync.plan(phone: [Self.mine, Self.other], server: server(nil, available: offered), state: nil)
                == .upload(["aaaa1111"])
        )
        // The phone's choice names only a library the server doesn't offer. A choice the server holds is taken;
        // without one nothing changes, so a mismatch of ids never clears the phone's choice.
        #expect(
            MusicLibrarySync.plan(phone: [Self.other], server: server(nil, available: offered), state: nil)
                == .unresolved)
        #expect(
            MusicLibrarySync.plan(phone: [Self.other], server: server(nil, available: offered), state: .pending)
                == .unresolved
        )
        #expect(
            MusicLibrarySync.plan(
                phone: [Self.other], server: server(["bbbb2222"], available: offered), state: .pending)
                == .adopt([Self.shared])
        )
        #expect(
            MusicLibrarySync.plan(phone: [Self.other], server: server(["bbbb2222"], available: offered), state: nil)
                == .adopt([Self.shared])
        )
    }

    @Test func idsMatchWithOrWithoutDashes() {
        let dashed = MusicLibrary(id: "AAAA-1111", name: "Mine")

        #expect(MusicLibrarySync.plan(phone: [dashed], server: server(["aaaa1111"]), state: .synced) == .none)
        #expect(server(["AAAA-1111"]).chosen == [Self.mine])
    }
}

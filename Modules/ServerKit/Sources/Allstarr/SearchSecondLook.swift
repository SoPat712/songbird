import SongbirdModels

/// Puts a search's one or two answers from the server together.
///
/// The server ends an answer after three seconds, whoever has answered by then. While it is busy that can be a single
/// song from the quickest service, which would stay all there is until the words are typed anew. Such an answer isn't
/// the end yet: the server is asked once more, and what it found first stays until the second answer has as much.
actor SearchSecondLook {
    /// What was handed on last.
    private var last: RankedSearchSnapshot?
    private var first: RankedSearchSnapshot?

    /// Whether the first answer calls for a second one.
    var isNeeded: Bool { first != nil }

    /// A snapshot of the first answer. A thin last one is handed on as one that more can follow.
    func take(_ snapshot: RankedSearchSnapshot) -> RankedSearchSnapshot {
        var taken = snapshot
        if snapshot.isThin {
            first = snapshot
            taken.done = false
        }
        last = taken
        return taken
    }

    /// A snapshot of the second answer, or nil while it has less than the first.
    func takeAgain(_ snapshot: RankedSearchSnapshot) -> RankedSearchSnapshot? {
        guard let first, snapshot.size >= first.size else { return nil }
        var taken = snapshot
        taken.revision += first.revision
        last = taken
        return taken
    }

    /// The end of the search, when the second answer broke off or had less than the first.
    func end() -> RankedSearchSnapshot? {
        guard var end = last, !end.done else { return nil }
        end.revision += 1
        end.done = true
        last = end
        return end
    }
}

extension RankedSearchSnapshot {
    /// Whether the answer ended with hardly a song while most of the services had yet to say anything.
    var isThin: Bool {
        done && sections.songs.count < 5 && late.count > Set(providers).subtracting(late).count
    }

    fileprivate var size: Int {
        max(
            items.count,
            sections.songs.count + sections.albums.count + sections.artists.count + sections.playlists.count)
    }
}

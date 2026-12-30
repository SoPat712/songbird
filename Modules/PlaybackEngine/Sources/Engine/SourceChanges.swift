import Synchronization

/// The changes of source that came to nothing: the source the listener chose for the playing song failed, or had no audio
/// in time, and the song plays on from the one it has. Counted by song, so whoever asked for a change can tell a source
/// that was given up from one that took over: `AudioPlayer.isChangingSource` ends with either.
public enum SourceChanges {
    private static let givenUp = Mutex<[String: Int]>([:])

    public static func timesGivenUp(for songID: String) -> Int { givenUp.withLock { $0[songID] ?? 0 } }

    /// Takes the engine's own word for it, in the names its log has for the two ways a source is given up.
    static func note(_ event: String, songID: String?) {
        guard let songID, event == "source-failed" || event == "source-given-up" else { return }
        givenUp.withLock { $0[songID, default: 0] += 1 }
    }
}

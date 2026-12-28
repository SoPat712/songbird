#if DEBUG
import Foundation
import MediaIntents
import PlaybackEngine

/// Hands a list of requests to Siri's music actions the way iOS does and prints what each one found and did, since
/// nobody can speak to a simulator. `-SongbirdDebugSiriAudit <file>` with the route `search`: one request on each line,
/// the words alone, or an action, a "|" and the words ("like|Papaoutai", "add to Gym|Papaoutai").
@MainActor
enum SiriAudit {
    static func runIfAsked(isSignedIn: Bool) async {
        guard #available(iOS 27.0, *), isSignedIn,
            let path = UserDefaults.standard.string(forKey: "SongbirdDebugSiriAudit"),
            let list = try? String(contentsOfFile: path, encoding: .utf8)
        else { return }
        for line in list.split(separator: "\n").map(String.init) {
            guard !Task.isCancelled else { return }
            let parts = line.split(separator: "|", maxSplits: 1).map(String.init)
            let (action, words) = parts.count == 2 ? (parts[0], parts[1]) : ("find", line)
            let start = ContinuousClock.now
            var outcome: String
            do {
                outcome = try await run(action, words: words)
            } catch {
                outcome = "FAILED: \(error.localizedDescription)"
            }
            let duration = Int((ContinuousClock.now - start) / .milliseconds(1))
            print("SIRI \(action) | \(words) -> \(outcome) (\(duration) ms)")
            fflush(stdout)
        }
        print("SIRI-END")
        fflush(stdout)
    }

    @available(iOS 27.0, *)
    private static func run(_ action: String, words: String) async throws -> String {
        let search = AudioSearch(criteria: words == "-" ? .unspecified : .searchQuery(words))
        guard let item = try await SiriAudioSearchQuery().values(for: search).first else { return "nothing" }
        let found = describe(item)
        switch action {
        case "find": return found
        case "like", "unset":
            let intent = UpdateAudioAffinityIntent()
            intent.affinityState = action == "like" ? .like : .unset
            intent.target = item
            _ = try await intent.perform()
        case "library":
            let intent = AddAudioToLibraryIntent()
            intent.audioEntity = item
            _ = try await intent.perform()
        case "play", "next", "tail", "shuffle":
            let intent = PlayAudioIntent()
            intent.audioEntity = item
            intent.playbackAttributes = action == "shuffle" ? [.shuffle] : []
            intent.queueLocation = action == "next" ? .next : action == "tail" ? .tail : nil
            _ = try await intent.perform()
        case let action where action.hasPrefix("add to "):
            let name = String(action.dropFirst("add to ".count))
            guard let list = try await PlaylistEntityQuery().entities(matching: name).first else {
                return "no playlist"
            }
            let intent = AddAudioToPlaylistIntent()
            intent.audioEntity = item
            intent.playlist = list
            _ = try await intent.perform()
            return "\(found), added to \(list.title)"
        default: return "unknown action"
        }
        return "\(found), done"
    }

    @available(iOS 27.0, *)
    private static func describe(_ item: SiriAudioItem) -> String {
        switch item {
        case .song(let song): "song \(song.title) · \(song.artistName) · \(song.albumTitle ?? "no album")"
        case .album(let album): "album \(album.title) · \(album.artistName)"
        case .artist(let artist): "artist \(artist.name)"
        case .playlist(let playlist): "playlist \(playlist.title)"
        case .songCollection(let songs): "songs \(songs.title ?? "")"
        }
    }
}
#endif

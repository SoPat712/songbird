import AVFAudio
import Foundation
import PlaybackEngine

struct PlayerStreamFailure: LocalizedError, StreamFailureWrapping {
    let sessionId: String
    let underlying: any Error

    var errorDescription: String? { underlying.localizedDescription }
}

extension StreamSource {
    func identifyingPlayerSession(_ id: String?) -> StreamSource {
        let url: URL
        switch self {
        case .file(let location, _, _), .transcode(let location, _, _): url = location
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return self }
        components.fragment = id.map { "songbird-playback-\($0)" }
        guard let location = components.url else { return self }
        switch self {
        case .file(_, let headers, let container): return .file(url: location, headers: headers, container: container)
        case .transcode(_, let headers, let container):
            return .transcode(url: location, headers: headers, container: container)
        }
    }

    var playerSessionId: String? {
        let url: URL
        switch self {
        case .file(let location, _, _), .transcode(let location, _, _): url = location
        }
        guard let fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.fragment,
            fragment.hasPrefix("songbird-playback-")
        else { return nil }
        return String(fragment.dropFirst("songbird-playback-".count))
    }
}

extension PCMSourceFactory {
    var trackingPlayerFailures: PCMSourceFactory {
        trackingPlayerFailures(onFailure: { _, _ in })
    }

    func trackingPlayerFailures(onFailure: @escaping @Sendable (String, any Error) -> Void) -> PCMSourceFactory {
        let factory = self
        return PCMSourceFactory { source, startAt in
            guard let id = source.playerSessionId else { return try factory.open(source, startAt) }
            // Fragments identify duplicate occurrences locally and never reach a decoder or server.
            do {
                let decoder = try factory.open(source.identifyingPlayerSession(nil), startAt)
                return PlayerPCMSource(source: decoder, sessionId: id, onFailure: onFailure)
            } catch {
                onFailure(id, error)
                throw PlayerStreamFailure(sessionId: id, underlying: error)
            }
        }
    }
}

private final class PlayerPCMSource: PCMSource, LoadingReporting {
    let source: any PCMSource
    let sessionId: String
    let onFailure: @Sendable (String, any Error) -> Void

    init(source: any PCMSource, sessionId: String, onFailure: @escaping @Sendable (String, any Error) -> Void) {
        self.source = source
        self.sessionId = sessionId
        self.onFailure = onFailure
    }

    var processingFormat: AVAudioFormat { source.processingFormat }
    var knownLengthInFrames: AVAudioFramePosition? { source.knownLengthInFrames }
    var position: AVAudioFramePosition { source.position }
    var loadedAudio: LoadedAudio? { (source as? any LoadingReporting)?.loadedAudio }

    func read(maxFrames: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
        do {
            return try source.read(maxFrames: maxFrames)
        } catch let gap as UnreadableAudio {
            // Not a failure: the engine goes on after the damaged stretch.
            throw gap
        } catch {
            onFailure(sessionId, error)
            throw PlayerStreamFailure(sessionId: sessionId, underlying: error)
        }
    }

    func seek(to frame: AVAudioFramePosition) throws {
        do { try source.seek(to: frame) } catch {
            onFailure(sessionId, error)
            throw PlayerStreamFailure(sessionId: sessionId, underlying: error)
        }
    }
}

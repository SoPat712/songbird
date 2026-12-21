import Foundation

/// What the Watch's screens need from whatever plays the music. Today that's the iPhone over WatchConnectivity;
/// a player on the Watch itself (downloaded playlists) can stand in later without the screens changing.
public protocol WatchMusicSource: AnyObject, Sendable {
    /// States and reachability as they change, for as long as the source lives. One reader.
    var events: AsyncStream<WatchSourceEvent> { get }
    /// Connects; calling it again does nothing.
    func start()
    /// Answers one request, or throws `WatchFailure` (including `.unavailable` when nothing answers in time).
    func send(_ request: WatchRequest) async throws -> WatchReply
    /// Returns once everything already on its way has arrived, or after a few seconds.
    func waitForDelivery() async
}

public enum WatchSourceEvent: Hashable, Sendable {
    case state(WatchPhoneState)
    /// Whether requests can be answered right now.
    case reachable(Bool)
}

extension WatchMusicSource {
    public func waitForDelivery() async {}

    /// Performs a command and returns the state after it.
    public func perform(_ command: WatchCommand) async throws -> WatchPhoneState {
        switch try await send(.command(command)) {
        case .state(let state): return state
        case .failed(let failure): throw failure
        default: throw WatchFailure.invalid
        }
    }

    public func browse(_ request: WatchBrowseRequest) async throws -> WatchBrowsePage {
        switch try await send(.browse(request)) {
        case .page(let page): return page
        case .failed(let failure): throw failure
        default: throw WatchFailure.invalid
        }
    }

    public func artwork(_ url: String, pixels: Int) async throws -> Data? {
        switch try await send(.artwork(url: url, pixels: pixels)) {
        case .artwork(let data): return data
        case .failed(.notFound): return nil
        case .failed(let failure): throw failure
        default: throw WatchFailure.invalid
        }
    }
}

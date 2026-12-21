import Foundation
import Network
import Synchronization

/// The network class used to select streaming quality.
public enum NetworkKind: Sendable {
    case wifi, cellular
}

/// Observes network changes and exposes the latest value across threads.
public final class NetworkMonitor: Sendable {
    struct Path: Equatable, Sendable {
        enum Interface: Hashable, Sendable {
            case wifi, cellular, wiredEthernet, loopback, other
        }

        let isConnected: Bool
        let interfaces: Set<Interface>

        func shouldNotifyChange(from previous: Path?) -> Bool {
            isConnected && self != previous
        }
    }

    private struct State {
        var kind = NetworkKind.wifi
        var isConnected = true
        var onConnectionChange: (@Sendable (Bool) -> Void)?
        var path: Path?
        var onPathChange: (@Sendable (NetworkKind) -> Void)?
    }

    private let monitor: NWPathMonitor
    private let state = Mutex(State())

    /// One for readers that only ask whether the phone has a network at all.
    public static let shared = NetworkMonitor()

    /// Starts observing paths on a background queue.
    public init() {
        monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let kind: NetworkKind = path.usesInterfaceType(.cellular) || path.isExpensive ? .cellular : .wifi
            let isConnected = path.status == .satisfied
            let interfaces: [(Path.Interface, NWInterface.InterfaceType)] = [
                (.wifi, .wifi), (.cellular, .cellular), (.wiredEthernet, .wiredEthernet),
                (.loopback, .loopback), (.other, .other),
            ]
            let current = Path(
                isConnected: isConnected,
                interfaces: Set(interfaces.compactMap { path.usesInterfaceType($0.1) ? $0.0 : nil })
            )
            let changed = self?.state.withLock { state in
                let handler = state.isConnected == isConnected ? nil : state.onConnectionChange
                let pathHandler = current.shouldNotifyChange(from: state.path) ? state.onPathChange : nil
                state.kind = kind
                state.isConnected = isConnected
                state.path = current
                return (handler, pathHandler)
            }
            changed?.0?(isConnected)
            changed?.1?(kind)
        }
        monitor.start(queue: DispatchQueue(label: "me.joshpatra.songbird.network"))
    }

    /// The latest path classification; Wi-Fi until the first path update arrives.
    public var current: NetworkKind {
        state.withLock { $0.kind }
    }

    /// Whether any network path is available; true until the first path update arrives.
    public var isConnected: Bool {
        state.withLock { $0.isConnected }
    }

    /// Called on the monitor's queue whenever the phone gains or loses its network path.
    public func onConnectionChange(_ handler: @escaping @Sendable (Bool) -> Void) {
        state.withLock { $0.onConnectionChange = handler }
    }

    /// Called on the monitor's queue when a satisfied path changes interface or becomes available.
    public func onPathChange(_ handler: @escaping @Sendable (NetworkKind) -> Void) {
        state.withLock { $0.onPathChange = handler }
    }

    deinit {
        monitor.cancel()
    }
}

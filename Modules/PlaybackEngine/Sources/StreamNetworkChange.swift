import Synchronization

protocol StreamNetworkChangeObserving: AnyObject, Sendable {
    func networkDidChange()
}

/// Tells active streams to check whether their connection needs replacing after a path change.
public enum StreamNetworkChange {
    static let registry = StreamNetworkChangeRegistry()

    /// Queues a connection check on each stream's background queue.
    public static func networkChanged() {
        registry.networkChanged()
    }
}

final class StreamNetworkChangeRegistry: Sendable {
    private struct WeakStream: Sendable {
        weak var value: (any StreamNetworkChangeObserving)?
    }

    private let streams = Mutex<[ObjectIdentifier: WeakStream]>([:])

    var count: Int { streams.withLock { $0.count } }

    func register(_ stream: any StreamNetworkChangeObserving) {
        streams.withLock { $0[ObjectIdentifier(stream)] = WeakStream(value: stream) }
    }

    func unregister(_ stream: any StreamNetworkChangeObserving) {
        _ = streams.withLock { $0.removeValue(forKey: ObjectIdentifier(stream)) }
    }

    func networkChanged() {
        let active = streams.withLock { streams in
            streams = streams.filter { $0.value.value != nil }
            return streams.values.compactMap(\.value)
        }
        for stream in active { stream.networkDidChange() }
    }
}

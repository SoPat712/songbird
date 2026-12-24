import Network

/// What the phone is connected through. iOS reports a connection again when only something else about it moved, its
/// quality for one, and a report taken for a change looks for the server again; two equal routes are the same network.
struct NetworkRoute: Equatable, Sendable {
    let isConnected: Bool
    let isCellular: Bool
    var interfaces: Set<String> = []
    /// Tells one Wi-Fi from the next, which share an interface.
    var gateways: Set<NWEndpoint> = []
}

extension NetworkRoute {
    init(_ path: NWPath) {
        isConnected = path.status == .satisfied
        isCellular = path.usesInterfaceType(.cellular) || path.isExpensive
        interfaces = Set(path.availableInterfaces.map(\.name))
        gateways = Set(path.gateways)
    }
}

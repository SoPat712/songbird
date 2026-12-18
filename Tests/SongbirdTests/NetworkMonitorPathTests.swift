import Testing

@testable import ServerKit

struct NetworkMonitorPathTests {
    @Test(arguments: [NetworkMonitor.Path.Interface.wifi, .cellular, .wiredEthernet])
    func repeatedSatisfiedPathsDoNotNotify(interface: NetworkMonitor.Path.Interface) {
        let path = NetworkMonitor.Path(isConnected: true, interfaces: [interface])
        #expect(!path.shouldNotifyChange(from: path))
    }

    @Test(arguments: [NetworkMonitor.Path.Interface.wifi, .cellular, .wiredEthernet])
    func changingTheConnectedInterfaceNotifies(interface: NetworkMonitor.Path.Interface) {
        let previous = NetworkMonitor.Path(isConnected: true, interfaces: [interface])
        let nextInterface: NetworkMonitor.Path.Interface = interface == .wifi ? .wiredEthernet : .wifi
        let current = NetworkMonitor.Path(isConnected: true, interfaces: [nextInterface])
        #expect(current.shouldNotifyChange(from: previous))
    }

    @Test func restoringTheSameInterfaceNotifies() {
        let disconnected = NetworkMonitor.Path(isConnected: false, interfaces: [.wifi])
        let connected = NetworkMonitor.Path(isConnected: true, interfaces: [.wifi])
        #expect(connected.shouldNotifyChange(from: disconnected))
        #expect(!connected.shouldNotifyChange(from: connected))
    }

    @Test func losingConnectivityAndUpdatesWhileDisconnectedDoNotNotify() {
        let connected = NetworkMonitor.Path(isConnected: true, interfaces: [.wifi])
        let disconnected = NetworkMonitor.Path(isConnected: false, interfaces: [])
        let changedInterface = NetworkMonitor.Path(isConnected: false, interfaces: [.cellular])
        #expect(!disconnected.shouldNotifyChange(from: connected))
        #expect(!disconnected.shouldNotifyChange(from: disconnected))
        #expect(!changedInterface.shouldNotifyChange(from: disconnected))
    }

    @Test func theFirstSatisfiedPathNotifies() {
        let connected = NetworkMonitor.Path(isConnected: true, interfaces: [.cellular])
        let disconnected = NetworkMonitor.Path(isConnected: false, interfaces: [])
        #expect(connected.shouldNotifyChange(from: nil))
        #expect(!disconnected.shouldNotifyChange(from: nil))
    }
}

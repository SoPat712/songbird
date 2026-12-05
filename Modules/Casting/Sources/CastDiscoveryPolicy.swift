import CastKit
import Foundation

protocol CastDiscovering: Sendable {
    func devices() async -> AsyncStream<[CastDevice]>
    func start() async
    func stop() async
    func refresh() async
}

extension CastDiscovery: CastDiscovering {}

enum CastDiscoveryPolicy {
    static func shouldDiscover(pickerCount: Int, hasSession: Bool) -> Bool {
        pickerCount > 0 || hasSession
    }
}

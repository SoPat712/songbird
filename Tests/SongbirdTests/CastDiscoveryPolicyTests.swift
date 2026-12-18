import CastKit
import Foundation
import Testing

@testable import Casting

@MainActor
struct CastDiscoveryPolicyTests {
    @Test func discoveryRunsOnlyWhilePlayOnIsOpen() async throws {
        let discovery = CastDiscoveryRecorder()
        let controller = CastController(discovery: discovery)
        try await Task.sleep(for: .milliseconds(10))
        #expect(await discovery.starts == 0)
        controller.beginDiscovery()
        try await waitUntil { await discovery.starts == 1 }
        controller.endDiscovery()
        try await waitUntil { await discovery.stops == 1 }
    }

    @Test func discoveryRequiresPickerOrSession() {
        #expect(!CastDiscoveryPolicy.shouldDiscover(pickerCount: 0, hasSession: false))
        #expect(CastDiscoveryPolicy.shouldDiscover(pickerCount: 1, hasSession: false))
        #expect(CastDiscoveryPolicy.shouldDiscover(pickerCount: 0, hasSession: true))
    }

    private func waitUntil(_ predicate: @MainActor () async -> Bool) async throws {
        for _ in 0..<200 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Discovery did not reach the expected state")
    }
}

private actor CastDiscoveryRecorder: CastDiscovering {
    private(set) var starts = 0
    private(set) var stops = 0
    private let pair = AsyncStream<[CastDevice]>.makeStream()

    func devices() -> AsyncStream<[CastDevice]> { pair.stream }
    func start() { starts += 1 }
    func stop() { stops += 1 }
    func refresh() {}
}

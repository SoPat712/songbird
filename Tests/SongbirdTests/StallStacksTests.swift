#if DEBUG && arch(arm64)
import Foundation
import Testing

struct StallStacksTests {
    /// The copy the stall watcher takes of the main thread, taken here of a thread parked in a known function: the
    /// function is on the copied stack, under the wait it sits in and above the thread's entry.
    @Test func aStoppedThreadsStackNamesTheFunctionItWaitsIn() throws {
        let parked = Parked()
        let thread = Thread { parked.park() }
        thread.start()
        parked.ready.wait()
        // Ready is signalled just before the wait; give the thread the moment it needs to be in it.
        Thread.sleep(forTimeInterval: 0.05)
        defer { parked.release.signal() }
        let target = try #require(parked.target)

        let frames = UnsafeMutablePointer<UInt>.allocate(capacity: 96)
        defer { frames.deallocate() }
        let count = StallStacks.capture(target, into: frames, capacity: 96)

        #expect(count > 3)
        let names = (0..<count).compactMap { StallStacks.place(of: frames[$0] - ($0 == 0 ? 0 : 4))?.symbol }
        #expect(names.contains { $0.contains("park") })
        // The running function is the wait itself, in the system's code.
        #expect(names.first.map { !$0.contains("park") } ?? false)
    }

    /// Walking a thread left running (the watcher's first, harmless pass over itself) returns without stopping it.
    @Test func aPassOverTheCallersOwnThreadReturns() {
        let frames = UnsafeMutablePointer<UInt>.allocate(capacity: 32)
        defer { frames.deallocate() }
        let count = StallStacks.capture(.current(), into: frames, capacity: 32, stopping: false)
        #expect(count >= 1)
    }

    /// An image's identifier is read from the image in memory.
    @Test func aLoadedImageHasAnIdentifier() throws {
        let frames = UnsafeMutablePointer<UInt>.allocate(capacity: 8)
        defer { frames.deallocate() }
        _ = StallStacks.capture(.current(), into: frames, capacity: 8, stopping: false)
        let place = try #require(StallStacks.place(of: frames[0]))
        #expect(UUID(uuidString: StallStacks.identifier(ofImageAt: place.imageBase)) != nil)
    }
}

private final class Parked: @unchecked Sendable {
    let ready = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private(set) var target: StallStacks.Target?

    @inline(never)
    func park() {
        target = .current()
        ready.signal()
        release.wait()
    }
}
#endif

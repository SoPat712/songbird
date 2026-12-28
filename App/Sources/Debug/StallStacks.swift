#if DEBUG
import Darwin
import Foundation
import MachO
import Synchronization

// What the main thread was doing during a stall. The stall log says when the main thread was busy and
// on which screen; this says with what. A second thread watches the turn the main thread is in, and once that turn
// has run 12 ms it copies the main thread's call stack every 4 ms until the turn ends. A turn that ends as a stall
// is written to `stall-stacks.log` beside `stalls.log`; the others are dropped.
//
// Why not Instruments: a recording writes gigabytes onto the phone first (a test phone had 10.9 GB free on the day this
// was written, and a full phone breaks every app), a time profile shows only running threads, so a main thread
// that waits on a lock or on another process is invisible in it, and the simulator's app can't be recorded at all.
// This costs no storage, sees waiting as well as work, and runs wherever the app does.
//
// Off unless asked for: `-SongbirdDebugStallStacks` at launch, or the switch in Settings › Test tuning (from the
// next launch on). Read the file with `scripts/stall-stacks.py`.

/// Where the app keeps what it writes down about its own stutter.
enum DiagnosticsFolder {
    static let url: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Songbird/Diagnostics", isDirectory: true)
    }()
}

enum StallStacks {
    static let defaultsKey = "stallStacksOn"
    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains("-SongbirdDebugStallStacks")
            || UserDefaults.standard.bool(forKey: defaultsKey)
    }

    static var url: URL { DiagnosticsFolder.url.appendingPathComponent("stall-stacks.log") }

    /// A thread whose stack can be copied: its Mach port and the memory its stack lives in.
    struct Target: Sendable {
        let port: thread_act_t
        let low: UInt
        let high: UInt

        /// The calling thread.
        static func current() -> Target {
            let thread = pthread_self()
            let high = UInt(bitPattern: pthread_get_stackaddr_np(thread))
            return Target(
                port: pthread_mach_thread_np(thread), low: high - UInt(pthread_get_stacksize_np(thread)), high: high)
        }
    }

    /// A stall the main thread has reported, waiting for the watcher to write it with its stacks.
    private struct Finished: Sendable {
        let began: UInt64
        let line: String
    }

    /// When the main thread's current turn began, in Mach ticks; 0 while it sleeps.
    private static let turn = Atomic<UInt64>(0)
    private static let isRunning = Atomic<Bool>(false)
    private static let finished = Mutex<[Finished]>([])
    /// The debug tour's current step, for the stall's line.
    @MainActor static var step = ""

    // MARK: The main thread's side

    /// Starts the watcher. Call on the main thread.
    @MainActor
    static func startIfRequested() {
        guard isRequested, !isRunning.exchange(true, ordering: .relaxed) else { return }
        let main = Target.current()
        let thread = Thread { watch(main) }
        thread.name = "stall stacks"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    @MainActor
    static func turnBegan() {
        turn.store(mach_absolute_time(), ordering: .relaxed)
    }

    /// The turn is over. `stall` is its line for the file when it was long enough to write down: time, milliseconds,
    /// screen and event, tab-separated as in `stalls.log`.
    @MainActor
    static func turnEnded(stall: String?) {
        let began = turn.load(ordering: .relaxed)
        if let stall, began != 0, isRunning.load(ordering: .relaxed) {
            let line = "\(stall)\t\(step)"
            finished.withLock { $0.append(Finished(began: began, line: line)) }
        }
        turn.store(0, ordering: .relaxed)
    }

    // MARK: Copying a stack

    /// Return addresses carry a signature in their upper bits on the phone's system libraries.
    private static let codeMask: UInt = 0x0000_000F_FFFF_FFFF
    /// A saved frame pointer has a flag in bit 60 inside Swift's async functions.
    private static let stackMask: UInt = 0x0000_FFFF_FFFF_FFFF

    /// Stops the thread, copies its call stack (the running function first, then each caller) and lets it go.
    /// Returns how many addresses were written.
    ///
    /// Between stopping and letting go, nothing here may allocate, take a lock or call into the runtime: the
    /// stopped thread may hold any of those, and this thread would wait for it forever. So only register reads
    /// and memory inside the thread's own stack.
    ///
    /// `stopping: false` runs the same steps on a thread left running (the caller's own): the watcher does that
    /// once before its first real copy, so whatever these steps set up on first use is set up by then.
    @inline(never)
    static func capture(
        _ target: Target, into frames: UnsafeMutablePointer<UInt>, capacity: Int, stopping: Bool = true
    ) -> Int {
        #if arch(arm64)
        guard capacity > 0 else { return 0 }
        if stopping, thread_suspend(target.port) != KERN_SUCCESS { return 0 }
        var state = arm_thread_state64_t()
        var size = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &state) { pointer in
            pointer.withMemoryRebound(to: natural_t.self, capacity: Int(size)) {
                thread_get_state(target.port, ARM_THREAD_STATE64, $0, &size)
            }
        }
        var count = 0
        if result == KERN_SUCCESS {
            frames[0] = UInt(state.__pc) & codeMask
            count = 1
            var frame = UInt(state.__fp) & stackMask
            while count < capacity, frame >= target.low, frame &+ 16 <= target.high, frame & 0x7 == 0,
                let pair = UnsafePointer<UInt>(bitPattern: frame)
            {
                let caller = pair[0] & stackMask
                let address = pair[1] & codeMask
                guard address > 0x1000 else { break }
                frames[count] = address
                count += 1
                // Callers live higher up the stack; anything else is not a frame.
                guard caller > frame else { break }
                frame = caller
            }
        }
        if stopping { thread_resume(target.port) }
        return count
        #else
        return 0
        #endif
    }

    // MARK: The watcher

    private static let sampleCapacity = 512
    private static let depth = 192
    /// A turn is watched from here on; shorter ones are most of an animation's frames.
    private static let watchedFrom = 12.0

    private static func watch(_ main: Target) {
        let frames = UnsafeMutablePointer<UInt>.allocate(capacity: sampleCapacity * depth)
        var counts = [Int](repeating: 0, count: sampleCapacity)
        var offsets = [Double](repeating: 0, count: sampleCapacity)
        var held = 0
        var heldTurn: UInt64 = 0
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let millisecondsPerTick = Double(timebase.numer) / Double(timebase.denom) / 1_000_000
        var writer = Writer()
        writer.begin()
        _ = capture(.current(), into: frames, capacity: depth, stopping: false)
        while true {
            usleep(4_000)
            let began = turn.load(ordering: .relaxed)
            if began != heldTurn {
                // The turn the held stacks belong to is over: written if the main thread called it a stall.
                let done = finished.withLock { list in
                    defer { list.removeAll(keepingCapacity: true) }
                    return list
                }
                for stall in done {
                    let own = stall.began == heldTurn ? held : 0
                    writer.write(
                        stall.line, frames: frames, depth: depth, counts: counts, offsets: offsets, samples: own)
                }
                held = 0
                heldTurn = began
            }
            guard began != 0, held < sampleCapacity else { continue }
            let now = mach_absolute_time()
            guard now > began else { continue }
            let age = Double(now - began) * millisecondsPerTick
            guard age >= watchedFrom else { continue }
            let count = capture(main, into: frames + held * depth, capacity: depth)
            guard count > 0 else { continue }
            counts[held] = count
            offsets[held] = age
            held += 1
        }
    }

    /// Names an address: the image it is in, where in the image, and the nearest symbol the loader knows. On the
    /// phone the system libraries' own names need the Mac's copy of their symbols (`scripts/stall-stacks.py`).
    struct Place {
        let image: String
        let imageBase: UInt
        let symbol: String
        let symbolOffset: UInt
    }

    static func place(of address: UInt) -> Place? {
        var info = Dl_info()
        guard dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0, let path = info.dli_fname else { return nil }
        let base = UInt(bitPattern: info.dli_fbase)
        let symbol = info.dli_sname.map { String(cString: $0) } ?? ""
        let start = UInt(bitPattern: info.dli_saddr)
        return Place(
            image: String(cString: path), imageBase: base, symbol: symbol,
            symbolOffset: start > 0 && address >= start ? address - start : 0
        )
    }

    /// The build identifier of the image loaded at `base`, to find its symbols again.
    static func identifier(ofImageAt base: UInt) -> String {
        guard let start = UnsafeRawPointer(bitPattern: base) else { return "" }
        let header = start.assumingMemoryBound(to: mach_header_64.self).pointee
        guard header.magic == MH_MAGIC_64 else { return "" }
        var command = start + MemoryLayout<mach_header_64>.size
        for _ in 0..<header.ncmds {
            let load = command.assumingMemoryBound(to: load_command.self).pointee
            if load.cmd == UInt32(LC_UUID) {
                return UUID(uuid: command.assumingMemoryBound(to: uuid_command.self).pointee.uuid).uuidString
            }
            command += Int(load.cmdsize)
        }
        return ""
    }

    /// The file: one run of the app after another, each with its stalls.
    ///
    ///     RUN    <time>  <process id>
    ///     STALL  <time>  <ms>  <screen>  <event>  <step>  <samples>
    ///     S      <ms into the turn>  <address> <address> …        the running function first
    ///     A      <address>  <image>  <offset in image>  <symbol>  <offset in symbol>
    ///     IMG    <image>  <load address>  <identifier>  <path>
    ///
    /// Addresses are of instructions: a caller's is the call itself, not where it returns to. `A` and `IMG` lines
    /// come once a run, before the first stall that needs them.
    struct Writer {
        /// The stall stacks' own file, or another log of the same form (`PowerLog`).
        let url: URL
        private var known: Set<UInt> = []
        private var images: Set<UInt> = []
        private static let limit: UInt64 = 3_000_000

        init(url: URL = StallStacks.url) { self.url = url }

        mutating func begin() {
            let folder = DiagnosticsFolder.url
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0
            if size > Self.limit {
                let name = url.deletingPathExtension().lastPathComponent
                let old = folder.appendingPathComponent("\(name)-old.log")
                try? FileManager.default.removeItem(at: old)
                try? FileManager.default.moveItem(at: url, to: old)
            }
            append("RUN\t\(Date().formatted(.iso8601))\t\(ProcessInfo.processInfo.processIdentifier)\n")
        }

        mutating func write(
            _ line: String, frames: UnsafeMutablePointer<UInt>, depth: Int, counts: [Int], offsets: [Double],
            samples: Int
        ) {
            var places = ""
            var body = ""
            for sample in 0..<samples {
                body += "S\t\(String(format: "%.1f", offsets[sample]))\t"
                for index in 0..<counts[sample] {
                    // A caller's address is where it will return to; one instruction back is the call.
                    let address = frames[sample * depth + index] - (index == 0 ? 0 : 4)
                    if known.insert(address).inserted { places += describe(address) }
                    body += String(address, radix: 16)
                    body += index + 1 < counts[sample] ? " " : "\n"
                }
            }
            append(places + "STALL\t\(line)\t\(samples)\n" + body)
        }

        private mutating func describe(_ address: UInt) -> String {
            guard let place = StallStacks.place(of: address) else {
                return "A\t\(String(address, radix: 16))\t?\t0\t\t0\n"
            }
            let name = (place.image as NSString).lastPathComponent
            var text = ""
            if images.insert(place.imageBase).inserted {
                let identifier = StallStacks.identifier(ofImageAt: place.imageBase)
                text += "IMG\t\(name)\t\(String(place.imageBase, radix: 16))\t\(identifier)\t\(place.image)\n"
            }
            text +=
                "A\t\(String(address, radix: 16))\t\(name)\t\(String(address - place.imageBase, radix: 16))\t\(place.symbol)\t\(place.symbolOffset)\n"
            return text
        }

        private func append(_ text: String) {
            guard let data = text.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}
#endif

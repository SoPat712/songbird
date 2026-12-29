#if DEBUG
import Darwin
import DesignSystem
import Foundation
import Player
import UIKit

// What Songbird costs while it is used, one line a minute: its processor time and energy, what it wrote to storage, the
// threads that took most of the time, the battery and the heat. Off the screen iOS can put the minute off, so each line
// says how long it covers. There, where music plays for hours, a busy one also gets three seconds of call stacks, from
// every thread that was running; on the screen a very busy one does while music plays. The simulator can't show any of
// that: it plays from the Mac's network, on the Mac's processor, and its threads aren't optimized. Only the app's own
// process counts: what helpers of iOS do on its behalf (reading the system log, drawing) shows only from outside.
//
//     <time>  <seconds covered>  <front|behind>  <playing|quiet>  <% of a core>  <milliwatts>  <MB written>
//     <battery %>  <battery|charging>  <heat>  <threads>  <small animations running, seen or not>
//
// `power.log` and `power-stacks.log`, beside the stall log. `scripts/stall-stacks.py` reads the second one too.
@MainActor
enum PowerLog {
    private static var minutes: Task<Void, Never>?
    private static weak var player: PlayerController?
    private static var lastStacks: [Bool: ContinuousClock.Instant] = [:]

    /// Above this share of a core a minute is worth its call stacks, at most every ten minutes: off the screen, and on
    /// it. `-SongbirdDebugPowerStacks`: any minute is, for trying it out.
    private static let takesAll = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugPowerStacks")
    private static let busyBehind = takesAll ? 0 : 0.25
    private static let busyInFront = takesAll ? 0 : 0.4
    private static let stacksEvery: Duration = .seconds(600)

    static func start(player: PlayerController) {
        self.player = player
        guard minutes == nil else { return }
        UIDevice.current.isBatteryMonitoringEnabled = true
        var main: UInt64 = 0
        pthread_threadid_np(nil, &main)
        minutes = Task(priority: .utility) { [main] in
            var before = ThreadUse.all(main: main)
            var spentBefore = ProcessUse.now()
            var clockBefore = ContinuousClock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60), tolerance: .seconds(5)) } catch { return }
                let now = ContinuousClock.now
                let threads = ThreadUse.all(main: main)
                let spent = ProcessUse.now()
                let elapsed = clockBefore.duration(to: now) / .seconds(1)
                note(
                    spent.minus(spentBefore), over: elapsed,
                    threads: ThreadUse.busiest(threads, since: before, over: elapsed))
                (before, spentBefore, clockBefore) = (threads, spent, now)
            }
        }
    }

    private static func note(_ use: ProcessUse, over elapsed: Double, threads: String) {
        let share = use.seconds / elapsed
        let isBehind = UIApplication.shared.applicationState == .background
        let device = UIDevice.current
        let heat =
            switch ProcessInfo.processInfo.thermalState {
            case .nominal: "nominal"
            case .fair: "fair"
            case .serious: "serious"
            case .critical: "critical"
            @unknown default: "unknown"
            }
        let line = [
            Date().formatted(.iso8601), String(format: "%.0f", elapsed), isBehind ? "behind" : "front",
            player?.isPlaying == true ? "playing" : "quiet",
            percent(share), String(format: "%.0f", use.joules / elapsed * 1_000),
            String(format: "%.1f", use.megabytesWritten), String(Int((device.batteryLevel * 100).rounded())),
            device.batteryState == .unplugged ? "battery" : "charging", heat, threads,
            String(RunningFrameTimelines.count),
        ].joined(separator: "\t")
        let isDue = lastStacks[isBehind].map { $0.duration(to: .now) >= stacksEvery } ?? true
        let isBusy = isBehind ? share >= busyBehind : player?.isPlaying == true && share >= busyInFront
        let wantsStacks = isBusy && isDue
        if wantsStacks { lastStacks[isBehind] = .now }
        let event = "\(percent(share)) % of a core"
        Thread.detachNewThread {
            PowerLogFile.append(line)
            if wantsStacks { BusyStacks.record(event: event, place: isBehind ? "behind" : "front") }
        }
    }

    nonisolated fileprivate static func percent(_ share: Double) -> String { String(format: "%.1f", share * 100) }
}

/// What the whole process has used so far, threads that are gone included.
private struct ProcessUse {
    var seconds: Double
    var joules = 0.0
    var megabytesWritten = 0.0

    private typealias ReadUsage = @convention(c) (pid_t, Int32, UnsafeMutableRawPointer) -> Int32
    /// The kernel's own account of a process. The phone's SDK describes its form but leaves out the function.
    private static let readUsage = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "proc_pid_rusage")
        .map { unsafeBitCast($0, to: ReadUsage.self) }

    static func now() -> ProcessUse {
        var use = ProcessUse(seconds: Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1_000_000_000)
        var account = rusage_info_v6()
        if let readUsage, readUsage(getpid(), RUSAGE_INFO_V6, &account) == 0 {
            use.joules = Double(account.ri_energy_nj) / 1_000_000_000
            use.megabytesWritten = Double(account.ri_logical_writes) / 1_000_000
        }
        return use
    }

    func minus(_ earlier: ProcessUse) -> ProcessUse {
        ProcessUse(
            seconds: seconds - earlier.seconds, joules: joules - earlier.joules,
            megabytesWritten: megabytesWritten - earlier.megabytesWritten)
    }
}

/// The process's threads, as the kernel lists them.
private enum ThreadPorts {
    private static let task = task_self_trap()

    static func forEach(_ body: (thread_act_t) -> Void) {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(task, &list, &count) == KERN_SUCCESS, let list else { return }
        for index in 0..<Int(count) {
            body(list[index])
            mach_port_deallocate(task, list[index])
        }
        vm_deallocate(
            task, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(count) * MemoryLayout<thread_act_t>.stride))
    }
}

/// How much processor time one thread has used so far.
private struct ThreadUse {
    let name: String
    let seconds: Double

    /// `main` is the main thread's own number: it has no name to go by.
    static func all(main: UInt64) -> [UInt64: ThreadUse] {
        var found: [UInt64: ThreadUse] = [:]
        ThreadPorts.forEach { port in
            var identity = thread_identifier_info()
            var identitySize = mach_msg_type_number_t(
                MemoryLayout<thread_identifier_info>.size / MemoryLayout<natural_t>.size)
            var details = thread_extended_info()
            var detailsSize = mach_msg_type_number_t(
                MemoryLayout<thread_extended_info>.size / MemoryLayout<natural_t>.size)
            let isKnown = withUnsafeMutablePointer(to: &identity) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(identitySize)) {
                    thread_info(port, thread_flavor_t(THREAD_IDENTIFIER_INFO), $0, &identitySize) == KERN_SUCCESS
                }
            }
            let isRead = withUnsafeMutablePointer(to: &details) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(detailsSize)) {
                    thread_info(port, thread_flavor_t(THREAD_EXTENDED_INFO), $0, &detailsSize) == KERN_SUCCESS
                }
            }
            guard isKnown, isRead else { return }
            let name = withUnsafeBytes(of: details.pth_name) { bytes in
                String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8) ?? ""
            }
            found[identity.thread_id] = ThreadUse(
                name: identity.thread_id == main ? "main" : name.isEmpty ? "workers" : name,
                seconds: Double(details.pth_user_time + details.pth_system_time) / 1_000_000_000)
        }
        return found
    }

    /// The five names with the most time since `before`, each with its share of a core. Threads of one name, such as
    /// the system's workers, which have none, count together.
    static func busiest(_ now: [UInt64: ThreadUse], since before: [UInt64: ThreadUse], over elapsed: Double) -> String {
        var spent: [String: Double] = [:]
        for (id, use) in now { spent[use.name, default: 0] += use.seconds - (before[id]?.seconds ?? 0) }
        return spent.sorted { $0.value > $1.value }.prefix(5)
            .map { "\($0.key) \(PowerLog.percent($0.value / elapsed))" }.joined(separator: ", ")
    }
}

/// Three seconds of call stacks from every thread that is running, not only the main one.
private enum BusyStacks {
    private static let rounds = 60
    private static let capacity = 600
    private static let depth = 192

    static func record(event: String, place: String) {
        let frames = UnsafeMutablePointer<UInt>.allocate(capacity: capacity * depth)
        defer { frames.deallocate() }
        var counts = [Int](repeating: 0, count: capacity)
        var offsets = [Double](repeating: 0, count: capacity)
        var held = 0
        let own = pthread_mach_thread_np(pthread_self())
        _ = StallStacks.capture(.current(), into: frames, capacity: depth, stopping: false)
        for round in 0..<rounds {
            ThreadPorts.forEach { port in
                guard held < capacity, port != own, isRunning(port), let thread = pthread_from_mach_thread_np(port)
                else { return }
                let high = UInt(bitPattern: pthread_get_stackaddr_np(thread))
                let target = StallStacks.Target(
                    port: port, low: high - UInt(pthread_get_stacksize_np(thread)), high: high)
                let count = StallStacks.capture(target, into: frames + held * depth, capacity: depth)
                guard count > 0 else { return }
                counts[held] = count
                offsets[held] = Double(round) * 50
                held += 1
            }
            usleep(50_000)
        }
        var writer = StallStacks.Writer(url: DiagnosticsFolder.url.appendingPathComponent("power-stacks.log"))
        writer.begin()
        writer.write(
            "\(Date().formatted(.iso8601))\t\(rounds * 50)\t\(place)\t\(event)\t", frames: frames, depth: depth,
            counts: counts, offsets: offsets, samples: held)
    }

    /// At work this moment. The audio system's own threads are left alone: stopping one, even briefly, can be heard.
    private static func isRunning(_ port: thread_act_t) -> Bool {
        var details = thread_extended_info()
        var size = mach_msg_type_number_t(MemoryLayout<thread_extended_info>.size / MemoryLayout<natural_t>.size)
        let isRead = withUnsafeMutablePointer(to: &details) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                thread_info(port, thread_flavor_t(THREAD_EXTENDED_INFO), $0, &size) == KERN_SUCCESS
            }
        }
        guard isRead, details.pth_run_state == TH_STATE_RUNNING else { return false }
        return withUnsafeBytes(of: details.pth_name) { bytes in
            let name = String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8) ?? ""
            return !name.contains("AURemoteIO") && !name.contains("audio.IOThread")
        }
    }
}

/// The power log on disk. Over its limit, about three weeks of minutes, the older half goes.
private enum PowerLogFile {
    private static let limit = 2_000_000

    static func append(_ line: String) {
        let folder = DiagnosticsFolder.url
        let url = folder.appendingPathComponent("power.log")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = Data((line + "\n").utf8)
        guard let handle = try? FileHandle(forWritingTo: url) else {
            try? data.write(to: url)
            return
        }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.write(contentsOf: data)
        guard size > UInt64(limit), let all = try? Data(contentsOf: url) else { return }
        let kept = all.suffix(limit / 2)
        let start = kept.firstIndex(of: 0x0A).map { kept.index(after: $0) } ?? kept.startIndex
        try? Data(kept[start...]).write(to: url, options: .atomic)
    }
}
#endif

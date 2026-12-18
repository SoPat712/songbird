#if DEBUG
import AVFAudio
import Foundation
import PlaybackEngine
import Player

@MainActor
enum DebugInterruptionSimulator {
    private static var task: Task<Void, Never>?

    static func startIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugInterruptions"), task == nil else { return }
        task = Task {
            let session = DebugInterruptionSession()
            let clock = ContinuousClock()
            var shouldResume = true
            while !Task.isCancelled {
                guard let player = SongbirdIntentRuntime.shared.player,
                    player.status == .playing, player.remoteDeviceName == nil
                else {
                    try? await Task.sleep(for: .milliseconds(100))
                    continue
                }
                try? await Task.sleep(for: .seconds(6))
                while !Task.isCancelled, player.status == .playing, player.remoteDeviceName == nil {
                    let nextCycle = clock.now.advanced(by: .seconds(6))
                    let entryId = player.queue.current?.id
                    await player.debugStopAudioEngine()
                    await session.deactivate()
                    post(.began)
                    await Task.yield()
                    log("began", player: player)

                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    post(.ended, shouldResume: shouldResume)
                    await Task.yield()
                    log("ended(resume:\(shouldResume))", player: player)
                    if !shouldResume {
                        do { try await Task.sleep(for: .seconds(1)) } catch { return }
                        if player.queue.current?.id == entryId { player.resume() }
                    }
                    for _ in 0..<100 {
                        if player.status == .playing || Task.isCancelled { break }
                        try? await Task.sleep(for: .milliseconds(25))
                    }
                    log("resumed", player: player)
                    shouldResume.toggle()
                    do { try await clock.sleep(until: nextCycle) } catch { return }
                }
            }
        }
    }

    private static func post(_ type: AVAudioSession.InterruptionType, shouldResume: Bool = false) {
        NotificationCenter.default.post(
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            userInfo: [
                AVAudioSessionInterruptionTypeKey: type.rawValue,
                AVAudioSessionInterruptionOptionKey: shouldResume
                    ? AVAudioSession.InterruptionOptions.shouldResume.rawValue : 0,
            ]
        )
    }

    private static func log(_ event: String, player: PlayerController) {
        let position = String(format: "%.3f", player.position)
        let failure = player.lastError?.replacingOccurrences(of: "\n", with: " ") ?? "none"
        print("INTERRUPT \(event) status=\(player.status) position=\(position) failure=\(failure)")
    }
}

private actor DebugInterruptionSession {
    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
#endif

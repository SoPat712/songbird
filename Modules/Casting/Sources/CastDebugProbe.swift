#if DEBUG
import CastKit
import Foundation
import os

/// A read-only launch check (`-SongbirdDebugCastProbe`): finds Cast devices, then runs only TLS and the device
/// check against each one and logs the outcome. It never opens a virtual connection, launches or plays anything.
public enum CastDebugProbe {
    private struct LoggingAuthenticator: CastDeviceAuthenticating {
        let inner = CastDeviceVerifier()
        let name: String
        let log: Logger

        func verify(_ response: CastAuthResponse, context: CastAuthContext) throws -> CastDeviceIdentity {
            do { return try inner.verify(response, context: context) } catch {
                log.notice(
                    "cast-probe: \(name, privacy: .public) device check: \(String(describing: error), privacy: .public)"
                )
                throw error
            }
        }
    }

    /// Runs once at launch when the argument is present.
    public static func runIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugCastProbe") else { return }
        Task.detached {
            let log = Logger(subsystem: "me.joshpatra.songbird", category: "cast-probe")
            let discovery = CastDiscovery()
            let stream = await discovery.devices()
            await discovery.start()
            let collector = Task {
                var last: [CastDevice] = []
                for await list in stream { last = list }
                return last
            }
            try? await Task.sleep(for: .seconds(8))
            collector.cancel()
            let devices = await collector.value
            await discovery.stop()
            log.notice("cast-probe: found \(devices.count) device(s)")
            for device in devices {
                let started = ContinuousClock.now
                let channel = CastChannel(
                    device: device, authenticator: LoggingAuthenticator(name: device.name, log: log)
                )
                do {
                    let identity = try await channel.connect()
                    log.notice(
                        "cast-probe: \(device.name, privacy: .public) verified in \(String(describing: ContinuousClock.now - started), privacy: .public), audioOnly=\(identity.isAudioOnly)"
                    )
                } catch {
                    log.notice(
                        "cast-probe: \(device.name, privacy: .public) failed after \(String(describing: ContinuousClock.now - started), privacy: .public): \(String(describing: error), privacy: .public)"
                    )
                }
                await channel.close()
            }
            log.notice("cast-probe: done")
        }
    }
}
#endif

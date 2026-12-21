import Foundation
import WatchConnectivity
import WatchLink

/// The iPhone's end of the Watch link. It activates at launch, so a request from the Watch can wake Songbird in the
/// background, and every encode and send happens off the main actor.
final class WatchConnection: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = WatchConnection()

    private let outbox = WatchOutbox()

    /// Starts WatchConnectivity on an iPhone; an iPad has no Watch, so it does nothing there.
    @MainActor
    func activate() {
        guard WCSession.isSupported(), WCSession.default.delegate == nil else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Whether a paired Watch has Songbird installed; until then the bridge does no work at all.
    var hasWatchApp: Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        return session.activationState == .activated && session.isPaired && session.isWatchAppInstalled
    }

    /// Whether the Watch app is open and can be messaged now.
    var isReachable: Bool {
        hasWatchApp && WCSession.default.isReachable
    }

    /// Sends the state if it tells the Watch anything new: as the application context, which the Watch reads
    /// when it next opens, and as a message too while it's open, so it doesn't wait.
    func publish(_ state: WatchPhoneState) {
        Task { await outbox.publish(state) }
    }

    /// Sends the next state even if it matches the last: a new Watch, or one that may have missed it.
    func forgetDelivery() {
        Task { await outbox.reset() }
    }

    // MARK: WCSessionDelegate

    func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?
    ) {
        Task { @MainActor in WatchBridge.current?.watchChanged(resetsDelivery: true) }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        // The listener switched Watches; the session for the new one starts here.
        WCSession.default.activate()
    }

    func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in WatchBridge.current?.watchChanged(resetsDelivery: true) }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in WatchBridge.current?.watchChanged(resetsDelivery: false) }
    }

    func session(_ session: WCSession, didReceiveMessageData messageData: Data, replyHandler: @escaping (Data) -> Void)
    {
        let reply = WatchReplyHandler(handler: replyHandler)
        let request = try? WatchWire.decode(WatchRequest.self, from: messageData)
        Task { @MainActor in
            let answer = if let request { await Self.answer(request) } else { WatchReply.failed(.invalid) }
            await reply.send(answer)
        }
    }

    /// Opens the app session first when the Watch woke Songbird in the background.
    @MainActor
    private static func answer(_ request: WatchRequest) async -> WatchReply {
        do {
            // The player's own controls and state wait for the saved queue, not for the server: opened from the Watch
            // the iPhone said nothing was playing, and in a dead spot it refused to pause.
            switch request {
            case .browse, .artwork, .command(.play), .command(.setSaved):
                _ = try await SongbirdIntentRuntime.shared.ready()
            case .state, .command, .lyrics:
                _ = try await SongbirdIntentRuntime.shared.readyPlayer()
            }
        } catch PlaybackIntentError.signedOut {
            if case .state = request { return .state(WatchPhoneState(account: .signedOut)) }
            return .failed(.signedOut)
        } catch {
            return .failed(.unavailable)
        }
        guard let bridge = WatchBridge.current else { return .failed(.unavailable) }
        return await bridge.answer(request)
    }
}

/// WatchConnectivity's reply block, called once from wherever the answer is ready.
private struct WatchReplyHandler: @unchecked Sendable {
    let handler: (Data) -> Void

    /// Encodes off the main actor, cutting a long page to the message budget on the way.
    func send(_ reply: WatchReply) async {
        let data = await Task.detached(priority: .userInitiated) {
            let reply = if case .page(let page) = reply { WatchReply.page(WatchPaging.fitting(page)) } else { reply }
            return (try? WatchWire.encode(reply)) ?? (try? WatchWire.encode(WatchReply.failed(.invalid))) ?? Data()
        }.value
        handler(data)
    }
}

/// Encodes and sends states in order, dropping any that match the last one sent.
private actor WatchOutbox {
    private var publisher = WatchStatePublisher()
    private var newest = Date.distantPast

    func publish(_ state: WatchPhoneState) {
        // Publishing tasks can arrive out of order; a newer state has already gone out.
        guard state.sentAt >= newest else { return }
        newest = state.sentAt
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else {
            publisher.reset()
            return
        }
        guard let data = (try? publisher.payload(for: state)) ?? nil else { return }
        do {
            try session.updateApplicationContext([WatchLink.stateKey: data])
        } catch {
            publisher.reset()
            return
        }
        if session.isReachable {
            session.sendMessageData(data, replyHandler: nil, errorHandler: nil)
        }
    }

    func reset() {
        publisher.reset()
    }
}

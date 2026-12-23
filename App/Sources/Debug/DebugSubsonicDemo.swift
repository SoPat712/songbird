#if DEBUG && targetEnvironment(simulator)
import Foundation
import ServerKit

/// Signs a fresh screenshot installation into the public Navidrome demonstration server, or into a stand-in on this
/// Mac named by `-SongbirdDebugSubsonicServer <address>`.
@MainActor
enum DebugSubsonicDemo {
    static func signIn(accounts: AccountManager) async {
        guard accounts.accounts.isEmpty,
            ProcessInfo.processInfo.arguments.contains("-SongbirdDebugSubsonicDemo"),
            let address = URL(
                string: UserDefaults.standard.string(forKey: "SongbirdDebugSubsonicServer")
                    ?? "https://demo.navidrome.org")
        else { return }
        do {
            let server = try await ServerProbe().firstDetected([address])
            guard server.kind == .subsonic else { return }
            try await accounts.signIn(server: server, username: "demo", password: "demo")
        } catch {
            if !Task.isCancelled { print("SUBSONICDEMO Could not sign in to the public demo server.") }
        }
    }
}
#endif

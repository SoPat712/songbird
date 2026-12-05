import Foundation
import Observation

/// Whether each account's Offline mode switch was on when the app last saw it. The switch itself is read from the
/// database a moment after launch, and a page that loads before then would ask the server; with this it goes by
/// what the switch last said, so a launch in Offline mode asks nothing.
@MainActor
@Observable
final class OfflineModeMemory {
    /// The memory the app's pages read.
    static let shared = OfflineModeMemory()

    private static let key = "offlineMode.accounts"

    private var accountsInOfflineMode: Set<UUID>
    /// The account whose switch has been read this launch. From then on its pages go by the switch itself.
    private var confirmedAccount: UUID?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        accountsInOfflineMode = Set((defaults.stringArray(forKey: Self.key) ?? []).compactMap { UUID(uuidString: $0) })
    }

    /// Whether the account's switch was on when it was last seen.
    func isOn(for accountID: UUID?) -> Bool {
        guard let accountID else { return false }
        return accountsInOfflineMode.contains(accountID)
    }

    /// Whether the account's switch has been read since launch, or since the app last changed to this account.
    func isConfirmed(for accountID: UUID?) -> Bool {
        accountID != nil && confirmedAccount == accountID
    }

    /// Notes what the account's switch says now that its settings have been read, and each time it is flipped.
    func remember(_ isOn: Bool, for accountID: UUID) {
        if confirmedAccount != accountID { confirmedAccount = accountID }
        guard accountsInOfflineMode.contains(accountID) != isOn else { return }
        if isOn {
            accountsInOfflineMode.insert(accountID)
        } else {
            accountsInOfflineMode.remove(accountID)
        }
        defaults.set(accountsInOfflineMode.map(\.uuidString).sorted(), forKey: Self.key)
    }
}

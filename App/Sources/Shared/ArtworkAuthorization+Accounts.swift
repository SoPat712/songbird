import DesignSystem
import ServerKit

extension ArtworkAuthorization {
    /// How covers are asked for for the current account, for the phone's window and for CarPlay alike. CarPlay had a
    /// rule of its own that dropped the account's other addresses and, offline, everything: covers already on the
    /// phone under the stand-in-free or another address weren't found in the car.
    @MainActor
    static func current(_ accounts: AccountManager) -> ArtworkAuthorization? {
        let account = accounts.currentAccount
        return accounts.currentMusicConnection.map {
            ArtworkAuthorization(
                serverURL: $0.baseURL, headers: $0.headers, asksWithoutStandIns: $0.isAllstarr,
                otherAddresses: account?.addresses ?? []
            )
            // With no server found this launch (offline), the covers already on the phone are still looked up the way
            // they were asked for. No account header goes with this one, so nothing of the listener's can leak to
            // an address that hasn't been checked.
        }
            ?? account.flatMap { account in
                account.addresses.first.map {
                    ArtworkAuthorization(
                        serverURL: $0, headers: [:],
                        asksWithoutStandIns: account.isAllstarr || accounts.currentCapabilities != nil,
                        otherAddresses: account.addresses
                    )
                }
            }
    }
}

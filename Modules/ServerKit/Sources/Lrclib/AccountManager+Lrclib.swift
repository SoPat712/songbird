import Foundation
import SongbirdModels

extension AccountManager {
    /// Whether LRCLIB has a place beside the current account's server. allstarr looks for better lyrics by itself, in more
    /// places.
    public var canUseLrclib: Bool {
        guard let currentAccountId, serverKind(for: currentAccountId) != .allstarr, currentCapabilities == nil,
            currentConnection?.isAllstarr != true
        else { return false }
        return detectedServer(for: currentAccountId)?.productName.localizedCaseInsensitiveContains("allstarr") != true
    }

    /// The song to look for on LRCLIB; nil on allstarr, while LRCLIB is switched off, and for a song the listener doesn't
    /// want its lyrics for.
    public func lrclibSong(for track: PlayableTrack?, lrclib: LrclibLyrics = .shared) -> LrclibSong? {
        guard lrclib.isOn, let track, let currentAccountId, canUseLrclib else { return nil }
        return lrclib.song(for: track, accountID: currentAccountId)
    }
}

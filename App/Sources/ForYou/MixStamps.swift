import Foundation
import SongbirdModels

/// What says a mix's songs are saved as the mix now is (`OfflineMixes`).
enum MixStamps {
    /// allstarr's own time for the mix and its cover's address, which carries a version. A mix with neither is
    /// read again each day.
    static func stamp(_ mix: ForYouStoredMix, now: Date = .now) -> String {
        if mix.summary.updatedAt == nil, mix.coverURL == nil {
            return "day:\(Int(now.timeIntervalSince1970 / 86_400))"
        }
        return "\(Int(mix.summary.updatedAt?.timeIntervalSince1970 ?? 0))|\(mix.coverURL?.absoluteString ?? "")"
    }

    /// The mixes whose songs aren't saved as they now are. A connected service's lists are left to be saved when
    /// they are opened: reading one can ask that service.
    static func due(_ mixes: [ForYouStoredMix], stamps: [String: String], now: Date = .now) -> [ForYouStoredMix] {
        mixes.filter { $0.isReady && !$0.isFromYourServices && stamps[$0.id] != stamp($0, now: now) }
    }
}

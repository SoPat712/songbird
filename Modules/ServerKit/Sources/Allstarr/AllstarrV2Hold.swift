import Foundation
import SongbirdModels

/// v2 calls that are written but stay on v1: not yet timed against v1, or timed and found slower. A call moves only
/// when v2 is no slower by the server's own total, **timed on an
/// account with a real library and history**: the test listener's empty lists made stats look level. Taking a feature
/// out of `held` is the switch. Test builds launched with `-SongbirdDebugV2Held` send the held ones to v2 meanwhile,
/// which is how they are timed: `scripts/sim-tour.py --network-log-full`, once each way, on the owner's read-only routes.
enum AllstarrV2Hold {
    static let held: Set<AllstarrCapabilities.Feature> = [
        // Stats moved to v2 on 2026-12-04 after Allstarr's 7b88a3ea (the Recap year in its warm-up): on a real library,
        // v2 asked first and cold took 35 ms for 30 days, 36 for all time and 25 for the year against v1's 40, 31 and
        // 20; warm 18–47 against 16–35, with the same lists (and song, artist and album ids v1 lacks). Earlier it
        // was held for 9.4 s and then 4.3–4.9 s first reads after a restart.
        // Search as you type moved to v2 on 2026-12-06, and v1's search is being retired. v2's first rows had come
        // 100–400 ms after v1's in the app's own timing, but the services' first answers reach both at the same time
        // and v2's wait for song details is under 100 ms; what v2's rows carry (saved, kept, lyrics, format, the
        // library's copy) v1's needed further reads for.
        // The library's lyric search moved to v2 on 2026-12-04 after Allstarr's 7b88a3ea: on a real library warm it is
        // level (260 against 266 ms), and the day's first one (1,345 ms when v2 went first) was the server's match
        // warm-up, 1,321 ms of it, which whichever version asks first pays; v2's own row build is 4–8 ms now.
    ]

    static let isLifted: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-SongbirdDebugV2Held")
        #else
        false
        #endif
    }()

    static func holds(_ feature: AllstarrCapabilities.Feature) -> Bool {
        held.contains(feature) && !isLifted
    }
}

extension AllstarrCapabilities {
    /// `route(_:v2:v1:)` for this module's callers: a held feature stays on v1.
    func liveRoute(_ feature: Feature, v2: String, v1: String) -> String {
        AllstarrV2Hold.holds(feature) ? v1 : route(feature, v2: v2, v1: v1)
    }
}

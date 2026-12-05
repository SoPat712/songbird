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
        // Search as you type. On a real library v2's first rows came 200–800 ms after v1's in four pairs, also when
        // v2 ran second on warm service answers (Allstarr, 2026-11-19 15:05; the last snapshot is level at 2.8–3.1 s).
        // 2026-12-03 after beta.3: level in one pair of runs (first rows 434–817 ms against 532–784), then 0.3–1.6 s
        // later in the next pair (1,007–2,543 against 724–936, Allstarr testing at the same time) and in two of
        // Allstarr's three rounds. v2's top result is the library's own artist where v1's is a service's with no
        // picture. 2026-12-04 after 3.0.0-beta.5 (Immich keeping the server's disk busy): level in one round, v2
        // 300–440 ms later by the server's totals in two (442–587 against 146–204), with build 167–221 ms and 3–4 more
        // Jellyfin calls on "charli". Held until its first snapshot is no later than v1's.
        .v2Search,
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

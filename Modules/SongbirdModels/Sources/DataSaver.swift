import Foundation
import Synchronization

/// Low data mode: Songbird's own switch, or iOS's Low Data Mode on the connection in use.
///
/// One place for the whole process, like `OfflineGate`, so the player, the cover loader and the prefetchers ask the
/// same thing. While it is on: songs stream at its own, smaller quality; the next song isn't fetched ahead;
/// covers are fetched at half their width; lyrics and albums aren't fetched ahead; the Library's lists aren't
/// read to their end for offline.
public enum DataSaver {
    private struct State: Sendable {
        var switchedOn: Bool
        var systemOn = false
        var quality: String
    }

    private static let switchKey = "lowData.on"
    private static let qualityKey = "lowData.quality"
    /// The stream quality used while the mode is on unless the listener picks another, by `StreamingQuality`'s name.
    public static let defaultQuality = "low"

    private static let state = Mutex(
        State(
            switchedOn: UserDefaults.standard.bool(forKey: switchKey),
            quality: UserDefaults.standard.string(forKey: qualityKey) ?? defaultQuality
        ))

    /// Whether the mode is on, by either switch.
    public static var isOn: Bool { state.withLock { $0.switchedOn || $0.systemOn } }

    /// Songbird's own switch, kept across launches.
    public static var isSwitchedOn: Bool {
        get { state.withLock { $0.switchedOn } }
        set {
            state.withLock { $0.switchedOn = newValue }
            UserDefaults.standard.set(newValue, forKey: switchKey)
        }
    }

    /// Whether iOS's Low Data Mode is on for the connection in use; told by whoever watches the network.
    public static var systemIsOn: Bool {
        get { state.withLock { $0.systemOn } }
        set { state.withLock { $0.systemOn = newValue } }
    }

    /// The stream quality while the mode is on, by `StreamingQuality`'s name.
    public static var quality: String {
        get { state.withLock { $0.quality } }
        set {
            state.withLock { $0.quality = newValue }
            UserDefaults.standard.set(newValue, forKey: qualityKey)
        }
    }

    /// The same cover at half its width, about a quarter of the bytes: an item picture asked at 600 points wide is
    /// asked at 300. Nil for an address that doesn't say its width, or says a small one already.
    public static func smallCover(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let index = components.queryItems?.firstIndex(where: { $0.name == "fillWidth" }),
            let width = components.queryItems?[index].value.flatMap(Int.init), width > 300
        else { return nil }
        components.queryItems?[index].value = "300"
        return components.url
    }
}

import Foundation

/// The level a streamed song plays at before its own loudness is known: the middle of the corrections the
/// listener's library songs carry, since the services serve the same masters. In one real library that is −9.6 dB
/// (measured by allstarr over all 1,471 songs, 2026-11-17); −8 stands in until enough library songs have been seen.
public struct LoudnessStandIn: Codable, Equatable, Sendable {
    public static let fallback: Float = -8
    /// Enough songs for their middle to mean something.
    public static let minimumCount = 15
    static let capacity = 200
    static let defaultsKey = "playback.loudnessStandIn"

    private var gains: [String: Float] = [:]
    private var order: [String] = []

    public init() {}

    /// The stand-in, in dB: the median of the library corrections seen, kept between "as mastered" and −14.
    public var value: Float {
        guard gains.count >= Self.minimumCount else { return Self.fallback }
        let sorted = gains.values.sorted()
        let middle = sorted.count / 2
        let median = sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        return min(0, max(-14, median))
    }

    /// Notes a library song's own correction, forgetting the oldest beyond the last 200 songs. Streamed songs and
    /// songs without a correction teach nothing. Returns whether anything changed.
    @discardableResult
    public mutating func note(trackID: String, gain: Float?) -> Bool {
        guard let gain, gain.isFinite, !trackID.hasPrefix("ext-"), gains[trackID] != gain else { return false }
        if gains[trackID] == nil {
            order.append(trackID)
            if order.count > Self.capacity { gains[order.removeFirst()] = nil }
        }
        gains[trackID] = gain
        return true
    }

    static func load(from defaults: UserDefaults = .standard) -> LoudnessStandIn {
        guard let data = defaults.data(forKey: defaultsKey),
              let saved = try? JSONDecoder().decode(LoudnessStandIn.self, from: data) else { return LoudnessStandIn() }
        return saved
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

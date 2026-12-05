import Foundation

/// A fade from the scenes on screen to a new one. A scene is drawn once however often it comes round: every
/// contribution is a whole field drawn again each frame, and going back and forth between two scenes (the cover
/// and Up next, pressed again and again) used to add one more with every press until the fades had run out,
/// which is what made those presses lag.
struct AmbientBlend<Scene: Sendable & Equatable>: Sendable {
    struct Contribution: Sendable {
        let scene: Scene
        let weight: Double
    }

    /// A fade that grows out of one place instead of happening everywhere at once: what was there, drawn whole,
    /// the scene arriving, and how far it has grown.
    struct Spread: Sendable {
        let origin: CGRect
        let fraction: Double
        let base: [Contribution]
        let incoming: Scene
    }

    static var duration: TimeInterval { 1.2 }

    private var outgoing: [Contribution] = []
    private var target: Scene
    private var startedAt: TimeInterval = 0
    /// Where the fade under way grows from, in the field's own points; nil for a fade everywhere at once.
    private var origin: CGRect?

    init(scene: Scene) {
        target = scene
    }

    func contributions(at time: TimeInterval, progress: Double? = nil) -> [Contribution] {
        guard !outgoing.isEmpty else { return [Contribution(scene: target, weight: 1)] }
        let fraction = progress ?? (time - startedAt) / Self.duration
        let clamped = fraction.isFinite ? min(1, max(0, fraction)) : 0
        let eased = clamped * clamped * (3 - 2 * clamped)
        var mixed = outgoing.map { Contribution(scene: $0.scene, weight: $0.weight * (1 - eased)) }
        if let same = mixed.firstIndex(where: { $0.scene == target }) {
            // On its way out and where the fade is going: one drawing with both shares.
            mixed[same] = Contribution(scene: target, weight: mixed[same].weight + eased)
        } else {
            mixed.append(Contribution(scene: target, weight: eased))
        }
        return mixed
    }

    /// The fade under way as a spread, or nil when nothing is spreading.
    func spread(at time: TimeInterval, progress: Double? = nil) -> Spread? {
        guard let origin, !outgoing.isEmpty else { return nil }
        let fraction = progress ?? (time - startedAt) / Self.duration
        return Spread(
            origin: origin, fraction: fraction.isFinite ? min(1, max(0, fraction)) : 0, base: outgoing, incoming: target
        )
    }

    /// A fade begun this instant grows out of `place` instead. The new scene and the word that it should spread
    /// reach the field in either order.
    mutating func spreadFadeJustBegun(from place: CGRect, at time: TimeInterval) {
        guard origin == nil, !outgoing.isEmpty, time - startedAt < 0.25 else { return }
        origin = place
    }

    /// - Parameter place: Where the new scene grows from (the card that stood for its song), in the field's own
    ///   points; nil fades it in everywhere at once.
    mutating func transition(to scene: Scene, at time: TimeInterval, spreadingFrom place: CGRect? = nil) {
        // Already there, or already on the way: nothing new to fade to, and a fade under way keeps its time.
        guard scene != target else {
            target = scene
            return
        }
        // A spread still growing keeps growing, toward whatever its scene turns out to be: a song's colors and its
        // cover's texture arrive a moment apart, and each makes a new scene.
        if origin != nil, !outgoing.isEmpty, time - startedAt < Self.duration, place == nil || place == origin {
            target = scene
            return
        }
        // Preserve interrupted fades; discard only contributions too faint to affect a pixel.
        let visible = contributions(at: time).filter { $0.weight > 0.0001 }
        let total = visible.reduce(0) { $0 + $1.weight }
        outgoing = visible.map { Contribution(scene: $0.scene, weight: $0.weight / total) }
        target = scene
        startedAt = time
        origin = place
    }

    mutating func updateTarget(_ scene: Scene) {
        target = scene
    }

    func remaining(at time: TimeInterval) -> TimeInterval {
        outgoing.isEmpty ? 0 : max(0, Self.duration - (time - startedAt))
    }

    mutating func finish() {
        outgoing.removeAll()
        origin = nil
    }
}

/// A render-clock sample used to blend artwork colors over an audio overlap.
public struct AmbientCrossfade: Equatable, Sendable {
    /// The identity of the audio overlap.
    public let id: UUID
    /// Whether rendered audio is advancing through the overlap.
    public var isAdvancing: Bool { rate > 0 }

    private let initialProgress: Double
    private let duration: TimeInterval
    private let rate: Double
    private let sampledAt: TimeInterval

    /// Creates a sample in the system-uptime timebase; a zero rate freezes paused or buffering audio.
    public init(
        id: UUID, progress: Double, duration: TimeInterval, rate: Double,
        sampledAt: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        self.id = id
        initialProgress = progress.isFinite ? min(1, max(0, progress)) : 0
        self.duration = duration.isFinite && duration > 0 ? duration : 1
        self.rate = rate.isFinite ? max(0, rate) : 0
        self.sampledAt = sampledAt.isFinite ? sampledAt : 0
    }

    /// Extrapolates linear audio progress for a display frame, clamped to the overlap.
    public func progress(at time: TimeInterval) -> Double {
        let elapsed = time.isFinite ? max(0, time - sampledAt) : 0
        return min(1, max(0, initialProgress + elapsed * rate / duration))
    }
}

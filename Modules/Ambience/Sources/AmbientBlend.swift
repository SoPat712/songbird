import Foundation

/// A fade from the scenes on screen to a new one. A scene is drawn once however often it comes round: every
/// contribution is a whole field drawn again each frame, and going back and forth between two scenes (the cover
/// and Up next, pressed again and again) used to add one more with every press until the fades had run out,
/// which is what made those presses lag.
///
/// A song whose card was in front doesn't fade in: its field grows out of the card as an oval, and goes back into it
/// when the listener goes back a song. Ovals lie over one another, so skips that follow quickly each have their own.
/// Going back quickly has one: the field that was there goes into the card, and the ones in between only color what it
/// uncovers on the way.
struct AmbientBlend<Scene: Sendable & Equatable>: Sendable {
    struct Contribution: Sendable {
        let scene: Scene
        let weight: Double
    }

    /// A field that has grown out of `origin` by `fraction`: at 0 it lies inside the card, at 1 it covers everything.
    struct Oval: Sendable {
        let scene: Scene
        let origin: CGRect
        let fraction: Double
        /// How much of its way from the card to the farthest corner the oval has gone.
        var grown: Double { AmbientBlend.grown(fraction) }
    }

    /// An oval grows at nearly an even pace, a little quicker at first: with a sharper start the color had covered most
    /// of the page within a tenth of a second, which read as a flash and not as leaving the card.
    private static func grown(_ fraction: Double) -> Double { 1 - pow(1 - clamp(fraction), 1.5) }

    /// The field while ovals lie on it: what is under them, drawn whole, and the ovals, the lowest first.
    struct Layers: Sendable {
        let base: [Contribution]
        let ovals: [Oval]
    }

    static var duration: TimeInterval { 1.2 }
    /// How long the field under a returning oval takes to follow the listener further back.
    private static var turnUnderOval: TimeInterval { 0.6 }
    /// Each contribution is one more whole field in every picture.
    private static var mostFaded: Int { 4 }
    /// Each oval is one more whole field in every picture.
    static var mostOvals: Int { 3 }

    private struct Spread: Sendable {
        var song: UUID?
        var scene: Scene
        let origin: CGRect
        /// How far it had grown when it began to grow, or to go back.
        var startedFrom = 0.0
        var startedAt: TimeInterval
        var grows = true

        func fraction(at time: TimeInterval) -> Double {
            let gone = max(0, time - startedAt) / AmbientBlend.duration
            if grows { return min(1, startedFrom + gone) }
            // Back at an even pace. The way out run backwards begins so slowly that nothing moved for half a second.
            return 1 - pow(1 - max(0, AmbientBlend.grown(startedFrom) - gone), 2 / 3)
        }

        mutating func turn(at time: TimeInterval) {
            startedFrom = fraction(at: time)
            startedAt = time
            grows.toggle()
        }
    }

    private var outgoing: [Contribution] = []
    private var target: Scene
    /// The song `target` belongs to.
    private var targetSong: UUID?
    private var startedAt: TimeInterval = 0
    private var fadeLasts = duration
    private var spreads: [Spread] = []

    init(scene: Scene, song: UUID? = nil) {
        target = scene
        targetSong = song
    }

    /// The song whose field is left once everything under way is over.
    var song: UUID? { spreads.last(where: \.grows).map(\.song) ?? targetSong }

    private var settlesAt: Scene { spreads.last(where: \.grows)?.scene ?? target }

    /// The shares of the scenes on the field, an oval's as large as a fade's would be by now.
    /// - Parameter progress: How far the newest change has come, when the audio sets its pace instead of the clock.
    func contributions(at time: TimeInterval, progress: Double? = nil) -> [Contribution] {
        let newest = spreads.lastIndex(where: \.grows)
        var mixed = fade(at: time, progress: newest == nil ? progress : nil)
        for (index, spread) in spreads.enumerated() {
            let fraction = (index == newest ? progress : nil) ?? spread.fraction(at: time)
            mixed = Self.mix(mixed, with: spread.scene, fraction: fraction)
        }
        return mixed
    }

    /// The fade alone, which lies under any ovals.
    private func fade(at time: TimeInterval, progress: Double? = nil) -> [Contribution] {
        guard !outgoing.isEmpty else { return [Contribution(scene: target, weight: 1)] }
        return Self.mix(outgoing, with: target, fraction: progress ?? (time - startedAt) / fadeLasts)
    }

    private static func mix(_ below: [Contribution], with scene: Scene, fraction: Double) -> [Contribution] {
        let clamped = clamp(fraction)
        let eased = clamped * clamped * (3 - 2 * clamped)
        var mixed = below.map { Contribution(scene: $0.scene, weight: $0.weight * (1 - eased)) }
        if let same = mixed.firstIndex(where: { $0.scene == scene }) {
            // On its way out and where the fade is going: one drawing with both shares.
            mixed[same] = Contribution(scene: scene, weight: mixed[same].weight + eased)
        } else {
            mixed.append(Contribution(scene: scene, weight: eased))
        }
        return mixed
    }

    private static func clamp(_ fraction: Double) -> Double { fraction.isFinite ? min(1, max(0, fraction)) : 0 }

    /// The ovals on the field and what is under them, or nil when there are none.
    func layers(at time: TimeInterval, progress: Double? = nil) -> Layers? {
        guard !spreads.isEmpty else { return nil }
        let newest = spreads.lastIndex(where: \.grows)
        var base = fade(at: time)
        var ovals: [Oval] = []
        for (index, spread) in spreads.enumerated() {
            let fraction = (index == newest ? progress.map(Self.clamp) : nil) ?? spread.fraction(at: time)
            if spread.grows, fraction >= 1 {
                // Nothing under it shows any more.
                base = [Contribution(scene: spread.scene, weight: 1)]
                ovals = []
            } else if spread.grows || fraction > 0 {
                ovals.append(Oval(scene: spread.scene, origin: spread.origin, fraction: fraction))
            }
        }
        return Layers(base: base, ovals: ovals)
    }

    /// - Parameters:
    ///   - song: Whose scene it is. A song's colors and its cover's texture arrive a moment apart, and each makes a
    ///     new scene: an oval of the same song goes on with the newest.
    ///   - origin: Where the new scene grows from (the card that stood for its song), in the field's own points; nil
    ///     fades it in everywhere at once.
    mutating func transition(
        to scene: Scene, of song: UUID? = nil, at time: TimeInterval, spreadingFrom origin: CGRect? = nil
    ) {
        settle(at: time)
        // Already there, or already on the way: nothing new to fade to, and a fade under way keeps its time.
        if scene == settlesAt || (!spreads.isEmpty && song == self.song) {
            update(to: scene, of: song)
            return
        }
        if let origin {
            if let returning = spreads.lastIndex(where: { !$0.grows && $0.song == song }) {
                // On its way back into the card, and called again.
                spreads[returning].scene = scene
                spreads[returning].turn(at: time)
            } else {
                spreads.append(Spread(song: song, scene: scene, origin: origin, startedAt: time))
            }
            while spreads.count > Self.mostOvals {
                let lowest = spreads.removeFirst()
                if lowest.grows { rest(on: lowest) }
            }
            return
        }
        beginFade(from: contributions(at: time), to: scene, of: song, at: time)
        spreads = []
    }

    /// Preserves interrupted fades; discards contributions too faint to affect a pixel, and the faintest of many.
    private mutating func beginFade(
        from shown: [Contribution], to scene: Scene, of song: UUID?, at time: TimeInterval,
        lasting: TimeInterval = duration
    ) {
        var visible = shown.filter { $0.weight > 0.0001 }
        while visible.count > Self.mostFaded,
            let faintest = visible.indices.min(by: { visible[$0].weight < visible[$1].weight })
        {
            visible.remove(at: faintest)
        }
        let total = visible.reduce(0) { $0 + $1.weight }
        outgoing = visible.map { Contribution(scene: $0.scene, weight: $0.weight / total) }
        target = scene
        targetSong = song
        startedAt = time
        fadeLasts = lasting
    }

    /// A fade begun this instant turned out to be for a song whose card was in front: it grows out of `origin` instead.
    /// The song and its cover reach the field in either order.
    mutating func spreadFadeJustBegun(of song: UUID, at time: TimeInterval, from origin: CGRect) {
        guard spreads.isEmpty, time - startedAt < 0.25, let under = outgoing.first(where: { $0.weight > 0.9 }) else {
            return
        }
        spreads = [Spread(song: song, scene: target, origin: origin, startedAt: startedAt)]
        target = under.scene
        targetSong = nil
        outgoing = []
    }

    /// The listener went back from the song `left` to `song`: the field that was there goes back into the card that
    /// stands for its song again, and the earlier song's shows from under it. One that was still growing turns round
    /// where it is.
    mutating func rewind(
        to scene: Scene, of song: UUID, from left: UUID, at time: TimeInterval, into origin: CGRect
    ) {
        settle(at: time)
        guard song != self.song, scene != settlesAt else { return transition(to: scene, of: song, at: time) }
        if let growing = spreads.lastIndex(where: \.grows) {
            spreads[growing].turn(at: time)
            if self.song != song {
                // Not the song it grew over.
                spreads.removeFirst(growing)
                outgoing = []
            }
            update(to: scene, of: song)
        } else if !spreads.isEmpty {
            // Further back while a field is still on its way into its card. Each had an oval of its own once, and the
            // songs passed over were put away one after another.
            beginFade(from: fade(at: time), to: scene, of: song, at: time, lasting: Self.turnUnderOval)
        } else if let whole = fade(at: time).first(where: { $0.scene == target }), whole.weight > 0.9 {
            spreads = [Spread(song: left, scene: target, origin: origin, startedFrom: 1, startedAt: time, grows: false)]
            outgoing = []
            target = scene
            targetSong = song
        } else {
            transition(to: scene, of: song, at: time)
        }
    }

    /// The scene all this ends at, changed in place.
    mutating func update(to scene: Scene, of song: UUID? = nil) {
        if let growing = spreads.lastIndex(where: \.grows) {
            spreads[growing].scene = scene
            spreads[growing].song = song
        } else {
            target = scene
            targetSong = song
        }
    }

    private mutating func rest(on spread: Spread) {
        target = spread.scene
        targetSong = spread.song
        outgoing = []
    }

    /// Forgets the ovals that are back in their cards, and what lies under one that covers everything.
    private mutating func settle(at time: TimeInterval) {
        spreads.removeAll { !$0.grows && $0.fraction(at: time) <= 0 }
        if let whole = spreads.lastIndex(where: { $0.grows && $0.fraction(at: time) >= 1 }) {
            rest(on: spreads[whole])
            spreads.removeFirst(whole + 1)
        }
    }

    func remaining(at time: TimeInterval) -> TimeInterval {
        let fade = outgoing.isEmpty ? 0 : max(0, fadeLasts - (time - startedAt))
        return spreads.reduce(fade) { longest, spread in
            let fraction = spread.fraction(at: time)
            return max(longest, Self.duration * (spread.grows ? 1 - fraction : Self.grown(fraction)))
        }
    }

    mutating func finish() {
        if let last = spreads.last(where: \.grows) { rest(on: last) }
        spreads.removeAll()
        outgoing.removeAll()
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

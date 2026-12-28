import AVFAudio
import Combine
import CryptoKit
import DesignSystem
import Foundation
import LyricsKit
import Player
import ServerKit
import SwiftUI
import UIKit

/// Listener timing nudges for lyrics, saved on this device per account, song and lyrics version.
@MainActor
enum LyricsTimingOffsets {
    static let range: ClosedRange<TimeInterval> = -5...5
    static let step: TimeInterval = 0.1
    private static let defaultsKey = "lyricsTimingOffsets"

    /// The version is the lyrics' own content, so choosing another version of the song starts at zero.
    static func key(accountId: UUID?, itemId: String, lyrics: Lyrics) -> String {
        var hash = SHA256()
        hash.update(data: Data("\(lyrics.sourceName ?? "")\n\(lyrics.timing.rawValue)".utf8))
        for line in lyrics.lines {
            hash.update(data: Data("\n\(line.start ?? -1)\t\(line.text)".utf8))
        }
        let version = hash.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
        return "\(accountId?.uuidString ?? "-")|\(itemId)|\(version)"
    }

    static func offset(for key: String) -> TimeInterval {
        (UserDefaults.standard.dictionary(forKey: defaultsKey)?[key] as? Double).map(clamped) ?? 0
    }

    /// The song's own nudge and the output's together; none for lyrics without times.
    static func offset(
        accountId: UUID?, itemId: String?, lyrics: Lyrics?, device: LyricsDeviceDelays.Device?
    ) -> TimeInterval {
        guard let itemId, let lyrics, lyrics.timing != .plain else { return 0 }
        return offset(for: key(accountId: accountId, itemId: itemId, lyrics: lyrics))
            + LyricsDeviceDelays.delay(for: device)
    }

    static func setOffset(_ offset: TimeInterval, for key: String) {
        var saved = UserDefaults.standard.dictionary(forKey: defaultsKey) ?? [:]
        saved[key] = offset == 0 ? nil : offset
        UserDefaults.standard.set(saved, forKey: defaultsKey)
    }

    /// Within range, on a tenth of a second.
    static func clamped(_ offset: TimeInterval) -> TimeInterval {
        guard offset.isFinite else { return 0 }
        return (min(range.upperBound, max(range.lowerBound, offset)) / step).rounded() * step
    }

    /// The size of the nudge without a sign, so the number keeps its shape as it crosses zero.
    static func amount(_ offset: TimeInterval) -> String {
        String(localized: "\(abs(offset).formatted(.number.precision(.fractionLength(1)))) s")
    }

    static func direction(_ offset: TimeInterval) -> String {
        offset > 0
            ? String(localized: "earlier") : offset < 0 ? String(localized: "later") : String(localized: "in sync")
    }

    static func accessibilityValue(_ offset: TimeInterval) -> String {
        let seconds = abs(offset).formatted(.number.precision(.fractionLength(1)))
        if offset > 0 { return String(localized: "\(seconds) seconds earlier") }
        if offset < 0 { return String(localized: "\(seconds) seconds later") }
        return String(localized: "Original timing")
    }
}

/// A nudge per output device (headphones, a car, a speaker), on top of the song's own and of the delay iOS reports
/// for the device. Some devices, car stereos most of all, report less delay than they have, so their lyrics run
/// early on every song; one nudge for the device fixes them all. Saved on this device, by the output's identity.
@MainActor
enum LyricsDeviceDelays {
    private static let defaultsKey = "lyricsDeviceDelays"

    struct Device: Equatable {
        let id: String
        let name: String
    }

    /// The output that isn't the phone's own speaker, if one is playing.
    static var current: Device? {
        #if DEBUG
        // `-SongbirdDebugOutputName <name>`: acts as if that device were playing, to see the device switch.
        if let name = UserDefaults.standard.string(forKey: "SongbirdDebugOutputName"), !name.isEmpty {
            return Device(id: "debug|\(name)", name: name)
        }
        #endif
        let builtIn: Set<AVAudioSession.Port> = [.builtInSpeaker, .builtInReceiver]
        guard
            let output = AVAudioSession.sharedInstance().currentRoute.outputs.first(where: {
                !builtIn.contains($0.portType)
            })
        else { return nil }
        return Device(id: "\(output.portType.rawValue)|\(output.uid)", name: output.portName)
    }

    static func delay(for device: Device?) -> TimeInterval {
        guard let device else { return 0 }
        return (UserDefaults.standard.dictionary(forKey: defaultsKey)?[device.id] as? Double)
            .map(LyricsTimingOffsets.clamped) ?? 0
    }

    static func setDelay(_ delay: TimeInterval, for device: Device) {
        var saved = UserDefaults.standard.dictionary(forKey: defaultsKey) ?? [:]
        saved[device.id] = delay == 0 ? nil : delay
        UserDefaults.standard.set(saved, forKey: defaultsKey)
        NotificationCenter.default.post(name: savedNotification, object: nil)
    }

    /// One publisher for every view that follows the output: a new one per redraw would subscribe again each time.
    static let routeChanges: AnyPublisher<Void, Never> = NotificationCenter.default
        .publisher(for: AVAudioSession.routeChangeNotification)
        .map { _ in () }
        .receive(on: RunLoop.main)
        .share()
        .eraseToAnyPublisher()
}

/// Applies the saved nudges whenever the playing song's lyrics or the output device change, so the mini player and
/// lyrics view both follow them, with or without Now Playing open.
struct LyricsTimingSync: ViewModifier {
    let lyrics: Lyrics?
    @Environment(PlayerController.self) private var player
    @Environment(AccountManager.self) private var accounts
    @State private var device = LyricsDeviceDelays.current
    /// Bumped when a device's nudge is saved, so the playing song takes it at once.
    @State private var savedRevision = 0

    private struct Subject: Equatable {
        let accountId: UUID?
        let itemId: String?
        let lyrics: Lyrics?
        let device: LyricsDeviceDelays.Device?
        let savedRevision: Int
    }

    func body(content: Content) -> some View {
        content.onChange(
            of: Subject(
                accountId: accounts.currentAccountId, itemId: player.currentTrack?.id, lyrics: lyrics, device: device,
                savedRevision: savedRevision),
            initial: true
        ) { _, subject in
            player.setLyricsOffset(
                LyricsTimingOffsets.offset(
                    accountId: subject.accountId, itemId: subject.itemId, lyrics: subject.lyrics, device: subject.device
                ))
        }
        .onReceive(LyricsDeviceDelays.routeChanges) {
            let now = LyricsDeviceDelays.current
            if now != device { device = now }
        }
        .onReceive(LyricsDeviceDelays.saves) { _ in
            savedRevision += 1
        }
    }
}

extension LyricsDeviceDelays {
    static let savedNotification = Notification.Name("SongbirdLyricsDeviceDelaySaved")
    static let saves: AnyPublisher<Void, Never> = NotificationCenter.default.publisher(for: savedNotification)
        .map { _ in () }
        .share()
        .eraseToAnyPublisher()
}

/// A horizontal glass bar above the player controls: ‹ ruler › with the amount in the middle,
/// and a ✓ beside it that closes it. Scroll the ruler left or tap ‹ for earlier lyrics, right or › for
/// later; tapping the amount or double tapping the ruler resets.
struct LyricsTimingBar: View {
    let offset: TimeInterval
    let color: Color
    /// Moves the lyrics; called at most every 80 ms while scrolling so the lyrics don't redraw on every tick.
    let onChange: @MainActor (TimeInterval) -> Void
    /// Keeps the final value once the ruler comes to rest.
    let onCommit: @MainActor (TimeInterval) -> Void
    let onDone: @MainActor () -> Void
    /// Reports the space the bar needs above the controls, including its scaled readout.
    let onHeightChange: @MainActor (CGFloat) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The value under the middle of the ruler, shown at once while the lyrics catch up.
    @State private var shown: TimeInterval
    @State private var isScrolling = false
    @State private var move: LyricsTimingRuler.Move?
    @State private var lastSent: ContinuousClock.Instant?
    @State private var sendTask: Task<Void, Never>?
    @State private var readoutSize = CGSize(width: 64, height: 44)

    static let height: CGFloat = 48
    /// The minimum reservation until the bar reports its measured height.
    static let totalHeight: CGFloat = height
    private static let sendInterval = Duration.milliseconds(80)

    private var barHeight: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? max(Self.height, readoutSize.height + 4) : Self.height
    }

    init(
        offset: TimeInterval, color: Color,
        onChange: @escaping @MainActor (TimeInterval) -> Void, onCommit: @escaping @MainActor (TimeInterval) -> Void,
        onDone: @escaping @MainActor () -> Void,
        onHeightChange: @escaping @MainActor (CGFloat) -> Void = { _ in }
    ) {
        self.offset = offset
        self.color = color
        self.onChange = onChange
        self.onCommit = onCommit
        self.onDone = onDone
        self.onHeightChange = onHeightChange
        _shown = State(initialValue: LyricsTimingOffsets.clamped(offset))
    }

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                bar
                done
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            onHeightChange($0)
        }
        .onChange(of: offset) {
            // A new song or lyrics version brings its own saved value; follow it unless the listener is scrolling.
            let value = LyricsTimingOffsets.clamped(offset)
            guard !isScrolling, value != shown else { return }
            shown = value
            move = LyricsTimingRuler.Move(value: value, isAnimated: false)
        }
        .onDisappear { sendTask?.cancel() }
    }

    private var bar: some View {
        HStack(spacing: 0) {
            arrow("chevron.left", label: "Earlier", step: LyricsTimingOffsets.step)
            LyricsTimingRuler(
                value: shown, color: UIColor(color), move: move,
                reduceMotion: reduceMotion,
                readoutWidth: dynamicTypeSize.isAccessibilitySize ? readoutSize.width : 64,
                onScroll: { value in
                    shown = value
                    send(value)
                },
                onSettle: { value in
                    shown = value
                    commit()
                },
                onScrollingChange: { isScrolling = $0 }
            )
            .overlay {
                // Touching the amount turns it into "Reset"; lifting resets, sliding away cancels.
                Button {
                    go(to: 0)
                } label: {
                    EmptyView()
                }
                .buttonStyle(LyricsTimingReadoutStyle(value: shown, color: color))
                .onGeometryChange(for: CGSize.self) {
                    $0.size
                } action: {
                    readoutSize = $0
                }
                .allowsHitTesting(shown != 0 && !isScrolling)
            }
            arrow("chevron.right", label: "Later", step: -LyricsTimingOffsets.step)
        }
        .frame(height: barHeight)
        .foregroundStyle(color)
        .glassEffect(.regular.tint(color.opacity(isScrolling ? 0.2 : 0.08)), in: .capsule)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: isScrolling)
        .frame(maxWidth: 420)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lyrics timing")
        .accessibilityValue(LyricsTimingOffsets.accessibilityValue(shown))
        .accessibilityHint("Swipe up for earlier lyrics, down for later")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: go(to: shown + LyricsTimingOffsets.step)
            case .decrement: go(to: shown - LyricsTimingOffsets.step)
            @unknown default: break
            }
        }
        .accessibilityAction(named: Text("Reset timing")) { go(to: 0) }
    }

    /// Closes the bar, keeping the value under the middle even if the ruler is still gliding.
    private var done: some View {
        Button {
            commit()
            onDone()
        } label: {
            Image(systemName: "checkmark")
                .font(.body.weight(.bold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(color)
                .frame(width: Self.height, height: Self.height)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(color.opacity(0.08)).interactive(), in: .circle)
        .accessibilityLabel("Done")
    }

    /// Steps one tenth; holding it keeps stepping.
    private func arrow(_ symbol: String, label: LocalizedStringKey, step: TimeInterval) -> some View {
        Button {
            go(to: shown + step)
        } label: {
            Image(systemName: symbol)
                .font(.body.weight(.bold))
                .frame(width: 48, height: Self.height)
                .contentShape(.rect)
        }
        .buttonStyle(NowPlayingGlyphButtonStyle())
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(label)
    }

    private func go(to value: TimeInterval) {
        let value = LyricsTimingOffsets.clamped(value)
        move = LyricsTimingRuler.Move(value: value, isAnimated: !reduceMotion)
        if reduceMotion {
            // Silent ruler placement has no scroll callback to publish or save the new value.
            shown = value
            commit()
        }
    }

    private func commit() {
        sendTask?.cancel()
        lastSent = .now
        onChange(shown)
        onCommit(shown)
    }

    /// Passes the value under the middle on to the lyrics, no more often than every 80 ms; the last one always lands.
    private func send(_ value: TimeInterval) {
        sendTask?.cancel()
        let now = ContinuousClock.now
        if let lastSent, lastSent.duration(to: now) < Self.sendInterval {
            let wait = Self.sendInterval - lastSent.duration(to: now)
            sendTask = Task { @MainActor in
                do { try await Task.sleep(for: wait) } catch { return }
                self.lastSent = .now
                onChange(value)
            }
            return
        }
        lastSent = now
        onChange(value)
    }
}

/// The amount and its direction in the middle of the ruler; pressed, it reads "Reset" until lifted.
private struct LyricsTimingReadoutStyle: ButtonStyle {
    let value: TimeInterval
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        ZStack {
            VStack(spacing: 0) {
                Text(LyricsTimingOffsets.amount(value))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    // Rolls by size, so crossing zero rolls down then back up.
                    .contentTransition(.numericText(value: abs(value)))
                    .animation(reduceMotion ? nil : .snappy(duration: 0.15), value: value)
                Text(LyricsTimingOffsets.direction(value))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(color.dimmed(0.7))
                    .contentTransition(.interpolate)
                    .animation(
                        reduceMotion ? nil : .smooth(duration: 0.25), value: LyricsTimingOffsets.direction(value))
            }
            .opacity(configuration.isPressed ? 0 : 1)
            Text("Reset")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(color.opacity(0.22), in: .rect(cornerRadius: SongbirdRadius.control))
                .opacity(configuration.isPressed ? 1 : 0)
        }
        .fixedSize()
        // Fits the gap the ticks leave around the middle, so drags beside it still move the ruler.
        .frame(minWidth: 64, minHeight: 44)
        .contentShape(.rect)
        .animation(reduceMotion ? nil : .snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// The ruler itself, in UIKit: a transparent scroll view owns the gesture, so flicks keep the system's own
/// momentum, and its landing point is rounded to a tick before the fling ends, so it comes to rest exactly on a
/// tenth without a second snap. The ticks are drawn in one pass per frame rather than as a view each.
struct LyricsTimingRuler: UIViewRepresentable {
    /// A jump the bar asks for: an arrow, a reset, or a value saved for another song.
    struct Move: Equatable {
        let value: TimeInterval
        let isAnimated: Bool
        let id = UUID()
    }

    let value: TimeInterval
    let color: UIColor
    let move: Move?
    let reduceMotion: Bool
    let readoutWidth: CGFloat
    let onScroll: @MainActor (TimeInterval) -> Void
    let onSettle: @MainActor (TimeInterval) -> Void
    let onScrollingChange: @MainActor (Bool) -> Void

    func makeUIView(context: Context) -> LyricsTimingRulerView {
        let view = LyricsTimingRulerView(value: value)
        update(view)
        return view
    }

    func updateUIView(_ view: LyricsTimingRulerView, context: Context) {
        update(view)
        if let move, move.id != view.lastMove {
            view.lastMove = move.id
            view.show(move.value, animated: move.isAnimated && !context.transaction.disablesAnimations)
        }
    }

    private func update(_ view: LyricsTimingRulerView) {
        view.tickColor = color
        view.reduceMotion = reduceMotion
        view.readoutWidth = readoutWidth
        view.onScroll = onScroll
        view.onSettle = onSettle
        view.onScrollingChange = onScrollingChange
    }
}

final class LyricsTimingRulerView: UIView, UIScrollViewDelegate {
    var tickColor: UIColor = .white {
        didSet { if tickColor != oldValue { ticks.setNeedsDisplay() } }
    }
    var onScroll: @MainActor (TimeInterval) -> Void = { _ in }
    var onSettle: @MainActor (TimeInterval) -> Void = { _ in }
    var onScrollingChange: @MainActor (Bool) -> Void = { _ in }
    var lastMove: UUID?
    var reduceMotion = false {
        didSet {
            scrollView.decelerationRate = reduceMotion ? .fast : UIScrollView.DecelerationRate(rawValue: 0.994)
        }
    }
    var readoutWidth: CGFloat = 64 {
        didSet { if readoutWidth != oldValue { ticks.setNeedsDisplay() } }
    }

    static let spacing: CGFloat = 12
    static let ticksPerSide = Int((LyricsTimingOffsets.range.upperBound / LyricsTimingOffsets.step).rounded())

    private let scrollView = UIScrollView()
    private let ticks = LyricsTimingTicksView()
    private let selection = UISelectionFeedbackGenerator()
    private let edge = UIImpactFeedbackGenerator(style: .soft)
    private let zero = UIImpactFeedbackGenerator(style: .rigid)
    private var tick: Int
    private var lastHaptic: TimeInterval = 0
    private var isInteracting = false
    /// Set while the bar moves the ruler without animation, which mustn't report back mid-update.
    private var isPlacingSilently = false

    init(value: TimeInterval) {
        tick = Self.tick(for: value)
        super.init(frame: .zero)
        ticks.owner = self
        ticks.isUserInteractionEnabled = false
        ticks.backgroundColor = .clear
        ticks.contentMode = .redraw
        addSubview(ticks)
        scrollView.delegate = self
        scrollView.backgroundColor = .clear
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        scrollView.isDirectionalLockEnabled = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.panGestureRecognizer.maximumNumberOfTouches = 1
        // Between .normal and .fast: a short ±5 s ruler shouldn't fling end to end.
        scrollView.decelerationRate =
            UIAccessibility.isReduceMotionEnabled ? .fast : UIScrollView.DecelerationRate(rawValue: 0.994)
        addSubview(scrollView)
        let reset = UITapGestureRecognizer(target: self, action: #selector(resetToZero))
        reset.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(reset)
        selection.prepare()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func tick(for value: TimeInterval) -> Int {
        Int((LyricsTimingOffsets.clamped(value) / LyricsTimingOffsets.step).rounded())
    }

    private static func value(for tick: Int) -> TimeInterval {
        LyricsTimingOffsets.clamped(Double(tick) * LyricsTimingOffsets.step)
    }

    /// Where the middle of the ruler sits along it, from the −5 s end.
    var travelled: CGFloat { scrollView.contentOffset.x + scrollView.contentInset.left }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = bounds.width / 2
        guard scrollView.frame != bounds || scrollView.contentInset.left != inset else { return }
        // Sizing the scroll view moves its content (on first layout, to the −5 s end); that isn't the listener
        // scrolling, so it stays silent and the ruler returns to the value it was given.
        let tick = self.tick
        isPlacingSilently = true
        scrollView.frame = bounds
        ticks.frame = bounds
        scrollView.contentInset = UIEdgeInsets(top: 0, left: inset, bottom: 0, right: inset)
        scrollView.contentSize = CGSize(width: CGFloat(Self.ticksPerSide * 2) * Self.spacing, height: bounds.height)
        isPlacingSilently = false
        place(tick, animated: false)
        ticks.setNeedsDisplay()
    }

    func show(_ value: TimeInterval, animated: Bool) {
        guard !isInteracting else { return }
        place(Self.tick(for: value), animated: animated)
    }

    private func place(_ tick: Int, animated: Bool) {
        let x = CGFloat(tick + Self.ticksPerSide) * Self.spacing - scrollView.contentInset.left
        guard abs(scrollView.contentOffset.x - x) > 0.5 else { return }
        if animated && !reduceMotion {
            scrollView.setContentOffset(CGPoint(x: x, y: 0), animated: true)
        } else {
            isPlacingSilently = true
            scrollView.setContentOffset(CGPoint(x: x, y: 0), animated: false)
            isPlacingSilently = false
            self.tick = tick
            ticks.setNeedsDisplay()
        }
    }

    @objc private func resetToZero() {
        place(0, animated: !reduceMotion)
        if reduceMotion { settle() }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        ticks.setNeedsDisplay()
        let current = min(
            Self.ticksPerSide, max(-Self.ticksPerSide, Int((travelled / Self.spacing).rounded()) - Self.ticksPerSide))
        guard current != tick, !isPlacingSilently else { return }
        tick = current
        feedback(at: current)
        onScroll(Self.value(for: current))
    }

    /// A light tick per tenth, throttled so a fast flick rattles rather than buzzes; a firmer one at zero and a
    /// soft bump at either end.
    private func feedback(at tick: Int) {
        if abs(tick) == Self.ticksPerSide {
            edge.impactOccurred(intensity: 0.65)
            return
        }
        if tick == 0 {
            zero.impactOccurred(intensity: 0.6)
            return
        }
        let now = CACurrentMediaTime()
        guard now - lastHaptic >= 0.055 else { return }
        lastHaptic = now
        selection.selectionChanged()
        selection.prepare()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isInteracting = true
        selection.prepare()
        onScrollingChange(true)
    }

    /// Keeps the fling's own curve but lands it exactly on a tick.
    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        let minX = -scrollView.contentInset.left
        let maxX = scrollView.contentSize.width - scrollView.bounds.width + scrollView.contentInset.right
        let x = ((targetContentOffset.pointee.x - minX) / Self.spacing).rounded() * Self.spacing + minX
        targetContentOffset.pointee.x = min(maxX, max(minX, x))
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settle() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { settle() }

    private func settle() {
        isInteracting = false
        onScrollingChange(false)
        onSettle(Self.value(for: tick))
    }
}

/// Draws every tick in one pass from the ruler's position: taller marks each second, fading toward both ends
/// and around the amount in the middle.
final class LyricsTimingTicksView: UIView {
    weak var owner: LyricsTimingRulerView?

    override func draw(_ rect: CGRect) {
        guard let owner, let context = UIGraphicsGetCurrentContext() else { return }
        let spacing = LyricsTimingRulerView.spacing
        let middle = bounds.midX
        let travelled = owner.travelled
        let first = Int(((travelled - middle) / spacing).rounded(.down)) - 1
        let last = Int(((travelled + middle) / spacing).rounded(.up)) + 1
        let gap = max(34, owner.readoutWidth / 2 + 2)
        for index in max(0, first)...max(0, min(LyricsTimingRulerView.ticksPerSide * 2, last)) {
            let x = middle + CGFloat(index) * spacing - travelled
            let fromMiddle = abs(x - middle)
            let fade = min(1, max(0, (fromMiddle - gap) / 14)) * min(1, max(0, min(x, bounds.width - x) / 28))
            guard fade > 0 else { continue }
            let isSecond = (index - LyricsTimingRulerView.ticksPerSide) % 10 == 0
            let height: CGFloat = isSecond ? 18 : 10
            let width: CGFloat = isSecond ? 2 : 1.5
            context.setFillColor(owner.tickColor.withAlphaComponent((isSecond ? 0.6 : 0.3) * fade).cgColor)
            let tick = CGRect(x: x - width / 2, y: (bounds.height - height) / 2, width: width, height: height)
            context.addPath(UIBezierPath(roundedRect: tick, cornerRadius: width / 2).cgPath)
            context.fillPath()
        }
    }
}

#Preview("Lyrics timing · Accessibility") {
    LyricsTimingBar(offset: 1.2, color: .white, onChange: { _ in }, onCommit: { _ in }, onDone: {})
        .padding(24)
        .background(.black)
        .dynamicTypeSize(.accessibility5)
}

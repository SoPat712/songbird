import Foundation
import Observation
import PlaybackEngine

/// The sources exposed by the player's mix controls, in their presentation order.
public enum KaraokeStem: CaseIterable, Sendable {
    case vocals, drums, bass, other
    /// Separated only by a six-source model (htdemucs_6s); otherwise part of `other`.
    case guitar, piano
}

/// Retains the song's mix between presentations without driving the playback transport.
@MainActor
@Observable
public final class KaraokeControlsState {
    /// Whether a model was present when this playback session was created; false once it is removed in Settings.
    /// A model downloaded later turns on at the next launch, which Settings says.
    public private(set) var modelAvailable: Bool
    /// Whether the microphone is there to tap. Another device plays the song from the server as it is, so karaoke would
    /// change nothing there.
    public var isOffered: Bool { modelAvailable && player?.remoteDeviceName == nil }
    /// The last chosen mix, including while karaoke is off. The first time, vocals start at 40% so the singer stays
    /// faintly audible to sing along with.
    public private(set) var levels = KaraokeSettings(vocals: 0.4)
    /// Whether the retained mix is applied to the player.
    public private(set) var isOn = false
    /// The listener's choice in the mixer, kept across launches: karaoke stays on from song to song until it is turned
    /// off. Otherwise it is for one song.
    public private(set) var staysOn: Bool
    /// Whether the volume panel is visible.
    public private(set) var showsSliders = false
    /// A tap while the model loaded: open the sliders (all four when true) once it is ready.
    private var opensWhenReady: Bool?
    /// Whether all four sources are visible.
    public private(set) var isExpanded = false
    /// Whether a recent model failure should replace the microphone symbol.
    public private(set) var showsFailure = false
    /// The recent failure was no service with the song not all on this iPhone, which the mic says beside it.
    public private(set) var failureNeedsConnection = false
    /// Selection feedback changes only on discrete actions, never on drag frames.
    public private(set) var toggleFeedback = 0
    /// Error feedback changes once per failed activation.
    public private(set) var failureFeedback = 0
    /// Karaoke was on for the last song: the mic flashes and a tap brings the same mix back to this one.
    public private(set) var offersPreviousMix = false

    @ObservationIgnored private weak var player: PlayerController?
    @ObservationIgnored private let preparationFailed: Bool
    @ObservationIgnored private var didWarmUp = false
    /// The listener turned karaoke on and hasn't turned it off. A song it can't run for doesn't change that, nor does
    /// another device that plays for a while.
    @ObservationIgnored private var isWanted = false
    @ObservationIgnored private var followed: Followed?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var isTouching = false
    /// Whether the listener moves between controls one at a time, so an open panel has to wait for them.
    @ObservationIgnored private let staysOpen: @MainActor () -> Bool
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var failureTask: Task<Void, Never>?
    @ObservationIgnored private var offerTask: Task<Void, Never>?

    /// The sources this model separates, in slider order: vocals, drums, bass, other, then guitar and piano when the
    /// model separates six.
    public let stems: [KaraokeStem]

    /// Creates a session control; omitting the player produces a silent preview. `sourceCount` is four, or six for a
    /// model that also separates guitar and piano.
    public init(
        player: PlayerController? = nil, modelAvailable: Bool = false, preparationFailed: Bool = false,
        sourceCount: Int = 4, defaults: UserDefaults = .standard, staysOpen: @escaping @MainActor () -> Bool = { false }
    ) {
        self.player = player
        self.defaults = defaults
        self.modelAvailable = modelAvailable
        self.preparationFailed = preparationFailed
        self.staysOpen = staysOpen
        staysOn = defaults.bool(forKey: Self.staysOnKey)
        stems = sourceCount >= 6 ? KaraokeStem.allCases : [.vocals, .drums, .bass, .other]
    }

    deinit {
        hideTask?.cancel()
        failureTask?.cancel()
        offerTask?.cancel()
    }

    /// What the player says that karaoke goes by.
    private struct Followed: Equatable {
        let song: String?
        let device: String?
        let needsConnection: Bool
    }

    /// Follows the player's song and device itself. A view told it before, and views aren't updated while the app is in
    /// the background: karaoke went on for the songs that started there and stopped in the middle of one on return.
    public func followPlayer() {
        guard let player else { return }
        let now = withObservationTracking {
            Followed(
                song: player.currentTrack?.id, device: player.remoteDeviceName,
                needsConnection: player.karaokeNeedsConnection)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.followPlayer() }
        }
        guard let last = followed else {
            followed = now
            return
        }
        followed = now
        if now.device != last.device { playbackDeviceDidChange() }
        if now.song != last.song {
            songDidChange()
        } else if last.needsConnection, !now.needsConnection {
            // The rest of the song has come, or the service is back.
            turnBackOn()
        }
    }

    /// The key of the mixer's choice.
    public static let staysOnKey = "karaoke.staysOn"

    /// Keeps karaoke on for the songs to come, or lets it end with this one.
    public func setStaysOn(_ staysOn: Bool) {
        guard self.staysOn != staysOn else { return }
        self.staysOn = staysOn
        defaults.set(staysOn, forKey: Self.staysOnKey)
        toggleFeedback += 1
        scheduleHide()
    }

    /// Karaoke goes on with the next song where the listener chose that. Otherwise it stays with the song it was turned
    /// on for: the next one plays normally while the mic offers the previous mix for ten seconds; the levels are kept,
    /// so a tap restores them.
    public func songDidChange() {
        if staysOn {
            if isOn, modelState == .failed {
                // One song that couldn't be split doesn't end it for the ones after it.
                player?.karaoke = nil
                player?.karaoke = levels
            }
            turnBackOn()
            return
        }
        isWanted = false
        guard isOn else { return }
        turnOff()
        offersPreviousMix = true
        offerTask?.cancel()
        offerTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self?.offersPreviousMix = false
        }
    }

    /// Another device took over playing, or gave it back: karaoke is off then, rather than shown as on over a speaker
    /// playing the whole song.
    public func playbackDeviceDidChange() {
        guard player?.remoteDeviceName != nil else {
            turnBackOn()
            return
        }
        if isOn { turnOff() }
        if !staysOn { isWanted = false }
        offerTask?.cancel()
        offersPreviousMix = false
    }

    /// The model's state, also observed while an active panel is hidden.
    public var modelState: KaraokeModelState {
        preparationFailed ? .failed : modelStateOverride ?? player?.karaokeModelState ?? .ready
    }
    /// Tests stand in for the player's model state.
    var modelStateOverride: KaraokeModelState?
    /// Tests stand in for the player's connection and loaded song.
    var needsConnectionOverride: Bool?

    /// Karaoke splits the song as it plays, so with no service it needs the whole song on this iPhone; otherwise the
    /// mic spun until the song ran out.
    private var needsConnection: Bool { needsConnectionOverride ?? player?.karaokeNeedsConnection ?? false }

    /// Playback waits while the vocals at the playhead are split, which the lyrics show at the top.
    public var isSplitting: Bool { isOn && (player?.karaokeIsHolding ?? false) }

    /// Shows progress only after activation, while the separator warms up.
    public var isLoading: Bool { isOn && modelState != .ready }

    /// Maps a top-origin vertical touch to a retained source level.
    public static func level(at verticalPosition: Double, height: Double) -> Float {
        guard verticalPosition.isFinite, height.isFinite, height > 0 else { return 0 }
        return Float(min(1, max(0, 1 - verticalPosition / height)))
    }

    /// Returns one source's retained level.
    public func level(for stem: KaraokeStem) -> Float {
        switch stem {
        case .vocals: levels.vocals
        case .drums: levels.drums
        case .bass: levels.bass
        case .other: levels.other
        case .guitar: levels.guitar
        case .piano: levels.piano
        }
    }

    /// Updates the mix continuously; the engine supplies its gain ramp.
    public func setLevel(_ level: Float, for stem: KaraokeStem) {
        guard modelAvailable, level.isFinite else { return }
        let value = min(1, max(0, level))
        guard value != self.level(for: stem) else { return }
        switch stem {
        case .vocals: levels.vocals = value
        case .drums: levels.drums = value
        case .bass: levels.bass = value
        case .other: levels.other = value
        case .guitar: levels.guitar = value
        case .piano: levels.piano = value
        }
        if isOn { player?.karaoke = levels }
    }

    /// The Settings switch that loads the model ahead of time.
    public static let preloadKey = "karaoke.preload"

    /// Whether the listener asked for the model to be loaded before karaoke is turned on. Off by default: loading it
    /// runs it on the GPU, which costs battery and writes the GPU's caches (about a gigabyte a day) for people who
    /// never sing along. Off, the model loads on the first tap of the microphone.
    public var preloads: Bool { defaults.bool(forKey: Self.preloadKey) }

    /// Starts cold work once, when the lyrics first reach the stage, if the listener chose to load the model early.
    public func lyricsDidAppear() {
        guard modelAvailable, !preparationFailed, !didWarmUp, preloads else { return }
        didWarmUp = true
        player?.warmUpKaraokeModel()
    }

    /// Turns karaoke on and opens the mixer, or opens or closes the mixer of a mix that is already on: closing it
    /// keeps karaoke on, and touch and hold turns it off. A tap while the model loads cancels.
    public func tapMicrophone() {
        guard modelAvailable else { return }
        toggleFeedback += 1
        offerTask?.cancel()
        offersPreviousMix = false
        if isOn && isLoading {
            isWanted = false
            turnOff()
        } else if isOn && showsSliders {
            hideSliders()
        } else {
            activate(expanded: false)
        }
    }

    /// A held microphone turns karaoke off; held while off, it turns on like a tap.
    public func holdMicrophone() {
        guard modelAvailable else { return }
        toggleFeedback += 1
        offerTask?.cancel()
        offersPreviousMix = false
        if isOn {
            isWanted = false
            turnOff()
        } else {
            activate(expanded: false)
        }
    }

    /// Opens all sources directly.
    public func showAllStems() {
        guard modelAvailable else { return }
        toggleFeedback += 1
        activate(expanded: true)
    }

    /// Fans out the remaining sources without changing any levels.
    public func expand() {
        guard isOn, showsSliders else { return }
        isExpanded = true
        scheduleHide()
    }

    /// Folds the instruments back behind vocals.
    public func collapse() {
        isExpanded = false
        scheduleHide()
    }

    /// Keeps the panel on screen throughout a continuous touch.
    public func beginTouch() {
        guard !isTouching else { return }
        isTouching = true
        hideTask?.cancel()
    }

    /// Restarts the four-second inactivity period after a touch or accessibility adjustment.
    public func endTouch() {
        isTouching = false
        scheduleHide()
    }

    /// The model was removed: karaoke turns off and the mic goes, instead of staying with nothing behind it.
    public func modelWasRemoved() {
        isWanted = false
        turnOff()
        showsFailure = false
        failureNeedsConnection = false
        offersPreviousMix = false
        modelAvailable = false
    }

    /// Dismisses the visible or pending panel while retaining the enabled mix and microphone state.
    public func hideSliders() {
        hideTask?.cancel()
        opensWhenReady = nil
        showsSliders = false
        isExpanded = false
        isTouching = false
    }

    /// Reacts to a loading or separation failure without altering transport state, and opens the sliders a tap
    /// asked for once the model is ready.
    public func modelStateDidChange() {
        if isOn && modelState == .failed {
            fail()
            return
        }
        if isOn, modelState == .ready, let expanded = opensWhenReady {
            opensWhenReady = nil
            showsSliders = true
            isExpanded = expanded
            scheduleHide()
        }
    }

    /// Karaoke that stays on, after a song it couldn't run for or another device that played. It says nothing where it
    /// still can't, and comes on with the next song that it can run for.
    private func turnBackOn() {
        guard staysOn, isWanted, !isOn, isOffered, !preparationFailed, !needsConnection else { return }
        showsFailure = false
        failureNeedsConnection = false
        failureTask?.cancel()
        isOn = true
        player?.karaoke = levels
    }

    private func activate(expanded: Bool) {
        isWanted = true
        guard !preparationFailed else {
            fail()
            return
        }
        guard isOn || !needsConnection else {
            fail(needsConnection: true)
            return
        }
        showsFailure = false
        failureNeedsConnection = false
        failureTask?.cancel()
        if !isOn {
            isOn = true
            player?.karaoke = levels
        }
        // Turning on loads a model that failed before again; only one that can't even begin is still failed here.
        guard modelState != .failed else {
            fail()
            return
        }
        // The mic shows progress in the output row until the model is ready to open the mixer.
        guard modelState == .ready else {
            opensWhenReady = expanded
            return
        }
        showsSliders = true
        isExpanded = expanded
        scheduleHide()
    }

    private func turnOff() {
        // Nil restores the engine's original levels; the last chosen mix stays here.
        player?.karaoke = nil
        isOn = false
        opensWhenReady = nil
        hideSliders()
    }

    private func fail(needsConnection: Bool = false) {
        turnOff()
        showsFailure = true
        failureNeedsConnection = needsConnection
        failureFeedback += 1
        failureTask?.cancel()
        failureTask = Task { [weak self] in
            // Long enough to read the sentence beside the mic.
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.showsFailure = false
            self?.failureNeedsConnection = false
        }
    }

    #if DEBUG
    /// Holds the no-service note beside the mic for screenshots.
    public func debugHoldNeedsConnectionNote() {
        showsFailure = true
        failureNeedsConnection = true
    }
    #endif

    /// Whether the open mixer is on its way to closing, for tests.
    var hidesByItself: Bool { hideTask.map { !$0.isCancelled } ?? false }

    private func scheduleHide() {
        hideTask?.cancel()
        // Moving to a slider takes longer than that with VoiceOver or Switch Control, and the card went away on the way.
        guard showsSliders, !isTouching, !staysOpen() else { return }
        hideTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            self?.hideSliders()
        }
    }
}

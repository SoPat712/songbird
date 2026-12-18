import AVFAudio
import AudioToolbox
import Foundation
import Synchronization

/// Gains for the original and the already-negated stem PCM; the separation residual follows "Other".
struct KaraokeMixGains {
    let original: Float
    let stems: [Float]

    init(_ settings: KaraokeSettings) {
        let value = settings.clampedForPlayback
        original = value.other
        stems = value.cancellationLevels.map { $0 - (1 - value.other) }
    }
}

// The main thread guards activationRevision and publishes atomic requests. The audio render
// thread exclusively owns both ramp cursors and the activation countdown.
final class KaraokeGain: @unchecked Sendable {
    private let original: Bool
    private let target = Atomic<UInt32>(Float.zero.bitPattern)
    private let activation = Atomic<UInt64>(0)
    private var activationRevision: UInt64 = 0
    private var ramp = KaraokeGainRamp()
    private var gate = KaraokeGainRamp()
    private var lastActivation: UInt64 = 0
    private var activationDelay = 0
    private var waitingToActivate = false

    init(original: Bool = false) { self.original = original }

    func setLevel(_ value: Float) { target.store(value.bitPattern, ordering: .releasing) }

    @MainActor
    func setEnabled(_ enabled: Bool, delayed: Bool) {
        activationRevision &+= 4
        let kind: UInt64 = enabled ? (delayed ? 2 : 1) : 3
        activation.store(activationRevision | kind, ordering: .releasing)
    }

    func process(
        _ buffers: UnsafeMutablePointer<AudioBufferList>, frames: Int, sampleRate: Double,
        envelope: UnsafePointer<Float>? = nil
    ) {
        let request = activation.load(ordering: .acquiring)
        let goal = Float(bitPattern: target.load(ordering: .acquiring))
        let levelFrames = max(1, Int((sampleRate * 0.03).rounded()))
        ramp.setTarget(goal, frames: levelFrames)
        if request != lastActivation {
            lastActivation = request
            waitingToActivate = false
            activationDelay = 0
            switch request & 3 {
            case 1:
                // A held start needs the requested mix on its first sample, including an unfinished level ramp.
                ramp.reset(goal)
                gate.reset(1)
            case 2:
                // Finish an off ramp first if the listener toggled back on before it settled.
                gate.setTarget(0, frames: levelFrames)
                activationDelay = max(1, Int((sampleRate * 0.05).rounded(.up)))
                waitingToActivate = true
            default: gate.setTarget(0, frames: levelFrames)
            }
        }
        let channels = UnsafeMutableAudioBufferListPointer(buffers)
        guard channels.count == 2, let left = channels[0].mData?.assumingMemoryBound(to: Float.self),
            let right = channels[1].mData?.assumingMemoryBound(to: Float.self)
        else { return }
        if !waitingToActivate, ramp.isSteady, gate.isSteady, !original {
            let gain = ramp.value * gate.value
            if gain == 0 {
                memset(left, 0, frames * MemoryLayout<Float>.size)
                memset(right, 0, frames * MemoryLayout<Float>.size)
            } else if gain != 1 {
                for frame in 0..<frames {
                    left[frame] *= gain
                    right[frame] *= gain
                }
            }
            return
        }
        for frame in 0..<frames {
            if waitingToActivate, activationDelay == 0 {
                waitingToActivate = false
                gate.setTarget(1, frames: max(1, Int((sampleRate * 0.1).rounded())))
            }
            let level = ramp.next() * gate.next()
            let gain = original ? 1 - level * (envelope?[frame] ?? 0) : level
            left[frame] *= gain
            right[frame] *= gain
            if activationDelay > 0 { activationDelay -= 1 }
        }
    }
}

struct KaraokeGainRamp {
    var value: Float { Float(current) }
    private var current: Double = 0
    private var target: Float = 0
    private var step: Double = 0
    private var remaining = 0

    var isSteady: Bool { remaining == 0 }

    mutating func reset(_ value: Float) {
        current = Double(value)
        target = value
        step = 0
        remaining = 0
    }

    mutating func setTarget(_ target: Float, frames: Int) {
        guard target != self.target else { return }
        self.target = target
        remaining = max(1, frames)
        step = (Double(target) - current) / Double(remaining)
    }

    mutating func next() -> Float {
        let result = Float(current)
        if remaining > 0 {
            remaining -= 1
            current = remaining == 0 ? Double(target) : current + step
        }
        return result
    }
}

// Bus formats change only while render resources are deallocated; the audio render thread
// alone uses KaraokeGainRenderState's scratch PCM and ramp cursor.
final class KaraokeGainAudioUnit: AUAudioUnit, @unchecked Sendable {
    static let component = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: 0x7374_676e,
        componentManufacturer: 0x416c_6f75, componentFlags: 0, componentFlagsMask: 0
    )
    private static let originalComponent = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: 0x6f72_676e,
        componentManufacturer: 0x416c_6f75, componentFlags: 0, componentFlagsMask: 0
    )
    private static let registration: Void = {
        AUAudioUnit.registerSubclass(KaraokeGainAudioUnit.self, as: component, name: "Songbird: Stem Gain", version: 1)
        AUAudioUnit.registerSubclass(
            KaraokeGainAudioUnit.self, as: originalComponent, name: "Songbird: Original Gain", version: 1)
    }()

    private let renderState: KaraokeGainRenderState
    var gain: KaraokeGain { renderState.gain }
    private let input: AUAudioUnitBus
    private let envelope: AUAudioUnitBus?
    private let output: AUAudioUnitBus
    private var inputs: AUAudioUnitBusArray!
    private var outputs: AUAudioUnitBusArray!

    static func makeNode(original: Bool = false) -> AVAudioUnitEffect {
        _ = registration
        return AVAudioUnitEffect(audioComponentDescription: original ? originalComponent : component)
    }

    override init(
        componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []
    ) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2) else {
            throw AudioEngineFailure.invalidFormat
        }
        let original = componentDescription.componentSubType == Self.originalComponent.componentSubType
        renderState = KaraokeGainRenderState(original: original)
        input = try AUAudioUnitBus(format: format)
        envelope = original ? try AUAudioUnitBus(format: format) : nil
        output = try AUAudioUnitBus(format: format)
        try super.init(componentDescription: componentDescription, options: options)
        inputs = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [input] + (envelope.map { [$0] } ?? []))
        outputs = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [output])
    }

    override var inputBusses: AUAudioUnitBusArray { inputs }
    override var outputBusses: AUAudioUnitBusArray { outputs }

    override func allocateRenderResources() throws {
        guard input.format == output.format, envelope == nil || envelope?.format == output.format,
            output.format.commonFormat == .pcmFormatFloat32,
            !output.format.isInterleaved, output.format.channelCount == 2
        else { throw AudioEngineFailure.invalidFormat }
        try super.allocateRenderResources()
        renderState.allocate(frames: Int(maximumFramesToRender), sampleRate: output.format.sampleRate)
    }

    override func deallocateRenderResources() {
        super.deallocateRenderResources()
        renderState.release()
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        let state = renderState
        return { flags, timestamp, count, _, buffers, _, pull in
            state.render(flags: flags, timestamp: timestamp, count: count, buffers: buffers, pull: pull)
        }
    }
}

// The audio render thread exclusively owns descriptors and PCM. Resource allocation/release runs
// on the playback node operations queue while rendering is stopped (the main thread for offline tests).
private final class KaraokeGainRenderState: @unchecked Sendable {
    let gain: KaraokeGain
    private let original: Bool
    private let descriptor: UnsafeMutableRawPointer
    private let input: UnsafeMutablePointer<AudioBufferList>
    private var pcm: UnsafeMutablePointer<Float>?
    private var capacity = 0
    private var sampleRate = 44_100.0

    init(original: Bool) {
        self.original = original
        gain = KaraokeGain(original: original)
        descriptor = .allocate(
            byteCount: MemoryLayout<AudioBufferList>.size + MemoryLayout<AudioBuffer>.stride,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        input = descriptor.bindMemory(to: AudioBufferList.self, capacity: 1)
        input.initialize(to: AudioBufferList(mNumberBuffers: 2, mBuffers: AudioBuffer()))
    }

    deinit {
        pcm?.deallocate()
        input.deinitialize(count: 1)
        descriptor.deallocate()
    }

    func allocate(frames: Int, sampleRate: Double) {
        release()
        capacity = max(1, frames)
        self.sampleRate = sampleRate
        pcm = .allocate(capacity: capacity * (original ? 6 : 4))
    }

    func release() {
        pcm?.deallocate()
        pcm = nil
        capacity = 0
    }

    func render(
        flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, timestamp: UnsafePointer<AudioTimeStamp>,
        count: AUAudioFrameCount, buffers: UnsafeMutablePointer<AudioBufferList>, pull: AURenderPullInputBlock?
    ) -> AUAudioUnitStatus {
        guard let pull, let pcm, Int(count) <= capacity else { return kAudioUnitErr_TooManyFramesToProcess }
        let destination = UnsafeMutableAudioBufferListPointer(buffers)
        guard destination.count == 2 else { return kAudioUnitErr_FormatNotSupported }
        input.pointee.mNumberBuffers = 2
        let source = UnsafeMutableAudioBufferListPointer(input)
        let bytes = count * UInt32(MemoryLayout<Float>.size)
        for channel in 0..<2 {
            source[channel] = AudioBuffer(
                mNumberChannels: 1, mDataByteSize: bytes,
                mData: UnsafeMutableRawPointer(pcm.advanced(by: channel * capacity)))
            guard destination[channel].mNumberChannels == 1 else { return kAudioUnitErr_FormatNotSupported }
            if destination[channel].mData == nil {
                destination[channel].mData = UnsafeMutableRawPointer(pcm.advanced(by: (channel + 2) * capacity))
            }
            destination[channel].mDataByteSize = bytes
        }
        // A pull can substitute a player's immutable scheduled PCM; never apply gain to those pointers.
        let status = pull(flags, timestamp, count, 0, input)
        guard status == noErr else { return status }
        let silent = flags.pointee.contains(.unitRenderAction_OutputIsSilence)
        guard silent || input.pointee.mNumberBuffers == 2 else { return kAudioUnitErr_FormatNotSupported }
        for channel in 0..<2 {
            guard let output = destination[channel].mData else { return kAudioUnitErr_FormatNotSupported }
            if silent {
                memset(output, 0, Int(bytes))
            } else {
                guard let samples = source[channel].mData, source[channel].mDataByteSize >= bytes else {
                    return kAudioUnitErr_FormatNotSupported
                }
                memmove(output, samples, Int(bytes))
            }
        }
        var envelope: UnsafePointer<Float>?
        if original {
            // Schedule this control PCM beside the stems so the original follows their exact join fade and gaps.
            input.pointee.mNumberBuffers = 2
            for channel in 0..<2 {
                source[channel] = AudioBuffer(
                    mNumberChannels: 1, mDataByteSize: bytes,
                    mData: UnsafeMutableRawPointer(pcm.advanced(by: (channel + 4) * capacity))
                )
            }
            var envelopeFlags: AudioUnitRenderActionFlags = []
            let status = pull(&envelopeFlags, timestamp, count, 1, input)
            guard status == noErr else { return status }
            if !envelopeFlags.contains(.unitRenderAction_OutputIsSilence) {
                guard input.pointee.mNumberBuffers == 2, let samples = source[0].mData,
                    source[0].mDataByteSize >= bytes
                else { return kAudioUnitErr_FormatNotSupported }
                envelope = UnsafePointer(samples.assumingMemoryBound(to: Float.self))
            }
        }
        gain.process(buffers, frames: Int(count), sampleRate: sampleRate, envelope: envelope)
        return noErr
    }
}

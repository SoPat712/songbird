import Accelerate
import Foundation

/// Demucs v4's normalized, periodic-Hann STFT and inverse, with reusable transform storage.
/// Keep an instance confined to one executor; its scratch buffers are reused by every call.
public final class DemucsSpectrogram {
    /// Number of real samples in each transform.
    public static let fftLength = 4_096
    /// Distance between adjacent frames in samples.
    public static let hopLength = 1_024
    /// Number of retained frequency bins, excluding Nyquist.
    public static let binCount = 2_048
    private static let padding = 1_536
    private static let log2Length: vDSP_Length = 12

    private let setup: FFTSetup
    private let window: [Float]
    private let real: UnsafeMutablePointer<Float>
    private let imaginary: UnsafeMutablePointer<Float>
    private var envelope: [Float] = []
    private var envelopeLength = -1

    /// Prepares the real FFT and window once, without allocating inside frame loops.
    public init() throws {
        guard let setup = vDSP_create_fftsetup(Self.log2Length, FFTRadix(kFFTRadix2)) else {
            throw StemSeparationError.transformSetupFailed
        }
        self.setup = setup
        let phase = Float(2 * Double.pi / Double(Self.fftLength))
        window = (0..<Self.fftLength).map { 0.5 - 0.5 * cosf(Float($0) * phase) }
        real = .allocate(capacity: Self.binCount)
        imaginary = .allocate(capacity: Self.binCount)
        real.initialize(repeating: 0, count: Self.binCount)
        imaginary.initialize(repeating: 0, count: Self.binCount)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
        real.deallocate()
        imaginary.deallocate()
    }

    /// The number of retained frames for a waveform's sample count.
    public static func frameCount(for length: Int) -> Int {
        precondition(length >= 0)
        return length / hopLength + (length % hopLength == 0 ? 0 : 1)
    }

    /// Returns contiguous `[4, 2048, frames]` planes: left real/imaginary, then right real/imaginary.
    public func forward(left: [Float], right: [Float]) throws -> [Float] {
        guard left.count == right.count else { throw StemSeparationError.channelLengthMismatch }
        let frames = Self.frameCount(for: left.count)
        var result = [Float](repeating: 0, count: 4 * Self.binCount * frames)
        guard frames > 0 else { return result }
        left.withUnsafeBufferPointer { left in
            right.withUnsafeBufferPointer { right in
                result.withUnsafeMutableBufferPointer { result in
                    forward(left: left, right: right, into: result.baseAddress!, layout: .contiguous(frames: frames))
                }
            }
        }
        return result
    }

    /// Restores a stereo waveform after adding the omitted zero Nyquist bin and boundary frames.
    public func inverse(_ spectrum: [Float], length: Int) throws -> StereoStem {
        guard length >= 0 else { throw StemSeparationError.invalidLength }
        let frames = Self.frameCount(for: length)
        let expected = 4 * Self.binCount * frames
        guard spectrum.count == expected else {
            throw StemSeparationError.invalidSpectrum(expected: expected, actual: spectrum.count)
        }
        var left = [Float](repeating: 0, count: length)
        var right = [Float](repeating: 0, count: length)
        guard length > 0 else { return StereoStem(left: left, right: right) }
        spectrum.withUnsafeBufferPointer { spectrum in
            left.withUnsafeMutableBufferPointer { left in
                right.withUnsafeMutableBufferPointer { right in
                    inverse(spectrum.baseAddress!, layout: .contiguous(frames: frames), left: left, right: right)
                }
            }
        }
        return StereoStem(left: left, right: right)
    }

    func forward(
        left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>,
        into output: UnsafeMutablePointer<Float>, layout: StemSpectralLayout
    ) {
        let frames = Self.frameCount(for: left.count)
        guard frames > 0 else { return }
        let padding = ReflectionPadding(length: left.count, frames: frames)
        var split = DSPSplitComplex(realp: real, imagp: imaginary)
        // The real FFT doubles its coefficients; PyTorch's normalized STFT also divides by sqrt(4096).
        let scale: Float = 1 / 128
        for channel in 0..<2 {
            let input = channel == 0 ? left : right
            let realPlane = channel * 2 * layout.channelStride
            let imaginaryPlane = realPlane + layout.channelStride
            for frame in 0..<frames {
                // Cropping STFT frames 2..<2+frames cancels its outer 2048-sample center padding.
                let start = frame * Self.hopLength
                for index in 0..<Self.binCount {
                    let even = 2 * index
                    real[index] = padding.sample(input, at: start + even) * window[even]
                    imaginary[index] = padding.sample(input, at: start + even + 1) * window[even + 1]
                }
                vDSP_fft_zrip(setup, &split, 1, Self.log2Length, FFTDirection(FFT_FORWARD))
                let column = frame * layout.frameStride
                for bin in 0..<Self.binCount {
                    let position = column + bin * layout.binStride
                    output[realPlane + position] = real[bin] * scale
                    // imaginary[0] holds Nyquist, which Demucs discards, rather than DC's imaginary part.
                    output[imaginaryPlane + position] = bin == 0 ? 0 : imaginary[bin] * scale
                }
            }
        }
    }

    func inverse(
        _ spectrum: UnsafePointer<Float>, layout: StemSpectralLayout,
        left: UnsafeMutableBufferPointer<Float>, right: UnsafeMutableBufferPointer<Float>
    ) {
        let length = left.count
        guard length > 0 else { return }
        prepareEnvelope(length: length)
        let frames = Self.frameCount(for: length)
        var split = DSPSplitComplex(realp: real, imagp: imaginary)
        // vDSP's unnormalized inverse needs 1/sqrt(4096) for the orthonormal inverse STFT.
        let scale: Float = 1 / 64
        for channel in 0..<2 {
            let output = channel == 0 ? left : right
            output.baseAddress!.update(repeating: 0, count: length)
            let realPlane = channel * 2 * layout.channelStride
            let imaginaryPlane = realPlane + layout.channelStride
            for frame in 0..<frames {
                let column = frame * layout.frameStride
                for bin in 0..<Self.binCount {
                    let position = column + bin * layout.binStride
                    real[bin] = spectrum[realPlane + position]
                    imaginary[bin] = bin == 0 ? 0 : spectrum[imaginaryPlane + position]
                }
                vDSP_fft_zrip(setup, &split, 1, Self.log2Length, FFTDirection(FFT_INVERSE))
                let start = frame * Self.hopLength - Self.padding
                let lower = max(0, -start)
                let upper = min(Self.fftLength, length - start)
                for index in lower..<upper {
                    let value = index.isMultiple(of: 2) ? real[index / 2] : imaginary[index / 2]
                    output[start + index] += value * scale * window[index]
                }
            }
            for index in 0..<length { output[index] /= envelope[index] }
        }
    }

    private func prepareEnvelope(length: Int) {
        guard envelopeLength != length else { return }
        envelope = [Float](repeating: 0, count: length)
        let frames = Self.frameCount(for: length)
        let trim = Self.fftLength / 2 + Self.padding
        // Zero boundary frames contribute to the ISTFT divisor even though they contribute no signal.
        for frame in 0..<(frames + 4) {
            let start = frame * Self.hopLength - trim
            let lower = max(0, -start)
            let upper = min(Self.fftLength, length - start)
            guard lower < upper else { continue }
            for index in lower..<upper { envelope[start + index] += window[index] * window[index] }
        }
        envelopeLength = length
    }

    private struct ReflectionPadding {
        let length: Int
        let extraLeft: Int
        let augmentedLength: Int
        let reflectLeft: Int

        init(length: Int, frames: Int) {
            self.length = length
            let right = DemucsSpectrogram.padding + frames * DemucsSpectrogram.hopLength - length
            let extra = max(0, max(DemucsSpectrogram.padding, right) - length + 1)
            let extraRight = min(right, extra)
            extraLeft = extra - extraRight
            augmentedLength = length + extra
            reflectLeft = DemucsSpectrogram.padding - extraLeft
        }

        func sample(_ input: UnsafeBufferPointer<Float>, at position: Int) -> Float {
            var index = position - reflectLeft
            if index < 0 { index = -index }
            else if index >= augmentedLength { index = 2 * augmentedLength - 2 - index }
            index -= extraLeft
            return (0..<length).contains(index) ? input[index] : 0
        }
    }
}

struct StemSpectralLayout {
    let channelStride: Int
    let binStride: Int
    let frameStride: Int

    static func contiguous(frames: Int) -> Self {
        Self(channelStride: DemucsSpectrogram.binCount * frames, binStride: frames, frameStride: 1)
    }
}

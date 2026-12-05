import AVFAudio
import Foundation

struct ProgressiveConversion: Sendable {
    struct Result {
        let status: AVAudioConverterOutputStatus
        let error: NSError?
    }

    let convert: @Sendable (AVAudioConverter, AVAudioPCMBuffer, @escaping AVAudioConverterInputBlock) -> Result

    static let live = ProgressiveConversion { converter, output, input in
        var error: NSError?
        let status = converter.convert(to: output, error: &error, withInputFrom: input)
        return Result(status: status, error: error)
    }
}

// Confined to the stream's decoding queue, including each converter input callback.
final class ProgressiveConverterInputs {
    private var retained: [AVAudioCompressedBuffer] = []

    func withBuffers<Result>(_ convert: (_ retain: @escaping (AVAudioCompressedBuffer) -> Void) -> Result) -> Result {
        var supplied: [AVAudioCompressedBuffer] = []
        let result = convert { supplied.append($0) }
        // A converter can carry unused input into its next call. Keep that input through the call
        // that requests its replacement, and every buffer supplied while that call spans packets.
        withExtendedLifetime(retained) {}
        if !supplied.isEmpty { retained = supplied }
        return result
    }
}

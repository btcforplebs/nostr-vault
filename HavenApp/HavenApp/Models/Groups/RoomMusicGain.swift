import AVFoundation
import Foundation

/// How loud a room song goes into your microphone track (Logen 5d8a245f:
/// "room music is too loud"). The song is scaled by `roomMusicGain` before
/// LiveKit's SoundPlayer mixes it in; your voice is not touched. Web
/// (net/room-music.js) and Android (RoomMusic.kt) use the same value.
///
/// SoundPlayer has no volume and plays you and the room from the same
/// decoded buffer, so the scaled copy is what you hear on your own phone too.
enum RoomMusicGain {
    /// About −9 dB (20·log10 0.35 ≈ −9.1).
    static let roomMusicGain: Float = 0.35

    /// Multiplies every sample of a float buffer by `gain` in place.
    static func apply(_ gain: Float, to buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        let stride = buffer.stride
        let count = buffer.format.isInterleaved ? 1 : Int(buffer.format.channelCount)
        let span = buffer.format.isInterleaved ? frames * stride : frames
        for c in 0..<count {
            let p = channels[c]
            for i in 0..<span { p[i] *= gain }
        }
    }

    /// Decodes `source` and writes it scaled by `gain` to a new .caf beside
    /// it (float PCM, same rate and channels); nil when it can't be read or
    /// written. The caller owns both files.
    static func scaledCopy(of source: URL, gain: Float = roomMusicGain) -> URL? {
        guard let input = try? AVAudioFile(forReading: source),
              input.length > 0, input.length <= Int64(UInt32.max),
              let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat,
                                            frameCapacity: AVAudioFrameCount(input.length)),
              (try? input.read(into: buffer)) != nil else { return nil }
        apply(gain, to: buffer)
        let target = source.deletingPathExtension().appendingPathExtension("gain.caf")
        do {
            let output = try AVAudioFile(forWriting: target, settings: input.processingFormat.settings,
                                         commonFormat: input.processingFormat.commonFormat,
                                         interleaved: input.processingFormat.isInterleaved)
            try output.write(from: buffer)
        } catch {
            try? FileManager.default.removeItem(at: target)
            return nil
        }
        return target
    }
}

import AVFoundation
import XCTest
@testable import MediaLogic

final class RoomMusicGainTests: XCTestCase {
    func testGainIsAboutMinus9dB() {
        XCTAssertEqual(RoomMusicGain.roomMusicGain, 0.35)
        XCTAssertEqual(20 * log10(Double(RoomMusicGain.roomMusicGain)), -9.1, accuracy: 0.05)
    }

    func testApplyScalesEverySample() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        buffer.frameLength = 4
        for c in 0..<2 { for i in 0..<4 { buffer.floatChannelData![c][i] = Float(i + 1) * (c == 0 ? 0.2 : -0.2) } }
        RoomMusicGain.apply(0.35, to: buffer)
        for c in 0..<2 { for i in 0..<4 {
            XCTAssertEqual(buffer.floatChannelData![c][i], Float(i + 1) * (c == 0 ? 0.2 : -0.2) * 0.35, accuracy: 1e-6)
        } }
    }

    /// The real path: a song file in, a scaled .caf out, RMS down to 0.35x.
    func testScaledCopyLowersRMS() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("song.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let frames: AVAudioFrameCount = 44_100
        let tone = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        tone.frameLength = frames
        for c in 0..<2 { for i in 0..<Int(frames) {
            tone.floatChannelData![c][i] = 0.8 * sinf(2 * .pi * 440 * Float(i) / 44_100)
        } }
        do {
            let out = try AVAudioFile(forWriting: source, settings: format.settings)
            try out.write(from: tone)
        }
        let scaled = try XCTUnwrap(RoomMusicGain.scaledCopy(of: source))
        XCTAssertEqual(scaled.pathExtension, "caf")
        let before = try rms(source), after = try rms(scaled)
        XCTAssertEqual(before, 0.8 / sqrt(2), accuracy: 0.01)
        XCTAssertEqual(after / before, 0.35, accuracy: 0.005)
        XCTAssertEqual(try AVAudioFile(forReading: scaled).length, Int64(frames))
    }

    func testUnreadableFileGivesNil() throws {
        let bad = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp3")
        try Data("not audio".utf8).write(to: bad)
        defer { try? FileManager.default.removeItem(at: bad) }
        XCTAssertNil(RoomMusicGain.scaledCopy(of: bad))
    }

    private func rms(_ url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        var sum = 0.0, n = 0
        for c in 0..<Int(buffer.format.channelCount) { for i in 0..<Int(buffer.frameLength) {
            let v = Double(buffer.floatChannelData![c][i]); sum += v * v; n += 1
        } }
        return (sum / Double(n)).squareRoot()
    }
}

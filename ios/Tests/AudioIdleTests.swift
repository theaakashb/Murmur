import AVFoundation
import XCTest
@testable import Murmur

private final class LevelSink: @unchecked Sendable {
    var levels: [Float] = []
}

private func pcmBuffer(frames: Int, sampleRate: Double = 48_000, value: Float) -> AVAudioPCMBuffer {
    let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames))!
    buf.frameLength = AVAudioFrameCount(frames)
    let p = buf.floatChannelData![0]
    for i in 0..<frames { p[i] = value }
    return buf
}

private func mean(_ samples: [Float], _ range: Range<Int>) -> Float {
    let r = range.clamped(to: 0..<samples.count)
    guard !r.isEmpty else { return 0 }
    return samples[r].reduce(0, +) / Float(r.count)
}

/// Idle listening does no conversion or metering; a short raw pre-roll keeps the first syllables when capture starts.
final class AudioIdleTests: XCTestCase {
    private let inFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    private let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: MicCapture.sampleRate, channels: 1, interleaved: false)!

    private func tempFile() throws -> (URL, FileHandle) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pcm")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return (url, try FileHandle(forWritingTo: url))
    }

    func testIdleBuffersSkipConversionAndMeteringAndPreRollKeepsTheFirstSyllables() throws {
        let mic = MicCapture()
        let conv = try XCTUnwrap(AVAudioConverter(from: inFmt, to: outFmt))
        let sink = LevelSink()
        mic.onLevel = { sink.levels.append($0) }
        let (url, file) = try tempFile()

        // 1.024 s idle at 48 kHz, all at 0.25: nothing converted, no level callbacks, nothing written.
        for _ in 0..<12 { mic.process(pcmBuffer(frames: 4096, value: 0.25), conv, outFmt) }
        XCTAssertEqual(mic.conversionCount, 0, "idle buffers were converted")
        XCTAssertTrue(sink.levels.isEmpty, "idle buffers were metered and dispatched")
        XCTAssertEqual(try Data(contentsOf: url).count, 0, "idle audio was written to disk")

        // Capture starts; the next live buffer is 0.5. The ring holds the last 0.5 s of idle input (0.25).
        mic.beginCapture(file: file)
        mic.process(pcmBuffer(frames: 4096, value: 0.5), conv, outFmt)
        XCTAssertGreaterThan(mic.conversionCount, 0)
        XCTAssertFalse(sink.levels.isEmpty, "capturing did not meter")
        XCTAssertGreaterThan(sink.levels.last ?? 0, 0.5, "level for a loud buffer")

        let (samples, failed) = mic.endCapture()
        XCTAssertFalse(failed)
        // 0.5 s pre-roll (8000 frames at 16 kHz) plus the live 4096-frame buffer (~1365 frames), with converter slack.
        XCTAssertGreaterThan(samples.count, 8_500)
        XCTAssertLessThan(samples.count, 10_500)
        XCTAssertEqual(mean(samples, 0..<2_000), 0.25, accuracy: 0.08, "pre-roll did not keep the audio from before the tap")
        XCTAssertEqual(mean(samples, (samples.count - 800)..<samples.count), 0.5, accuracy: 0.1, "live audio missing after the pre-roll")

        let written = try Data(contentsOf: url)
        XCTAssertEqual(written.count, samples.count * MemoryLayout<Float>.size)
        let roundTrip = written.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(roundTrip, samples)

        // After endCapture the tap is idle again: another buffer is neither converted nor metered.
        let countAfterCapture = mic.conversionCount
        let levelsAfterCapture = sink.levels.count
        mic.process(pcmBuffer(frames: 4096, value: 0.3), conv, outFmt)
        XCTAssertEqual(mic.conversionCount, countAfterCapture, "conversion ran while idle after a dictation")
        XCTAssertEqual(sink.levels.count, levelsAfterCapture, "metering ran while idle after a dictation")
    }

    /// Idle buffers skip the converter, so without a reset at the seam the previous dictation's tail leaks into the next one.
    func testConverterIsResetAtThePreRollSeam() throws {
        let mic = MicCapture()
        let conv = try XCTUnwrap(AVAudioConverter(from: inFmt, to: outFmt))
        let (_, file) = try tempFile()
        mic.beginCapture(file: file)
        for _ in 0..<4 { mic.process(pcmBuffer(frames: 4096, value: 0.9), conv, outFmt) }
        _ = mic.endCapture()

        // Silence while idle, then a silent dictation: nothing loud may appear in it.
        for _ in 0..<12 { mic.process(pcmBuffer(frames: 4096, value: 0), conv, outFmt) }
        let (_, file2) = try tempFile()
        mic.beginCapture(file: file2)
        mic.process(pcmBuffer(frames: 4096, value: 0), conv, outFmt)
        let second = mic.endCapture().samples
        XCTAssertFalse(second.isEmpty)
        XCTAssertLessThan(second.map(abs).max() ?? 0, 0.01, "audio from the previous dictation leaked in at the pre-roll seam")
    }

    func testPreRollIsBoundedAndClearedByStop() throws {
        let mic = MicCapture()
        let conv = try XCTUnwrap(AVAudioConverter(from: inFmt, to: outFmt))
        let (_, file) = try tempFile()

        // Two seconds idle: the ring keeps at most the last 0.5 s, not the whole idle history.
        for _ in 0..<24 { mic.process(pcmBuffer(frames: 4096, value: 0.2), conv, outFmt) }
        mic.beginCapture(file: file)
        mic.process(pcmBuffer(frames: 4096, value: 0.4), conv, outFmt)
        let first = mic.endCapture().samples
        XCTAssertGreaterThan(first.count, 7_000)
        XCTAssertLessThan(first.count, 10_500, "pre-roll kept more than its bound")

        // A stop clears the ring: the next dictation starts with live audio only.
        for _ in 0..<6 { mic.process(pcmBuffer(frames: 4096, value: 0.2), conv, outFmt) }
        mic.stop()
        let (_, file2) = try tempFile()
        mic.beginCapture(file: file2)
        mic.process(pcmBuffer(frames: 4096, value: 0.4), conv, outFmt)
        let second = mic.endCapture().samples
        XCTAssertLessThan(second.count, 2_000, "audio from before stop() leaked into the next dictation")
        XCTAssertEqual(mean(second, 100..<min(second.count, 600)), 0.4, accuracy: 0.12)
    }
}

@MainActor
final class AudioSessionOptionsTests: XCTestCase {
    /// The iOS 27.3 SDK header says `allowBluetoothA2DP` keeps a paired A2DP device as an output route while recording
    /// through the built-in microphone: other apps' music stays on Bluetooth headphones while listening is on.
    func testMixOptionsKeepBluetoothA2DPOutputWithoutHFP() {
        XCTAssertTrue(LiveSessionAudio.mixOptions.contains(.mixWithOthers))
        XCTAssertTrue(LiveSessionAudio.mixOptions.contains(.defaultToSpeaker))
        XCTAssertTrue(LiveSessionAudio.mixOptions.contains(.allowBluetoothA2DP), "without A2DP, music on Bluetooth headphones moves to the speaker")
        XCTAssertFalse(LiveSessionAudio.mixOptions.contains(.allowBluetoothHFP), "HFP would move music onto the low-quality HFP routeHFP route")
    }
}

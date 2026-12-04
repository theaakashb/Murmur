import AVFoundation

enum SessionError: LocalizedError {
    case micDenied, noInput
    var errorDescription: String? {
        switch self {
        case .micDenied: return "Microphone access is off. Turn it on in Settings."
        case .noInput: return "No microphone input is available."
        }
    }
}

/// AVAudioEngine capture converted to 16 kHz mono Float. The engine runs for the whole session; samples are kept only while capturing.
final class MicCapture {
    static let sampleRate = 16_000.0
    static let maxSamples = 16_000 * 300   // 5 minutes per dictation

    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var samples: [Float] = []
    private var recording: FileHandle?
    private var writeFailure: Error?
    var onWriteFailure: (@Sendable () -> Void)?
    private var capturing = false
    private var observer: NSObjectProtocol?

    var onLevel: (@Sendable (Float) -> Void)?
    var onLimit: (@Sendable () -> Void)?
    var onConfigChange: (@Sendable () -> Void)?

    func start() throws {
        let input = engine.inputNode
        let inFmt = input.outputFormat(forBus: 0)
        guard inFmt.sampleRate > 0,
              let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.sampleRate, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: inFmt, to: outFmt) else { throw SessionError.noInput }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: inFmt) { [weak self] buf, _ in self?.handle(buf, conv, outFmt) }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in self?.onConfigChange?() }
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.lock(); capturing = false; try? recording?.close(); recording = nil; samples = []; lock.unlock()
    }

    func beginCapture(file: FileHandle) { lock.lock(); samples = []; writeFailure = nil; recording = file; capturing = true; lock.unlock() }
    func endCapture() -> (samples: [Float], writeFailed: Bool) {
        lock.lock(); defer { lock.unlock() }
        capturing = false
        try? recording?.close(); recording = nil
        let s = samples; samples = []
        return (s, writeFailure != nil)
    }

    private func handle(_ buf: AVAudioPCMBuffer, _ conv: AVAudioConverter, _ outFmt: AVAudioFormat) {
        let cap = AVAudioFrameCount(Double(buf.frameLength) * Self.sampleRate / buf.format.sampleRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: cap) else { return }
        var fed = false
        var err: NSError?
        let status = conv.convert(to: out, error: &err) { _, st in
            if fed { st.pointee = .noDataNow; return nil }
            fed = true; st.pointee = .haveData; return buf
        }
        guard status != .error, let ch = out.floatChannelData?[0], out.frameLength > 0 else { return }
        let p = UnsafeBufferPointer(start: ch, count: Int(out.frameLength))
        var sum: Float = 0
        for v in p { sum += v * v }
        let rms = (sum / Float(p.count)).squareRoot()
        let level = min(1, max(0, (20 * log10(max(rms, 1e-6)) + 55) / 45))

        lock.lock()
        var hitLimit = false
        var failed = false
        if capturing {
            do { try retainAndWrite(p, samples: &samples) { data in
                guard let recording else { throw CocoaError(.fileWriteUnknown) }
                try recording.write(contentsOf: data)
            } } catch { writeFailure = error; capturing = false; failed = true }
            if samples.count >= Self.maxSamples { capturing = false; hitLimit = true }
        }
        lock.unlock()
        onLevel?(level)
        if failed { onWriteFailure?() }
        if hitLimit { onLimit?() }
    }
}

/// Retain each converted buffer before attempting disk I/O so a failed write cannot lose it while the app stays alive.
func retainAndWrite(_ buffer: UnsafeBufferPointer<Float>, samples: inout [Float], write: (Data) throws -> Void) throws {
    samples.append(contentsOf: buffer)
    try write(Data(buffer: buffer))
}

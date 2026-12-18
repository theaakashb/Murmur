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

/// AVAudioEngine capture converted to 16 kHz mono Float. The engine runs for the whole session, but while idle the tap
/// only keeps a short raw pre-roll ring (no conversion, no metering, no callbacks). Samples are kept only while capturing.
final class MicCapture {
    static let sampleRate = 16_000.0
    static let maxSamples = 16_000 * 300   // 5 minutes per dictation
    /// Raw input kept while idle so the first syllables after a tap are converted and kept with the recording.
    static let preRollSeconds = 0.5

    /// Raw input frames in a circular buffer, copied as delivered and converted only when a dictation starts.
    private final class PreRoll {
        let format: AVAudioFormat
        let capacity: Int
        var channels: [[Float]]
        var write = 0
        var count = 0
        init(format: AVAudioFormat, capacity: Int, channelCount: Int) {
            self.format = format
            self.capacity = capacity
            self.channels = Array(repeating: [Float](repeating: 0, count: capacity), count: channelCount)
        }
    }

    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var samples: [Float] = []
    private var recording: FileHandle?
    private var writeFailure: Error?
    var onWriteFailure: (@Sendable () -> Void)?
    private var capturing = false
    private var pendingPreRoll = false
    private var seamPending = false   // the next captured buffer starts a dictation: clear the converter's old state first
    private var preRoll: PreRoll?
    private var inputFormat: AVAudioFormat?   // the format the installed tap's converter was built for
    private var installed = false
    private var observer: NSObjectProtocol?
    /// Buffers converted and metered. Internal so tests can prove idle buffers skip conversion and metering.
    private(set) var conversionCount = 0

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
        lock.lock(); preRoll = nil; pendingPreRoll = false; inputFormat = inFmt; lock.unlock()
        input.installTap(onBus: 0, bufferSize: 4096, format: inFmt) { [weak self] buf, _ in self?.process(buf, conv, outFmt) }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in self?.onConfigChange?() }
        }
        installed = true
        engine.prepare()
        try engine.start()
    }

    /// Stops the engine without discarding a recording in progress (another app took the microphone).
    func suspend() {
        stopEngine()
        lock.lock(); preRoll = nil; pendingPreRoll = false; lock.unlock()
    }

    func stop() {
        stopEngine()
        lock.lock()
        capturing = false; pendingPreRoll = false; inputFormat = nil
        try? recording?.close(); recording = nil
        samples = []; preRoll = nil
        lock.unlock()
    }

    private func stopEngine() {
        guard installed else { return }
        installed = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    func beginCapture(file: FileHandle) {
        lock.lock()
        samples = []; writeFailure = nil; recording = file; capturing = true
        pendingPreRoll = (preRoll?.count ?? 0) > 0
        seamPending = true
        lock.unlock()
    }

    func endCapture() -> (samples: [Float], writeFailed: Bool) {
        lock.lock(); defer { lock.unlock() }
        capturing = false
        pendingPreRoll = false
        try? recording?.close(); recording = nil
        let s = samples; samples = []
        return (s, writeFailure != nil)
    }

    /// Tap callback. Idle: copy the raw buffer into the pre-roll ring and return — no conversion, metering or callbacks.
    /// Capturing: convert the pre-roll ring once, then convert and meter every live buffer.
    func process(_ buf: AVAudioPCMBuffer, _ conv: AVAudioConverter, _ outFmt: AVAudioFormat) {
        lock.lock()
        guard capturing else {
            retainPreRollLocked(buf)
            lock.unlock()
            return
        }
        let expected = inputFormat
        var flush: (format: AVAudioFormat, channels: [[Float]])?
        if pendingPreRoll {
            flush = takePreRollLocked()
            pendingPreRoll = false
        }
        let seam = seamPending
        seamPending = false
        lock.unlock()

        // Idle buffers skip the converter, so its filter still holds the tail of the previous dictation.
        if seam { conv.reset() }

        // A buffer left over from before a route change can arrive after the tap was rebuilt with a new converter:
        // converting a mismatched format is not safe, so drop it rather than feed the new converter.
        if let flush, expected == nil || flush.format == expected {
            convertAndKeep(format: flush.format, channels: flush.channels, conv, outFmt)
        }
        if expected == nil || buf.format == expected {
            convertAndKeep(buf, conv, outFmt)
        }
    }

    /// Keeps the newest `preRollSeconds` of raw input in place: no allocation after the first buffer, only a copy.
    private func retainPreRollLocked(_ buf: AVAudioPCMBuffer) {
        let fmt = buf.format
        guard fmt.commonFormat == .pcmFormatFloat32, let src = buf.floatChannelData else { return }
        let frames = Int(buf.frameLength)
        let channelCount = Int(fmt.channelCount)
        guard frames > 0, channelCount > 0, fmt.sampleRate > 0 else { return }
        let capacity = max(1, Int(fmt.sampleRate * Self.preRollSeconds))
        let store: PreRoll
        if let existing = preRoll, existing.format == fmt, existing.capacity == capacity, existing.channels.count == channelCount {
            store = existing
        } else {
            store = PreRoll(format: fmt, capacity: capacity, channelCount: channelCount)
            preRoll = store
        }
        let toCopy = min(frames, capacity)
        let startIn = frames - toCopy   // a buffer longer than the ring keeps only its newest frames
        let first = min(toCopy, capacity - store.write)
        for c in 0..<channelCount {
            let source = src[c].advanced(by: startIn)
            store.channels[c].withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.advanced(by: store.write).update(from: source, count: first)
                if toCopy > first { dst.baseAddress!.update(from: source.advanced(by: first), count: toCopy - first) }
            }
        }
        store.write = (store.write + toCopy) % capacity
        store.count = min(capacity, store.count + toCopy)
    }

    /// Copies the ring out in chronological order and empties it; the storage stays for the next idle period.
    private func takePreRollLocked() -> (format: AVAudioFormat, channels: [[Float]])? {
        guard let store = preRoll, store.count > 0 else { return nil }
        let start = (store.write - store.count + store.capacity) % store.capacity
        let first = min(store.count, store.capacity - start)
        var channels: [[Float]] = []
        channels.reserveCapacity(store.channels.count)
        for c in 0..<store.channels.count {
            var out = [Float](repeating: 0, count: store.count)
            let source = store.channels[c]
            out.replaceSubrange(0..<first, with: source[start..<(start + first)])
            if store.count > first { out.replaceSubrange(first..<store.count, with: source[0..<(store.count - first)]) }
            channels.append(out)
        }
        store.write = 0; store.count = 0
        return (store.format, channels)
    }

    private func convertAndKeep(format: AVAudioFormat, channels: [[Float]], _ conv: AVAudioConverter, _ outFmt: AVAudioFormat) {
        let frames = channels.first?.count ?? 0
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)), let dst = buf.floatChannelData else { return }
        for (c, samples) in channels.enumerated() where c < Int(format.channelCount) {
            samples.withUnsafeBufferPointer { src in
                if let base = src.baseAddress { dst[c].update(from: base, count: samples.count) }
            }
        }
        buf.frameLength = AVAudioFrameCount(frames)
        convertAndKeep(buf, conv, outFmt)
    }

    private func convertAndKeep(_ buf: AVAudioPCMBuffer, _ conv: AVAudioConverter, _ outFmt: AVAudioFormat) {
        let cap = AVAudioFrameCount(Double(buf.frameLength) * Self.sampleRate / buf.format.sampleRate) + 64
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
        conversionCount += 1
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

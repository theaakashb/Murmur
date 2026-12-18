import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Deterministic checks for Routes.swift with mock providers and transports: no network, no real
// keys, no AppKit. See app/README.md for the compile command.

private var failures = 0
private var passes = 0
private func check(_ condition: @autoclosure () throws -> Bool, _ label: String, line: Int = #line) rethrows {
    if try condition() { passes += 1 } else { failures += 1; print("FAIL [line \(line)]: \(label)") }
}
private func checkA(_ condition: @autoclosure () async -> Bool, _ label: String, line: Int = #line) async {
    let value = await condition(); check(value, label, line: line)
}

private let secret = "test-key"
private let testKey = APIKey(secret)!

/// A server that refuses every connection.
private struct RefusingTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> HTTPResult { throw URLError(.cannotConnectToHost) }
}

/// Counts requests and answers each with a fixed result. Never touches the network.
private final class MockTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    let result: HTTPResult
    private var _lastBody: Data?
    init(_ result: HTTPResult) { self.result = result }
    var count: Int { lock.lock(); defer { lock.unlock() }; return _count }
    var lastBody: String { lock.lock(); defer { lock.unlock() }; return String(decoding: _lastBody ?? Data(), as: UTF8.self) }
    func send(_ request: URLRequest) async throws -> HTTPResult { lock.withLock { _count += 1; _lastBody = request.httpBody }; return result }
}

/// A transcriber stub with no network, for checking retry, fallback and error mapping.
private final class SpyTranscriber: TranscriptionProvider, @unchecked Sendable {
    let id: ProviderID
    private let lock = NSLock()
    private var _calls = 0
    let response: Result<String, ProviderError>
    let delaySeconds: Double
    init(_ response: Result<String, ProviderError>, id: ProviderID = .customAPI, delaySeconds: Double = 0) {
        self.id = id; self.response = response; self.delaySeconds = delaySeconds
    }
    var calls: Int { lock.lock(); defer { lock.unlock() }; return _calls }
    private func bump() { lock.lock(); _calls += 1; lock.unlock() }
    var disclosure: DataDisclosure {
        DataDisclosure(provider: id, stage: .transcription, destinationHost: "example.invalid", leavesDevice: ["the recorded audio"], staysOnDevice: ["history"], retentionNote: "test")
    }
    func transcribe(_ audio: AudioPayload) async throws -> String {
        bump()
        if delaySeconds > 0 { try await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000)) }
        return try response.get()
    }
    func validate() async throws {}
}

private final class MockCleaner: CleanupProvider, @unchecked Sendable {
    let id = ProviderID.customAPI
    let response: Result<String, ProviderError>
    init(_ response: Result<String, ProviderError>) { self.response = response }
    var disclosure: DataDisclosure {
        DataDisclosure(provider: id, stage: .cleanup, destinationHost: "example.invalid", leavesDevice: ["the transcript text"], staysOnDevice: ["audio"], retentionNote: "test")
    }
    func cleanup(_ messages: CleanupMessages) async throws -> String { try response.get() }
    func validate() async throws {}
}

private func tone(seconds: Double, amplitude: Float, rate: Int = 48_000) -> [Float] {
    (0..<Int(seconds * Double(rate))).map { amplitude * Float(sin(Double($0) * 2 * Double.pi * 220 / Double(rate))) }
}

private func noise(seconds: Double, amplitude: Float, rate: Int = 48_000) -> [Float] {
    (0..<Int(seconds * Double(rate))).map { _ in Float.random(in: -amplitude...amplitude) }
}

/// A verbose_json body with `no_speech_prob` 0, as Groq returns it.
private func verboseJSON(_ segments: [(text: String, start: Double, end: Double, logprob: Double)]) -> String {
    let items: [[String: Any]] = segments.map { ["text": $0.text, "start": $0.start, "end": $0.end, "avg_logprob": $0.logprob, "no_speech_prob": 0] }
    return String(decoding: try! JSONSerialization.data(withJSONObject: ["text": segments.map(\.text).joined(), "segments": items]), as: UTF8.self)
}

/// Runs the real verbose_json parser on the audio levels the route computes. No network.
private final class VerboseJSONStub: TranscriptionProvider, @unchecked Sendable {
    let id = ProviderID.customAPI
    let json: String
    init(_ json: String) { self.json = json }
    var disclosure: DataDisclosure {
        DataDisclosure(provider: id, stage: .transcription, destinationHost: "example.invalid", leavesDevice: ["the recorded audio"], staysOnDevice: ["history"], retentionNote: "test")
    }
    func transcribe(_ audio: AudioPayload) async throws -> String { try await transcribeDetailed(audio).text }
    func transcribeDetailed(_ audio: AudioPayload) async throws -> TranscriptionResult {
        try OpenAITranscriptionFormat.parseDetailed(provider: .customAPI, result: HTTPResult(status: 200, body: Data(json.utf8)), levels: audio.levels)
    }
    func validate() async throws {}
}

/// A float32 stereo WAVE_FORMAT_EXTENSIBLE file, the shape AVAudioFile may write.
private func floatStereoWAV(_ left: [Float], _ right: [Float], rate: Int) -> Data {
    var b = [UInt8]()
    func p32(_ v: Int) { for s in stride(from: 0, to: 32, by: 8) { b.append(UInt8((v >> s) & 0xFF)) } }
    func p16(_ v: Int) { b.append(UInt8(v & 0xFF)); b.append(UInt8((v >> 8) & 0xFF)) }
    let bytes = left.count * 8
    b += Array("RIFF".utf8); p32(4 + 8 + 40 + 8 + 4 + 8 + bytes); b += Array("WAVE".utf8)
    b += Array("fmt ".utf8); p32(40); p16(0xFFFE); p16(2); p32(rate); p32(rate * 8); p16(8); p16(32)
    p16(22); p16(32); p32(3); p16(3); b += [0, 0, 0, 0, 0x10, 0, 0x80, 0, 0, 0xAA, 0, 0x38, 0x9B, 0x71]
    b += Array("FLLR".utf8); p32(4); b += [0, 0, 0, 0]
    b += Array("data".utf8); p32(bytes)
    for i in left.indices {
        for v in [left[i], right[i]] { let u = v.bitPattern; for s in stride(from: 0, to: 32, by: 8) { b.append(UInt8((u >> UInt32(s)) & 0xFF)) } }
    }
    return Data(b)
}

@main struct RouteChecks {
    static func main() async throws {
        let suite = "murmur-routes-check-\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { print("FAIL: no defaults suite"); exit(1) }
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-routes-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }

        factoryChecks()
        planChecks()
        disclosureChecks()
        settingsChecks(defaults)
        audioChecks()
        await languageSelectionChecks()
        await transcriptionChecks()
        await phantomTextChecks()
        try await dictionaryTranscriptionChecks(root.appendingPathComponent("transcription"), defaults)
        await keyChecks()
        try await lexiconChecks(root.appendingPathComponent("lexicon"), defaults)
        try await cleanupChecks(root.appendingPathComponent("cleanup"), defaults)
        await cancelChecks()
        endpointChecks()
        shapeChecks()

        let stored = defaults.dictionaryRepresentation().values.map { "\($0)" }.joined()
        check(!stored.contains(secret), "no key in UserDefaults")
        check(Set([Prefs.transcriptionRoute.key, Prefs.cleanupChoice.key, Prefs.customAPIBaseURL.key, Prefs.customTranscriptionAPIBaseURL.key, Prefs.liveWordsOnCustom.key, "meetingTranscription", "meetingNotesRoute"])
                == DataBackup.destinationSettings, "every destination setting stays on this Mac when restoring")
        print("\(passes) checks passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    // MARK: Factory

    static func factoryChecks() {
        let speechURL = "https://speech.example/v1"
        check(makeTranscriptionProvider(key: testKey, apiBaseURL: speechURL, model: "m") is OpenAICompatibleTranscriptionProvider && makeTranscriptionProvider(key: nil, apiBaseURL: speechURL, model: "m") != nil, "custom transcription factory; its key is optional")
        check(makeTranscriptionProvider(key: testKey, apiBaseURL: "ftp://x", model: "m") == nil && makeTranscriptionProvider(key: testKey, apiBaseURL: speechURL, model: " ") == nil, "custom transcription rejects a bad URL or a missing model")
        let unset = RouteSettings()
        check(unset.customAPIBaseURL.isEmpty && unset.customTranscriptionAPIBaseURL.isEmpty && unset.customAPIModel.isEmpty && unset.customTranscriptionModel.isEmpty, "a custom provider has no default address or model")
        check(RoutePlan.make({ var s = unset; s.transcription = .custom; s.cleanup = .customAPI; return s }(), cleanupSendsText: true) { _ in testKey }.stages.isEmpty, "an unconfigured custom provider has no destination")
        check(makeCleanupProvider(.customAPI, key: nil, apiBaseURL: "http://localhost:11434", model: "llama3.2") is OpenAICompatibleCleanupProvider, "local custom API needs no key")
        check(makeCleanupProvider(.customAPI, key: nil, apiBaseURL: "http://localhost:11434", model: " ") == nil, "custom API needs a model")
        check((makeCleanupProvider(.customAPI, key: nil, apiBaseURL: "http://localhost:11434", model: "m", reasoningEffort: " low ") as? OpenAICompatibleCleanupProvider)?.reasoningEffort == "low"
              && (makeCleanupProvider(.customAPI, key: nil, apiBaseURL: "http://localhost:11434", model: "m", reasoningEffort: " ") as? OpenAICompatibleCleanupProvider)?.reasoningEffort == nil
              && RouteSettings().customAPIReasoningEffort == "low", "reasoning effort defaults to low, is trimmed, and empty sends none")
        check(makeCleanupProvider(.customAPI, key: testKey, apiBaseURL: "ftp://x", model: "m") == nil, "custom API rejects a bad URL")
        check(makeCleanupProvider(.customAPI, key: nil, apiBaseURL: "https://api.example.com/v1", model: "m") is OpenAICompatibleCleanupProvider, "custom API key is optional")
        check(CleanupChoice.allCases == [.localModel, .customAPI] && CleanupChoice(rawValue: "local-rules") == nil, "cleanup runs on the Local model or a Custom Provider; Local rules is gone (Tidy covers it) and Apple Intelligence is meeting notes only")
        do { // AI engine: availability and defaults
            var r = RouteSettings()
            check(AIEngine.customProvider.unavailableReason(routes: r) != nil && AIEngine.customProvider.provider(routes: r, key: { _ in testKey }) == nil, "Custom engine needs a configured provider; an unavailable engine builds no provider")
            r.customAPIBaseURL = "https://api.example.com/v1"; r.customAPIModel = "m"
            check(AIEngine.customProvider.unavailableReason(routes: r) == nil && AIEngine.customProvider.provider(routes: r, key: { _ in nil }) is OpenAICompatibleCleanupProvider, "Custom engine builds the existing provider")
            let apple = AIEngine.derive(cleanup: .localModel)
            check(AIEngine.derive(cleanup: .customAPI) == .customProvider, "the custom route keeps its own engine")
            check(apple == nil || apple == .appleIntelligence, "the local route uses Apple Intelligence only where available")
        }
        check(CleanupChoice.localModel.providerID == .localModel && CleanupChoice.localModel.providerID != CleanupChoice.customAPI.providerID && CleanupChoice.localModel.credentialID == .localModel, "local model is its own provider with no key")
        check(makeCleanupProvider(.localModel, key: nil, apiBaseURL: "https://api.example.com/v1", model: "m") is LocalModelCleanupProvider, "local model factory ignores custom provider settings")
        let localPlan = RoutePlan.make({ var s = RouteSettings(); s.cleanup = .localModel; return s }(), cleanupSendsText: true, key: { _ in nil })
        check(localPlan.refusal == nil && localPlan.stages.isEmpty && localPlan.cleaner?.id == .localModel, "local model needs no key and discloses nothing leaving this Mac")
        check(localPlan.cleaner?.disclosure.summary.contains("nothing leaves this Mac") == true, "local model disclosure says it stays on this Mac")
        check(CleanupChoice.allCases.allSatisfy { $0.processingRoute == .custom }, "processing route mapping: every choice has a provider")
        check(TranscriptionRoute(rawValue: "cloud") == .custom && CleanupRoute(rawValue: "cloud") == .custom && TranscriptionRoute.custom.rawValue == "cloud", "a stored cloud route value still loads as the Custom Provider")
    }

    // MARK: Plans, no fallback

    static func planChecks() {
        let none: (ProviderID) -> APIKey? = { _ in nil }
        let all: (ProviderID) -> APIKey? = { _ in testKey }

        let local = RoutePlan.make(RouteSettings(), cleanupSendsText: true, key: all)
        check(local.usesLocalModel && local.cleaner?.id == .localModel && local.stages.isEmpty && local.refusal == nil, "defaults are this Mac's speech model and Local model, with no disclosure")

        var cloud = RouteSettings(); cloud.transcription = .custom
        let unconfigured = RoutePlan.make(cloud, cleanupSendsText: true, key: all)
        check(unconfigured.transcriber == nil && !unconfigured.usesLocalModel, "no fallback: an unconfigured cloud route never uses the local model")
        check(unconfigured.refusal == ProviderError.invalidConfiguration(.customAPI).userMessage, "unconfigured cloud route refuses")
        cloud.customTranscriptionAPIBaseURL = "https://speech.example/v1"; cloud.customTranscriptionModel = "speech-model"
        let configured = RoutePlan.make(cloud, cleanupSendsText: true, key: none)
        let summary = configured.stages.first?.summary ?? ""
        check(configured.transcriber != nil && configured.refusal == nil && summary.contains("audio") && summary.contains("speech.example"), "the disclosure names the audio and the host before a key is saved")

        var separate = RouteSettings()
        separate.transcription = .custom; separate.customTranscriptionModel = "speech-model"
        separate.customTranscriptionAPIBaseURL = "https://speech.example/v1"
        separate.customAPIBaseURL = "https://cleanup.example/v1"
        separate.cleanup = .customAPI; separate.customAPIModel = "cleanup-model"
        let speechKey = APIKey("speech-key")!, cleanupKey = APIKey("cleanup-key")!
        let independent = RoutePlan.make(separate, cleanupSendsText: true) { id in
            id == .customTranscription ? speechKey : id == .customCleanup ? cleanupKey : nil
        }
        let speechProvider = independent.transcriber as? OpenAICompatibleTranscriptionProvider
        let cleanupProvider = independent.cleaner as? OpenAICompatibleCleanupProvider
        check(speechProvider?.server.apiKey == speechKey && cleanupProvider?.server.apiKey == cleanupKey &&
              independent.stages.map(\.destinationHost).contains("speech.example") &&
              independent.stages.map(\.destinationHost).contains("cleanup.example"),
              "custom transcription and cleanup use independent endpoints and credentials")

        var loopback = RouteSettings(); loopback.cleanup = .customAPI; loopback.customAPIBaseURL = "http://localhost:11434"; loopback.customAPIModel = "llama3.2"
        let onMac = RoutePlan.make(loopback, cleanupSendsText: true, key: none)
        check(onMac.cleaner != nil && onMac.stages.isEmpty && onMac.refusal == nil, "loopback server needs no disclosure")
        loopback.customAPIBaseURL = "http://192.168.1.20:11434"
        let lan = RoutePlan.make(loopback, cleanupSendsText: true, key: all)
        check(lan.stages.count == 1 && lan.stages[0].warning != nil, "LAN server is disclosed with a plain-http warning")
        let publicNoKey = RoutePlan.make(loopback, cleanupSendsText: true, key: none)
        check(publicNoKey.cleaner != nil && publicNoKey.refusal == nil && publicNoKey.stages.count == 1, "public custom API may omit a key")
        loopback.customAPIModel = ""
        check(RoutePlan.make(loopback, cleanupSendsText: true, key: all).refusal == ProviderError.invalidConfiguration(.customAPI).userMessage, "custom API without a model refuses")

        var cloudCleanup = RouteSettings(); cloudCleanup.cleanup = .customAPI; cloudCleanup.customAPIModel = ""
        let off = RoutePlan.make(cloudCleanup, cleanupSendsText: false, key: none)
        check(off.cleaner == nil && off.refusal == nil && off.stages.isEmpty, "cleanup with every option off sends nothing and needs no setup")
        let missing = RoutePlan.make(cloudCleanup, cleanupSendsText: true, key: none)
        check(missing.refusal != nil && missing.cleaner == nil, "cloud cleanup that is not set up refuses instead of using local rules")
    }

    // MARK: Inline disclosure

    static func disclosureChecks() {
        let all: (ProviderID) -> APIKey? = { _ in testKey }
        var settings = RouteSettings(); settings.transcription = .custom
        settings.customTranscriptionAPIBaseURL = "https://speech.example/v1"; settings.customTranscriptionModel = "speech-model"
        let first = RoutePlan.make(settings, cleanupSendsText: true, key: all)
        check(first.stages.count == 1 && first.stages[0].stage == .transcription &&
              first.stages[0].summary.contains("audio"), "cloud transcription shows its disclosure in Settings")

        settings.cleanup = .customAPI; settings.customAPIModel = "m"; settings.customAPIBaseURL = "https://cleanup.example/v1"
        let both = RoutePlan.make(settings, cleanupSendsText: true, key: all)
        check(both.stages.map(\.stage) == [.transcription, .cleanup], "transcription and cleanup disclosures stay visible inline")

        settings.customTranscriptionAPIBaseURL = "http://10.0.0.5:8080"
        settings.customAPIBaseURL = "http://10.0.0.7:8080"
        let endpoint = RoutePlan.make(settings, cleanupSendsText: true, key: all)
        check(Set(endpoint.stages.map(\.destinationHost)) == ["10.0.0.5", "10.0.0.7"],
              "separate custom destinations are disclosed without a confirmation alert")
        settings.customTranscriptionAPIBaseURL = "http://10.0.0.6:8080"
        check(RoutePlan.make(settings, cleanupSendsText: true, key: all).stages.map(\.destinationHost).contains("10.0.0.6"),
              "custom destination changes update the inline disclosure")
    }

    static func settingsChecks(_ defaults: UserDefaults) {
        check(RouteSettings.load(from: defaults) == RouteSettings() && defaults[Prefs.cleanupTidy], "missing settings load as local defaults, on Tidy (no stored route was Local rules)")
        defaults[Prefs.cleanupTidy] = false
        var settings = RouteSettings(); settings.transcription = .custom
        settings.cleanup = .customAPI; settings.customAPIBaseURL = "https://api.example.com/v1"; settings.customAPIModel = "qwen"
        settings.save(to: defaults)
        check(RouteSettings.load(from: defaults) == settings, "route settings round-trip")
        check(defaults[Prefs.cleanupTidy] == false, "a stored Custom Provider route keeps its style")
        defaults.set("gemini", forKey: Prefs.cleanupChoice.key)
        check(RouteSettings.load(from: defaults).cleanup == .localModel, "a stored choice that no longer exists loads as the Local model")
        defaults.set("removed-route", forKey: Prefs.transcriptionRoute.key); defaults.set("removed-route", forKey: Prefs.cleanupChoice.key)
        check({ let s = RouteSettings.load(from: defaults); return s.transcription == .local && s.cleanup == .localModel }(), "a stored route that no longer exists loads as the local defaults")
        check(defaults[Prefs.cleanupTidy] == false, "an unknown route is not a Local rules route")
        // The removed Local rules route (and no stored route: it was the default) opens as Tidy on the Local model, once.
        for stored in ["local-rules", nil] as [String?] {
            let suite = "murmur-check-local-rules-\(UUID())", old = UserDefaults(suiteName: suite)!
            defer { old.removePersistentDomain(forName: suite) }
            old.set(stored, forKey: Prefs.cleanupChoice.key); old.set(true, forKey: Prefs.cleanupPolish.key)
            let loaded = RouteSettings.load(from: old)
            check(loaded.cleanup == .localModel && old.string(forKey: Prefs.cleanupChoice.key) == "local-model" && old[Prefs.cleanupTidy], "a \(stored ?? "missing") route becomes Tidy on the Local model")
            check(ProcessingSettings.load(from: old).options == CleanupOptions(punctuation: true, spoken: true, tidy: true), "processing loads the migrated Tidy")
            old[Prefs.cleanupTidy] = false
            check(RouteSettings.load(from: old).cleanup == .localModel && !old[Prefs.cleanupTidy], "the migration runs once: a style chosen later stays")
        }
    }

    // MARK: Audio

    static func audioChecks() {
        let samples = tone(seconds: 1, amplitude: 0.5)
        let pcm = WAVAudio.encodePCM16(samples, sampleRate: 48_000)
        let decoded = WAVAudio.decode(pcm)
        check(decoded?.sampleRate == 48_000 && decoded?.samples.count == 48_000, "PCM16 round trip")
        let prepared = UploadAudio.prepare(pcm)
        check(prepared.payload.data.count == 44 + 16_000 * 2 && prepared.payload.mimeType == "audio/wav", "downsampled to 16 kHz mono PCM16")
        check(abs((prepared.peak ?? 0) - 0.5) < 0.01 && abs((prepared.duration ?? 0) - 1) < 0.001, "peak and duration")
        check(prepared.payload.levels?.count == 10 && prepared.payload.levels!.allSatisfy { abs($0 - 0.5) < 0.01 }, "one peak per 100 ms of the audio sent")
        let stereo = floatStereoWAV(tone(seconds: 0.5, amplitude: 0.8, rate: 44_100), [Float](repeating: 0, count: 22_050), rate: 44_100)
        let floatDecoded = WAVAudio.decode(stereo)
        check(floatDecoded?.samples.count == 22_050 && abs((floatDecoded?.samples.map { abs($0) }.max() ?? 0) - 0.4) < 0.01, "float32 extensible stereo is averaged to mono")
        check(WAVAudio.decode(Data("not a wav".utf8)) == nil, "non-WAV is not decoded")
        let raw = UploadAudio.prepare(Data("not a wav".utf8))
        check(raw.peak == nil && raw.payload.data == Data("not a wav".utf8), "unparsable audio is sent unchanged with no peak")
        check(WAVAudio.downsample([1, 2, 3], from: 8_000, to: 16_000) == [1, 2, 3], "never upsamples")
        let tail = UploadAudio.prepare(WAVAudio.encodePCM16(tone(seconds: 1, amplitude: 0.5) + [Float](repeating: 0.001, count: 96_000), sampleRate: 48_000))
        check(tail.payload.data.count == 44 + 24_000 * 2 && abs((tail.duration ?? 0) - 3) < 0.001, "silent tail trimmed to a 0.5 s pad; duration is the recording's")
        check(UploadAudio.trimTrailingSilence([0.001, 0, 0.002], sampleRate: 16_000) == [0.001, 0, 0.002], "all-silent clip left for the pre-check")
        var click = [Float](repeating: 0.002, count: 48_000); click[20_000] = 0.5
        check(AudioFormat.shouldSkipForSilence(peakLevel: UploadAudio.prepare(WAVAudio.encodePCM16(click, sampleRate: 48_000)).peak ?? 1), "a lone click does not make a silent clip count as speech")
        let word = [Float](repeating: 0.002, count: 24_000) + tone(seconds: 0.2, amplitude: 0.3) + [Float](repeating: 0.002, count: 24_000)
        check(!AudioFormat.shouldSkipForSilence(peakLevel: UploadAudio.prepare(WAVAudio.encodePCM16(word, sampleRate: 48_000)).peak ?? 0), "a 0.2 s word is speech")
    }

    static func languageSelectionChecks() async {
        check(DictationLanguages.english.localModel == .parakeetEnglish, "English setup uses the existing model")
        check(DictationLanguages(codes: ["en", "es", "fr"])?.localModel == .parakeetTDT, "TDT covers the complete selection")
        let locale = Locale(identifier: "en_US")
        check(DictationLanguages.matching("  HINDI ", locale: locale) == ["hi"], "search ignores case and surrounding whitespace")
        check(DictationLanguages.matching("العربية", locale: locale).contains("ar"), "search matches Arabic's native name")
        check(DictationLanguages.matching("espanol", locale: locale).contains("es"), "search matches Spanish without an accent")
        let broader = DictationLanguages(codes: ["en", "hi", "ar"])!
        check(broader.localModel == .whisperTurbo, "Hindi and Arabic select Whisper")
        let mixed = DictationLanguages(codes: ["mt", "hi"])!
        check(mixed.localModel == .whisperTurbo, "Whisper also covers Maltese in a broader selection")
        check(DictationLanguages(codes: []) == nil && DictationLanguages(codes: ["invalid"]) == nil, "invalid selections are rejected")

        let audio = WAVAudio.encodePCM16(tone(seconds: 1, amplitude: 0.3), sampleRate: 16_000)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try audio.write(to: url)
            var provider = try! OpenAICompatibleTranscriptionProvider(baseURL: "https://stt.example.test", model: "whisper-1", apiKey: testKey)
            let transport = MockTransport(HTTPResult(status: 200, body: Data(#"{"text":"नमस्ते، مرحبًا"}"#.utf8)))
            provider.transport = transport
            let english = await ProviderTranscription.runDetailed(provider: provider, audioData: audio)
            check(english.outcome == .transcript("नमस्ते، مرحبًا") && transport.lastBody.contains("name=\"language\"\r\n\r\nen\r\n"), "the default request still sends English")
            let multilingual = await ProviderTranscription.runDetailed(provider: provider, audioFile: url, languages: broader)
            check(multilingual.outcome == .transcript("नमस्ते، مرحبًا"), "multilingual Unicode survives the file route")
            check(!transport.lastBody.contains("name=\"language\"") && !transport.lastBody.contains("name=\"prompt\""), "multilingual multipart omits language and prompt")
            check(UploadAudio.prepare(Data([0]), language: broader.uploadLanguage).payload.language == nil, "passthrough audio preserves automatic language detection")
        } catch {
            check(false, "could not write speech fixture")
        }
    }

    // MARK: Cloud transcription

    static func transcriptionChecks() async {
        let speech = WAVAudio.encodePCM16(tone(seconds: 1, amplitude: 0.3), sampleRate: 48_000)
        let silence = WAVAudio.encodePCM16([Float](repeating: 0.001, count: 48_000), sampleRate: 48_000)

        // Silence skip: the transcriber is never called for silence.
        var custom = try! OpenAICompatibleTranscriptionProvider(baseURL: "https://stt.example.test", model: "whisper-large-v3-turbo", apiKey: testKey)
        let whisperQuiet = MockTransport(HTTPResult(status: 200, body: Data(#"{"text":"Thank you."}"#.utf8)))
        custom.transport = whisperQuiet
        await checkA(await ProviderTranscription.run(provider: custom, audioData: silence) == .noSpeech(skipped: true), "custom Whisper transcriber skips silence")
        check(whisperQuiet.count == 0, "skipped silence sends no Whisper request")
        let tap = WAVAudio.encodePCM16(tone(seconds: 0.1, amplitude: 0.5), sampleRate: 48_000)
        await checkA(await ProviderTranscription.run(provider: custom, audioData: tap) == .noSpeech(skipped: true), "an accidental tap is skipped")

        // A transcriber without a pre-check: silence is sent, and an empty result is "no speech".
        let whisper = SpyTranscriber(.success("  "))
        await checkA(await ProviderTranscription.run(provider: whisper, audioData: silence) == .noSpeech(skipped: false), "empty transcript is no speech")
        check(whisper.calls == 1, "no pre-check for a transcriber without one")
        await checkA(await ProviderTranscription.run(provider: SpyTranscriber(.success(" .")), audioData: silence) == .noSpeech(skipped: false), "punctuation-only transcript is no speech")
        await checkA(await ProviderTranscription.run(provider: SpyTranscriber(.success(" 42.")), audioData: silence) == .transcript(" 42."), "a spoken number is speech")

        // Provider text is preserved as returned, including names, lists and literal discussion of vocabulary.
        for spoken in ["Aakash.", "Aakash, spaceyboi, Open Router.", "Meet at three. Aakash.",
                       "Call Aakash, spaceyboi", "Vocabulary: Aakash, spaceyboi.",
                       "We adjusted the camera settings. Vocabulary is aakash, spaceyboi. Vocabulary is",
                       "Thanks, Aakash.", "Ask Aakash about it."] {
            let response = try! JSONSerialization.data(withJSONObject: ["text": spoken])
            let customSpeech = MockTransport(HTTPResult(status: 200, body: response))
            custom.transport = customSpeech
            await checkA(await ProviderTranscription.run(provider: custom, audioData: speech) == .transcript(spoken), "custom preserves spoken dictionary terms: \(spoken)")
            check(!customSpeech.lastBody.contains("name=\"prompt\"") && !customSpeech.lastBody.contains("spaceyboi"), "custom request has no dictionary prompt")
        }

        // Errors: one call, no retry, no other provider; audio kept for retry.
        let failing = SpyTranscriber(.failure(.authentication(.customAPI)))
        let bystander = SpyTranscriber(.success("should never run"))
        let failed = await ProviderTranscription.run(provider: failing, audioData: speech)
        check(failed == .failed(message: ProviderError.authentication(.customAPI).userMessage, keepAudio: true), "error maps to userMessage")
        check(failing.calls == 1 && bystander.calls == 0, "no retry and no fallback provider")
        check(ProviderTranscription.message(failed)?.hasSuffix("Audio is saved for retry for up to 24 hours.") == true, "preserve disposition keeps audio")
        let limited = await ProviderTranscription.run(provider: SpyTranscriber(.failure(.rateLimited(.customAPI, retryAfter: 30))), audioData: speech)
        check(limited == .failed(message: ProviderError.rateLimited(.customAPI, retryAfter: 30).userMessage, keepAudio: true), "rate limit keeps audio")
        await checkA(await ProviderTranscription.run(provider: SpyTranscriber(.failure(.cancelled)), audioData: speech) == .cancelled, "cancelled maps to cancelled")

        // Real request path with a 401 whose body echoes the key: the message has no key.
        let rejecting = MockTransport(HTTPResult(status: 401, body: Data("{\"error\":{\"message\":\"bad key \(secret)\",\"code\":401}}".utf8)))
        custom.transport = rejecting
        let rejected = await ProviderTranscription.run(provider: custom, audioData: speech)
        check(ProviderTranscription.message(rejected).map { !$0.contains(secret) && $0.contains(ProviderError.authentication(.customAPI).userMessage) } == true, "key never in transcription messages")
        await checkA(await ProviderTranscription.run(provider: whisper, audioFile: URL(fileURLWithPath: "/nonexistent/\(UUID()).wav")) == .failed(message: ProviderTranscription.unreadableAudio, keepAudio: true), "unreadable file keeps audio")
    }

    @MainActor static func dictionaryTranscriptionChecks(_ root: URL, _ defaults: UserDefaults) async throws {
        let p = try ProcessingCoordinator(directory: root, defaults: defaults)
        try p.dictionary.add(preferred: "Aakash", variants: ["Akash"])
        try p.dictionary.add(preferred: "spaceyboi", variants: ["spacey boy"], source: .learned)
        try p.dictionary.add(preferred: "Shelfmate", variants: [], source: .learned)
        var settings = p.settings
        settings.options = .allOff
        try p.update(settings)
        var provider = try OpenAICompatibleTranscriptionProvider(baseURL: "https://stt.example.test", model: "whisper-1", apiKey: testKey)
        let speech = WAVAudio.encodePCM16(tone(seconds: 1, amplitude: 0.3), sampleRate: 48_000)
        let raw = "Call Akash and spacey boy."
        let response = try JSONSerialization.data(withJSONObject: ["text": raw])
        let transport = MockTransport(HTTPResult(status: 200, body: response))
        provider.transport = transport
        let outcome = await ProviderTranscription.run(provider: provider, audioData: speech)
        guard case .transcript(let text) = outcome else { check(false, "custom transcript reaches dictionary"); return }
        check(text == raw, "raw provider text remains available for history")
        check((p.process(text)).outcome == .insert("Call Aakash and spaceyboi."), "manual and learned variants correct without ASR hints or cleanup")
        check(!transport.lastBody.contains("name=\"prompt\"") && !transport.lastBody.contains("Shelfmate"), "whole dictionary stays out of custom ASR")
        // OpenAI documents `keywords[]` for gpt-transcribe: only enabled preferred spellings go with the audio.
        let terms = p.dictionary.transcriptionTerms
        check(terms == ["Aakash", "spaceyboi", "Shelfmate"], "cloud vocabulary is the enabled preferred spellings")
        var openAI = try OpenAICompatibleTranscriptionProvider(baseURL: "https://api.openai.com", model: "gpt-transcribe", apiKey: testKey)
        let keyed = MockTransport(HTTPResult(status: 200, body: response))
        openAI.transport = keyed
        await checkA(await ProviderTranscription.runDetailed(provider: openAI, audioData: speech, vocabulary: terms).outcome == .transcript(raw), "gpt-transcribe request succeeds")
        for term in terms { check(keyed.lastBody.contains("name=\"keywords[]\"\r\n\r\n\(term)\r\n"), "keywords[] carries \(term)") }
        check(!keyed.lastBody.contains("Akash") && !keyed.lastBody.contains("spacey boy") && !keyed.lastBody.contains(raw) && !keyed.lastBody.contains("name=\"prompt\""), "variants, transcripts and prompts are not sent")
        let none = MockTransport(HTTPResult(status: 200, body: response))
        openAI.transport = none
        _ = await ProviderTranscription.runDetailed(provider: openAI, audioData: speech)
        check(!none.lastBody.contains("keywords"), "an empty dictionary sends no keywords field")
        check((p.process("Send a shelf made report.")).outcome == .insert("Send a shelf made report."), "preferred-only learned entry does not make all-off correction fuzzy")
        var providers = CleanupProviders(route: .custom)
        settings.options = .standard; settings.options.polish = true
        try p.update(settings)
        providers.custom = MockCleaner(.success("Send a Shelfmate report."))
        await checkA((await p.processAsync("Send a shelf made report.", providers: providers)).outcome == .insert("Send a Shelfmate report."), "preferred-only learned spelling still corrected by guarded cleanup")
        providers.custom = MockCleaner(.failure(.timeout(.customAPI)))
        await checkA((await p.processAsync(text, providers: providers)).outcome == .insert("Call Aakash and spaceyboi."), "cleanup failure keeps manual and learned exact corrections")
    }

    // MARK: Keys

    static func keyChecks() async {
        let bindingSuite = "murmur-key-binding-" + UUID().uuidString
        let binding = UserDefaults(suiteName: bindingSuite)!
        defer { binding.removePersistentDomain(forName: bindingSuite) }
        let boundKeys = InMemoryCredentialStore([.customAPI: testKey])
        do { _ = try CustomAPIKeyBinding.read(at: "https://first.example/v1", defaults: binding, credentials: boundKeys); check(false, "unbound keys must not leave") }
        catch { check(error as? CredentialError == .destinationMismatch, "legacy unbound key refuses") }
        try! CustomAPIKeyBinding.save(testKey, at: "https://FIRST.example:443/v1/", defaults: binding, credentials: boundKeys)
        check((try? CustomAPIKeyBinding.read(at: "https://first.example/v1", defaults: binding, credentials: boundKeys)) == testKey, "normalized destination accepts its key")
        for address in ["https://second.example/v1", "http://first.example/v1", "https://first.example:8443/v1", "https://first.example/tenant/v1"] {
            do { _ = try CustomAPIKeyBinding.read(at: address, defaults: binding, credentials: boundKeys); check(false, "changed destination must not reuse key") }
            catch { check(error as? CredentialError == .destinationMismatch, "host, scheme, port and path changes refuse") }
        }
        let relaunched = UserDefaults(suiteName: bindingSuite)!
        check((try? CustomAPIKeyBinding.read(at: "https://first.example/v1", defaults: relaunched, credentials: boundKeys)) == testKey, "binding survives relaunch")
        check(!binding.dictionaryRepresentation().values.map { "\($0)" }.joined().contains(secret), "binding stores no secret")
        check(APIKey("sk bad 99") == nil && !KeyText.invalid.contains("sk bad 99"), "invalid key message does not echo input")
        check(KeyText.providers == [.customTranscription, .customCleanup], "separate custom provider keys appear in settings")
        let movedSuite = "murmur-bundle-id-" + UUID().uuidString, moved = UserDefaults(suiteName: movedSuite)!
        defer { moved.removePersistentDomain(forName: movedSuite) }
        moved.set("kept", forKey: "alreadySet")
        check(BundleIDMigration.run(into: moved, current: "cc.clouddev.murmur", old: ["alreadySet": "old", "carried": 7]), "old settings are copied on the first launch under the new identifier")
        check(moved.string(forKey: "alreadySet") == "kept" && moved.integer(forKey: "carried") == 7, "copied settings never overwrite ones already set")
        check(!BundleIDMigration.run(into: moved, current: "cc.clouddev.murmur", old: ["carried": 9]) && moved.integer(forKey: "carried") == 7, "settings are copied only once")
        let unmoved = UserDefaults(suiteName: movedSuite + "-old")!
        defer { unmoved.removePersistentDomain(forName: movedSuite + "-old") }
        check(!BundleIDMigration.run(into: unmoved, current: BundleIDMigration.oldIdentifier, old: ["carried": 7]) && unmoved.object(forKey: "carried") == nil, "a build still using the old identifier copies nothing")
        let migration = UserDefaults(suiteName: "murmur-migration-" + UUID().uuidString)!
        let changedKeys = InMemoryCredentialStore([.customCleanup: testKey])
        migration.set("https://other.example", forKey: CustomAPIKeyBinding.preference(.customCleanup))
        do { _ = try CustomAPIKeyBinding.read(at: "https://changed.example/v1", defaults: migration, credentials: changedKeys, provider: .customCleanup); check(false, "changed custom endpoint must not reuse another key") }
        catch { check(error as? CredentialError == .destinationMismatch, "each custom route keeps its own endpoint binding") }
        let echo = HTTPResult(status: 401, body: Data("{\"error\":{\"message\":\"API key not valid: \(secret)\",\"code\":401}}".utf8))
        for provider in [ProviderID.customAPI, .customTranscription, .customCleanup] {
            let message = await KeyCheck.run(provider, key: testKey, apiBaseURL: "http://localhost:11434", transport: MockTransport(echo))
            let errorProvider: ProviderID = provider == .customTranscription || provider == .customCleanup ? .customAPI : provider
            check(!message.contains(secret) && message == ProviderError.authentication(errorProvider).userMessage, "validate \(provider.rawValue) message has no key")
        }
        let ok = MockTransport(HTTPResult(status: 200, body: Data("{\"data\":[{\"id\":\"llama3.2\"}],\"object\":\"list\"}".utf8)))
        await checkA(await KeyCheck.run(.customAPI, key: testKey, apiBaseURL: "https://api.example.com/v1", transport: ok) == KeyText.validated, "custom API validates its configured endpoint")
        await checkA(await KeyCheck.run(.customAPI, key: testKey, apiBaseURL: "ftp://typo", transport: ok) == "The custom API provider isn't set up. Check the API base URL, model name and key in Settings.", "a mistyped Custom Provider address is a Custom Provider setup error, not the local model server's")
        await checkA(await KeyCheck.run(.customAPI, key: nil, apiBaseURL: "https://api.example.com/v1", transport: ok) == KeyText.validated, "custom API validates without a key when the endpoint permits it")
        let refused = RefusingTransport()
        for provider in [ProviderID.customAPI, .customTranscription, .customCleanup] {
            await checkA(await KeyCheck.run(provider, key: nil, apiBaseURL: "http://localhost:11434", transport: refused) == "No local model server is running at localhost:11434. Start it, or check the address in Settings.", "\(provider.rawValue) validation on a refused loopback address says the server is not running")
            await checkA(await KeyCheck.run(provider, key: nil, apiBaseURL: "https://api.example.com/v1", transport: refused) == ProviderError.network(.customAPI).userMessage, "\(provider.rawValue) validation on a refused remote address stays the network error")
        }
    }

    // MARK: Learning lexicon (approved condition)

    static func lexiconChecks(_ directory: URL, _ defaults: UserDefaults) async throws {
        let lexicon: Set<String> = ["lunch", "launch", "casual", "causal", "team"]
        let p = try ProcessingCoordinator(directory: directory.appendingPathComponent("with"), defaults: defaults, isCommonWord: { lexicon.contains($0) })
        var settings = p.settings; settings.learningEnabled = true; try p.update(settings)
        func observe(_ c: ProcessingCoordinator, _ s: String, _ t: String) throws -> CorrectionLedger.RecordOutcome {
            try c.observe(ObservedCorrection(sessionID: UUID(), source: s, target: t, observedAt: Date()))
        }
        try check(try observe(p, "lunch", "launch") == .rejected(.ordinaryWords), "lexicon rejects lunch -> launch")
        try check(try observe(p, "casual", "causal") == .rejected(.ordinaryWords), "lexicon rejects casual -> causal")
        try check(try observe(p, "Acme", "Akme") == .provisional, "lexicon keeps a name respelling")
        let without = try ProcessingCoordinator(directory: directory.appendingPathComponent("without"), defaults: defaults)
        try check(try observe(without, "casual", "causal") == .provisional, "without a lexicon the swap passes (known limit)")
    }

    // MARK: Cloud cleanup

    @MainActor static func cleanupChecks(_ directory: URL, _ defaults: UserDefaults) async throws {
        let p = try ProcessingCoordinator(directory: directory, defaults: defaults)
        var providers = CleanupProviders(route: CleanupChoice.customAPI.processingRoute)
        var settings = p.settings; settings.options = .standard; settings.options.polish = true; try p.update(settings)
        providers.custom = MockCleaner(.success("Call Akme."))
        await checkA((await p.processAsync("Um, call Akme.", providers: providers)).outcome == .insert("Call Akme."), "configured cloud cleanup inserts")
        providers.custom = MockCleaner(.failure(.quota(.customAPI)))
        let result6 = await p.processAsync("Um, call Akme.", providers: providers)
        let fellBack = result6.outcome
        check(fellBack == .insert("Call Akme."), "cleanup error uses local rules: \(fellBack)")
        check(result6.providerError == .quota(.customAPI), "provider error kept for the notice")
        providers.custom = nil
        let result7 = await p.processAsync("Um, call Akme.", providers: providers)
        await checkA(result7.outcome == .insert("Call Akme."), "unconfigured cloud cleanup uses local rules")
        check(result7.providerError == nil, "error cleared per call")
    }

    // MARK: Cancellation prevents insertion

    /// Whole route from audio to outcome: the real parser runs on the real audio levels, so a
    /// silent recording or an invented Whisper ending never reaches the paste.
    static func phantomTextChecks() async {
        let speech = WAVAudio.encodePCM16(tone(seconds: 1, amplitude: 0.3) + noise(seconds: 1, amplitude: 0.002), sampleRate: 48_000)
        let silence = WAVAudio.encodePCM16(noise(seconds: 5, amplitude: 0.02), sampleRate: 48_000)

        await checkA(await ProviderTranscription.run(provider: VerboseJSONStub(verboseJSON([
            (" Send the report.", 0, 1, -0.2), (" Thank you.", 1.2, 1.9, -0.2)])), audioData: speech) == .transcript("Send the report."),
            "Whisper ending over quiet audio is dropped")
        await checkA(await ProviderTranscription.run(provider: VerboseJSONStub(verboseJSON([
            (" Thank you.", 0.3, 0.9, -0.2)])), audioData: speech) == .transcript(" Thank you."),
            "Whisper ending over speech is kept")
        await checkA(await ProviderTranscription.run(provider: VerboseJSONStub(verboseJSON([
            (" I'm going to go ahead and get started.", 0, 5, -1.4)])), audioData: silence) == .noSpeech(skipped: false),
            "invented low-confidence text on silence is no speech")
        await checkA(await ProviderTranscription.run(provider: VerboseJSONStub(verboseJSON([
            (" .", 0, 1, -0.2)])), audioData: speech) == .noSpeech(skipped: false),
            "lone punctuation is no speech")
        // The no-speech log line names why and carries scores, never words.
        let invented = await ProviderTranscription.runDetailed(provider: VerboseJSONStub(verboseJSON([(" Hello there friend.", 0, 5, -1.4)])), audioData: silence)
        await checkA(invented.detail.noSpeechReason == .lowConfidence && invented.detail.noSpeechLogLine.contains("segments=1 logprob-min-max=-1.40/-1.40") && !invented.detail.noSpeechLogLine.contains("Hello"), "low-confidence no-speech line has scores, no text")
        let twoWindows = WAVAudio.encodePCM16(tone(seconds: 0.2, amplitude: 0.3), sampleRate: 48_000)
        let tooShort = await ProviderTranscription.runDetailed(provider: VerboseJSONStub(verboseJSON([(" Hello.", 0, 0.2, -0.259)])), audioData: twoWindows)
        await checkA(tooShort.outcome == .noSpeech(skipped: false) && tooShort.detail.segments?.first?.loudWindows == 2
                     && tooShort.detail.noSpeechReason == .insufficientLoudness, "two loud windows at high confidence report the loudness rejection")
        await checkA(tooShort.detail.noSpeechLogLine.contains("reason=insufficientLoudness") && !tooShort.detail.noSpeechLogLine.contains("Hello"), "loudness rejection log contains the cause without transcript text")
        let uncertain = await ProviderTranscription.runDetailed(provider: VerboseJSONStub(verboseJSON([(" Hello.", 0, 0.2, -1.17)])), audioData: twoWindows)
        await checkA(uncertain.outcome == .noSpeech(skipped: false) && uncertain.detail.noSpeechReason == .lowConfidence, "all-low-confidence rejection takes precedence even on a short clip")
        let threeWindows = WAVAudio.encodePCM16(tone(seconds: 0.3, amplitude: 0.3), sampleRate: 48_000)
        let boundary = await ProviderTranscription.runDetailed(provider: VerboseJSONStub(verboseJSON([(" Hello.", 0, 0.3, -0.259)])), audioData: threeWindows)
        await checkA(boundary.outcome == .transcript(" Hello.") && boundary.detail.segments?.first?.loudWindows == 3
                     && boundary.detail.noSpeechReason == nil, "three loud windows retain speech without a rejection reason")
        let punctuation = await ProviderTranscription.runDetailed(provider: VerboseJSONStub(verboseJSON([(" .", 0, 1, -0.2)])), audioData: speech)
        await checkA(punctuation.detail.noSpeechReason == .punctuationOnly, "punctuation-only reason")
        var precheckProvider = try! OpenAICompatibleTranscriptionProvider(baseURL: "https://stt.example.test", model: "whisper-1", apiKey: testKey); precheckProvider.transport = MockTransport(HTTPResult(status: 200, body: Data(#"{"text":"unused"}"#.utf8)))
        let skipped = await ProviderTranscription.runDetailed(provider: precheckProvider, audioData: WAVAudio.encodePCM16([Float](repeating: 0.001, count: 48_000), sampleRate: 48_000))
        await checkA(skipped.detail.noSpeechReason == .precheck && skipped.detail.noSpeechLogLine.hasPrefix("no-speech reason=precheck clip="), "pre-check skip reason")
        await checkA(await ProviderTranscription.run(provider: VerboseJSONStub(verboseJSON([
            (" Send the report.", 0, 1, -0.8)])), audioData: speech) == .transcript(" Send the report."),
            "moderately confident speech is kept")
    }

    /// Providers declare how shared code shapes their requests (no type tests): context caps, sections, model id, notes timeout.
    static func shapeChecks() {
        let key = APIKey("shape-key")!
        let apple: CleanupProvider = AppleCleanupProvider(), local: CleanupProvider = LocalModelCleanupProvider()
        check(apple.shape == CleanupShape(contextCaps: .init(selected: 400, clipboard: 400, window: 1_000), sectionTarget: 400, trustsModel: false, runsProfessional: false, selectionLimit: 3_000) && apple.modelID == nil, "Apple: capped context, 400-word sections, full guard, no Professional, 3,000-character voice-edit selection, no model id")
        check(local.shape == CleanupShape(sectionTarget: 150, keepsCorrectionsAttached: true, fixedPrompt: true, checksProfessional: true, naturalIsModelPass: true) && local.modelID == LocalCleanupIdentity.modelID, "local model: context and presets, 150-word sections kept with corrections, Professional drift check")
        let custom = try? OpenAICompatibleCleanupProvider(baseURL: "https://api.example.com/v1", model: "m", apiKey: key)
        check(custom?.shape == CleanupShape() && custom?.shape.trustsModel == true && custom?.shape.runsProfessional == true && custom?.shape.selectionLimit == 8_000 && custom?.shape.fixedPrompt == false && custom?.shape.naturalIsModelPass == false && custom?.modelID == "m" && (custom?.forMeetingNotes() as? OpenAICompatibleCleanupProvider)?.timeout == OpenAICompatibleCleanupProvider.maximumTimeout, "custom cleanup: its model id, the longest notes wait")
        check(apple.forMeetingNotes() is AppleCleanupProvider, "providers without a longer wait are unchanged for notes")
    }

    /// The custom providers' key follows its own endpoint setting; others have none.
    static func endpointChecks() {
        var settings = RouteSettings()
        settings.customAPIBaseURL = "https://cleanup.example/v1"; settings.customTranscriptionAPIBaseURL = "https://speech.example/v1"
        check(settings.apiBaseURL(for: .customCleanup) == "https://cleanup.example/v1" && settings.apiBaseURL(for: .customTranscription) == "https://speech.example/v1", "custom keys map to their own endpoint settings")
        check(settings.apiBaseURL(for: .customAPI) == nil && settings.apiBaseURL(for: .localServer) == nil, "other providers have no endpoint binding")
    }

    @MainActor static func cancelChecks() async {
        let request = ProviderRequest()
        var delivered: [ProviderTranscriptionOutcome] = []

        // Cancel while the provider call is in flight.
        let slow = SpyTranscriber(.success("late text"), delaySeconds: 5)
        let speech = WAVAudio.encodePCM16(tone(seconds: 1, amplitude: 0.3), sampleRate: 16_000)
        request.start({ await ProviderTranscription.run(provider: slow, audioData: speech) }) { delivered.append($0) }
        check(request.isActive, "request active")
        for _ in 0..<200 where slow.calls == 0 { try? await Task.sleep(nanoseconds: 5_000_000) }
        check(slow.calls == 1, "provider call started")
        let started = Date()
        request.cancel()
        check(!request.isActive, "cancel clears the request")
        try? await Task.sleep(nanoseconds: 300_000_000)
        check(delivered.isEmpty && Date().timeIntervalSince(started) < 4, "canceled request never delivers")

        // Cancel after the work finished but before the main actor delivered it.
        request.start({ "done" }) { _ in delivered.append(.transcript("should not insert")) }
        request.cancel()
        try? await Task.sleep(nanoseconds: 100_000_000)
        check(delivered.isEmpty, "finished-but-canceled work never delivers")

        // A superseding request cancels the first one.
        var texts: [String] = []
        request.start({ try? await Task.sleep(nanoseconds: 2_000_000_000); return "first" }) { texts.append($0) }
        request.start({ "second" }) { texts.append($0) }
        for _ in 0..<200 where texts.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        check(texts == ["second"] && !request.isActive, "only the latest request delivers: \(texts)")
    }
}

extension ProviderTranscription {
    static func run(provider: TranscriptionProvider, audioData: Data) async -> ProviderTranscriptionOutcome {
        await runDetailed(provider: provider, audioData: audioData).outcome
    }
}

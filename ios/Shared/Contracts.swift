import Foundation

/// Shared contracts for app, keyboard and widget targets. Change only via the coordinator.
public enum Murmur {
    public static let appGroup = "group.cc.clouddev.murmur"
    public static let urlScheme = "murmur"
    /// Darwin notification names (no payload; data travels through SharedStore).
    public enum Note {
        public static let startDictation = "cc.clouddev.murmur.ios.start"   // keyboard -> app
        public static let finishDictation = "cc.clouddev.murmur.ios.finish" // keyboard -> app
        public static let cancelDictation = "cc.clouddev.murmur.ios.cancel" // keyboard -> app
        public static let stateChanged = "cc.clouddev.murmur.ios.state"     // app -> keyboard
        public static let resultDelivered = "cc.clouddev.murmur.ios.delivered"
        public static let resultReady = "cc.clouddev.murmur.ios.result"     // app -> keyboard
        public static let stopListening = "cc.clouddev.murmur.ios.stop"     // keyboard -> app
        /// Waveform samples only. Throttled apart from control notes so level traffic can never delay or drop a state change.
        public static let levelChanged = "cc.clouddev.murmur.ios.level"     // app -> keyboard
        /// Liveness probe when the keyboard appears: the running app answers with `pong` (one ping per appearance, no heartbeat).
        public static let ping = "cc.clouddev.murmur.ios.ping"              // keyboard -> app
        public static let pong = "cc.clouddev.murmur.ios.pong"              // app -> keyboard
    }
}

/// The latest waveform level, kept in its own file so control state (`session.json`) is written only on real state changes.
public struct WaveformLevel: Codable, Equatable {
    public var level: Float
    public var at = Date()
    public init(level: Float, at: Date = Date()) { self.level = level; self.at = at }
}

/// The iPhone's cleanup styles: Tidy (local rules only, every rule on), then the Mac's three (strict = "Natural",
/// polish, professional). Codable and free of CleanupOptions so the keyboard stays small; the app maps it to CleanupStyle.
public enum Style: String, Codable, CaseIterable {
    case tidy, strict, polish, professional

    /// A removed `faithful` value decodes as Tidy, its closest replacement; an unknown value falls back to Polish, the app's default voice.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Style(rawValue: raw) ?? (raw == "faithful" ? .tidy : .polish)
    }
}

/// Whether the speech model can transcribe right now, shared so the keyboard and the Live Activity say "Ready" only
/// when the session is alive and the model is loaded.
public enum SpeechReadiness: String, Codable, Equatable {
    case ready          // loaded: a dictation transcribes straight away
    case loading        // downloading or loading into memory: recording works, the text takes longer
    case unavailable    // not downloaded, unloaded under memory pressure, or a failed load
}

public struct SessionState: Codable, Equatable {
    public var listening = false          // listening session alive
    public var dictating = false          // mic is capturing a dictation now
    public var expiresAt: Date?           // when "keep listening" ends
    public var request: UUID?             // keyboard request being recorded or processed
    public var level: Float = 0           // 0...1 for the keyboard waveform
    public var style: Style = .polish
    public var updatedAt: Date? = nil     // app heartbeat while the session is alive; lets the keyboard spot a killed app
    /// The speech model's readiness; nil in a session file written by an older build, which is never treated as ready.
    public var speechReadiness: SpeechReadiness? = nil
    public init() {}
}

/// A liveness probe from the keyboard when it appears. The running app answers it; a killed app cannot, so its
/// stale session file cannot keep "Ready" showing. One ping per appearance, not an idle heartbeat.
public struct AppPing: Codable, Equatable {
    public var id: UUID
    public var at: Date
    public init(id: UUID = UUID(), at: Date = Date()) { self.id = id; self.at = at }
}

public struct AppPong: Codable, Equatable {
    public var id: UUID
    public var at: Date
    public init(id: UUID, at: Date = Date()) { self.id = id; self.at = at }
}

public struct DictationResult: Codable, Equatable, Identifiable {
    public var id = UUID()
    public var raw: String
    public var cleaned: String
    public var style: Style
    public var at = Date()
    public var delivered = false          // keyboard consumed it
    public var request: UUID?             // the keyboard request this answers; nil for in-app dictation
    public var failure: String?           // set when a keyboard request produced no text
    public init(raw: String, cleaned: String, style: Style) { self.raw = raw; self.cleaned = cleaned; self.style = style }
}

/// Written by the keyboard before it asks the app to record; results are typed only into the request that asked for them.
/// `adopted` marks a field the keyboard claimed for an app-started recording, where the target field was not known at the start.
/// `goBack` marks the request the go-back screen's "Start recording now" writes: the user came from a keyboard and will return
/// to it, so the keyboard adopts this fieldless request while it is processing or after it finished, whatever the Control Center
/// switch says. It still asks before inserting, and inserts once into the field that adopts it. The keyboard gives the same mark
/// to its own request when it opens again without it in hand (the phone was locked mid-dictation), so that field takes it over.
public struct KeyboardRequest: Codable, Equatable {
    public var id: UUID
    public var field: UUID?
    public var adopted: Bool?
    public var goBack: Bool?
    public var at = Date()
    public init(id: UUID, field: UUID?, adopted: Bool? = nil, goBack: Bool? = nil) {
        self.id = id; self.field = field; self.adopted = adopted; self.goBack = goBack
    }
}

/// Binds a delivery to the immutable request that asked and the result (recording) that answered.
/// The app records one when it hands a keyboard result over; the keyboard acknowledges only after inserting that result into the field that asked.
public struct DeliveryAck: Codable, Equatable {
    public var request: UUID
    public var result: UUID
    public init(request: UUID, result: UUID) { self.request = request; self.result = result }
}

/// The keyboard's finish or cancel command for one immutable request; the app acts on it only for the request it is recording.
public struct KeyboardCommand: Codable, Equatable {
    public var request: UUID
    public var finish: Bool
    public var at = Date()
    public init(request: UUID, finish: Bool) { self.request = request; self.finish = finish }
}

/// The keyboard's Stop listening command. Darwin notes carry no sender: the app acts only on a fresh one.
public struct StopCommand: Codable, Equatable {
    public var at = Date()
    public init() {}
}

public enum DeliveryContract {
    /// How long unclaimed pending text and its recovery copy are kept.
    public static let pendingLifetime: TimeInterval = 300
    public static func ackName(_ request: UUID) -> String { "delivered-\(request.uuidString).json" }
    public static func recordName(_ recording: UUID) -> String { "delivery-\(recording.uuidString).json" }
}

/// File-backed store in the App Group container (JSON). Darwin notes wake the other side.
public struct SharedStore {
    public let dir: URL
    /// The App Group container. A missing container is a configuration error (entitlement), not a state to work around.
    public init() {
        guard let u = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Murmur.appGroup) else {
            fatalError("App Group \(Murmur.appGroup) is not available: check the entitlement")
        }
        self.init(dir: u)
    }
    public init(dir: URL) {
        self.dir = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    func read<T: Decodable>(_ t: T.Type, _ name: String) -> T? {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(t, from: d)
    }
    func write<T: Encodable>(_ v: T, _ name: String) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(v) { try? d.write(to: dir.appendingPathComponent(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
    }
    public var session: SessionState { get { read(SessionState.self, "session.json") ?? SessionState() } nonmutating set { write(newValue, "session.json") } }
    /// The waveform channel, separate from the control state in session.json.
    public var waveform: WaveformLevel? { get { read(WaveformLevel.self, "waveform.json") } nonmutating set {
        if let v = newValue { write(v, "waveform.json") } else { try? FileManager.default.removeItem(at: dir.appendingPathComponent("waveform.json")) } } }
    public var request: KeyboardRequest? { get { read(KeyboardRequest.self, "request.json") } nonmutating set {
        if let v = newValue { write(v, "request.json") } else { try? FileManager.default.removeItem(at: dir.appendingPathComponent("request.json")) } } }
    public var pending: DictationResult? { get { read(DictationResult.self, "pending.json") } nonmutating set {
        if let v = newValue { write(v, "pending.json") } else { try? FileManager.default.removeItem(at: dir.appendingPathComponent("pending.json")) } } }
    /// A failure note for a request, kept apart from pending.json while that holds a delivered result still waiting for its field.
    public var failure: DictationResult? { get { read(DictationResult.self, "failure.json") } nonmutating set {
        if let v = newValue { write(v, "failure.json") } else { try? FileManager.default.removeItem(at: dir.appendingPathComponent("failure.json")) } } }
    public var stopCommand: StopCommand? { get { read(StopCommand.self, "stop.json") } nonmutating set {
        if let v = newValue { write(v, "stop.json") } else { try? FileManager.default.removeItem(at: dir.appendingPathComponent("stop.json")) } } }
    public var ping: AppPing? { get { read(AppPing.self, "ping.json") } nonmutating set {
        if let v = newValue { write(v, "ping.json") } else { try? FileManager.default.removeItem(at: dir.appendingPathComponent("ping.json")) } } }
    public var pong: AppPong? { get { read(AppPong.self, "pong.json") } nonmutating set {
        if let v = newValue { write(v, "pong.json") } else { try? FileManager.default.removeItem(at: dir.appendingPathComponent("pong.json")) } } }
    public var command: KeyboardCommand? { get { read(KeyboardCommand.self, "command.json") } nonmutating set {
        if let v = newValue { write(v, "command.json") } else { try? FileManager.default.removeItem(at: dir.appendingPathComponent("command.json")) } } }
    /// The keyboard's acknowledgement for a request; only a matching request and result releases the recovery copy.
    func writeAck(_ ack: DeliveryAck) { write(ack, DeliveryContract.ackName(ack.request)) }
    func readAck(request: UUID) -> DeliveryAck? { read(DeliveryAck.self, DeliveryContract.ackName(request)) }
    /// The app's record tying a retained recording to the request that produced it.
    func writeDeliveryRecord(_ record: DeliveryAck) { write(record, DeliveryContract.recordName(record.result)) }
    func readDeliveryRecord(recording: UUID) -> DeliveryAck? { read(DeliveryAck.self, DeliveryContract.recordName(recording)) }
    public func readHistoryChecked() throws -> [DictationResult] {
        let url = dir.appendingPathComponent("history.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([DictationResult].self, from: data)
    }
    public func writeHistoryChecked(_ entries: [DictationResult]) throws {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(entries).write(to: dir.appendingPathComponent("history.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    /// The keyboard's event trace (no speech, no text): why it gave up on or recovered a request. The app's own trace is
    /// `audio-log.txt` in its Documents; Diagnostics shares both. Kept to the newest `keyboardLogLimit` bytes.
    public static let keyboardLogName = "keyboard-log.txt"
    public static let keyboardLogLimit = 32_768
    public func appendKeyboardLog(_ line: String, now: Date = Date()) {
        let url = dir.appendingPathComponent(Self.keyboardLogName)
        var data = (try? Data(contentsOf: url)) ?? Data()
        data.append(Data("\(now.formatted(.iso8601)) \(line)\n".utf8))
        if data.count > Self.keyboardLogLimit, let cut = data.dropFirst(data.count - Self.keyboardLogLimit).firstIndex(of: 0x0A) {
            data = Data(data[(cut + 1)...])
        }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    public var keyboardLog: String { (try? String(contentsOf: dir.appendingPathComponent(Self.keyboardLogName), encoding: .utf8)) ?? "" }
    public var history: [DictationResult] { get { read([DictationResult].self, "history.json") ?? [] } nonmutating set { write(newValue, "history.json") } }
    public mutating func append(_ r: DictationResult) { var h = history; h.insert(r, at: 0); history = h }
}

public enum Darwin {
    public static func post(_ name: String) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true)
    }
    private final class Box { let f: () -> Void; init(_ f: @escaping () -> Void) { self.f = f } }
    private static var boxes: [Box] = []
    public static func observe(_ name: String, _ f: @escaping () -> Void) {
        let b = Box(f); boxes.append(b)
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(b).toOpaque(), { _, o, _, _, _ in
            Unmanaged<Box>.fromOpaque(o!).takeUnretainedValue().f() }, name as CFString, nil, .deliverImmediately)
    }
}

/// Engines. App target implements; benchmark and dictation use these.
public protocol Transcriber { func load() async throws; func transcribe(_ samples16k: [Float]) async throws -> String; func unload() }
public struct CleanupStats { public var promptTPS = 0.0, genTPS = 0.0, firstTokenSec = 0.0, totalSec = 0.0, loadSec = 0.0, threads = 0 }
public protocol CleanupEngine { func load(model: URL, gpuLayers: Int) async throws; func clean(_ text: String, style: Style) async throws -> (String, CleanupStats); func unload() }

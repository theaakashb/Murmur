import Foundation

/// The app <-> ModelBench protocol, compiled into both the app (via app/sources.sh) and the runner, so neither
/// side spells a flag, request or answer key as a literal. Foundation only.
///
/// Argument order, as the runner parses it (ModelBench.main):
/// - A multilingual `runnerFlag` (`parakeetTDT`, `whisperTurbo`) must be the LAST argument; the runner removes it first.
/// - `ctc DIR` must be immediately followed by `vocabulary FILE`; the pair is only valid with `serve` or `single`.
/// - `MODEL_DIR serve`, `MODEL_DIR AUDIO single`, `MODEL_DIR stream RATE`, `MODEL_DIR diarize AUDIO THRESHOLD`.
/// - `stream` loads the model before it reads stdin, so running it with a null stdin and waiting for exit pre-compiles the model.
/// Multilingual `serve` answers only `Request.path` and `Request.samples`; `timed` and `boundary` answer an error.
enum HelperWire {
    static let serve = "--serve", single = "--single", stream = "--stream", diarize = "--diarize"
    static let ctc = "--ctc", vocabulary = "--vocabulary"
    static let parakeetTDT = "--parakeet-tdt", whisperTurbo = "--whisper-turbo"

    /// One request line on `serve`'s stdin.
    enum Request: Equatable {
        /// Raw audio file path, the whole line.
        case path(String)
        /// 16 kHz mono little-endian Float32 held in memory, base64 (an undone cancel, never written to disk).
        case samples(String)
        /// A meeting's Them chunk with speaker separation: the answer adds `words`.
        case timed(String)
        /// A clip spanning a cut between two recording chunks: the answer lists dictionary `replacements`, not text.
        case boundary(String)

        /// The line to send, without the newline; nil when it cannot be encoded.
        var line: String? {
            switch self {
            case .path(let path): return path
            case .samples(let encoded): return #"{"samples":""# + encoded + #""}"#
            case .timed(let path): return Self.object(["timed": path])
            case .boundary(let path): return Self.object(["boundary": path])
            }
        }

        init?(line: String) {
            guard line.hasPrefix("{") else { self = .path(line); return }
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return nil }
            if let encoded = object["samples"] as? String { self = .samples(encoded) }
            else if let path = object["timed"] as? String { self = .timed(path) }
            else if let path = object["boundary"] as? String { self = .boundary(path) }
            else { return nil }
        }

        private static func object(_ fields: [String: String]) -> String? {
            (try? JSONSerialization.data(withJSONObject: fields)).map { String(decoding: $0, as: UTF8.self) }
        }
    }

    /// One answer line, with the keys the app reads. The helper may send more (timings, counts).
    struct Answer: Decodable {
        var text: String?
        /// `[start, end]` seconds per word of the transcript, only for a `timed` request.
        var words: [[Double]]?
        var replacements: [Replacement]?
        var error: String?
        /// The hello line after the model loads.
        var ready: Bool?
        /// In the hello line: dictionary support could not load.
        var vocabularyError: Bool?
        /// A `stream` helper's running transcript.
        var partial: String?
        /// A `diarize` helper's speaker turns.
        var segments: [Segment]?

        struct Replacement: Decodable { var from: String, to: String }
        struct Segment: Decodable { var speaker: String?, start: Double?, end: Double? }
        private enum CodingKeys: String, CodingKey {
            case text, words, replacements, error, ready, partial, segments
            case vocabularyError = "vocabulary_error"
        }

        init?(line: Data?) {
            guard let line, let answer = try? JSONDecoder().decode(Answer.self, from: line) else { return nil }
            self = answer
        }
    }
}

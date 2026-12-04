import Foundation

/// One measured step. `values` holds numbers by metric name; `error` is set when the step failed.
struct BenchEntry: Codable, Equatable {
    var name: String
    var values: [String: Double] = [:]
    var error: String?
}

struct BenchReport: Codable, Equatable {
    var device: String
    var ios: String
    var build: String
    var date: Date
    var phase: String                 // "foreground" or "background"
    var sessionAliveSec: Double?      // background run only
    var entries: [BenchEntry] = []

    func json() throws -> Data {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }
    static func decode(_ d: Data) throws -> BenchReport {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try dec.decode(BenchReport.self, from: d)
    }

    /// Plain-text table for Copy and Share.
    func table() -> String {
        var s = "\(device) · iOS \(ios) · build \(build) · \(phase)\n"
        if let a = sessionAliveSec { s += "session alive: \(BenchMath.fmt(a)) s\n" }
        for e in entries {
            if let err = e.error { s += "\(e.name): ERROR \(err)\n"; continue }
            s += "\(e.name): " + e.values.keys.sorted().map { "\($0)=\(BenchMath.fmt(e.values[$0]!))" }.joined(separator: " ") + "\n"
        }
        return s
    }
}

enum BenchMath {
    /// Real-time factor: processing seconds per audio second (below 1 is faster than real time).
    static func rtf(processing: Double, audio: Double) -> Double { audio > 0 ? processing / audio : 0 }
    static func median(_ xs: [Double]) -> Double {
        let s = xs.sorted(); guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
    static func mb(_ bytes: UInt64) -> Double { Double(bytes) / 1_048_576 }
    static func fmt(_ v: Double) -> String { String(format: abs(v) >= 100 ? "%.0f" : "%.2f", v) }
}

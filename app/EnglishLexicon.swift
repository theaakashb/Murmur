// The one English word list behind every "is this an ordinary word?" decision: dictionary respelling,
// learning, suggestions. Windows ships the same file with the same rules (Lexicon.cs), so both give
// the same answer for the same transcript. Provenance and measurements: windows/shared/lexicon/README.md.
import Compression
import Foundation

struct EnglishLexicon {
    let words: Set<String>

    /// Reads the shipped `gzip -9n` list: a 10-byte header, a raw deflate stream, then CRC32 and the size.
    init(gzipFile url: URL) throws {
        let data = try Data(contentsOf: url)
        guard data.count > 18, data[0] == 0x1f, data[1] == 0x8b, data[2] == 8, data[3] == 0 else { throw CocoaError(.fileReadCorruptFile) }
        let size = (0..<4).reduce(0) { $0 | Int(data[data.count - 4 + $1]) << (8 * $1) }
        var text = [UInt8](repeating: 0, count: size)
        let written = data.withUnsafeBytes { raw in
            compression_decode_buffer(&text, size, raw.bindMemory(to: UInt8.self).baseAddress! + 10, data.count - 18, nil, COMPRESSION_ZLIB)
        }
        guard written == size else { throw CocoaError(.fileReadCorruptFile) }
        words = Set(String(decoding: text, as: UTF8.self).split(separator: "\n").map(String.init))
    }

    /// True for an ordinary English word. Case-insensitive; the list holds only words SCOWL lists in
    /// lowercase, so names are not common. "word's" is common when "word" is, and a hyphenated word
    /// when every part is. Same rules as Windows `Lexicon.IsCommonWord`.
    func isCommonWord(_ word: String) -> Bool {
        let w = word.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\u{2019}", with: "'").lowercased()
        if w.isEmpty { return false }
        if base(w) { return true }
        guard w.contains("-") else { return false }
        return w.split(separator: "-", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && base(String($0)) }
    }

    private func base(_ w: String) -> Bool { words.contains(w) || (w.hasSuffix("'s") && words.contains(String(w.dropLast(2)))) }

    /// The list inside the app bundle; a check that runs outside a bundle sets this first.
    nonisolated(unsafe) static var location = Bundle.main.url(forResource: "english-scowl-60", withExtension: "txt.gz")

    /// Loaded once. A missing or corrupt list is a broken build, so it stops loudly instead of calling every word a name.
    static let shared: EnglishLexicon = {
        guard let location, let lexicon = try? EnglishLexicon(gzipFile: location) else { fatalError("The English word list is missing or unreadable.") }
        return lexicon
    }()
}

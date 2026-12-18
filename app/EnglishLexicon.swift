// The one English word list behind every "is this an ordinary word?" decision: dictionary respelling,
// learning, suggestions. Windows ships the same file with the same rules (Lexicon.cs), so both give
// the same answer for the same transcript. Provenance and measurements: windows/shared/lexicon/README.md.
import Compression
import Foundation

struct EnglishLexicon {
    let words: Set<String>
    /// Lowercased known names (SCOWL words listed only with a capital: Robert, Paris). Never "common"; only `isKnownName` reads it.
    let names: Set<String>

    init(gzipFile url: URL, namesFile: URL? = nil) throws {
        words = try Self.read(url)
        names = try namesFile.map(Self.read) ?? []
    }

    /// Reads a shipped `gzip -9n` list: a 10-byte header, a raw deflate stream, then CRC32 and the size.
    private static func read(_ url: URL) throws -> Set<String> {
        let data = try Data(contentsOf: url)
        guard data.count > 18, data[0] == 0x1f, data[1] == 0x8b, data[2] == 8, data[3] == 0 else { throw CocoaError(.fileReadCorruptFile) }
        let size = (0..<4).reduce(0) { $0 | Int(data[data.count - 4 + $1]) << (8 * $1) }
        var text = [UInt8](repeating: 0, count: size)
        let written = data.withUnsafeBytes { raw in
            compression_decode_buffer(&text, size, raw.bindMemory(to: UInt8.self).baseAddress! + 10, data.count - 18, nil, COMPRESSION_ZLIB)
        }
        guard written == size else { throw CocoaError(.fileReadCorruptFile) }
        return Set(String(decoding: text, as: UTF8.self).split(separator: "\n").map(String.init))
    }

    /// True for a known name written Capitalized ("Robert", not "robert" or "ROBERT"). Not part of `isCommonWord`:
    /// the dictionary uses it only to decide that a word is already a name, so it is not respelled loosely.
    func isKnownName(_ word: String) -> Bool {
        let w = word.trimmingCharacters(in: .whitespacesAndNewlines)
        return w == w.lowercased().capitalized && names.contains(w.lowercased())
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
    nonisolated(unsafe) static var namesLocation = Bundle.main.url(forResource: "english-names-60", withExtension: "txt.gz")

    /// Loaded once. A missing or corrupt list is a broken build, so it stops loudly instead of calling every word a name.
    static let shared: EnglishLexicon = {
        guard let location, let lexicon = try? EnglishLexicon(gzipFile: location, namesFile: namesLocation) else { fatalError("The English word list is missing or unreadable.") }
        return lexicon
    }()
}

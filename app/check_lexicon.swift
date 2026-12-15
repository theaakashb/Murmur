// Standalone check for EnglishLexicon: swiftc app/EnglishLexicon.swift app/check_lexicon.swift. Run from the repository root.
import CryptoKit
import Foundation

@main struct LexiconChecks {
    static func main() {
        let dir = "windows/shared/lexicon/"
        let file = URL(fileURLWithPath: dir + "english-scowl-60.txt.gz")
        func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: \(what)"); exit(1) } }

        // The shipped file is the pinned one the Windows port embeds.
        check(SHA256.hash(data: try! Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined() == "ffc9f45f19a9fde10fedbc6a3a34c099e4bcd99d9414f04b196040e47b59f682", "shipped list SHA-256")
        let namesFile = URL(fileURLWithPath: dir + "english-names-60.txt.gz")
        check(SHA256.hash(data: try! Data(contentsOf: namesFile)).map { String(format: "%02x", $0) }.joined() == "4461014725918252ac8e128d96f83a10b6f2a2599d264e5050e9ac92e6f375bd", "shipped names SHA-256")
        let lexicon = try! EnglishLexicon(gzipFile: file, namesFile: namesFile)
        check(lexicon.names.count == 8_995, "8,995 names, got \(lexicon.names.count)")
        check(lexicon.words.count == 88_210, "88,210 words, got \(lexicon.words.count)")
        for w in ["lunch", "launch", "Meeting", "report", "schedule", "don't", "don\u{2019}t", "dog's", "twenty-six", "well-known", "receive"] { check(lexicon.isCommonWord(w), "\(w) is common") }
        for w in ["Zorvix", "Zorvix2", "robert", "ROBERT", "GitHub", "OpenAI", "recieve", "lunhc", "xq-zv", "lunch-zzzq", "-", "", "  "] { check(!lexicon.isCommonWord(w), "\(w) is not common") }

        // Known names count only written Capitalized, and are never common words.
        for w in ["Robert", "Steven", "Jessica", "Paris"] { check(lexicon.isKnownName(w) && !lexicon.isCommonWord(w), "\(w) is a known name, not a common word") }
        for w in ["robert", "ROBERT", "Zorvix", "Akmeq", "lunch"] { check(!lexicon.isKnownName(w), "\(w) is not a known name") }
        check(!lexicon.words.contains("robert") && !lexicon.words.contains("jessica"), "names stay out of the word list")

        // The sample Windows `LexiconTests.AgreesWithNSSpellCheckerOnTheSample` uses: the same words must give the same counts there (4065 agree, 15 false common).
        let rows = try! String(contentsOfFile: dir + "NSSpellChecker-sample.tsv", encoding: .utf8).split(separator: "\n").map { $0.split(separator: "\t") }
        check(rows.count == 4756, "sample rows")
        let agree = rows.filter { lexicon.isCommonWord(String($0[0])) == ($0[1] == "1") }.count
        let falseCommon = rows.filter { lexicon.isCommonWord(String($0[0])) && $0[1] != "1" }.count
        check(agree == 4065 && falseCommon == 15, "sample agreement \(agree)/4756, \(falseCommon) false common")

        // The app's lazy accessor finds the file the way the bundle would.
        EnglishLexicon.location = file; EnglishLexicon.namesLocation = namesFile
        check(EnglishLexicon.shared.isCommonWord("lunch") && !EnglishLexicon.shared.isCommonWord("akmeq"), "shared lexicon")
        print("lexicon check passed: \(agree)/\(rows.count) agree, \(falseCommon) false common")
    }
}

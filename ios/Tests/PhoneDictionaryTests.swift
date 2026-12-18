import XCTest
@testable import Murmur

@MainActor final class PhoneDictionaryTests: XCTestCase {
    func testImportsLegacyTermsAndAppliesVariants() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "dictionary-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        defaults.set("ExampleName", forKey: "dictionary")
        let dictionary = PhoneDictionary(directory: directory, defaults: defaults)
        XCTAssertEqual(dictionary.entries.map(\.preferred), ["ExampleName"])
        XCTAssertNil(defaults.string(forKey: "dictionary"))
        dictionary.add("Akme", variants: "Acme")
        XCTAssertNil(dictionary.error)
        XCTAssertEqual(try dictionary.apply("ask Acme today"), "ask Akme today")
        let reopened = PhoneDictionary(directory: directory, defaults: defaults)
        XCTAssertEqual(try reopened.apply("ask Acme today"), "ask Akme today")
    }

    func testShippedWordListLetsATypedKnownNameVariantCorrect() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "dictionary-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        XCTAssertTrue(EnglishLexicon.shared.isKnownName("Steven"))
        let dictionary = PhoneDictionary(directory: directory, defaults: defaults)
        dictionary.add("Stephen", variants: "Steven")
        XCTAssertNil(dictionary.error)
        XCTAssertEqual(try dictionary.apply("Steven called"), "Stephen called")
    }
}

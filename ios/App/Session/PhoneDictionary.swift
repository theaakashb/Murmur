import Foundation
import Combine
import UIKit

@MainActor final class PhoneDictionary: ObservableObject {
    static let shared = PhoneDictionary()
    @Published private(set) var entries: [DictionaryEntry] = []
    @Published var error: String?
    private var store: DictionaryStore?
    private var ledger: CorrectionLedger?
    init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("Dictionary", isDirectory: true), defaults: UserDefaults = .standard) {
        do {
            let language = UITextChecker.availableLanguages.first { $0.lowercased().hasPrefix("en") }
            let common: ((String) -> Bool)? = language.map { language in
                { word in
                    MainActor.assumeIsolated {
                        let range = NSRange(location: 0, length: (word as NSString).length)
                        return UITextChecker().rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: language).location == NSNotFound
                    }
                }
            }
            let store = try DictionaryStore(directory: directory, isCommonWord: common)
            // Keep the legacy value intact until every old term has been imported.
            if let legacy = defaults.string(forKey: "dictionary"), !legacy.isEmpty {
                for term in legacy.split(separator: "\n").map(String.init) where !store.entries.contains(where: { $0.preferred == term }) {
                    try store.add(preferred: term, variants: [])
                }
                defaults.removeObject(forKey: "dictionary")
            }
            self.store = store
            self.ledger = try CorrectionLedger(directory: directory, dictionary: store)
            entries = store.entries
        } catch { self.error = error.localizedDescription }
    }
    func add(_ preferred: String, variants: String) {
        do {
            guard let store else { throw StoreError("Dictionary is unavailable") }
            try store.add(preferred: preferred, variants: variants.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) })
            entries = store.entries; error = nil
        } catch { self.error = String(describing: error) }
    }
    func delete(_ ids: Set<UUID>) {
        do {
            guard let store else { throw StoreError("Dictionary is unavailable") }
            for id in ids { try store.delete(id: id) }
            entries = store.entries; error = nil
        } catch { entries = store?.entries ?? []; self.error = String(describing: error) }
    }
    func learnEdit(original: String, edited: String) {
        do {
            guard let ledger, let store else { throw StoreError("Dictionary is unavailable") }
            guard store.isCommonWord != nil else { throw StoreError("Correction learning needs an English spell-check dictionary.") }
            try ledger.learnFromEdit(original: original, edited: edited)
            entries = store.entries; error = nil
        } catch { self.error = String(describing: error) }
    }
    func apply(_ text: String) throws -> String {
        guard let store else { throw StoreError("Dictionary is unavailable") }
        return store.apply(to: text)
    }
}

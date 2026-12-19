import XCTest
@testable import Murmur

/// The cleanup model gate: which phones get the model styles and which get Tidy alone, with the memory figure injected.
final class CleanupSupportTests: XCTestCase {
    private static let gib: UInt64 = 1024 * 1024 * 1024

    func testGateFollowsPhysicalMemory() {
        XCTAssertFalse(CleanupModelSupport.supports(physicalMemory: 3 * Self.gib))
        XCTAssertFalse(CleanupModelSupport.supports(physicalMemory: 4 * Self.gib), "a 4 GB iPhone cannot run the cleanup model")
        XCTAssertTrue(CleanupModelSupport.supports(physicalMemory: 6 * Self.gib), "a 6 GB iPhone can")
        XCTAssertTrue(CleanupModelSupport.supports(physicalMemory: 8 * Self.gib), "an 8 GB iPhone can")
    }

    func testOfferedStylesAreTidyAloneOnUnsupportedPhones() {
        XCTAssertEqual(Style.offered(cleanupSupported: false), [.tidy])
        XCTAssertEqual(Style.offered(cleanupSupported: true), [.tidy, .strict, .polish, .professional])
    }

    @MainActor private func tempStore(_ style: Style? = nil) -> (UserDefaults, SharedStore, String) {
        let suite = "cleanup-support-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(dir: dir)
        if let style { var s = store.session; s.style = style; store.session = s }
        return (defaults, store, suite)
    }

    /// A stored Polish on a phone that cannot run the cleanup model lands on Tidy and no pick moves it off Tidy.
    @MainActor func testUnsupportedPhoneStyleIsTidy() {
        let (defaults, store, _) = tempStore(.polish)
        let voice = VoicePreference(store: store, defaults: defaults, cleanupSupported: false)
        XCTAssertEqual(voice.style, .tidy)
        XCTAssertEqual(store.session.style, .tidy)
        XCTAssertEqual(voice.select(.professional), .tidy)
        XCTAssertEqual(store.session.style, .tidy)
        var s = store.session; s.style = .polish; store.session = s
        voice.refresh()
        XCTAssertEqual(voice.style, .tidy)
        XCTAssertEqual(store.session.style, .tidy)

        // The same stored Polish stands on a phone that can run the model.
        let (supportedDefaults, supportedStore, _) = tempStore(.polish)
        XCTAssertEqual(VoicePreference(store: supportedStore, defaults: supportedDefaults, cleanupSupported: true).style, .polish)
    }

    /// The keyboard chip offers Tidy alone on a phone that cannot run the cleanup model and writes Tidy, never another style.
    @MainActor func testKeyboardOffersTidyAloneOnUnsupportedPhone() {
        let (_, store, _) = tempStore(.professional)
        let model = KeyboardModel(cleanupSupported: { false })
        XCTAssertEqual(model.availableStyles, [.tidy])
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: store)
        XCTAssertEqual(model.style, .tidy)
        model.setStyle(.professional)
        XCTAssertEqual(model.style, .tidy)
        XCTAssertEqual(store.session.style, .tidy)

        let supported = KeyboardModel(cleanupSupported: { true })
        XCTAssertEqual(supported.availableStyles, Style.allCases)
    }

    /// The cleanup model is never downloaded on a phone that cannot run it.
    @MainActor func testUnsupportedPhoneNeverDownloadsTheCleanupModel() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ModelStore(directory: dir, cleanupSupported: { false })
        do {
            try await store.download(.murmurCleanupQ8)
            XCTFail("the cleanup model downloaded on an unsupported phone")
        } catch {
            guard case ModelStoreError.unsupported = error else { return XCTFail("unexpected error \(error)") }
        }
        XCTAssertTrue(store.progress.isEmpty)
        XCTAssertNil(store.localURL(.murmurCleanupQ8))
    }
}

import XCTest
@testable import Murmur

/// The keyboard's space, delete and return keys and its style picker.
@MainActor
final class KeyboardKeysTests: XCTestCase {
    private func store() -> SharedStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return SharedStore(dir: dir)
    }

    func testSpaceAndReturnTypeIntoTheField() {
        let model = KeyboardModel(coldStartEnabled: { false }, cleanupSupported: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        model.attach(host: host, store: store())
        model.type(" ")
        model.type("\n")
        XCTAssertEqual(host.inserted, [" ", "\n"])
    }

    func testDeleteRemovesOneCharacterPerTap() {
        let model = KeyboardModel(coldStartEnabled: { false }, cleanupSupported: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        host.contextBeforeInput = "abc"
        model.attach(host: host, store: store())
        model.deleteDown(delay: 10, interval: 10)
        model.deleteUp()
        XCTAssertEqual(host.contextBeforeInput, "ab")
        model.backspace()   // VoiceOver's activation
        XCTAssertEqual(host.contextBeforeInput, "a")
    }

    func testDeleteRepeatsWhileHeldAndStopsOnRelease() async throws {
        let model = KeyboardModel(coldStartEnabled: { false }, cleanupSupported: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        host.contextBeforeInput = String(repeating: "x", count: 200)
        model.attach(host: host, store: store())
        model.deleteDown(delay: 0.05, interval: 0.01)
        model.deleteDown(delay: 0.05, interval: 0.01)   // a second touch-down while held starts no second repeater
        try await Task.sleep(nanoseconds: 300_000_000)
        model.deleteUp()
        let afterRelease = host.contextBeforeInput?.count ?? 0
        XCTAssertLessThan(afterRelease, 200 - 3, "held delete repeats")
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(host.contextBeforeInput?.count, afterRelease, "release stops the repeat")
    }

    func testDetachStopsARepeatingDelete() async throws {
        let model = KeyboardModel(coldStartEnabled: { false }, cleanupSupported: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        host.contextBeforeInput = String(repeating: "x", count: 100)
        model.attach(host: host, store: store())
        model.deleteDown(delay: 0.02, interval: 0.01)
        model.detach(host: host)
        let left = host.contextBeforeInput?.count
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(host.contextBeforeInput?.count, left)
    }

    func testStylePickerOffersFourStylesAndSavesThePick() {
        let s = store()
        let model = KeyboardModel(coldStartEnabled: { false }, cleanupSupported: { true })
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: s)
        XCTAssertEqual(model.availableStyles.map(\.chipTitle), ["Tidy", "Natural", "Polish", "Professional"])
        model.setStyle(.professional)
        XCTAssertEqual(model.style, .professional)
        XCTAssertEqual(s.session.style, .professional, "the next dictation uses the pick")
    }

    func testStylePickerIsTidyAloneWithoutCleanupSupport() {
        let s = store()
        let model = KeyboardModel(coldStartEnabled: { false }, cleanupSupported: { false })
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: s)
        XCTAssertEqual(model.availableStyles, [.tidy])
        model.setStyle(.polish)
        XCTAssertEqual(model.style, .tidy)
        XCTAssertEqual(s.session.style, .tidy)
    }

    func testRecordTapStopsARepeatingDelete() async throws {
        let model = KeyboardModel(coldStartEnabled: { false }, cleanupSupported: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        host.contextBeforeInput = String(repeating: "x", count: 100)
        model.attach(host: host, store: store())
        model.deleteDown(delay: 0.02, interval: 0.01)
        model.micTapped()
        let left = host.contextBeforeInput?.count
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(host.contextBeforeInput?.count, left)
    }
}

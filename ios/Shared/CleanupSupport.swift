import Foundation

/// Whether this iPhone can run the Murmur Cleanup 1.2B model (Q8_0, about 1.25 GB, CPU only). The app, the keyboard
/// and the guide all read this one gate, so a phone that cannot run the model offers Tidy alone and never downloads it.
public enum CleanupModelSupport {
    /// Physical memory an iPhone needs to hold the cleanup model beside the speech model and the app. 4 GB phones
    /// cannot; 6 GB phones and up can. See the PR for the measured footprint and the device figures.
    public static let minimumPhysicalMemory: UInt64 = 6 * 1024 * 1024 * 1024

    public static func supports(physicalMemory: UInt64) -> Bool { physicalMemory >= minimumPhysicalMemory }

    public static var isSupported: Bool {
        #if DEBUG
        // A Mac simulator reports the Mac's memory; this stands in for a phone below the threshold in UI tests.
        if ProcessInfo.processInfo.arguments.contains("-tidyOnlyDevice") { return false }
        #endif
        return supports(physicalMemory: ProcessInfo.processInfo.physicalMemory)
    }
}

public extension Style {
    /// The styles a phone offers: Tidy alone when it cannot run the cleanup model.
    static func offered(cleanupSupported: Bool) -> [Style] { cleanupSupported ? allCases : [.tidy] }
}

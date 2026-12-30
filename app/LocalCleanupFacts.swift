import Foundation

// The managed local cleanup model's download facts (the provider and helper client are in LocalCleanup.swift); needs ModelText.swift.
extension ModelFacts {
    static let localCleanup = ModelFacts(
        displayName: LocalCleanupIdentity.modelName,
        repository: "clouddevaakash/murmur-cleanup-1.2b",
        directory: LocalCleanupIdentity.directory,
        retired: [{ $0.appendingPathComponent("Library/Application Support/Dictation/Models/vedu-scribe-0.8b") },
                  { $0.appendingPathComponent("Library/Application Support/Dictation/Models/murmur-cleanup-2b") },
                  { $0.appendingPathComponent("Library/Application Support/Dictation/Models/murmur-cleanup-2b-r3") },
                  { $0.appendingPathComponent("Library/Application Support/Dictation/Models/murmur-cleanup-2b-r4") },
                  { $0.appendingPathComponent("Library/Application Support/Dictation/Models/murmur-cleanup-2b-r5") },
                  { $0.appendingPathComponent("Library/Application Support/Dictation/Models/murmur-cleanup-2b-r6") }],
        confirmName: LocalCleanupIdentity.modelName,
        summaryLead: LocalCleanupIdentity.modelName,
        summaryTail: ["English", "LFM Open License v1.0"],
        placement: { _ in "Cleanup then runs on this Mac without the network." },
        removeTitle: "Remove the local cleanup model?",
        removeBody: { _, _ in "Cleanup falls back to the built-in rules until you download it again." },
        completed: "The model is downloaded and verified.",
        removed: "The local cleanup model was removed.")
}

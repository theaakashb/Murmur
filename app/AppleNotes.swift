import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// Meeting notes on Apple's on-device model, in the line format of MeetingNotes.swift. Dictation cleanup is AppleCleanup.swift.

extension AppleSystemModel {
    @Sendable static func notes(system: String, user: String, kind: NotesKind = .meeting) async throws -> String {
#if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return try await Native.notes(system: system, user: user, kind: kind) }
#endif
        throw ProviderError.modelUnavailable(.appleIntelligence, .deviceNotEligible)
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
extension Native {
    /// Meeting notes with guided generation: the on-device model breaks free-form formats, so a
    /// schema fixes the shape. The result is rendered in the notes reply format (MeetingNotes.swift),
    /// so grounding is the same on every route. A fresh session per call, like cleanup.
    /// Notes for one chunk are short. Without a cap, a few replies ran on for over 3 minutes
    /// (measured October 15, 2026). With a 5,000-character request (about 1,700 tokens) and the
    /// instructions, 1,200 still fits the 4,096-token context.
    static let maximumNotesTokens = 1_200

    @Sendable static func notes(system: String, user: String, kind: NotesKind = .meeting) async throws -> String {
        let int = DynamicGenerationSchema(type: Int.self), text = DynamicGenerationSchema(type: String.self)
        let cites = DynamicGenerationSchema.Property(name: "lines", description: "The L numbers of the lines it rests on", schema: DynamicGenerationSchema(arrayOf: int))
        let item = DynamicGenerationSchema(name: "Item", properties: [cites, .init(name: "text", schema: text)])
        let action = DynamicGenerationSchema(name: "Action", properties: [
            cites,
            .init(name: "owner", description: kind == .lecture ? "Leave empty" : "Who took it on, as named in the lines, or Me, or the other side’s speaker label as written in the lines (Them, Speaker 2 or a name)", schema: text, isOptional: true),
            .init(name: "due", description: kind == .lecture ? "Leave empty" : "When it is due, only if said", schema: text, isOptional: true),
            .init(name: "text", description: kind == .lecture ? "The perspective expressed" : "The task", schema: text),
        ])
        let root = DynamicGenerationSchema(name: "Notes", properties: [
            .init(name: "title", description: "At most 8 words, in sentence case: only the first word and names capitalized", schema: text),
            .init(name: "summary", description: "2 to 4 sentences", schema: text),
            // Generated in this order: decisions and action items before key points, so a reply that
            // reaches the token cap loses points, not commitments.
            .init(name: "decisions", description: kind == .lecture ? "Examples actually given in the lecture" : "Choices the group agreed on", schema: DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(referenceTo: "Item"), maximumElements: 10)),
            .init(name: "actions", description: kind == .lecture ? "Perspectives explicitly expressed in the lecture" : "Tasks someone committed to or accepted", schema: DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(referenceTo: "Action"), maximumElements: 12)),
            .init(name: "points", description: kind == .lecture ? "Concepts explained in the lecture" : "Key points, each a short phrase", schema: DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(referenceTo: "Item"), maximumElements: 8)),
        ])
        let session = LanguageModelSession(instructions: system)
        let content: GeneratedContent
        do {
            content = try await session.respond(to: user, schema: try GenerationSchema(root: root, dependencies: [item, action]),
                                           options: GenerationOptions(sampling: .greedy, maximumResponseTokens: maximumNotesTokens)).content
        } catch let error as LanguageModelSession.GenerationError {
            throw providerError(error)
        } catch is CancellationError {
            throw ProviderError.cancelled
        } catch {
            throw ProviderError.malformedResponse(.appleIntelligence)
        }
        func one(_ value: String?) -> String { (value ?? "").replacingOccurrences(of: "|", with: "/").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) }
        func lines(_ entry: GeneratedContent) -> String { ((try? entry.value([Int].self, forProperty: "lines")) ?? []).map { "L\($0)" }.joined(separator: " ") }
        func entries(_ key: String) -> [GeneratedContent] { (try? content.value([GeneratedContent].self, forProperty: key)) ?? [] }
        var out: [String] = []
        if let title = try? content.value(String.self, forProperty: "title") { out.append("TITLE | " + one(title)) }
        if let summary = try? content.value(String.self, forProperty: "summary") { out.append("SUMMARY | " + one(summary)) }
        for (key, kind) in [("decisions", "DECISION"), ("points", "POINT")] {
            for entry in entries(key) { out.append("\(kind) | \(lines(entry)) | " + one(try? entry.value(String.self, forProperty: "text"))) }
        }
        for entry in entries("actions") {
            let owner = one((try? entry.value(String?.self, forProperty: "owner")) ?? nil), due = one((try? entry.value(String?.self, forProperty: "due")) ?? nil)
            out.append("ACTION | \(lines(entry)) | \(owner.isEmpty ? "-" : owner) | \(due.isEmpty ? "-" : due) | " + one(try? entry.value(String.self, forProperty: "text")))
        }
        return out.joined(separator: "\n")
    }
}
#endif

import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// Apple's on-device system model through
// FoundationModels. Nothing to download, no key, and nothing leaves this Mac, so the route has no
// disclosure. Prompts come from `CleanupPrompt.build` unchanged. ProcessingCoordinator guards the
// output and falls back to local rules on any error, as for every provider route.
// The context is about 4,096 tokens, so ProcessingCoordinator cleans text of 600 words or more in
// sections of about 400. The Professional prompt is about 3,300 characters. Measured October 14,
// 2026: a single 900-word unpunctuated request did not exceed the context, but long text is slow
// (about 3 s per 100 words), and a context error would only fall back to local rules. Without FoundationModels (Linux checks) the model reports itself unavailable.

struct AppleCleanupProvider: CleanupProvider {
    let id = ProviderID.appleIntelligence
    /// Nil when the model can run. Checks inject a fixed status.
    var status: @Sendable () -> OnDeviceModelUnavailable? = AppleSystemModel.status
    /// One generation, no retry. Checks inject a fake model.
    var generate: @Sendable (CleanupMessages) async throws -> String = AppleSystemModel.respond
    /// ponytail: fixed caps keep prompt + a 400-word section inside Apple's ~4K-token window; size by token count if it still overflows.
    var shape: CleanupShape { CleanupShape(contextCaps: .init(selected: 400, clipboard: 400, window: 1_000), sectionTarget: 400, trustsModel: false, runsProfessional: false, selectionLimit: 3_000) }
    var disclosure: DataDisclosure {
        DataDisclosure(provider: id, stage: .cleanup, destinationHost: "Apple's on-device model", leavesDevice: [],
                       staysOnDevice: ["the transcript"], retentionNote: "")
    }

    func cleanup(_ messages: CleanupMessages) async throws -> String {
        if let reason = status() { throw ProviderError.modelUnavailable(id, reason) }
        return try await generate(messages)
    }

    func validate() async throws {
        if let reason = status() { throw ProviderError.modelUnavailable(id, reason) }
    }
}

enum AppleSystemModel {
    /// FoundationModels needs macOS 26; on older systems the route is unavailable and hidden.
    static var isSupported: Bool {
#if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return true }
#endif
        return false
    }

    @Sendable static func status() -> OnDeviceModelUnavailable? {
#if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return Native.status() }
#endif
        return .deviceNotEligible
    }

    @Sendable static func respond(_ messages: CleanupMessages) async throws -> String {
#if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return try await Native.respond(messages) }
#endif
        throw ProviderError.modelUnavailable(.appleIntelligence, .deviceNotEligible)
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
enum Native {
    @Sendable static func status() -> OnDeviceModelUnavailable? {
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.deviceNotEligible): return .deviceNotEligible
        case .unavailable(.appleIntelligenceNotEnabled): return .appleIntelligenceOff
        case .unavailable: return .modelNotReady
        }
    }

    /// A fresh session per call: a session keeps its transcript, which would fill the context.
    @Sendable static func respond(_ messages: CleanupMessages) async throws -> String {
        let session = LanguageModelSession(instructions: messages.system)
        do {
            return try await session.respond(to: messages.user, options: GenerationOptions(sampling: .greedy)).content
        } catch let error as LanguageModelSession.GenerationError {
            throw providerError(error)
        } catch is CancellationError {
            throw ProviderError.cancelled
        }
    }

    static func providerError(_ error: LanguageModelSession.GenerationError) -> ProviderError {
        let id = ProviderID.appleIntelligence
        switch error {
        case .exceededContextWindowSize: return .payloadTooLarge(id, limitBytes: nil)
        case .assetsUnavailable: return .modelUnavailable(id, .modelNotReady)
        case .guardrailViolation, .refusal: return .contentBlocked(id)
        case .rateLimited, .concurrentRequests: return .rateLimited(id, retryAfter: nil)
        default: return .malformedResponse(id)
        }
    }
}
#endif

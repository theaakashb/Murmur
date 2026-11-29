import Foundation

// API key UI strings and key validation.

enum KeyText {
    static let saved = "Key saved"
    static let none = "No key saved"
    static let invalid = "That doesn't look like an API key: it is empty or has spaces or unsupported characters. Nothing was saved."
    static let storeFailed = "The key could not be saved to the Keychain."
    static let removeFailed = "The key could not be removed from the Keychain."
    static let removed = "Key removed"
    static let checking = "Checking…"
    static let missing = "Save a key first."
    static let unreadable = "The saved key could not be read from the Keychain."

    /// Only active provider credentials appear in Settings.
    static let providers: [ProviderID] = [.customTranscription, .customCleanup]

    static let validated = "The custom API endpoint answered."
}

enum KeyCheck {
    /// One validation request (no tokens used). Returns a message with no key or response body.
    static func run(_ provider: ProviderID, key: APIKey?, apiBaseURL: String, transport: HTTPTransport? = nil) async -> String {
        do {
            var p = try OpenAICompatibleCleanupProvider(baseURL: apiBaseURL, model: "validation", apiKey: key, provider: .customAPI)
            if let transport { p.transport = transport }
            try await p.validate()
            return KeyText.validated
        } catch let error as ProviderError {
            return error.userMessage
        } catch {
            return ProviderError.network(provider).userMessage
        }
    }
}

import Foundation
import Security

// MARK: - Summary Engine

/// Handles post-call summarization via the Claude API (claude-haiku-4-5).
/// The API key is stored securely in the macOS Keychain.
class SummaryEngine {

    private static let keychainService = "com.callrecorder.apikey"
    private static let keychainAccount = "claude-api-key"

    // MARK: - API Key Management (Keychain)

    /// Returns whether a Claude API key is stored in the Keychain.
    func hasAPIKey() -> Bool {
        return getAPIKey() != nil
    }

    /// Retrieves the Claude API key from the macOS Keychain.
    /// - Returns: The API key string, or nil if not found.
    func getAPIKey() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess,
              let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else {
            return nil
        }
        return key
    }

    /// Saves the Claude API key to the macOS Keychain.
    /// - Parameter key: The API key to store.
    func saveAPIKey(_ key: String) throws {
        // Delete any existing entry first
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount
        ]
        SecItemDelete(deleteQuery as CFDictionary)

        // Validate key format before storing
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty, trimmedKey.hasPrefix("sk-ant-") else {
            throw SummaryError.invalidAPIKey
        }

        guard let data = trimmedKey.data(using: .utf8) else {
            throw SummaryError.invalidAPIKey
        }

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SummaryError.keychainSaveFailed
        }
    }

    /// Deletes the Claude API key from the macOS Keychain.
    func deleteAPIKey() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Summarization

    /// Summarizes a transcript using the Claude API and saves the result as a markdown file.
    /// - Parameters:
    ///   - transcript: The full transcript text to summarize.
    ///   - outputDirectory: The directory where the summary file will be saved.
    ///   - baseFilename: The base filename (without extension) for the summary file.
    /// - Returns: The URL of the generated summary markdown file.
    func summarize(transcript: String, outputDirectory: URL, baseFilename: String) async throws -> URL {
        guard let apiKey = getAPIKey() else {
            throw SummaryError.apiKeyNotFound
        }

        let summaryText = try await callClaudeAPI(transcript: transcript, apiKey: apiKey)

        let summaryURL = outputDirectory.appendingPathComponent("\(baseFilename)_summary.md")
        try summaryText.write(to: summaryURL, atomically: true, encoding: .utf8)

        return summaryURL
    }

    // MARK: - Claude API

    /// Calls the Claude API to generate a summary of the transcript.
    private func callClaudeAPI(transcript: String, apiKey: String) async throws -> String {
        let url = URL(string: "https://api.anthropic.com/v1/messages")!

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let systemPrompt = """
            You are a meeting summarizer. Given a transcript of a call or meeting, produce:
            1. A 3-sentence summary of the meeting
            2. Key decisions made during the meeting
            3. Action items with owners (if identifiable)

            Format the output as clean markdown with headers: ## Summary, ## Key Decisions, ## Action Items
            """

        let body: [String: Any] = [
            "model": "claude-haiku-4-5-20251001",
            "max_tokens": 1024,
            "system": systemPrompt,
            "messages": [
                [
                    "role": "user",
                    "content": "Please summarize this meeting transcript:\n\n\(transcript)"
                ]
            ]
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 60

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw SummaryError.networkError
        }

        guard httpResponse.statusCode == 200 else {
            let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw SummaryError.apiError(statusCode: httpResponse.statusCode, message: errorBody)
        }

        // Parse the Claude API response
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? [[String: Any]],
              let firstBlock = content.first,
              let text = firstBlock["text"] as? String else {
            throw SummaryError.invalidResponse
        }

        return text
    }
}

// MARK: - Errors

/// Errors that can occur during summarization.
enum SummaryError: LocalizedError {
    case apiKeyNotFound
    case invalidAPIKey
    case keychainSaveFailed
    case networkError
    case apiError(statusCode: Int, message: String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .apiKeyNotFound:
            return "Claude API key not found. Please add it in Settings."
        case .invalidAPIKey:
            return "The provided API key is invalid."
        case .keychainSaveFailed:
            return "Failed to save API key to Keychain."
        case .networkError:
            return "Network error while contacting Claude API."
        case .apiError(let code, let message):
            return "Claude API error (\(code)): \(message)"
        case .invalidResponse:
            return "Received an invalid response from the Claude API."
        }
    }
}

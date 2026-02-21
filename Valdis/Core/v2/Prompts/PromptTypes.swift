import Foundation

enum PromptMode: String, Codable, CaseIterable, Sendable {
    case text
    case voice
    case title
}

enum PromptLanguage: Codable, Equatable, Sendable {
    case appPreferred

    /// Returns the language code to insert into prompt templates.
    /// - Parameter appLanguageCode: Current `AppSettings.languageCode`.
    /// - Returns: Two-letter language code that downstream builders can embed into prompts.
    func resolve(appLanguageCode: String) -> String {
        appLanguageCode
    }
}

struct PromptChunk: Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable {
        case system
        case user
        case assistant
    }

    var role: Role
    var content: String
    var attachmentIDs: [UUID]

    init(role: Role, content: String, attachmentIDs: [UUID] = []) {
        self.role = role
        self.content = content
        self.attachmentIDs = attachmentIDs
    }
}

struct PromptEnvelope: Codable, Equatable, Sendable {
    var mode: PromptMode
    var language: PromptLanguage
    var systemPrompts: [PromptChunk]
    var history: [PromptChunk]
    var numKeepTokens: Int?
    var tokenCount: Int?

    init(
        mode: PromptMode,
        language: PromptLanguage,
        systemPrompts: [PromptChunk] = [],
        history: [PromptChunk] = [],
        numKeepTokens: Int? = nil,
        tokenCount: Int? = nil
    ) {
        self.mode = mode
        self.language = language
        self.systemPrompts = systemPrompts
        self.history = history
        self.numKeepTokens = numKeepTokens
        self.tokenCount = tokenCount
    }
}

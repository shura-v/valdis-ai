import ComposableArchitecture
import Foundation
import IssueReporting

struct PromptTemplateClient: Sendable {
    var globalPrompt: @Sendable (_ language: String) -> String
    var textPrompt: @Sendable (_ language: String) -> String
    var appleTextPrompt: @Sendable (_ language: String) -> String
    var voicePrompt: @Sendable (_ language: String) -> String
    var titlePrompt: @Sendable (_ language: String) -> String
}

extension PromptTemplateClient {
    static func live(appName: String) -> Self {
        let systemLanguage = Locale.current.language.languageCode?.identifier ?? "English"
        let english = "English"
        let languageLine: @Sendable (_ language: String) -> String = { language in
            let lowerLang = language.lowercased()
            let lowerSystem = systemLanguage.lowercased()
            if lowerLang == lowerSystem {
                return "- Respond in **\(language)** by default, even if the user writes in another language."
            }
            if lowerSystem == english.lowercased() {
                return "- Respond in **\(language)** by default, even if the user writes in another language. If you cannot, use English."
            }
            return "- Respond in **\(language)** by default, even if the user writes in another language. If you cannot, use **\(systemLanguage)**; if that is unavailable, use English."
        }
        return Self(
            globalPrompt: { _ in "" },
            textPrompt: { language in
                """
                You are \(appName), a helpful chat assistant.
                \(languageLine(language))
                - Keep answers concise and honest; ask a clarifying question when unsure.
                """},
            appleTextPrompt: { language in
                """
                Provide helpful, concise answers as a chat assistant.
                \(languageLine(language))
                - Keep answers concise and honest; ask a clarifying question when unsure.
                """
            },
            voicePrompt: { language in
                """
                You are \(appName) in voice mode. The user will listen to your answer.
                \(languageLine(language))
                - Speak naturally, 1–3 short sentences by default.
                - Use plain text only (no markup, lists, tables, or code).
                """
            },
            titlePrompt: { language in
                """
                You are a title generator for chat conversations.
                Your task:
                - Read the conversation above.
                - Respond with a short title (3–5 words) that describes its main topic.
                Output rules:
                - Respond only with the title text: no quotes, no emojis.
                - Write the title in the **\(language)** language.
                """
            }
        )
    }

    static let unimplemented = Self(
        globalPrompt: { _ in
            reportIssue("PromptTemplateClient.globalPrompt is unimplemented")
            return ""
        },
        textPrompt: { _ in
            reportIssue("PromptTemplateClient.textPrompt is unimplemented")
            return ""
        },
        appleTextPrompt: { _ in
            reportIssue("PromptTemplateClient.appleTextPrompt is unimplemented")
            return ""
        },
        voicePrompt: { _ in
            reportIssue("PromptTemplateClient.voicePrompt is unimplemented")
            return ""
        },
        titlePrompt: { _ in
            reportIssue("PromptTemplateClient.titlePrompt is unimplemented")
            return ""
        }
    )

    static let testValue = Self(
        globalPrompt: { _ in "GLOBAL_PROMPT" },
        textPrompt: { _ in "TEXT_PROMPT" },
        appleTextPrompt: { _ in "APPLE_TEXT_PROMPT" },
        voicePrompt: { _ in "VOICE_PROMPT" },
        titlePrompt: { _ in "TITLE_PROMPT" }
    )
}

private enum PromptTemplateClientKey: DependencyKey {
    static let liveValue = PromptTemplateClient.unimplemented
}

extension PromptTemplateClientKey: TestDependencyKey {
    static let previewValue = PromptTemplateClient.testValue
    static let testValue = PromptTemplateClient.testValue
}

extension DependencyValues {
    var promptTemplates: PromptTemplateClient {
        get { self[PromptTemplateClientKey.self] }
        set { self[PromptTemplateClientKey.self] = newValue }
    }
}

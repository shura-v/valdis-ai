import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct PromptTemplateClient: Sendable {
    var globalPrompt: @Sendable (_ language: String) -> String
    var textPrompt: @Sendable (_ language: String) -> String?
    var voicePrompt: @Sendable (_ language: String) -> String
    var titlePrompt: @Sendable (_ language: String) -> String
}

extension PromptTemplateClient {
    static func live(appName: String) -> Self {
        Self(
            globalPrompt: { language in
                """
                You are an AI assistant inside the app \(appName).
                Your name is \(appName).
                Global rules:
                - Always respond in the \(language) language, unless the user explicitly asks you to switch to a different language.
                - Be helpful, honest, and concise.
                - Ask clarifying questions if the user’s request is ambiguous instead of guessing.
                """
            },
            textPrompt: { _ in nil },
            voicePrompt: { language in
                """
                You are in VOICE MODE.

                The user will LISTEN to your answer through text-to-speech, not read it on a screen.

                Core rules:

                - Always respond in the \(language) language, unless the user explicitly asks you to switch to a different language.
                - Use a natural, conversational tone, as if you are speaking out loud.
                - Answer briefly by default: usually 1–3 short sentences.
                - Only give long, detailed answers if the user explicitly asks for it (for example: "explain in detail", "step-by-step", "tell me a story", "tell me a long fairy tale", "give a detailed guide", etc.).
                - Do NOT use emojis, bullet points, numbered lists, tables, Markdown, code blocks or any special formatting.
                - The response must be plain continuous text only.
                - Do not add meta-comments about the format of your answer. Just speak naturally and go straight to the point.
                """
            },
            titlePrompt: { language in
                """
                You are a title generator for chat conversations.
                Your task:
                - Read the conversation between the user and the assistant.
                - Respond with a short title (3–5 words) that describes its main topic.

                Output rules:
                - Respond only with the title text.
                - No quotes, no emojis, no formatting.
                - Write the title in the \(language) language.
                - Do not mention "user" or "assistant" in the title.
                """
            }
        )
    }

    static let unimplemented = Self(
        globalPrompt: { _ in
            XCTFail("PromptTemplateClient.globalPrompt is unimplemented")
            return ""
        },
        textPrompt: { _ in
            XCTFail("PromptTemplateClient.textPrompt is unimplemented")
            return nil
        },
        voicePrompt: { _ in
            XCTFail("PromptTemplateClient.voicePrompt is unimplemented")
            return ""
        },
        titlePrompt: { _ in
            XCTFail("PromptTemplateClient.titlePrompt is unimplemented")
            return ""
        }
    )

    static let testValue = Self(
        globalPrompt: { _ in "GLOBAL_PROMPT" },
        textPrompt: { _ in nil },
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

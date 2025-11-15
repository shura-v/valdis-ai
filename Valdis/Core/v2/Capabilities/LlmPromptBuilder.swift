import Foundation

protocol LlmPromptBuilder: Sendable {
    associatedtype Message: Sendable

    func makeMessages(
        history: [MessageSnapshot],
        params: LLMParams?
    ) -> [Message]
}

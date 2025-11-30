import Foundation

protocol LlmPromptBuilder: Sendable {
    associatedtype Message: Sendable

    func makeMessages(envelope: PromptEnvelope) -> [Message]
}

import Foundation

struct InferenceEventResultCollector: Sendable {
    func collectResult(
        from events: AsyncStream<InferenceEvent>
    ) async -> LlmResponseResult? {
        for await event in events {
            switch event {
            case let .completed(message, completion):
                return .completed(message: message, completion: completion)
            case let .failed(payload):
                return .failed(payload)
            case let .cancelled(payload):
                return .cancelled(payload)
            }
        }

        return nil
    }
}

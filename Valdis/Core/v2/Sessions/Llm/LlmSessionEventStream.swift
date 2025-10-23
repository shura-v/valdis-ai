import Foundation

extension AsyncStream where Element == ServerBackedSessionEvent {
    func mapToLlmSessionEvents() -> AsyncStream<LlmSessionEvent> {
        AsyncStream<LlmSessionEvent> { continuation in
            let task = Task {
                for await sessionEvent in self {
                    continuation.yield(LlmSessionEvent(sessionEvent: sessionEvent))
                }
                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

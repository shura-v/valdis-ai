import Foundation

enum TransportError: Error, Equatable, Sendable {
    case timedOut
    case droppedPayload
    case localFailure(String)
    case codecFailure(ServerBackedCodecError)
    case invalidCommandContext(expected: String)
}

extension TransportError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .timedOut:
            return "Transport operation timed out"
        case .droppedPayload:
            return "Transport dropped payload due to backpressure"
        case let .localFailure(message):
            return message
        case let .codecFailure(error):
            return error.errorDescription
        case let .invalidCommandContext(expected):
            return "Invalid command for transport. Expected \(expected)."
        }
    }
}

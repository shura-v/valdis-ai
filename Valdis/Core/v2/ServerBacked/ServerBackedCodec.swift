import Foundation
import Logging

struct ServerBackedCodec: Sendable {
    private let logger: Logger

    init(logger: Logger = Logger(label: "ServerBackedCodec")) {
        self.logger = logger
    }

    // MARK: - Decode

    func decodeEvent(from data: Data) -> Result<ServerBackedEvent, ServerBackedCodecError> {
        do {
            let envelope = try ServerBackedJSON.makeDecoder().decode(ServerBackedEnvelope.self, from: data)
            return .success(decodeEvent(from: envelope))
        } catch {
            logger.error("Failed to decode envelope", metadata: ["error": "\(error)"])
            return .failure(.envelopeDecodingFailed(String(describing: error)))
        }
    }

    func decodeEvent(from envelope: ServerBackedEnvelope) -> ServerBackedEvent {
        let decoder = ServerBackedJSON.makeDecoder()
        let payload = envelope.payload
        switch envelope.kind {
        case .error:
            do {
                return .error(try decoder.decode(ServerBackedErrorEvent.self, from: payload))
            } catch {
                logger.warning("Failed to decode error payload", metadata: ["error": "\(error)"])
                return .unknown(.init(kind: envelope.kind.rawValue, payload: payload))
            }

        case .conversationCreated:
            do {
                return .conversationCreated(
                    try decoder.decode(ServerBackedConversationCreatedEvent.self, from: payload)
                )
            } catch {
                logger.warning(
                    "Failed to decode conversation.created",
                    metadata: ["error": "\(error)"]
                )
                return .unknown(.init(kind: envelope.kind.rawValue, payload: payload))
            }

        case .conversationUpdated:
            do {
                return .conversationUpdated(
                    try decoder.decode(ServerBackedConversationUpdatedEvent.self, from: payload)
                )
            } catch {
                logger.warning(
                    "Failed to decode conversation.updated",
                    metadata: ["error": "\(error)"]
                )
                return .unknown(.init(kind: envelope.kind.rawValue, payload: payload))
            }

        case .conversationDeleted:
            do {
                return .conversationDeleted(
                    try decoder.decode(ServerBackedConversationDeletedEvent.self, from: payload)
                )
            } catch {
                logger.warning(
                    "Failed to decode conversation.deleted",
                    metadata: ["error": "\(error)"]
                )
                return .unknown(.init(kind: envelope.kind.rawValue, payload: payload))
            }

        case .providerTagsRequest:
            logger.warning(
                "Received provider.tags.request from server; treating as unknown",
                metadata: ["payload": "\(String(data: payload, encoding: .utf8) ?? "<non-utf8>")"]
            )
            return .unknown(.init(kind: envelope.kind.rawValue, payload: payload))

        case .providerTagsResponse:
            do {
                return .providerTagsResponse(
                    try decoder.decode(ServerBackedProviderTagsResponseEvent.self, from: payload)
                )
            } catch {
                logger.warning(
                    "Failed to decode provider tags response",
                    metadata: ["error": "\(error)"]
                )
                return .unknown(.init(kind: envelope.kind.rawValue, payload: payload))
            }

        case .llmMessageCreated:
            do {
                return .llm(
                    .messageCreated(try decoder.decode(ServerBackedLLMMessageCreatedEvent.self, from: payload))
                )
            } catch {
                logger.warning("Failed to decode llm.message.created", metadata: ["error": "\(error)"])
                return .unknown(.init(kind: envelope.kind.rawValue, payload: payload))
            }

        case .llmResponseCreated:
            do {
                return .llm(
                    .responseCreated(try decoder.decode(ServerBackedLLMResponseCreatedEvent.self, from: payload))
                )
            } catch {
                logger.warning("Failed to decode llm.response.created", metadata: ["error": "\(error)"])
                return .unknown(.init(kind: envelope.kind.rawValue, payload: payload))
            }

        case .llmResponseCompleted:
            do {
                return .llm(
                    .responseCompleted(try decoder.decode(ServerBackedLLMResponseCompletedEvent.self, from: payload))
                )
            } catch {
                logger.warning("Failed to decode llm.response.completed", metadata: ["error": "\(error)"])
                return .unknown(.init(kind: envelope.kind.rawValue, payload: payload))
            }

        case .llmResponseFailed:
            do {
                return .llm(
                    .responseFailed(try decoder.decode(ServerBackedLLMResponseFailedEvent.self, from: payload))
                )
            } catch {
                logger.warning("Failed to decode llm.response.failed", metadata: ["error": "\(error)"])
                return .unknown(.init(kind: envelope.kind.rawValue, payload: payload))
            }

        case .llmResponseCancelled:
            do {
                return .llm(
                    .responseCancelled(try decoder.decode(ServerBackedLLMResponseCancelledEvent.self, from: payload))
                )
            } catch {
                logger.warning("Failed to decode llm.response.cancelled", metadata: ["error": "\(error)"])
                return .unknown(.init(kind: envelope.kind.rawValue, payload: payload))
            }

        case let .custom(rawKind):
            logger.notice("Unknown server-backed kind", metadata: ["kind": "\(rawKind)"])
            return .unknown(.init(kind: rawKind, payload: payload))
        }
    }

    // MARK: - Encode

    func encodeEvent(_ event: ServerBackedEvent) -> Result<Data, ServerBackedCodecError> {
        do {
            let envelope = try makeEnvelope(from: event)
            let data = try ServerBackedJSON.makeEncoder().encode(envelope)
            return .success(data)
        } catch let error as ServerBackedCodecError {
            return .failure(error)
        } catch {
            return .failure(.eventEncodingFailed(String(describing: error)))
        }
    }

    func makeEnvelope(from event: ServerBackedEvent) throws -> ServerBackedEnvelope {
        let encoder = ServerBackedJSON.makeEncoder()
        switch event {
        case let .error(payload):
            return .init(kind: .error, payload: try encoder.encode(payload))

        case .conversationCreated,
             .conversationUpdated,
             .conversationDeleted:
            throw ServerBackedCodecError.eventEncodingFailed("Encoding conversation events is unsupported")

        case let .providerTagsResponse(payload):
            return .init(kind: .providerTagsResponse, payload: try encoder.encode(payload))

        case let .llm(payload):
            return .init(kind: payload.kind, payload: try payload.encode(with: encoder))

        case let .command(envelope):
            return .init(kind: .custom(envelope.type.rawValue), payload: envelope.payload)

        case let .unknown(payload):
            return .init(kind: .custom(payload.kind), payload: payload.payload)
        }
    }
}

// MARK: - Helpers

extension ServerBackedLLMEvent {
    fileprivate var kind: ServerBackedKind {
        switch self {
        case .messageCreated:
            return .llmMessageCreated
        case .responseCreated:
            return .llmResponseCreated
        case .responseCompleted:
            return .llmResponseCompleted
        case .responseFailed:
            return .llmResponseFailed
        case .responseCancelled:
            return .llmResponseCancelled
        }
    }

    fileprivate func encode(with encoder: JSONEncoder) throws -> Data {
        switch self {
        case let .messageCreated(event):
            return try encoder.encode(event)
        case let .responseCreated(event):
            return try encoder.encode(event)
        case let .responseCompleted(event):
            return try encoder.encode(event)
        case let .responseFailed(event):
            return try encoder.encode(event)
        case let .responseCancelled(event):
            return try encoder.encode(event)
        }
    }
}

enum ServerBackedCodecError: Error, Sendable, Equatable {
    case envelopeDecodingFailed(String)
    case eventEncodingFailed(String)
}

extension ServerBackedCodecError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case let .envelopeDecodingFailed(message):
            return "Failed to decode server envelope: \(message)"
        case let .eventEncodingFailed(message):
            return "Failed to encode server event: \(message)"
        }
    }
}

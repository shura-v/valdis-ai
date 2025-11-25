import Foundation
import Logging

extension ServerBackedMessageFacet {
    internal func conversationMetadata(
        _ conversationId: UUID,
        extra: Logger.Metadata = [:]
    ) -> Logger.Metadata {
        var metadata = extra
        metadata["conversationId"] = uuidMetadata(conversationId)
        return metadata
    }

    internal func uuidMetadata(_ id: UUID) -> Logger.MetadataValue {
        .string(id.uuidString.lowercased())
    }

    internal func boolMetadata(_ value: Bool) -> Logger.MetadataValue {
        .string(value ? "true" : "false")
    }

    internal func conversationStateMetadata(_ state: ConversationState) -> Logger.MetadataValue {
        switch state {
        case .idle:
            return .string("idle")
        case .streaming:
            return .string("streaming")
        case let .error(message):
            return .string("error:\(message)")
        }
    }
}

import Foundation
import Logging

enum ConversationRenderLogger {
    static let logger = Logger(label: "ChatConversationView.Render")

    static func logRendered(_ message: MessageSnapshot) {
        logger.debug(
            "render_message",
            metadata: [
                "id": .string(message.id.uuidString),
                "conversationId": .string(message.conversationId.uuidString),
                "role": .string(message.role.rawValue),
                "isDeleted": .string(message.isDeleted ? "true" : "false"),
                "createdAt": .string(message.createdAt.ISO8601Format()),
                "seq": .stringConvertible(message.seq)
            ]
        )
    }
}

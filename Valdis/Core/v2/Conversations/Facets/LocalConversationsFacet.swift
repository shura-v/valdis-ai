import Foundation
import Logging

actor LocalConversationsFacet: LlmConversationsFacet {
    private let conversations: ConversationsClient
    private let conversationDeletion: ConversationDeletionClient
    private let eventEmitter: any RealtimeEventEmitting
    typealias DeletionScope = @Sendable (UUID, @escaping @Sendable () async throws -> Void) async throws -> Void
    private let withConversationDeletion: DeletionScope
    private let dateProvider: DateProvider
    private let logger: Logger

    init(
        conversations: ConversationsClient,
        conversationDeletion: ConversationDeletionClient = .unimplemented,
        eventEmitter: any RealtimeEventEmitting,
        withConversationDeletion: @escaping DeletionScope,
        dateProvider: DateProvider,
        logger: Logger = Logger(label: "Conversations.LocalConversationsFacet")
    ) {
        self.conversations = conversations
        self.conversationDeletion = conversationDeletion
        self.eventEmitter = eventEmitter
        self.withConversationDeletion = withConversationDeletion
        self.dateProvider = dateProvider
        self.logger = logger
    }

    func createConversation(id: UUID, title: String?) async throws {
        let now = dateProvider.now()
        try await conversations.createWithId(id, title, now, .idle)
        let snapshot = try await conversations.snapshot(id)
        await emitConversationUpdated(snapshot, source: "createConversation")
    }

    func editConversation(id: UUID, title: String?) async throws {
        logger.info(
            "Local conversation edit requested",
            metadata: [
                "conversationId": .string(id.uuidString),
                "title": .string(title ?? "")
            ]
        )
        let snapshot = try await conversations.rename(id, title)
        await emitConversationUpdated(snapshot, source: "editConversation")
    }

    func deleteConversation(id: UUID) async throws {
        logger.info(
            "Local conversation delete requested",
            metadata: ["conversationId": .string(id.uuidString)]
        )
        try await withConversationDeletion(id) { [conversationDeletion, eventEmitter, logger] in
            guard let snapshot = try await conversationDeletion.deleteConversation(id) else {
                logger.warning(
                    "Local conversation delete skipped: not found",
                    metadata: ["conversationId": .string(id.uuidString)]
                )
                throw LocalConversationsFacetError.conversationNotFound
            }
            await eventEmitter.sendConversationDeleted(conversationId: snapshot.id)
        }
        logger.info(
            "Local conversation delete completed",
            metadata: ["conversationId": .string(id.uuidString)]
        )
    }

}

enum LocalConversationsFacetError: LocalizedError, Equatable, Sendable {
    case conversationNotFound

    var errorDescription: String? {
        switch self {
        case .conversationNotFound:
            return "Conversation not found."
        }
    }
}

private extension LocalConversationsFacet {
    func emitConversationUpdated(
        _ snapshot: ConversationSnapshot?,
        source: String
    ) async {
        guard let snapshot else {
            logger.debug(
                "Skipping conversation.updated emission: snapshot missing",
                metadata: ["source": .string(source)]
            )
            return
        }
        await eventEmitter.sendConversationStateChanged(ConversationDTO(snapshot: snapshot))
    }
}

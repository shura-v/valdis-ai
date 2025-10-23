import Foundation
import Logging

/// Provides conversation management commands for LLM providers that own server-backed history.
///
/// The client supplies globally unique identifiers and expects the transport to echo the same
/// values in acknowledgements and subsequent events. This keeps offline replays safe and lets the
/// queueing layer deduplicate by identifier.
protocol LlmConversationsFacet: Sendable {
    /// Creates a conversation using the client-generated identifier and optional title.
    ///
    /// - Parameters:
    ///   - id: Client-generated conversation identifier (`UUIDv7`/`ULID`). The server must echo
    ///     the same identifier verbatim in its acknowledgement and follow-up events.
    ///   - title: Optional display title supplied by the client.
    ///
    /// - Important: Message creation must reuse the client-provided `message.id`. Server-generated
    ///   identifiers are rejected to keep history replay deterministic.
    func createConversation(id: UUID, title: String?) async throws

    /// Deletes the conversation identified by the client-generated identifier. The transport must
    /// echo the same identifier in its acknowledgement so retries remain idempotent.
    func deleteConversation(id: UUID) async throws
}

struct NoopConversationsFacet: LlmConversationsFacet {
    private let logger: Logger

    init(logger: Logger = Logger(label: "Providers.NoopConversationsFacet")) {
        self.logger = logger
    }

    func createConversation(id: UUID, title: String?) async throws {
        logger.warning(
            "Ignoring createConversation for client-authority provider",
            metadata: ["conversationId": "\(id)", "title": title ?? "<nil>"]
        )
    }

    func deleteConversation(id: UUID) async throws {
        logger.warning(
            "Ignoring deleteConversation for client-authority provider",
            metadata: ["conversationId": "\(id)"]
        )
    }
}

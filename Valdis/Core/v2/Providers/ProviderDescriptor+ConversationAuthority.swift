import Foundation

extension ProviderDescriptor {
    /// Returns the authority model that owns canonical conversation history for this provider.
    ///
    /// - Returns: `.server` for server-backed descriptors where the remote runtime controls
    ///   history and must echo client identifiers; `.client` for every other provider kind
    ///   where the local client is the source of truth.
    var conversationAuthority: ConversationAuthority {
        switch kind {
        case .serverBacked:
            return .server
        case .ollama, .apple, .whisper:
            return .client
        }
    }
}

import Foundation

struct LlmRealtimeContext: Sendable {
    let conversationRepo: ConversationRepo
    let messageRepo: MessageRepo
    let runtimeStore: ConversationRuntimeStore
    let idGenerator: IdGenerator
    let dateProvider: DateProvider
    let eventEmitter: any RealtimeEventEmitting
    let capabilitySessions: CapabilitySessionsClient
    let inferenceSessions: InferenceSessionsClient
    let capabilitySessionRegistry: CapabilitySessionRegistryClient
}

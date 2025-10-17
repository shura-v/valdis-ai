//
//  LLMProvider.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import Foundation

protocol ConversationRepository: Sendable {
    func snapshot(_ id: UUID) async throws -> ConversationSnapshot?
    func markActivity(conversationId: UUID, at date: Date) async throws
    func updateState(conversationId: UUID, state: ConversationState) async throws
}

protocol MessageRepository: Sendable {
    func getSnapshot(_ id: UUID) async throws -> MessageSnapshot?
    func insert(_ value: MessageSnapshot) async throws
}

protocol GraphRunning: Sendable {
    func run(runId: String, conversationId: UUID, model: String, params: LLMParams?) async throws -> String
}

struct LLMProviderRealtimeContext {
    let conversationRepo: any ConversationRepository
    let messageRepo: any MessageRepository
    let inferenceStore: InferenceContextStore
    let graphRunner: any GraphRunning
    let uuidGenerator: UUIDGenerator
    let dateProvider: DateProvider
    let eventEmitter: any RealtimeEventEmitting
}

protocol LLMProvider: Sendable {
    func probeConnection() async throws
    func listModels() async throws -> [String]
    /// Start a streaming completion for a specific model and prompt parts.
    /// The returned stream MUST finish when the consuming Task is cancelled.
    /// (Implementers should check Task.isCancelled and cancel underlying network work.)
    ///
    /// > Note: архитектура постепенно двигается к тому, что `LLMProvider`
    /// > владеет не только сетевым клиентом, но и локальными репозиториями/
    /// > транспортом. Пока интерфейс остаётся минимальным; новые методы (напр.,
    /// > для подготовки бесед и публикации `conversation.message.create`) будут
    /// > добавляться по мере выноса логики из `ChatConversationService`.
    func startStreamingCompletion(model: String, promptParts: [String]) -> AsyncThrowingStream<LLMStreamEvent, Error>
    func configureRealtimeContext(_ context: LLMProviderRealtimeContext)
    func handleProviderResponseCreate(_ event: ProviderResponseCreateEvent, connectionId: UUID) async
}

extension LLMProvider {
    func startStreamingCompletion(model: String, prompt: String) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        startStreamingCompletion(model: model, promptParts: [prompt])
    }

    func complete(model: String, promptParts: [String]) async throws -> String {
        let stream = startStreamingCompletion(model: model, promptParts: promptParts)
        var aggregated = ""

        do {
            for try await event in stream {
                if Task.isCancelled {
                    throw CancellationError()
                }

                switch event {
                case .token(let token):
                    aggregated.append(token.textChunk)
                case .done:
                    return aggregated
                }
            }

            return aggregated
        } catch {
            throw error
        }
    }

    func configureRealtimeContext(_ context: LLMProviderRealtimeContext) {
        // Default implementation does nothing.
    }

    func handleProviderResponseCreate(_ event: ProviderResponseCreateEvent, connectionId: UUID) async {
        // Default implementations can ignore realtime events.
    }
}

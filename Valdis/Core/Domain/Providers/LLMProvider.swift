//
//  LLMProvider.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import Foundation


struct LLMProviderRealtimeContext {
    let conversationRepo: ConversationRepo
    let messageRepo: MessageRepo
    let inferenceStore: InferenceContextStore
    let graphRunner: GraphRunner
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
    /// > добавляться по мере выноса логики из `ChatConversationFeature`.
    func startStreamingCompletion(model: String, promptParts: [String]) -> AsyncThrowingStream<LLMStreamEvent, Error>
    func handleProviderResponseCreate(
        _ event: ProviderResponseCreateEvent,
        connectionId: UUID,
        context: LLMProviderRealtimeContext
    ) async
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

    func handleProviderResponseCreate(
        _ event: ProviderResponseCreateEvent,
        connectionId: UUID,
        context: LLMProviderRealtimeContext
    ) async {
        // Default implementations can ignore realtime events.
    }
}

//
//  InferenceWorkflowRunner.swift
//  Valdis
//
//  Created by OpenAI's ChatGPT on 2024.
//

import Foundation
import Logging

protocol InferenceWorkflowRunning: Sendable {
    func handleProviderResponseCreate(
        event: ProviderResponseCreateEvent,
        connectionId: UUID,
        provider: any InferenceWorkflowProvider,
        context: LLMProviderRealtimeContext
    ) async
}

protocol InferenceWorkflowProvider: AnyObject, Sendable {
    func runInference(
        conversationId: UUID,
        inferenceId: UUID,
        model: String,
        params: LLMParams?,
        context: LLMProviderRealtimeContext
    ) async throws -> String

    func failureMessage(for error: Error) -> String
}

final class InferenceWorkflowRunner: InferenceWorkflowRunning {
    private let logger = Logger(label: "InferenceWorkflowRunner")

    func handleProviderResponseCreate(
        event: ProviderResponseCreateEvent,
        connectionId: UUID,
        provider: any InferenceWorkflowProvider,
        context: LLMProviderRealtimeContext
    ) async {
        let conversationRepo = context.conversationRepo
        let messageRepo = context.messageRepo
        let inferenceStore = context.inferenceStore
        let eventEmitter = context.eventEmitter
        let now = context.dateProvider.now()

        logger.debug(
            "Starting provider response handling",
            metadata: [
                "connectionId": .string(connectionId.uuidString),
                "conversationId": .string(event.conversation_id.uuidString),
                "messageCount": .stringConvertible(event.messages.count)
            ]
        )

        do {
            let conversationId = event.conversation_id
            var conversation = try await conversationRepo.snapshot(conversationId)

            if conversation == nil {
                logger.warning(
                    "Conversation missing during provider response; creating a placeholder",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )

                do {
                    try await conversationRepo.create(
                        id: conversationId,
                        createdAt: now,
                        state: .sending
                    )
                    conversation = try await conversationRepo.snapshot(conversationId)
                } catch {
                    logger.error(
                        "Failed to create placeholder conversation",
                        metadata: [
                            "conversationId": .string(conversationId.uuidString),
                            "error": .string(String(describing: error))
                        ]
                    )
                }
            }

            guard let conversation else {
                logger.error(
                    "Conversation not found during provider response",
                    metadata: ["conversationId": .string(event.conversation_id.uuidString)]
                )
                await eventEmitter.sendError(
                    msg: "Conversation not found",
                    ws: nil,
                    connectionId: connectionId,
                    details: [
                        "conversation_id": event.conversation_id.uuidString,
                        "type": RealtimeEventType.providerResponseCreate.rawValue
                    ]
                )
                return
            }

            let hadActiveInference = await inferenceStore.hasActiveInference(for: conversationId)
            let isErrorState: Bool
            if case .error = conversation.state {
                isErrorState = true
            } else {
                isErrorState = false
            }

            if event.messages.isEmpty,
               hadActiveInference,
               isErrorState == false {
                logger.debug(
                    "Empty payload received with active inference",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                return
            }

            logger.debug(
                "Marking conversation activity",
                metadata: ["conversationId": .string(conversationId.uuidString)]
            )
            try await conversationRepo.markActivity(conversationId: conversationId, at: now)

            var ignoredMessageIds: [UUID] = []
            var createdMessages: [MessageSnapshot] = []
            var offset: TimeInterval = 0

            logger.debug(
                "Processing provider message payloads",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "messageCount": .stringConvertible(event.messages.count)
                ]
            )

            let isRetryRequest = event.messages.isEmpty

            for (index, payload) in event.messages.enumerated() {
                logger.debug(
                    "Processing provider payload",
                    metadata: [
                        "conversationId": .string(conversationId.uuidString),
                        "payloadIndex": .stringConvertible(index + 1),
                        "total": .stringConvertible(event.messages.count),
                        "messageId": .string(payload.id.uuidString)
                    ]
                )

                let trimmed = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.isEmpty == false else {
                    logger.debug(
                        "Skipping empty provider payload",
                        metadata: ["messageId": .string(payload.id.uuidString)]
                    )
                    continue
                }

                if try await messageRepo.getSnapshot(payload.id) != nil {
                    logger.debug(
                        "Provider payload already exists",
                        metadata: ["messageId": .string(payload.id.uuidString)]
                    )
                    ignoredMessageIds.append(payload.id)
                    continue
                }

                let createdAt = now.addingTimeInterval(offset)
                let message = MessageSnapshot(
                    id: payload.id,
                    conversationId: conversationId,
                    seq: 0,
                    role: .user,
                    text: trimmed,
                    createdAt: createdAt,
                    updatedAt: createdAt
                )

                logger.debug(
                    "Inserting provider payload",
                    metadata: [
                        "messageId": .string(payload.id.uuidString),
                        "textLength": .stringConvertible(trimmed.count)
                    ]
                )
                try await messageRepo.insert(message)
                createdMessages.append(message)
                offset += 0.001
            }

            logger.debug(
                "Completed provider payload processing",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "created": .stringConvertible(createdMessages.count),
                    "ignored": .stringConvertible(ignoredMessageIds.count)
                ]
            )

            for ignoredId in ignoredMessageIds {
                logger.debug(
                    "Sending ignored notification",
                    metadata: [
                        "conversationId": .string(conversationId.uuidString),
                        "messageId": .string(ignoredId.uuidString)
                    ]
                )
                await eventEmitter.sendConversationMessageIgnored(id: ignoredId, connectionId: connectionId)
            }

            if createdMessages.isEmpty {
                logger.debug(
                    "No provider messages created",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                if isRetryRequest == false {
                    if hadActiveInference {
                        logger.debug(
                            "Active inference already running",
                            metadata: ["conversationId": .string(conversationId.uuidString)]
                        )
                        return
                    }
                    logger.debug(
                        "No active inference to resume",
                        metadata: ["conversationId": .string(conversationId.uuidString)]
                    )
                    return
                }
            } else {
                logger.debug(
                    "Broadcasting created provider messages",
                    metadata: [
                        "conversationId": .string(conversationId.uuidString),
                        "count": .stringConvertible(createdMessages.count)
                    ]
                )
                let userDTOs = createdMessages.map { MessageDTO(snapshot: $0) }
                for dto in userDTOs {
                    logger.debug(
                        "Sending message created event",
                        metadata: [
                            "conversationId": .string(conversationId.uuidString),
                            "messageId": .string(dto.id.uuidString)
                        ]
                    )
                    try await eventEmitter.sendConversationMessageCreated(
                        dto,
                        conversationId: conversationId,
                        initiating: connectionId
                    )
                }
            }

            if await inferenceStore.hasActiveInference(for: conversationId) {
                logger.debug(
                    "Cancelling existing inference",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                await inferenceStore.cancel(conversationId: conversationId)
            }

            let inferenceId = context.uuidGenerator.next()
            logger.debug(
                "Starting new inference",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "inferenceId": .string(inferenceId.uuidString)
                ]
            )
            await inferenceStore.setActive(conversationId: conversationId, inferenceId: inferenceId)
            await applyConversationState(conversationId, state: .streaming, context: context)
            await startInference(
                provider: provider,
                context: context,
                conversationId: conversationId,
                inferenceId: inferenceId,
                model: event.model,
                params: event.params
            )

            logger.debug(
                "Completed provider response handling",
                metadata: ["conversationId": .string(conversationId.uuidString)]
            )
        } catch {
            let details: [String: String] = [
                "error": String(describing: error),
                "conversation_id": event.conversation_id.uuidString,
                "type": RealtimeEventType.providerResponseCreate.rawValue
            ]
            await eventEmitter.sendError(
                msg: "Failed to handle provider.response.create",
                ws: nil,
                connectionId: connectionId,
                details: details
            )
        }
    }

    // MARK: - Private helpers

    private func startInference(
        provider: any InferenceWorkflowProvider,
        context: LLMProviderRealtimeContext,
        conversationId: UUID,
        inferenceId: UUID,
        model: String,
        params: LLMParams?
    ) async {
        let task = Task {
            do {
                let text = try await provider.runInference(
                    conversationId: conversationId,
                    inferenceId: inferenceId,
                    model: model,
                    params: params,
                    context: context
                )
                let stillActive = await context.inferenceStore.matches(conversationId: conversationId, inferenceId: inferenceId)
                guard stillActive else { return }
                try await handleInferenceSuccess(
                    conversationId: conversationId,
                    inferenceId: inferenceId,
                    text: text,
                    context: context
                )
            } catch {
                let stillActive = await context.inferenceStore.matches(conversationId: conversationId, inferenceId: inferenceId)
                guard stillActive else { return }
                await handleInferenceFailure(
                    provider: provider,
                    conversationId: conversationId,
                    inferenceId: inferenceId,
                    error: error,
                    context: context
                )
            }
        }
        await context.inferenceStore.attachTask(conversationId: conversationId, inferenceId: inferenceId, task: task)
    }

    private func handleInferenceSuccess(
        conversationId: UUID,
        inferenceId: UUID,
        text: String,
        context: LLMProviderRealtimeContext
    ) async throws {
        let now = context.dateProvider.now()
        let assistantMessage = MessageSnapshot(
            id: context.uuidGenerator.next(),
            conversationId: conversationId,
            seq: 0,
            role: .assistant,
            text: text,
            createdAt: now,
            updatedAt: now
        )
        try await context.messageRepo.insert(assistantMessage)
        let dto = MessageDTO(snapshot: assistantMessage)
        try await context.eventEmitter.sendConversationMessageCreated(
            dto,
            conversationId: conversationId,
            initiating: nil
        )
        try await context.conversationRepo.markActivity(conversationId: conversationId, at: now)
        await applyConversationState(conversationId, state: .idle, context: context)
        _ = await context.inferenceStore.clear(conversationId: conversationId, inferenceId: inferenceId)
    }

    private func handleInferenceFailure(
        provider: any InferenceWorkflowProvider,
        conversationId: UUID,
        inferenceId: UUID,
        error: Error,
        context: LLMProviderRealtimeContext
    ) async {
        let message = provider.failureMessage(for: error)
        await applyConversationState(conversationId, state: .error(message), context: context)
        _ = await context.inferenceStore.clear(conversationId: conversationId, inferenceId: inferenceId)
    }

    private func applyConversationState(
        _ conversationId: UUID,
        state: ConversationState,
        context: LLMProviderRealtimeContext
    ) async {
        do {
            try await context.conversationRepo.updateState(conversationId: conversationId, state: state)
            if let snapshot = try await context.conversationRepo.snapshot(conversationId) {
                let dto = ConversationDTO(snapshot: snapshot)
                await context.eventEmitter.sendConversationStateChanged(dto, excluding: nil)
            }
        } catch {
            logger.error(
                "Failed to update conversation state",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }
}

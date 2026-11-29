import Foundation
import Logging

struct StatefulPromptAssemblerPassthrough: StatefulPromptAssembling {
    func assembleStatefulPrompt(
        for request: InferenceRequest,
        mode: PromptMode,
        inferenceId: UUID
    ) async -> StatefulPrompt? {
        nil
    }
}

extension InferenceRunner {
    func runStateful(
        request: InferenceRequest,
        requestId: UUID,
        replyToMessageID: UUID,
        responseId: UUID,
        inferenceId: UUID,
        currentState: SessionState
    ) async throws -> AsyncStream<InferenceEvent> {
        let statefulPrompt = await statefulPromptAssembler.assembleStatefulPrompt(
            for: request,
            mode: request.promptMode,
            inferenceId: inferenceId
        )
        try Task.checkCancellation()
        guard let statefulPrompt else {
            throw AppError(code: .inference(.invalidRequest))
        }

        guard
            await runtimeStore.matches(
                conversationId: request.conversationId,
                inferenceId: inferenceId
            )
        else {
            logger.debug(
                "Skipping stale inference start",
                metadata: [
                    "conversationId": .string(request.conversationId.uuidString),
                    "responseId": .string(responseId.uuidString),
                ]
            )
            throw CancellationError()
        }

        if let proactiveEvents = await handleProactiveSummary(
            statefulPrompt: statefulPrompt,
            request: request,
            requestId: requestId,
            replyToMessageID: replyToMessageID,
            responseId: responseId,
            inferenceId: inferenceId,
            currentState: currentState
        ) {
            return proactiveEvents
        }

        if let summary = statefulPrompt.summary {
            let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedSummary.isEmpty == false {
                let alreadyPersisted = request.history.contains { snapshot in
                    snapshot.kind == .summaryCheckpoint
                        && snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedSummary
                }
                if alreadyPersisted == false {
                    await promptContext.persistSummaryCheckpoint(
                        conversationId: request.conversationId,
                        text: trimmedSummary
                    )
                }
            }
        }

        var startMetadata: Logger.Metadata = [
            "conversationId": .string(request.conversationId.uuidString),
            "responseId": .string(responseId.uuidString),
            "model": .string(request.model),
            "hasParams": .stringConvertible(request.params != nil),
            "promptMode": .string(request.promptMode.rawValue),
            "stateful": .stringConvertible(true),
            "sentUserOnly": .stringConvertible(true),
            "userTextLength": .stringConvertible(statefulPrompt.userText.count),
            "hasInstructions": .stringConvertible((statefulPrompt.instructions ?? []).isEmpty == false),
        ]
        if let params = request.params {
            startMetadata.merge(loggerMetadata(for: params)) { current, _ in current }
        }
        logger.debug(
            "Starting inference",
            metadata: startMetadata
        )

        return try await inferenceSessions.withActiveLlmSession(
            capability: .llm
        ) { session in
            if let instructions = statefulPrompt.instructions {
                self.logger.debug(
                    "(Inference) (stateful-init) instructions",
                    metadata: [
                        "instructionCount": .stringConvertible(instructions.count),
                        "instructionChars": .stringConvertible(instructions.reduce(0) { $0 + $1.count }),
                        "instructionBytes": .stringConvertible(instructions.reduce(0) { $0 + $1.utf8.count })
                    ]
                )
                try await session.ensureStatefulSession(
                    conversationID: request.conversationId,
                    instructions: instructions,
                    history: statefulPrompt.transcriptHistory,
                    tools: request.tools,
                    clientTools: request.clientTools
                )
            }
            self.logger.debug(
                "(Inference) (stateful-turn) user prompt",
                metadata: [
                    "promptChars": .stringConvertible(statefulPrompt.userText.count),
                    "promptBytes": .stringConvertible(statefulPrompt.userText.utf8.count)
                ]
            )
            return InferenceRunner.makeToolLoopStream(
                runtimeStore: self.runtimeStore,
                toolExecutor: self.toolExecutor,
                clientToolExecutionBroker: self.clientToolExecutionBroker,
                toolExecutionStatusTracker: self.toolExecutionStatusTracker,
                logger: self.logger,
                now: self.dateProvider.now,
                request: request,
                conversationId: request.conversationId,
                responseId: responseId,
                inferenceId: inferenceId,
                initialStep: {
                    try await session.sendStatefulTurnEvents(
                        conversationID: request.conversationId,
                        responseID: responseId,
                        userText: statefulPrompt.userText,
                        params: request.params
                    )
                },
                continueStep: { rounds in
                    try await session.continueStatefulTurnEventsAfterToolResults(
                        conversationID: request.conversationId,
                        responseID: responseId,
                        params: request.params,
                        rounds: rounds
                    )
                }
            )
        }
    }
}

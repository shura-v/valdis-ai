import Dependencies
import Foundation
import Logging

actor ConversationTitleGenerator {
    private enum Constants {
        static let historyLimit = 30
    }

    private let conversationRepo: ConversationRepo
    private let messageRepo: MessageRepo
    private let eventEmitter: any RealtimeEventEmitting
    private let inferenceSessions: InferenceSessionsClient
    private let chatSelection: ChatSelectionClient
    private let promptOrchestrator: PromptOrchestrator?
    private let promptTemplates: PromptTemplateClient
    private let promptConfigResolver: @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig?
    private let languageResolver: @Sendable () async -> String
    private let idGenerator: IdGenerator
    private let logger = Logger(label: "Conversations.TitleGenerator")
    private var inflightConversations: Set<UUID> = []

    init(
        conversationRepo: ConversationRepo,
        messageRepo: MessageRepo,
        eventEmitter: any RealtimeEventEmitting,
        inferenceSessions: InferenceSessionsClient,
        chatSelection: ChatSelectionClient,
        promptOrchestrator: PromptOrchestrator?,
        promptTemplates: PromptTemplateClient,
        promptConfigResolver: @escaping @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig?,
        languageResolver: @escaping @Sendable () async -> String,
        idGenerator: IdGenerator
    ) {
        self.conversationRepo = conversationRepo
        self.messageRepo = messageRepo
        self.eventEmitter = eventEmitter
        self.inferenceSessions = inferenceSessions
        self.chatSelection = chatSelection
        self.promptOrchestrator = promptOrchestrator
        self.promptTemplates = promptTemplates
        self.promptConfigResolver = promptConfigResolver
        self.languageResolver = languageResolver
        self.idGenerator = idGenerator
    }

    func requestGeneration(
        conversationId: UUID,
        request: InferenceRequest? = nil,
        force: Bool = false
    ) {
        guard inflightConversations.contains(conversationId) == false else { return }
        inflightConversations.insert(conversationId)
        Task { [weak self] in
            await self?.generateTitle(
                conversationId: conversationId,
                request: request,
                force: force
            )
        }
    }
}

private extension ConversationTitleGenerator {
    func generateTitle(
        conversationId: UUID,
        request: InferenceRequest?,
        force: Bool
    ) async {
        defer { inflightConversations.remove(conversationId) }

        do {
            guard let snapshot = try await conversationRepo.snapshot(conversationId) else {
                logger.debug(
                    "title_generation_skipped_missing_conversation",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                return
            }

            if force == false {
                guard isTitleMissing(snapshot.title) else { return }
            }
            guard snapshot.state == .idle else {
                logger.debug(
                    "title_generation_skipped_state",
                    metadata: [
                        "conversationId": .string(conversationId.uuidString),
                        "state": .string("\(snapshot.state)")
                    ]
                )
                return
            }

            let history = try await messageRepo.latestMessages(
                conversationId: conversationId,
                limit: Constants.historyLimit
            )
            let preparedHistory = prepareHistory(from: history)
            guard hasRequiredRoles(in: preparedHistory) else {
                logger.debug(
                    "title_generation_skipped_history_roles",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                return
            }

            let baseRequest: InferenceRequest
            if let request {
                baseRequest = request
            } else if let constructed = await buildInferenceRequest(
                conversationId: conversationId,
                history: preparedHistory
            ) {
                baseRequest = constructed
            } else {
                logger.debug(
                    "title_generation_skipped_missing_request",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                return
            }

            guard let promptOrchestrator else {
                logger.debug(
                    "title_generation_skipped_missing_prompt_orchestrator",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                return
            }
            guard let config = promptConfigResolver(baseRequest.session.provider, baseRequest.params) else {
                logger.debug(
                    "title_generation_skipped_config",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                return
            }

            let language = await languageResolver()
            let userPrompt = promptTemplates.titlePrompt(language)
            let promptEnvelope = await promptOrchestrator.makeEnvelope(
                mode: .title,
                language: language,
                history: preparedHistory,
                params: baseRequest.params,
                config: config
            )

            guard let generatedTitle = try await inferTitle(
                envelope: promptEnvelope,
                history: preparedHistory,
                userPrompt: userPrompt,
                baseRequest: baseRequest
            ) else {
                logger.debug(
                    "title_generation_skipped_empty_result",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                return
            }

            guard let latestSnapshot = try await conversationRepo.snapshot(conversationId),
                  isTitleMissing(latestSnapshot.title) else {
                return
            }

            guard let updatedSnapshot = try await conversationRepo.rename(
                conversationId,
                title: generatedTitle
            ) else {
                return
            }

            logger.info(
                "title_generation_succeeded",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "title": .string(generatedTitle)
                ]
            )

            let dto = ConversationDTO(snapshot: updatedSnapshot)
            let event = ConversationUpdatedEvent(
                conversation_id: dto.id,
                conversation: dto
            )
            await eventEmitter.broadcastToAllConnections(event)
        } catch {
            logger.error(
                "title_generation_failed",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }

    func inferTitle(
        envelope: PromptEnvelope,
        history: [MessageSnapshot],
        userPrompt: String,
        baseRequest: InferenceRequest
    ) async throws -> String? {
        let conversationID = idGenerator.next()
        let responseID = idGenerator.next()
        let requestID = idGenerator.next()
        let promptMessageID = idGenerator.next()
        var historyWithPrompt = history
        let now = Date()
        historyWithPrompt.append(
            MessageSnapshot(
                id: promptMessageID,
                conversationId: baseRequest.conversationId,
                seq: history.count + 1,
                isDeleted: false,
                role: .user,
                text: userPrompt,
                createdAt: now,
                updatedAt: now
            )
        )

        let request = LlmInferenceRequest(
            conversationID: conversationID,
            responseID: responseID,
            requestID: requestID,
            replyToMessageID: promptMessageID,
            items: [],
            modelID: baseRequest.model,
            params: baseRequest.params,
            history: historyWithPrompt,
            promptEnvelope: envelope,
            promptMode: .title
        )

        let command = InferenceCommand(
            sessionState: baseRequest.session,
            request: request
        )
        let result = try await inferenceSessions.runInference(command)
        guard case let .completed(message, _) = result else {
            return nil
        }
        return normalizeTitle(message.text)
    }

    func isTitleMissing(_ raw: String?) -> Bool {
        normalizeTitle(raw) == nil
    }

    func normalizeTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func prepareHistory(from snapshots: [MessageSnapshot]) -> [MessageSnapshot] {
        snapshots
            .sorted { $0.createdAt < $1.createdAt }
            .filter { snapshot in
                guard snapshot.role == .user || snapshot.role == .assistant else { return false }
                let trimmed = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty == false
            }
    }

    func hasRequiredRoles(in history: [MessageSnapshot]) -> Bool {
        var hasUser = false
        var hasAssistant = false
        for snapshot in history {
            switch snapshot.role {
            case .user:
                hasUser = true
            case .assistant:
                hasAssistant = true
            }
            if hasUser && hasAssistant { return true }
        }
        return false
    }

    func buildInferenceRequest(
        conversationId: UUID,
        history: [MessageSnapshot]
    ) async -> InferenceRequest? {
        guard let sessionState = await inferenceSessions.current(.llm),
              sessionState.phase == .connected,
              sessionState.provider != nil else {
            logger.debug(
                "title_generation_skipped_missing_session",
                metadata: ["conversationId": .string(conversationId.uuidString)]
            )
            return nil
        }

        let context = await chatSelection.llmContext()
        guard let selection = context.selection,
              let modelID = selection.resourceID.nonEmpty else {
            logger.debug(
                "title_generation_skipped_missing_selection",
                metadata: ["conversationId": .string(conversationId.uuidString)]
            )
            return nil
        }

        return InferenceRequest(
            session: sessionState,
            conversationId: conversationId,
            model: modelID,
            params: selection.params,
            requestID: nil,
            responseID: nil,
            replyToMessageID: nil,
            history: history,
            promptMode: .title
        )
    }
}

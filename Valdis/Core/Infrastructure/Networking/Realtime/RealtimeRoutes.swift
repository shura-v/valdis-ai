import Foundation
import Vapor

final class RealtimeRoutes {
    private let deps: AppDependencies
    private let selection: SelectionContext
    private let graphRunner: GraphRunner
    private let conversationService: ConversationService
    private let clientHub: ClientHub
    private let responses: ResponseContextStore

    private var sockets: [UUID: WebSocket] = [:]

    init(
        deps: AppDependencies,
        selection: SelectionContext,
        graphRunner: GraphRunner,
        conversationService: ConversationService,
        clientHub: ClientHub,
        responses: ResponseContextStore
    ) {
        self.deps = deps
        self.selection = selection
        self.graphRunner = graphRunner
        self.conversationService = conversationService
        self.clientHub = clientHub
        self.responses = responses
    }

    func register(connectionId: UUID, ws: WebSocket) {
        sockets[connectionId] = ws
        Task { await clientHub.register(connectionId: connectionId) }
    }

    func unregister(connectionId: UUID) {
        sockets.removeValue(forKey: connectionId)
        Task { await clientHub.unregister(connectionId: connectionId) }
    }

    func handleInbound(event: RealtimeEvent, connectionId: UUID) {
        switch type(of: event).eventType {
        case .messageSend:
            guard let payload = event as? MessageSendEvent else { return }
            Task { await self.handleMessageSend(payload, connectionId: connectionId) }
        case .conversationHistoryRequest:
            guard let payload = event as? ConversationHistoryRequestEvent else { return }
            Task { await self.handleHistoryRequest(payload, connectionId: connectionId) }
        case .sessionUpdate:
            guard let payload = event as? SessionUpdateEvent else { return }
            Task { await self.handleSessionUpdate(payload, connectionId: connectionId) }
        case .responseCancel:
            guard let payload = event as? ResponseCancelEvent else { return }
            Task { await self.handleResponseCancel(payload) }
        case .setupProviderProbeRequest:
            guard let payload = event as? SetupProviderProbeRequestEvent else { return }
            Task { await self.handleSetupProbe(payload, connectionId: connectionId) }
        case .modelsListRequest:
            guard let payload = event as? ModelsListRequestEvent else { return }
            Task { await self.handleModelsList(payload, connectionId: connectionId) }
        default:
            break
        }
    }

    private func handleMessageSend(_ event: MessageSendEvent, connectionId: UUID) async {
        let now = Date()
        let assistantMessageId = UUID()
        let responseId = UUID().uuidString

        do {
            if let conversationId = event.conversation_id {
                let (user, assistant) = try await conversationService.appendMessage(
                    conversationId: conversationId,
                    userMessageId: event.message_id,
                    assistantMessageId: assistantMessageId,
                    text: event.text,
                    now: now
                )
                await responses.set(
                    ResponseContextStore.Context(
                        conversationId: conversationId,
                        responseId: responseId,
                        assistantMessageId: assistantMessageId,
                        userMessageId: event.message_id,
                        task: nil
                    )
                )
                await broadcast(MessageCreatedEvent(conversation_id: conversationId, message: user), conversationId: conversationId, fallbackConnection: connectionId)
                await broadcast(MessageCreatedEvent(conversation_id: conversationId, message: assistant), conversationId: conversationId, fallbackConnection: connectionId)
                await considerStartInference(for: conversationId)
            } else {
                let (conversationId, user, assistant) = try await conversationService.createConversation(
                    userMessageId: event.message_id,
                    assistantMessageId: assistantMessageId,
                    text: event.text,
                    now: now
                )

                await responses.set(
                    ResponseContextStore.Context(
                        conversationId: conversationId,
                        responseId: responseId,
                        assistantMessageId: assistantMessageId,
                        userMessageId: event.message_id,
                        task: nil
                    )
                )

                await send(ConversationCreatedEvent(conversation_id: conversationId), to: connectionId)
                await send(MessageCreatedEvent(conversation_id: conversationId, message: user), to: connectionId)
                await send(MessageCreatedEvent(conversation_id: conversationId, message: assistant), to: connectionId)
            }
        } catch {
            await sendError(error.localizedDescription, details: [:], to: connectionId)
        }
    }

    private func handleHistoryRequest(_ event: ConversationHistoryRequestEvent, connectionId: UUID) async {
        do {
            let history = try await conversationService.history(conversationId: event.conversation_id)
            let result = ConversationHistoryResultEvent(
                request_id: event.request_id,
                conversation_id: event.conversation_id,
                messages: history
            )
            await send(result, to: connectionId)
        } catch {
            await sendError(error.localizedDescription, details: ["request_id": event.request_id], to: connectionId)
        }
    }

    private func handleSessionUpdate(_ event: SessionUpdateEvent, connectionId: UUID) async {
        let change = await clientHub.updateSubscription(connectionId: connectionId, conversationId: event.conversation_id)

        if let conversationId = event.conversation_id, let afterId = event.after_message_id {
            do {
                let items = try await conversationService.messages(after: afterId, conversationId: conversationId)
                for dto in items {
                    await send(MessageCreatedEvent(conversation_id: conversationId, message: dto), to: connectionId)
                }
            } catch {
                await sendError(error.localizedDescription, details: [:], to: connectionId)
            }
        }

        if let conversationId = event.conversation_id, change.previousCount == 0 && change.newCount > 0 {
            await considerStartInference(for: conversationId)
        }
    }

    private func handleResponseCancel(_ event: ResponseCancelEvent) async {
        guard let context = await responses.clear(responseId: event.response_id) else { return }
        context.task?.cancel()
        do {
            if let updated = try await conversationService.markAssistantMessage(
                messageId: context.assistantMessageId,
                conversationId: context.conversationId,
                state: .cancelled,
                text: nil,
                now: Date()
            ) {
                await broadcast(MessageUpdatedEvent(conversation_id: context.conversationId, message: updated), conversationId: context.conversationId)
            }
            await broadcast(ResponseErrorEvent(response_id: event.response_id), conversationId: context.conversationId)
        } catch {
            await broadcast(ResponseErrorEvent(response_id: event.response_id), conversationId: context.conversationId)
        }
    }

    private func handleSetupProbe(_ event: SetupProviderProbeRequestEvent, connectionId: UUID) async {
        let llmFacade: LLMFacadeType?
        switch event.provider_kind {
        case "ollama":
            llmFacade = deps.makeLLMFacade(
                kind: .ollama,
                baseURL: event.baseURL,
                keychainRef: event.keychain_ref,
                credentials: event.bearer
            )
        default:
            await sendError("Unsupported provider_kind", details: ["request_id": event.request_id], to: connectionId)
            return
        }

        guard let llm = llmFacade else {
            await sendError("Failed to create LLM facade", details: ["request_id": event.request_id], to: connectionId)
            return
        }

        do {
            try await llm.probeConnection()
            await send(
                SetupProviderProbeResultEvent(
                    request_id: event.request_id,
                    provider_kind: event.provider_kind,
                    ok: true
                ),
                to: connectionId
            )
        } catch {
            await sendError(error.localizedDescription, details: ["request_id": event.request_id], to: connectionId)
        }
    }

    private func handleModelsList(_ event: ModelsListRequestEvent, connectionId: UUID) async {
        do {
            var modelNames: [String] = []
            let active = await MainActor.run { [deps = self.deps, selection = self.selection] in
                deps.acquireCurrentLLM(from: selection)
            }
            if let (llm, _) = active {
                modelNames = try await llm.listModels()
            }
            await send(
                ModelsListResultEvent(
                    request_id: event.request_id,
                    data: modelNames.map { ModelInfo(id: $0) }
                ),
                to: connectionId
            )
        } catch {
            await sendError(error.localizedDescription, details: ["request_id": event.request_id], to: connectionId)
        }
    }

    private func considerStartInference(for conversationId: UUID) async {
        let subscriberCount = await clientHub.subscriberCount(for: conversationId)
        guard subscriberCount > 0 else { return }
        guard let context = await responses.context(for: conversationId), context.task == nil else { return }
        guard let assistant = try? await conversationService.message(id: context.assistantMessageId), assistant.state == .streaming else { return }
        guard let userMessage = try? await conversationService.message(id: context.userMessageId) else { return }

        await broadcast(
            ResponseStartedEvent(
                response_id: context.responseId,
                conversation_id: conversationId,
                assistant_message_id: context.assistantMessageId
            ),
            conversationId: conversationId
        )

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let text = try await self.graphRunner.run(conversationId: conversationId, userMessage: userMessage)
                await self.broadcast(ResponseOutputTextEvent(response_id: context.responseId, text: text), conversationId: conversationId)
                if let updated = try await self.conversationService.markAssistantMessage(
                    messageId: context.assistantMessageId,
                    conversationId: conversationId,
                    state: .complete,
                    text: text,
                    now: Date()
                ) {
                    await self.broadcast(MessageUpdatedEvent(conversation_id: conversationId, message: updated), conversationId: conversationId)
                }
                await self.broadcast(ResponseCompletedEvent(response_id: context.responseId), conversationId: conversationId)
                await self.responses.clear(responseId: context.responseId)
            } catch let graphError as GraphRunnerError {
                await self.handleInferenceFailure(
                    graphError: graphError,
                    context: context,
                    conversationId: conversationId
                )
            } catch {
                await self.handleInferenceFailure(
                    graphError: .providerFailed(String(describing: error)),
                    context: context,
                    conversationId: conversationId
                )
            }
        }

        await responses.setTask(task, for: context.responseId)
    }

    private func handleInferenceFailure(
        graphError: GraphRunnerError,
        context: ResponseContextStore.Context,
        conversationId: UUID
    ) async {
        switch graphError {
        case .cancelled:
            break
        default:
            if let updated = try? await conversationService.markAssistantMessage(
                messageId: context.assistantMessageId,
                conversationId: conversationId,
                state: .error,
                text: nil,
                now: Date()
            ) {
                await broadcast(MessageUpdatedEvent(conversation_id: conversationId, message: updated), conversationId: conversationId)
            }
            await broadcast(ResponseErrorEvent(response_id: context.responseId), conversationId: conversationId)
        }
        await responses.clear(responseId: context.responseId)
    }

    private func send(_ event: RealtimeEvent, to connectionId: UUID) async {
        guard let ws = sockets[connectionId] else { return }
        if let payload = try? RealtimeEventCodec.encodeString(event) {
            try? await ws.send(payload)
        }
    }

    private func broadcast(_ event: RealtimeEvent, conversationId: UUID, fallbackConnection: UUID? = nil) async {
        let targets = await clientHub.connections(for: conversationId)
        let payload = try? RealtimeEventCodec.encodeString(event)
        for id in targets {
            guard let ws = sockets[id], let payload else { continue }
            try? await ws.send(payload)
        }
        if let fallback = fallbackConnection, !targets.contains(fallback) {
            if let ws = sockets[fallback], let payload {
                try? await ws.send(payload)
            }
        }
    }

    private func sendError(_ message: String, details: [String: String], to connectionId: UUID) async {
        await send(ErrorEvent(message: message, details: details), to: connectionId)
    }
}

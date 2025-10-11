//
//  ChatConversationService.swift
//  Valdis
//
//  Created by super on 21.09.2025.
//

import SwiftUI
import Combine
import Foundation

@MainActor
final class ChatConversationService: ObservableObject {
    private let conversationStore: ConversationStore
    private let chatListService: ChatListService

    @Published private(set) var isAwaitingConversationAck = false

    var state: State { conversationStore.state }
    var currentConversationId: UUID? { conversationStore.currentConversationId }
    var messages: [MessageSnapshot] { conversationStore.messages }
    var conversationState: ConversationState { conversationStore.conversationState }

    private let agent: RealtimeAgent

    private struct PendingHistoryRequest {
        let id: UUID
        let conversationId: UUID
        let fromSeq: Int?
    }

    private struct PendingConversationAck {
        let responseId: String
    }

    private struct RequestContext {
        var conversationId: UUID?
        let userMessageId: UUID
        let userText: String
    }

    private struct BufferedMessage {
        let conversationId: UUID?
        let payload: MessagesSendEvent.Message
        let order: Int
    }

    private var pendingHistoryRequest: PendingHistoryRequest?
    private var pendingConversationAck: PendingConversationAck?
    private var requestContextsByResponseId: [String: RequestContext] = [:]
    private var responseAssistantMessages: [String: UUID] = [:]
    private var isApplyingConversationAck = false
    private var cancellables: Set<AnyCancellable> = []
    private var outgoingMessageBuffer: [UUID: BufferedMessage] = [:]
    private var outgoingMessageBufferSequence = 0
    private var shouldFlushBufferAfterHistory = false

    init(
        agent: RealtimeAgent,
        conversationStore: ConversationStore,
        chatListService: ChatListService
    ) {
        self.agent = agent
        self.conversationStore = conversationStore
        self.chatListService = chatListService

        agent.onEvent = { [weak self] event in
            Task { @MainActor in
                self?.handle(event: event)
            }
        }
        agent.onOpen = { [weak self] in
            Task { @MainActor in
                self?.handleAgentOpened()
            }
        }
        agent.onClose = { [weak self] in
            Task { @MainActor in
                self?.handleAgentClosed()
            }
        }

        conversationStore.$currentConversationId
            .dropFirst()
            .sink { [weak self] newValue in
                Task { @MainActor [weak self] in
                    self?.handleCurrentConversationIdChange(to: newValue)
                }
            }
            .store(in: &cancellables)
    }

    func setConversationId(_ id: UUID?) {
        guard id != conversationStore.currentConversationId else { return }

        conversationStore.clearMessages()
        conversationStore.setCurrentConversationId(id)
        responseAssistantMessages.removeAll()
        requestContextsByResponseId.removeAll()

        if let id {
            conversationStore.setState(.loading)
            conversationStore.setConversationState(.idle, streamingMessageId: nil)
            subscribe(to: id, after: nil)
            requestHistory(for: id)
        } else {
            conversationStore.setState(.idle)
            conversationStore.setConversationState(.idle, streamingMessageId: nil)
            sendSessionUpdate(conversationId: nil, after: nil)
        }
    }

    func sendText(_ text: String) {
        let userMessageId = UUID()
        let now = Date()
        let conversationId = conversationStore.currentConversationId
        let snapshotConversationId = conversationId ?? .null
        let nextSeq = (conversationStore.messages.map(\.seq).max() ?? 0) + 1
        let normalizedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedText.isEmpty == false else { return }

        let messagePayload = MessagesSendEvent.Message(text: normalizedText, id: userMessageId)

        let userSnapshot = MessageSnapshot(
            id: userMessageId,
            conversationId: snapshotConversationId,
            seq: nextSeq,
            role: .user,
            text: messagePayload.text,
            createdAt: now,
            updatedAt: now
        )

        conversationStore.upsert(userSnapshot)
        conversationStore.setConversationState(.streaming, streamingMessageId: nil)

        if let conversationId {
            chatListService.setState(.sending, for: conversationId)
        }

        let responseId = userMessageId.uuidString

        requestContextsByResponseId[responseId] = RequestContext(
            conversationId: conversationId,
            userMessageId: userMessageId,
            userText: messagePayload.text
        )

        storeBufferedMessage(messagePayload, conversationId: conversationId)
        flushBufferedMessages()
    }

    func requestHistoryForCurrentConversation(flushBufferedMessages: Bool) {
        guard agent.connectionState == .connected else { return }
        guard let conversationId = conversationStore.currentConversationId else {
            if flushBufferedMessages {
                flushBufferedMessages()
            }
            return
        }

        shouldFlushBufferAfterHistory = flushBufferedMessages
        let lastSeq = conversationStore.messages.map(\.seq).max()
        subscribe(to: conversationId, after: lastSeq)
        if let pending = pendingHistoryRequest,
           pending.conversationId == conversationId,
           pending.fromSeq == lastSeq {
            return
        }
        requestHistory(for: conversationId, since: lastSeq)
    }

    func sendBufferedMessagesFromBuffer() {
        flushBufferedMessages()
    }

    private func requestHistory(for conversationId: UUID, since seq: Int? = nil) {
        let requestId = UUID()
        pendingHistoryRequest = PendingHistoryRequest(
            id: requestId,
            conversationId: conversationId,
            fromSeq: seq
        )
        let event = ConversationHistoryRequestEvent(
            request_id: requestId,
            conversation_id: conversationId,
            since_seq: seq
        )
        agent.send(event: event)
    }

    private func storeBufferedMessage(_ message: MessagesSendEvent.Message, conversationId: UUID?) {
        outgoingMessageBufferSequence += 1
        outgoingMessageBuffer[message.id] = BufferedMessage(
            conversationId: conversationId,
            payload: message,
            order: outgoingMessageBufferSequence
        )
    }

    private func adoptBufferedMessages(conversationId: UUID) {
        for (id, buffered) in outgoingMessageBuffer where buffered.conversationId == nil {
            outgoingMessageBuffer[id] = BufferedMessage(
                conversationId: conversationId,
                payload: buffered.payload,
                order: buffered.order
            )
        }
    }

    private func removeBufferedMessage(id: UUID) {
        guard outgoingMessageBuffer.removeValue(forKey: id) != nil else { return }
        flushBufferedMessages()
    }

    private func flushBufferedMessages() {
        guard agent.connectionState == .connected else { return }
        let grouped = Dictionary(grouping: outgoingMessageBuffer.values, by: { $0.conversationId })
        for (conversationId, bufferedMessages) in grouped {
            let messages = bufferedMessages
                .sorted(by: { $0.order < $1.order })
                .map(\.payload)
            guard messages.isEmpty == false else { continue }

            if conversationId == nil {
                guard isAwaitingConversationAck == false else { continue }
                guard let responseId = messages.first?.id.uuidString else { continue }
                let event = MessagesSendEvent(conversation_id: nil, messages: messages)
                startAwaitingConversationAck(for: responseId, event: event)
            } else if let conversationId {
                let event = MessagesSendEvent(conversation_id: conversationId, messages: messages)
                agent.send(event: event)
            }
        }
    }

    private func startAwaitingConversationAck(for responseId: String, event: MessagesSendEvent) {
        isAwaitingConversationAck = true
        pendingConversationAck = PendingConversationAck(responseId: responseId)

        Task { @MainActor [weak self] in
            do {
                guard let self else { return }
                let inbound = try await agent.emitWithAck(
                    request: event,
                    match: { ev in
                        switch ev {
                        case let ack as MessageSendAckEvent:
                            return ack.response_id == responseId
                        case let err as ErrorEvent:
                            return err.error.details["response_id"] == responseId
                        default:
                            return false
                        }
                    },
                    mapError: { ev in
                        if let err = ev as? ErrorEvent,
                           err.error.details["response_id"] == responseId {
                            return NSError(
                                domain: "ChatConversationService",
                                code: -1,
                                userInfo: [NSLocalizedDescriptionKey: err.error.humanMessage()]
                            )
                        }
                        return nil
                    }
                )
                guard let ack = inbound as? MessageSendAckEvent else {
                    pendingConversationAck = nil
                    isAwaitingConversationAck = false
                    return
                }
                guard let pendingAck = pendingConversationAck, pendingAck.responseId == responseId else { return }
                isApplyingConversationAck = true
                if var context = requestContextsByResponseId[responseId] {
                    context.conversationId = ack.conversation_id
                    requestContextsByResponseId[responseId] = context
                }
                if conversationStore.currentConversationId != ack.conversation_id {
                    conversationStore.setCurrentConversationId(ack.conversation_id)
                }
                adoptBufferedMessages(conversationId: ack.conversation_id)
                isApplyingConversationAck = false
                pendingConversationAck = nil
                isAwaitingConversationAck = false
                chatListService.handleAgentOpened()
                flushBufferedMessages()
            } catch {
                guard let self else { return }
                guard let pending = self.pendingConversationAck, pending.responseId == responseId else { return }
                self.pendingConversationAck = nil
                self.isAwaitingConversationAck = false
                let message = error.localizedDescription.isEmpty
                    ? "Failed to start conversation."
                    : error.localizedDescription
                if let messageId = self.responseAssistantMessages.removeValue(forKey: responseId) {
                    self.removeAssistantMessageIfEmpty(messageId)
                }
                self.clearRequestContext(forResponseId: responseId)
                self.conversationStore.setConversationState(.error(message), streamingMessageId: nil)
                self.refreshComposerState()
            }
        }
    }

    private func handleAgentOpened() {
        chatListService.handleAgentOpened()

        guard agent.connectionState == .connected else { return }

        if let conversationId = conversationStore.currentConversationId {
            let lastSeq = conversationStore.messages.map(\.seq).max()
            subscribe(to: conversationId, after: lastSeq)
        } else {
            flushBufferedMessages()
        }
    }

    private func handleAgentClosed() {
        conversationStore.setState(.idle)
        responseAssistantMessages.removeAll()
        requestContextsByResponseId.removeAll()
        pendingHistoryRequest = nil
        pendingConversationAck = nil
        isAwaitingConversationAck = false
        isApplyingConversationAck = false
        shouldFlushBufferAfterHistory = false
        chatListService.resetForDisconnect()
    }

    private func subscribe(to conversationId: UUID, after seq: Int?) {
        sendSessionUpdate(conversationId: conversationId, after: seq)
    }

    private func sendSessionUpdate(conversationId: UUID?, after: Int?) {
        let event = SessionUpdateEvent(
            conversation_id: conversationId,
            after_seq: after
        )
        agent.send(event: event)
    }

    private func handle(event: RealtimeEvent) {
        switch type(of: event).eventType {
        case .conversationCreated:
            guard let created = event as? ConversationCreatedEvent else { return }
            chatListService.handleConversationCreated(created)
            let shouldAdoptConversation = conversationStore.currentConversationId == nil
                || conversationStore.currentConversationId == created.conversation_id
            if shouldAdoptConversation {
                conversationStore.setCurrentConversationId(created.conversation_id)
            }
            for (responseId, context) in requestContextsByResponseId where context.conversationId == nil {
                var updated = context
                updated.conversationId = created.conversation_id
                requestContextsByResponseId[responseId] = updated
            }
            if shouldAdoptConversation {
                conversationStore.setState(.loading)
                subscribe(to: created.conversation_id, after: nil)
                requestHistory(for: created.conversation_id)
                refreshComposerState()
            }
        case .conversationUpdated:
            guard let updated = event as? ConversationUpdatedEvent else { return }
            chatListService.handleConversationUpdated(updated)
            if updated.conversation_id == conversationStore.currentConversationId {
                let streamingId = updated.conversation.state == .streaming ? conversationStore.streamingAssistantMessageId : nil
                conversationStore.setConversationState(updated.conversation.state, streamingMessageId: streamingId)
            }
        case .conversationHistoryResult:
            guard let result = event as? ConversationHistoryResultEvent else { return }
            guard let pending = pendingHistoryRequest, result.request_id == pending.id else { return }
            pendingHistoryRequest = nil
            guard result.conversation_id == conversationStore.currentConversationId else { return }
            let snapshots = result.messages
                .map { $0.toSnapshot() }
                .sorted(by: ConversationStore.compareMessages)
            if pending.fromSeq == nil {
                conversationStore.replaceMessages(snapshots)
            } else {
                for message in snapshots {
                    conversationStore.upsert(message)
                }
            }
            if let lastSeq = conversationStore.messages.map(\.seq).max() {
                subscribe(to: result.conversation_id, after: lastSeq)
            }
            conversationStore.setState(.idle)
            conversationStore.setConversationState(.idle, streamingMessageId: nil)
            refreshComposerState()
            if shouldFlushBufferAfterHistory {
                shouldFlushBufferAfterHistory = false
                flushBufferedMessages()
            }
        case .messageCreated:
            guard let created = event as? MessageCreatedEvent else { return }
            removeBufferedMessage(id: created.message.id)
            chatListService.handleMessageCreated(created)
            guard created.conversation_id == conversationStore.currentConversationId else { return }
            conversationStore.upsert(created.message.toSnapshot())
            refreshComposerState()
        case .messageIgnored:
            guard let ignored = event as? MessageIgnoredEvent else { return }
            removeBufferedMessage(id: ignored.message_id)
        case .messageUpdated:
            guard let updated = event as? MessageUpdatedEvent else { return }
            chatListService.handleMessageUpdated(updated)
            guard updated.conversation_id == conversationStore.currentConversationId else { return }
            let message = updated.message.toSnapshot()
            conversationStore.upsert(message)
            refreshComposerState()
        case .conversationDeleted:
            guard let deleted = event as? ConversationDeletedEvent else { return }
            chatListService.handleConversationDeleted(deleted.conversation_id)
            handleConversationDeleted(deleted.conversation_id)
        case .responseStarted:
            guard let started = event as? ResponseStartedEvent else { return }
            responseAssistantMessages[started.response_id] = started.assistant_message_id
            if var context = requestContextsByResponseId[started.response_id] {
                context.conversationId = started.conversation_id
                requestContextsByResponseId[started.response_id] = context
            }
            chatListService.setState(.streaming, for: started.conversation_id)
            if conversationMatchesCurrent(started.conversation_id) {
                conversationStore.setConversationState(.streaming, streamingMessageId: started.assistant_message_id)
            }
            refreshComposerState()
        case .responseOutputText:
            guard let output = event as? ResponseOutputTextEvent else { return }
            guard responseBelongsToCurrentConversation(output.response_id) else { return }
            guard let messageId = responseAssistantMessages[output.response_id] else { return }
            conversationStore.updateAssistantMessageText(id: messageId, text: output.text)
        case .responseCompleted:
            guard let completed = event as? ResponseCompletedEvent else { return }
            let conversationId = conversationId(for: completed.response_id)
            clearRequestContext(forResponseId: completed.response_id)
            if let conversationId {
                chatListService.setState(.idle, for: conversationId)
            }
            if conversationMatchesCurrent(conversationId) {
                conversationStore.setConversationState(.idle, streamingMessageId: nil)
            }
            refreshComposerState()
        case .responseError:
            guard let error = event as? ResponseErrorEvent else { return }
            let conversationId = conversationId(for: error.response_id)
            let humanMessage = error.error.humanMessage()
            if let conversationId {
                chatListService.setState(.error(humanMessage), for: conversationId)
            }
            if let messageId = responseAssistantMessages.removeValue(forKey: error.response_id),
               conversationMatchesCurrent(conversationId) {
                removeAssistantMessageIfEmpty(messageId)
            }
            if let conversationId, var context = requestContextsByResponseId[error.response_id] {
                context.conversationId = conversationId
                requestContextsByResponseId[error.response_id] = context
            }
            if conversationMatchesCurrent(conversationId) {
                conversationStore.setConversationState(.error(humanMessage), streamingMessageId: nil)
            }
            refreshComposerState()
        case .messageSendAck:
            break
        case .error:
            guard let err = event as? ErrorEvent else { return }
            if chatListService.handleConversationListError(err) {
                return
            }
            if let requestIdString = err.error.details["request_id"],
               let requestId = UUID(uuidString: requestIdString),
               let pending = pendingHistoryRequest,
               requestId == pending.id,
               err.error.details["type"] == RealtimeEventType.conversationHistoryRequest.rawValue {
                pendingHistoryRequest = nil
                if pending.conversationId == conversationStore.currentConversationId,
                   conversationStore.state == .loading {
                    conversationStore.setState(.error(err.error.humanMessage()))
                    refreshComposerState()
                }
                if shouldFlushBufferAfterHistory {
                    shouldFlushBufferAfterHistory = false
                    flushBufferedMessages()
                }
                return
            }
            if conversationStore.state == .loading {
                conversationStore.setState(.error(err.error.humanMessage()))
                refreshComposerState()
            }
        case .conversationsListResult:
            guard let result = event as? ConversationsListResultEvent else { return }
            chatListService.handleConversationsListResult(result)
        default:
            break
        }
    }

    private func clearRequestContext(forResponseId responseId: String) {
        _ = requestContextsByResponseId.removeValue(forKey: responseId)
    }

    private func handleCurrentConversationIdChange(to _: UUID?) {
        guard pendingConversationAck != nil else { return }
        guard isApplyingConversationAck == false else { return }
        pendingConversationAck = nil
        isAwaitingConversationAck = false
        shouldFlushBufferAfterHistory = false
    }

    private func responseId(forAssistantMessage messageId: UUID) -> String? {
        responseAssistantMessages.first { $0.value == messageId }?.key
    }

    private func removeAssistantMessageIfEmpty(_ messageId: UUID) {
        if let message = conversationStore.messages.first(where: { $0.id == messageId }),
           message.text.isEmpty {
            conversationStore.removeMessage(id: messageId)
        }
    }

    private func conversationMatchesCurrent(_ conversationId: UUID?) -> Bool {
        if let conversationId {
            return conversationId == conversationStore.currentConversationId
        }
        return conversationStore.currentConversationId == nil
    }

    private func conversationId(for responseId: String) -> UUID? {
        if let context = requestContextsByResponseId[responseId] {
            return context.conversationId
        }
        if let messageId = responseAssistantMessages[responseId],
           let message = conversationStore.messages.first(where: { $0.id == messageId }) {
            if message.conversationId == .null {
                return requestContextsByResponseId[responseId]?.conversationId
            }
            return message.conversationId
        }
        return nil
    }

    private func handleConversationDeleted(_ id: UUID) {
        outgoingMessageBuffer = outgoingMessageBuffer.filter { _, buffered in
            buffered.conversationId != id
        }

        let contextsToRemove = requestContextsByResponseId
            .filter { $0.value.conversationId == id }
            .map(\.key)
        requestContextsByResponseId = requestContextsByResponseId.filter { $0.value.conversationId != id }
        for responseId in contextsToRemove {
            responseAssistantMessages.removeValue(forKey: responseId)
        }

        responseAssistantMessages = responseAssistantMessages.filter { _, messageId in
            if let message = conversationStore.messages.first(where: { $0.id == messageId }) {
                return message.conversationId != id
            }
            return true
        }

        if conversationStore.currentConversationId == id {
            conversationStore.setCurrentConversationId(nil)
            conversationStore.clearMessages()
            conversationStore.setState(.idle)
            conversationStore.setConversationState(.idle, streamingMessageId: nil)
        }

        refreshComposerState()
    }

    private func refreshComposerState() {
        // Composer state no longer tracks responding flags.
    }
}

private extension ChatConversationService {
    func responseBelongsToCurrentConversation(_ responseId: String) -> Bool {
        if let currentConversationId = conversationStore.currentConversationId {
            if let context = requestContextsByResponseId[responseId],
               context.conversationId == currentConversationId {
                return true
            }
            if let messageId = responseAssistantMessages[responseId],
               let message = conversationStore.messages.first(where: { $0.id == messageId }) {
                if message.conversationId == currentConversationId {
                    return true
                }
                if message.conversationId == .null,
                   let context = requestContextsByResponseId[responseId],
                   context.conversationId == currentConversationId {
                    return true
                }
            }
            return false
        } else {
            if let context = requestContextsByResponseId[responseId] {
                return context.conversationId == nil
            }
            if let messageId = responseAssistantMessages[responseId],
               let message = conversationStore.messages.first(where: { $0.id == messageId }) {
                return message.conversationId == .null
            }
            return false
        }
    }
}

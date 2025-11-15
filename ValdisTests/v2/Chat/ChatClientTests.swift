import Foundation
import XCTest

@testable import Valdis

final class ChatClientTests: XCTestCase {
    func testSubmitCreatesInferenceCommandAndCompletes() async throws {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server Provider",
            baseURL: "https://example.com"
        )
        let environment = makeChatClientEnvironment(provider: provider)
        let client = environment.client
        let probe = environment.probe
        let snapshot = environment.snapshot
        let sessionState = environment.sessionState

        let conversationID = UUID()
        await client.setConversationContext(conversationID, snapshot, sessionState)

        let requestID = UUID()
        let responseID = UUID()
        let item = ConversationItemsCreateEvent.Item(text: "Hello", id: requestID)
        let envelope = ConversationItemsCreateEvent.ResponseEnvelope(
            response_id: responseID,
            reply_to: requestID,
            model: "model-a",
            params: nil
        )
        let itemsEvent = ConversationItemsCreateEvent(
            request_id: requestID,
            conversation_id: conversationID,
            items: [item],
            create_response: envelope
        )

        let task = try await client.submit(itemsEvent)

        let command = await probe.nextCommand()
        XCTAssertEqual(command.request.prompt, "Hello")
        XCTAssertEqual(command.request.responseID, responseID)
        XCTAssertEqual(command.request.requestID, requestID)
        XCTAssertEqual(command.sessionState, sessionState)

        let now = Date()
        let message = MessageDTO(
            id: UUID(),
            conversation_id: conversationID,
            seq: 1,
            role: .assistant,
            text: "Answer",
            created_at: now,
            updated_at: now
        )
        let completed = ConversationResponseCompletedEvent(
            conversation_id: conversationID,
            response_id: responseID,
            updated_at: now
        )
        let itemEvent = ConversationItemAddedEvent(
            conversation_id: conversationID,
            message: message
        )

        await probe.complete(responseID: responseID, with: .completed(message: itemEvent, completion: completed))

        let result = try await task.value
        guard case .completed(let messageEvent, let completionEvent) = result else {
            XCTFail("Expected completed result")
            return
        }

        XCTAssertEqual(messageEvent, itemEvent)
        XCTAssertEqual(completionEvent, completed)
    }

    func testSubmitUsesLastItemWhenReplyToMissing() async throws {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server Provider",
            baseURL: "https://example.com"
        )
        let environment = makeChatClientEnvironment(provider: provider)
        let client = environment.client
        let probe = environment.probe
        let snapshot = environment.snapshot
        let sessionState = environment.sessionState

        let conversationID = UUID()
        await client.setConversationContext(conversationID, snapshot, sessionState)

        let requestID = UUID()
        let responseID = UUID()
        let item = ConversationItemsCreateEvent.Item(text: "Ping", id: requestID)
        let envelope = ConversationItemsCreateEvent.ResponseEnvelope(
            response_id: responseID,
            reply_to: nil,
            model: "model-a",
            params: nil
        )
        let itemsEvent = ConversationItemsCreateEvent(
            request_id: requestID,
            conversation_id: conversationID,
            items: [item],
            create_response: envelope
        )

        _ = try await client.submit(itemsEvent)
        let command = await probe.nextCommand()
        XCTAssertEqual(command.request.replyToMessageID, requestID)
    }

    func testCancelActiveCancelsInferenceTask() async throws {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server Provider",
            baseURL: "https://example.com"
        )
        let environment = makeChatClientEnvironment(provider: provider)
        let client = environment.client
        let probe = environment.probe
        let snapshot = environment.snapshot
        let sessionState = environment.sessionState

        let conversationID = UUID()
        await client.setConversationContext(conversationID, snapshot, sessionState)

        let requestID = UUID()
        let responseID = UUID()
        let item = ConversationItemsCreateEvent.Item(text: "Question", id: requestID)
        let envelope = ConversationItemsCreateEvent.ResponseEnvelope(
            response_id: responseID,
            reply_to: requestID,
            model: "model-b",
            params: nil
        )
        let itemsEvent = ConversationItemsCreateEvent(
            request_id: requestID,
            conversation_id: conversationID,
            items: [item],
            create_response: envelope
        )

        let task = try await client.submit(itemsEvent)
        _ = await probe.nextCommand()

        await client.cancelActive(conversationID)

        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let cancellations = await probe.cancellations(for: responseID)
        XCTAssertEqual(cancellations.count, 1)
        XCTAssertEqual(cancellations.first?.conversationID, conversationID)
        XCTAssertEqual(cancellations.first?.responseID, responseID)
    }


    func testSubmitRecoversAfterSessionReconnect() async throws {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server Provider",
            baseURL: "https://example.com"
        )

        let reconnectedSession = SessionState(
            capability: .llm,
            provider: provider,
            phase: .connected,
            failure: nil
        )

        let sessionSource = CapabilitySessionStateSource(states: [nil, reconnectedSession])

        let capabilitySessions = CapabilitySessionsClient(
            current: { capability in
                guard capability == .llm else { return nil }
                return await sessionSource.nextState()
            },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            observeHistory: { _ in AsyncStream { $0.finish() } },
            withLlmSession: { _ in },
            withSttSession: { _ in },
            withTtsSession: { _ in },
        withHistorySession: { _ in },
        historySessionSnapshot: { nil },
        reset: { _ in },
        updateInventory: { _, _ in },
        refreshInventory: { _ in }
    )

        let probe = InferenceSessionsProbe()

        let inferenceSessions = InferenceSessionsClient(
            current: { _ in nil },
            observeStream: { _, _ in AsyncStream { $0.finish() } },
            withSession: { _, _ in },
        runInference: { command in
            try await probe.run(command: command)
        },
        resumeInference: { command in
            try await probe.resume(command: command)
        },
        cancelInference: { cancellation in
            await probe.cancel(cancellation: cancellation)
        }
    )

        let client = ChatClient.live(
            capabilitySessions: capabilitySessions,
            inferenceSessions: inferenceSessions
        )

        let conversationID = UUID()
        await client.setConversationContext(conversationID, provider, nil as SessionState?)

        func makeItemsEvent() -> (ConversationItemsCreateEvent, UUID) {
            let requestID = UUID()
            let responseID = UUID()
            let item = ConversationItemsCreateEvent.Item(text: "Hello", id: requestID)
            let envelope = ConversationItemsCreateEvent.ResponseEnvelope(
                response_id: responseID,
                reply_to: requestID,
                model: "model-reconnect",
                params: nil
            )
            let itemsEvent = ConversationItemsCreateEvent(
                request_id: requestID,
                conversation_id: conversationID,
                items: [item],
                create_response: envelope
            )
            return (itemsEvent, responseID)
        }

        let (firstItemsEvent, _) = makeItemsEvent()
        do {
            _ = try await client.submit(firstItemsEvent)
            XCTFail("Expected session unavailable before reconnect")
        } catch let error as ChatClientError {
            XCTAssertEqual(error, .sessionUnavailable(conversationID: conversationID))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let (secondItemsEvent, secondResponseID) = makeItemsEvent()
        let task = try await client.submit(secondItemsEvent)

        let command = await probe.nextCommand()
        XCTAssertEqual(command.sessionState.provider?.id, provider.id)

        let now = Date()
        let message = MessageDTO(
            id: UUID(),
            conversation_id: conversationID,
            seq: 1,
            role: .assistant,
            text: "Answer",
            created_at: now,
            updated_at: now
        )
        let completed = ConversationResponseCompletedEvent(
            conversation_id: conversationID,
            response_id: secondResponseID,
            updated_at: now
        )
        let added = ConversationItemAddedEvent(
            conversation_id: conversationID,
            message: message
        )

        await probe.complete(
            responseID: secondResponseID,
            with: .completed(message: added, completion: completed)
        )

        let result = try await task.value
        guard case .completed(let messageEvent, let completionEvent) = result else {
            XCTFail("Expected completed result")
            return
        }

        XCTAssertEqual(messageEvent, added)
        XCTAssertEqual(completionEvent, completed)
    }
}

private func makeChatClientEnvironment(
    provider: ProviderSnapshot
) -> (
    client: ChatClient,
    probe: InferenceSessionsProbe,
    snapshot: ProviderSnapshot,
    sessionState: SessionState
) {
    var snapshot = provider
    snapshot.updatedAt = Date(timeIntervalSince1970: 1_700_000_000)

    let sessionState = SessionState(
        capability: .llm,
        provider: snapshot,
        phase: .connected,
        failure: nil
    )

    let capabilitySessions = CapabilitySessionsClient(
        current: { capability in
            capability == .llm ? sessionState : nil
        },
        observeStream: { _, _ in AsyncStream { continuation in continuation.finish() } },
        observeHistory: { _ in AsyncStream { continuation in continuation.finish() } },
        withLlmSession: { _ in },
        withSttSession: { _ in },
        withTtsSession: { _ in },
        withHistorySession: { _ in },
        historySessionSnapshot: { nil },
        reset: { _ in },
        updateInventory: { _, _ in },
        refreshInventory: { _ in }
    )

    let probe = InferenceSessionsProbe()

    let inferenceSessions = InferenceSessionsClient(
        current: { capability in
            capability == .llm ? sessionState : nil
        },
        observeStream: { _, _ in AsyncStream { continuation in continuation.finish() } },
        withSession: { _, _ in },
        runInference: { command in
            try await probe.run(command: command)
        },
        resumeInference: { command in
            try await probe.resume(command: command)
        },
        cancelInference: { cancellation in
            await probe.cancel(cancellation: cancellation)
        }
    )

    let client = ChatClient.live(
        capabilitySessions: capabilitySessions,
        inferenceSessions: inferenceSessions
    )

    return (client, probe, snapshot, sessionState)
}

private actor CapabilitySessionStateSource {
    private var states: [SessionState?]
    private var lastProvided: SessionState?

    init(states: [SessionState?]) {
        self.states = states
    }

    func nextState() -> SessionState? {
        if states.isEmpty == false {
            let next = states.removeFirst()
            if let snapshot = next {
                lastProvided = snapshot
            }
            return next
        }
        return lastProvided
    }
}

private actor InferenceSessionsProbe {
    private var commands: [InferenceCommand] = []
    private var commandWaiters: [CheckedContinuation<InferenceCommand, Never>] = []
    private var resumeCommands: [InferenceResumeCommand] = []
    private var resumeWaiters: [CheckedContinuation<InferenceResumeCommand, Never>] = []
    private var continuations: [UUID: CheckedContinuation<LlmResponseResult, Error>] = [:]
    private var cancellations: [InferenceCancellation] = []

    func run(command: InferenceCommand) async throws -> LlmResponseResult {
        if commandWaiters.isEmpty == false {
            let continuation = commandWaiters.removeFirst()
            continuation.resume(returning: command)
        } else {
            commands.append(command)
        }

        return try await withCheckedThrowingContinuation { continuation in
            continuations[command.request.responseID] = continuation
        }
    }

    func resume(command: InferenceResumeCommand) async throws -> LlmResponseResult {
        if resumeWaiters.isEmpty == false {
            let continuation = resumeWaiters.removeFirst()
            continuation.resume(returning: command)
        } else {
            resumeCommands.append(command)
        }

        return try await withCheckedThrowingContinuation { continuation in
            continuations[command.request.responseID] = continuation
        }
    }

    func nextCommand() async -> InferenceCommand {
        if commands.isEmpty == false {
            return commands.removeFirst()
        }

        return await withCheckedContinuation { continuation in
            commandWaiters.append(continuation)
        }
    }

    func nextResumeCommand() async -> InferenceResumeCommand {
        if resumeCommands.isEmpty == false {
            return resumeCommands.removeFirst()
        }

        return await withCheckedContinuation { continuation in
            resumeWaiters.append(continuation)
        }
    }

    func complete(responseID: UUID, with result: LlmResponseResult) {
        guard let continuation = continuations.removeValue(forKey: responseID) else { return }
        continuation.resume(returning: result)
    }

    func cancel(cancellation: InferenceCancellation) async {
        cancellations.append(cancellation)
        guard let continuation = continuations.removeValue(forKey: cancellation.responseID) else { return }
        continuation.resume(throwing: CancellationError())
    }

    func cancellations(for responseID: UUID) async -> [InferenceCancellation] {
        cancellations.filter { $0.responseID == responseID }
    }
}
    func testResumeCreatesResumeCommand() async throws {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server Provider",
            baseURL: "https://example.com"
        )
        let environment = makeChatClientEnvironment(provider: provider)
        let client = environment.client
        let probe = environment.probe
        let snapshot = environment.snapshot
        let sessionState = environment.sessionState

        let conversationID = UUID()
        await client.setConversationContext(conversationID, snapshot, sessionState)

        let requestID = UUID()
        let responseID = UUID()
        let responseEvent = ConversationResponseCreateEvent(
            request_id: requestID,
            conversation_id: conversationID,
            reply_to: nil,
            response_id: responseID,
            model: "model-resume",
            params: nil
        )

        let task = try await client.resume(responseEvent)
        let command = await probe.nextResumeCommand()
        XCTAssertEqual(command.request.requestID, requestID)
        XCTAssertEqual(command.request.responseID, responseID)
        XCTAssertEqual(command.request.conversationID, conversationID)
        XCTAssertNil(command.request.replyToMessageID)

        let now = Date()
        let completion = ConversationResponseCompletedEvent(
            conversation_id: conversationID,
            response_id: responseID,
            updated_at: now
        )
        let message = ConversationItemAddedEvent(
            conversation_id: conversationID,
            message: MessageDTO(
                id: UUID(),
                conversation_id: conversationID,
                seq: 1,
                role: .assistant,
                text: "Resume output",
                created_at: now,
                updated_at: now
            )
        )
        await probe.complete(responseID: responseID, with: .completed(message: message, completion: completion))
        let result = try await task.value
        guard case .completed(let receivedMessage, let receivedCompletion) = result else {
            XCTFail("Expected completion")
            return
        }
        XCTAssertEqual(receivedMessage, message)
        XCTAssertEqual(receivedCompletion, completion)
    }

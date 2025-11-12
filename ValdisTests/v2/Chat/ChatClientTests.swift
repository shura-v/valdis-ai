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
        let itemsEvent = ConversationItemsCreateEvent(
            request_id: requestID,
            conversation_id: conversationID,
            items: [item]
        )
        let responseEvent = ConversationResponseCreateEvent(
            request_id: requestID,
            conversation_id: conversationID,
            reply_to: requestID,
            response_id: responseID,
            model: "model-a",
            params: nil
        )

        let task = try await client.submit(itemsEvent, responseEvent, nil)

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
        let itemsEvent = ConversationItemsCreateEvent(
            request_id: requestID,
            conversation_id: conversationID,
            items: [item]
        )
        let responseEvent = ConversationResponseCreateEvent(
            request_id: requestID,
            conversation_id: conversationID,
            reply_to: requestID,
            response_id: responseID,
            model: "model-b",
            params: nil
        )

        let task = try await client.submit(itemsEvent, responseEvent, nil)
        _ = await probe.nextCommand()

        await client.cancelActive(conversationID, nil)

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

    func testCancelActiveByConnectionCancelsAllResponses() async throws {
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

        let connectionID = UUID()
        let firstConversation = UUID()
        let secondConversation = UUID()
        await client.setConversationContext(firstConversation, snapshot, sessionState)
        await client.setConversationContext(secondConversation, snapshot, sessionState)

        func makeEvents(conversationID: UUID) -> (
            ConversationItemsCreateEvent,
            ConversationResponseCreateEvent
        ) {
            let requestID = UUID()
            let responseID = UUID()
            let item = ConversationItemsCreateEvent.Item(text: "Message \(conversationID)", id: requestID)
            let itemsEvent = ConversationItemsCreateEvent(
                request_id: requestID,
                conversation_id: conversationID,
                items: [item]
            )
            let responseEvent = ConversationResponseCreateEvent(
                request_id: requestID,
                conversation_id: conversationID,
                reply_to: requestID,
                response_id: responseID,
                model: "model-\(conversationID.uuidString.prefix(4))",
                params: nil
            )
            return (itemsEvent, responseEvent)
        }

        let (firstItemsEvent, firstResponseEvent) = makeEvents(conversationID: firstConversation)
        let (secondItemsEvent, secondResponseEvent) = makeEvents(conversationID: secondConversation)

        let firstTask = try await client.submit(firstItemsEvent, firstResponseEvent, connectionID)
        let secondTask = try await client.submit(secondItemsEvent, secondResponseEvent, connectionID)

        _ = await probe.nextCommand()
        _ = await probe.nextCommand()

        await client.cancelActive(nil, connectionID)

        do {
            _ = try await firstTask.value
            XCTFail("Expected first task cancellation")
        } catch is CancellationError {
            // expected
        }

        do {
            _ = try await secondTask.value
            XCTFail("Expected second task cancellation")
        } catch is CancellationError {
            // expected
        }

        let firstCancellations = await probe.cancellations(for: firstResponseEvent.response_id)
        XCTAssertEqual(firstCancellations.count, 1)
        XCTAssertEqual(firstCancellations.first?.responseID, firstResponseEvent.response_id)

        let secondCancellations = await probe.cancellations(for: secondResponseEvent.response_id)
        XCTAssertEqual(secondCancellations.count, 1)
        XCTAssertEqual(secondCancellations.first?.responseID, secondResponseEvent.response_id)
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
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            lastTransitionAt: Date(),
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
            withLlmLease: { _ in },
            withSttSession: { _, _ in },
            withTtsSession: { _, _ in },
            withHistorySession: { _ in },
            historySessionSnapshot: { nil },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in },
            updateSelection: { _ in },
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
            cancelInference: { cancellation in
                await probe.cancel(cancellation: cancellation)
            },
            addBeforeDisconnectHook: { _, _ in nil },
            removeBeforeDisconnectHook: { _ in }
        )

        let client = ChatClient.live(
            capabilitySessions: capabilitySessions,
            inferenceSessions: inferenceSessions
        )

        let conversationID = UUID()
        await client.setConversationContext(conversationID, provider, nil as SessionState?)

        func makeEvents() -> (
            ConversationItemsCreateEvent,
            ConversationResponseCreateEvent
        ) {
            let requestID = UUID()
            let responseID = UUID()
            let item = ConversationItemsCreateEvent.Item(text: "Hello", id: requestID)
            let itemsEvent = ConversationItemsCreateEvent(
                request_id: requestID,
                conversation_id: conversationID,
                items: [item]
            )
            let responseEvent = ConversationResponseCreateEvent(
                request_id: requestID,
                conversation_id: conversationID,
                reply_to: requestID,
                response_id: responseID,
                model: "model-reconnect",
                params: nil
            )
            return (itemsEvent, responseEvent)
        }

        let (firstItemsEvent, firstResponseEvent) = makeEvents()
        do {
            _ = try await client.submit(firstItemsEvent, firstResponseEvent, nil as UUID?)
            XCTFail("Expected session unavailable before reconnect")
        } catch let error as ChatClientError {
            XCTAssertEqual(error, .sessionUnavailable(conversationID: conversationID))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let (secondItemsEvent, secondResponseEvent) = makeEvents()
        let task = try await client.submit(secondItemsEvent, secondResponseEvent, nil as UUID?)

        let command = await probe.nextCommand()
        XCTAssertEqual(command.sessionState.connectionId, reconnectedSession.connectionId)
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
            response_id: secondResponseEvent.response_id,
            updated_at: now
        )
        let added = ConversationItemAddedEvent(
            conversation_id: conversationID,
            message: message
        )

        await probe.complete(
            responseID: secondResponseEvent.response_id,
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
        connectionId: UUID(),
        provider: snapshot,
        phase: .connected,
        lastTransitionAt: Date(),
        failure: nil
    )

    let capabilitySessions = CapabilitySessionsClient(
        current: { capability in
            capability == .llm ? sessionState : nil
        },
        observeStream: { _, _ in AsyncStream { continuation in continuation.finish() } },
        observeHistory: { _ in AsyncStream { continuation in continuation.finish() } },
        withLlmSession: { _ in },
        withLlmLease: { _ in },
        withSttSession: { _, _ in },
        withTtsSession: { _, _ in },
        withHistorySession: { _ in },
        historySessionSnapshot: { nil },
        addBeforeDisconnectHook: { _, _ in nil },
        removeBeforeDisconnectHook: { _ in },
        updateSelection: { _ in },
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
        cancelInference: { cancellation in
            await probe.cancel(cancellation: cancellation)
        },
        addBeforeDisconnectHook: { _, _ in nil },
        removeBeforeDisconnectHook: { _ in }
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

    func nextCommand() async -> InferenceCommand {
        if commands.isEmpty == false {
            return commands.removeFirst()
        }

        return await withCheckedContinuation { continuation in
            commandWaiters.append(continuation)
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

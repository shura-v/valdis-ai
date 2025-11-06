@testable import Valdis
import Foundation
import XCTest

final class ChatClientTests: XCTestCase {
    func testSubmitCreatesInferenceCommandAndCompletes() async throws {
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com"
        )
        let environment = makeChatClientEnvironment(descriptor: descriptor)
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
        guard case let .completed(messageEvent, completionEvent) = result else {
            XCTFail("Expected completed result")
            return
        }

        XCTAssertEqual(messageEvent, itemEvent)
        XCTAssertEqual(completionEvent, completed)
    }

    func testCancelActiveCancelsInferenceTask() async throws {
        let descriptor = ProviderDescriptor(
            id: UUID(),
            kind: .serverBacked,
            baseURL: "https://example.com"
        )
        let environment = makeChatClientEnvironment(descriptor: descriptor)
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
}

private func makeChatClientEnvironment(
    descriptor: ProviderDescriptor
) -> (
    client: ChatClient,
    probe: InferenceSessionsProbe,
    snapshot: ProviderSnapshot,
    sessionState: SessionState
) {
    let snapshot = ProviderSnapshot(
        id: descriptor.id,
        capability: .llm,
        kind: descriptor.kind,
        label: "Server Provider",
        baseURL: descriptor.baseURL,
        authKind: descriptor.authKind,
        keychainRef: descriptor.keychainRef,
        updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )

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
        withLlmSession: { _, _ in },
        withLlmLease: { _, _ in },
        withSttSession: { _, _ in },
        withTtsSession: { _, _ in },
        withHistorySession: { _, _ in },
        addBeforeDisconnectHook: { _, _ in nil },
        removeBeforeDisconnectHook: { _ in },
        updateSelection: { _ in },
        reset: { _ in }
    )

    let probe = InferenceSessionsProbe()

    let inferenceSessions = InferenceSessionsClient(
        current: { capability in
            capability == .llm ? sessionState : nil
        },
        observeStream: { _, _ in AsyncStream { continuation in continuation.finish() } },
        withSession: { _, _, _ in },
        runInference: { command in
            try await probe.run(command: command)
        },
        cancelInference: { cancellation in
            await probe.cancel(cancellation: cancellation)
        },
        addBeforeDisconnectHook: { _, _, _ in nil },
        removeBeforeDisconnectHook: { _ in }
    )

    let client = ChatClient.live(
        capabilitySessions: capabilitySessions,
        inferenceSessions: inferenceSessions
    )

    return (client, probe, snapshot, sessionState)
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

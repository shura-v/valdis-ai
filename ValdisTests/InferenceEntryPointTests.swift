import XCTest
@testable import Valdis
import SwiftData

final class InferenceEntryPointTests: XCTestCase {
    func testServerBackedEntryPointSendsEventThroughSender() async {
        let sender = TestRealtimeSender()
        let entryPoint = ServerBackedInferenceEntryPoint(sender: sender)
        let event = ProviderResponseCreateEvent(
            conversation_id: UUID(),
            messages: [.init(text: "hello", id: UUID())],
            model: "test",
            params: nil
        )

        await entryPoint.submit(event: event)

        let sent = await sender.sentEvents
        XCTAssertEqual(sent.count, 1)
        if let last = sent.last as? ProviderResponseCreateEvent {
            XCTAssertEqual(last.conversation_id, event.conversation_id)
            XCTAssertEqual(last.messages.first?.text, "hello")
        } else {
            XCTFail("Expected ProviderResponseCreateEvent")
        }
    }

    func testLocalEntryPointInvokesWorkflowRunner() async throws {
        let context = try await makeContext()
        let runner = TestWorkflowRunner()
        let provider = TestProvider(mode: .success("ok"))

        let entryPoint = LocalInferenceEntryPoint(
            runner: runner,
            context: context,
            providerFactory: {
                provider
            },
            connectionIdProvider: { UUID(uuidString: "11111111-1111-1111-1111-111111111111")! }
        )

        let event = ProviderResponseCreateEvent(
            conversation_id: UUID(),
            messages: [.init(text: "ping", id: UUID())],
            model: "model",
            params: nil
        )

        await entryPoint.submit(event: event)

        let handled = await runner.handled
        XCTAssertEqual(handled.count, 1)
        XCTAssertEqual(handled.first?.event.conversation_id, event.conversation_id)
        XCTAssertEqual(handled.first?.connectionId.uuidString, "11111111-1111-1111-1111-111111111111")
    }

    // MARK: - Helpers

    private func makeContext() async throws -> LLMProviderRealtimeContext {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: Conversation.self,
            Message.self,
            ProviderInstance.self,
            RoleSelection.self,
            LastInstance.self,
            LastResource.self,
            InstallableResource.self,
            configurations: configuration
        )

        let settings = await MainActor.run { AppSettings(defaults: UserDefaultsService(suiteName: "InferenceEntryPointTests")) }
        let deps = AppDependencies(container: container, appSettings: settings)
        let selection = SelectionContext()
        let graphRunner = GraphRunner(deps: deps, selection: selection)

        return LLMProviderRealtimeContext(
            conversationRepo: deps.conversations,
            messageRepo: deps.messages,
            inferenceStore: InferenceContextStore(),
            graphRunner: graphRunner,
            uuidGenerator: .live,
            dateProvider: .live,
            eventEmitter: RealtimeEventEmitter(socketStore: SocketStore(), settings: settings)
        )
    }
}

// MARK: - Test doubles

actor TestRealtimeSender: RealtimeEventSending {
    private(set) var sentEvents: [RealtimeEvent] = []

    nonisolated func send(event: RealtimeEvent) {
        Task { [weak self] in
            await self?.sentEvents.append(event)
        }
    }
}

actor TestWorkflowRunner: InferenceWorkflowRunning {
    private(set) var handled: [(event: ProviderResponseCreateEvent, connectionId: UUID)] = []

    func handleProviderResponseCreate(
        event: ProviderResponseCreateEvent,
        connectionId: UUID,
        provider: any InferenceWorkflowProvider,
        context: LLMProviderRealtimeContext
    ) async {
        handled.append((event, connectionId))
    }
}

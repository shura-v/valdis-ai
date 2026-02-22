import XCTest
import Vapor
@testable import Valdis

@MainActor
final class RealtimeRoutesTests: XCTestCase {
    func testHandleConversationItemsCreateDelegatesToLocalFacetIngest() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let messageId = UUID()

        let event = ConversationItemsCreateEvent(
            request_id: messageId,
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)]
        )

        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationItemsCreate(event, clientId: clientId)

        let recorded = await system.facet.recordedIngestRequests()
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.conversationID, conversationId)
        XCTAssertEqual(recorded.first?.items.first?.id, messageId)
        XCTAssertEqual(recorded.first?.source, .realtime)
    }

    func testHandleConversationItemsCreateEmitsErrorOnFacetFailure() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let requestId = UUID()
        let messageId = UUID()
        let event = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)]
        )

        await system.selection.setProvider(kind: .ollama)
        await system.facet.setError(LocalMessageFacetError.serverBackedProvider(kind: .ollama))

        await system.routes.handleConversationItemsCreate(event, clientId: clientId)

        let errors = await system.eventEmitter.errors
        XCTAssertEqual(errors.count, 1)
    }

    func testHandleConversationItemsCreateProcessesDuplicateRequestId() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let messageId = UUID()
        let requestId = UUID()

        let event = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)]
        )

        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationItemsCreate(event, clientId: clientId)
        await system.routes.handleConversationItemsCreate(event, clientId: clientId)

        let recorded = await system.facet.recordedIngestRequests()
        XCTAssertEqual(recorded.count, 2)
    }

    func testHandleConversationItemsCreateBuffersChunksUntilComplete() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let firstItem = ConversationItemsCreateEvent.Item(text: "Hello part one", id: UUID())
        let secondItem = ConversationItemsCreateEvent.Item(text: "Hello part two", id: UUID())

        await system.selection.setProvider(kind: .ollama)

        let firstChunk = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [firstItem],
            create_response: nil,
            has_more: true
        )

        await system.routes.handleConversationItemsCreate(firstChunk, clientId: clientId)
        let ingestedAfterFirst = await system.facet.recordedIngestRequests()
        XCTAssertTrue(ingestedAfterFirst.isEmpty)

        let responseEnvelope = ConversationItemsCreateEvent.ResponseEnvelope(
            response_id: responseId,
            reply_to: secondItem.id,
            model: "llama",
            params: nil
        )

        let finalChunk = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [secondItem],
            create_response: responseEnvelope,
            has_more: false
        )

        await system.routes.handleConversationItemsCreate(finalChunk, clientId: clientId)

        let ingested = await system.facet.recordedIngestRequests()
        XCTAssertEqual(ingested.count, 1)
        XCTAssertEqual(ingested.first?.items.map(\.id), [firstItem.id, secondItem.id])

        let started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.responseID, responseId)
        XCTAssertEqual(started.first?.requestID, requestId)
    }

    func testHandleConversationItemsCreateStartsResponseWhenEnvelopeProvided() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let messageId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let envelope = ConversationItemsCreateEvent.ResponseEnvelope(
            response_id: responseId,
            reply_to: messageId,
            model: "llama",
            params: nil
        )
        let event = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)],
            create_response: envelope
        )

        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationItemsCreate(event, clientId: clientId)

        let started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.responseID, responseId)
        XCTAssertEqual(started.first?.replyTo, messageId)
        XCTAssertEqual(started.first?.requestID, requestId)
        XCTAssertEqual(started.first?.model, envelope.model)
    }

    func testHandleConversationItemsCreateHonorsPromptModeInEnvelope() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let messageId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let envelope = ConversationItemsCreateEvent.ResponseEnvelope(
            response_id: responseId,
            reply_to: messageId,
            model: "llama",
            params: nil,
            prompt_mode: .voice
        )
        let event = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)],
            create_response: envelope
        )

        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationItemsCreate(event, clientId: clientId)

        let started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.promptMode, .voice)
    }

    func testHandleConversationItemsCreatePassesVoiceGenderHintFromEnvelope() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let messageId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let envelope = ConversationItemsCreateEvent.ResponseEnvelope(
            response_id: responseId,
            reply_to: messageId,
            model: "llama",
            params: nil,
            prompt_mode: .voice,
            voice_gender_hint: .female
        )
        let event = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)],
            create_response: envelope
        )

        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationItemsCreate(event, clientId: clientId)

        let started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.voiceGenderHint, .female)
    }

    func testHandleConversationResponseCreateDelegatesToLocalFacetStart() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let event = ConversationResponseCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            reply_to: UUID(),
            response_id: responseId,
            model: "llama",
            params: LLMParams(maxPromptTokens: 16)
        )

        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationResponseCreate(event, clientId: clientId)

        let started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.conversationID, conversationId)
        XCTAssertEqual(started.first?.model, event.model)
        XCTAssertEqual(started.first?.responseID, responseId)
        XCTAssertEqual(started.first?.source, .realtime)
        XCTAssertEqual(started.first?.replyTo, event.reply_to)
    }

    func testHandleConversationResponseCreateHonorsPromptMode() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let event = ConversationResponseCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            reply_to: UUID(),
            response_id: responseId,
            model: "llama",
            params: nil,
            prompt_mode: .voice
        )

        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationResponseCreate(event, clientId: clientId)

        let started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.promptMode, .voice)
    }

    func testHandleConversationResponseCreatePassesVoiceGenderHint() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let event = ConversationResponseCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            reply_to: UUID(),
            response_id: responseId,
            model: "llama",
            params: nil,
            prompt_mode: .voice,
            voice_gender_hint: .female
        )

        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationResponseCreate(event, clientId: clientId)

        let started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.voiceGenderHint, .female)
    }

    func testHandleConversationResponseCreateAttachesSessionState() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        await system.selection.setProvider(kind: .ollama)
        let provider = system.selection.currentProvider()

        let event = ConversationResponseCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            reply_to: UUID(),
            response_id: responseId,
            model: "llama",
            params: nil
        )

        await system.routes.handleConversationResponseCreate(event, clientId: clientId)

        let started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.session?.provider?.id, provider?.id)
        XCTAssertEqual(started.first?.session?.phase, .connected)
    }

    func testHandleConversationResponseCreateEmitsErrorOnFacetFailure() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let event = ConversationResponseCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            reply_to: UUID(),
            response_id: responseId,
            model: "llama",
            params: nil
        )

        await system.selection.setProvider(kind: .ollama)
        await system.facet.setError(LocalMessageFacetError.missingModel)

        await system.routes.handleConversationResponseCreate(event, clientId: clientId)

        let errors = await system.eventEmitter.errors
        XCTAssertEqual(errors.count, 1)
    }

    func testHandleConversationResponseCreateProcessesDuplicateRequestId() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let requestId = UUID()

        let event = ConversationResponseCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            reply_to: UUID(),
            response_id: UUID(),
            model: "llama",
            params: nil
        )

        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationResponseCreate(event, clientId: clientId)
        await system.routes.handleConversationResponseCreate(event, clientId: clientId)

        let started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 2)
    }

    func testHandleConversationResponseCreateRecoversAfterProviderReconnect() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let event = ConversationResponseCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            reply_to: UUID(),
            response_id: responseId,
            model: "llama",
            params: nil
        )

        await system.routes.handleConversationResponseCreate(event, clientId: clientId)

        let initialErrors = await system.eventEmitter.errors.count
        var started = await system.facet.recordedStartRequests()
        XCTAssertTrue(started.isEmpty)

        await system.selection.setProvider(kind: .ollama)

        let retriedEvent = ConversationResponseCreateEvent(
            request_id: UUID(),
            conversation_id: conversationId,
            reply_to: event.reply_to,
            response_id: responseId,
            model: event.model,
            params: event.params
        )
        await system.routes.handleConversationResponseCreate(retriedEvent, clientId: clientId)

        let errors = await system.eventEmitter.errors
        XCTAssertEqual(errors.count, initialErrors)
        started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.conversationID, conversationId)
        XCTAssertEqual(started.first?.responseID, responseId)
    }

    func testModelLifecycleEventsBroadcastToRealtimeClients() async throws {
        let registryHarness = CapabilityRegistryClientHarness()
        let system = try await makeSystem(registryClient: registryHarness.client)
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost"
        )
        let started = ModelLifecycleEvent(
            capability: .llm,
            provider: provider,
            modelID: "llama3.2",
            action: .unload,
            status: .started,
            message: "queued"
        )
        let succeeded = ModelLifecycleEvent(
            capability: .llm,
            provider: provider,
            modelID: "llama3.2",
            action: .unload,
            status: .succeeded,
            message: nil
        )
        registryHarness.send(.modelLifecycle(started))
        registryHarness.send(.modelLifecycle(succeeded))

        try await Task.sleep(nanoseconds: 50_000_000)

        let lifecycleEvents = await system.eventEmitter.lifecycleEvents()
        XCTAssertEqual(lifecycleEvents.count, 2)
        XCTAssertEqual(lifecycleEvents.first?.status, .started)
        XCTAssertEqual(lifecycleEvents.first?.message, "queued")
        XCTAssertEqual(lifecycleEvents.last?.status, .succeeded)
        XCTAssertEqual(lifecycleEvents.last?.provider_id, provider.id)
    }

    func testHandleConversationItemsCreateAttachesSessionState() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let messageId = UUID()
        let requestId = UUID()

        await system.selection.setProvider(kind: .ollama)
        let provider = system.selection.currentProvider()

        let event = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)]
        )

        await system.routes.handleConversationItemsCreate(event, clientId: clientId)

        let ingested = await system.facet.recordedIngestRequests()
        XCTAssertEqual(ingested.count, 1)
        XCTAssertEqual(ingested.first?.session?.provider?.id, provider?.id)
    }

    func testRoutesUseLatestProviderAfterSelectionChange() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let event = ConversationResponseCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            reply_to: UUID(),
            response_id: responseId,
            model: "llama",
            params: nil
        )

        let firstProviderID = UUID()
        await system.selection.setProvider(
            kind: .ollama,
            baseURL: "http://localhost:11434",
            id: firstProviderID
        )
        await system.routes.handleConversationResponseCreate(event, clientId: clientId)

        var started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.last?.session?.provider?.id, firstProviderID)
        XCTAssertEqual(started.last?.session?.provider?.baseURL, "http://localhost:11434")

        let secondProviderID = UUID()
        await system.selection.setProvider(
            kind: .ollama,
            baseURL: "http://localhost:11435",
            id: secondProviderID
        )
        let secondEvent = ConversationResponseCreateEvent(
            request_id: UUID(),
            conversation_id: conversationId,
            reply_to: event.reply_to,
            response_id: UUID(),
            model: event.model,
            params: nil
        )
        await system.routes.handleConversationResponseCreate(secondEvent, clientId: clientId)

        started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 2)
        XCTAssertEqual(started.last?.session?.provider?.id, secondProviderID)
        XCTAssertEqual(started.last?.session?.provider?.baseURL, "http://localhost:11435")
    }

    func testHandleConversationItemsCreateEmitsErrorWhenSessionUnavailable() async throws {
        let system = try await makeSystem()
        let clientId = UUID()
        let conversationId = UUID()
        let messageId = UUID()

        let event = ConversationItemsCreateEvent(
            request_id: UUID(),
            conversation_id: conversationId,
            items: [.init(text: "Hello", id: messageId)]
        )

        await system.routes.handleConversationItemsCreate(event, clientId: clientId)

        let ingested = await system.facet.recordedIngestRequests()
        XCTAssertEqual(ingested.count, 0)
        let errors = await system.eventEmitter.errors
        XCTAssertEqual(errors.count, 1)
    }

}

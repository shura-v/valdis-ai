import XCTest
import Vapor
@testable import Valdis

@MainActor
final class RealtimeRoutesTests: XCTestCase {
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

    func testHandleConversationResponseCreateAttachesRuntimeToolCatalog() async throws {
        let system = try await makeSystem()
        let clientId = await system.routes.clientHub.register()
        let conversationId = UUID()
        let event = ConversationResponseCreateEvent(
            request_id: UUID(),
            conversation_id: conversationId,
            reply_to: UUID(),
            response_id: UUID(),
            model: "llama",
            params: nil
        )
        let toolsEvent = ClientToolsUpdatedEvent(
            request_id: UUID(),
            use_server_tools: false,
            tools: [expectedNearbyPlacesTool(enabled: true)]
        )

        await system.routes.handleClientToolsUpdated(toolsEvent, clientId: clientId)
        await system.selection.setProvider(kind: .ollama)
        await system.routes.handleConversationResponseCreate(event, clientId: clientId)

        let started = await system.facet.recordedStartRequests()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.tools, [expectedNearbyPlacesTool(enabled: true)])
        XCTAssertEqual(started.first?.realtimeClientID, clientId)
        XCTAssertEqual(started.first?.clientTools, [expectedNearbyPlacesTool(enabled: true)])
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
        await system.facet.setError(AppError(code: .inference(.modelSelectionMissing)))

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

    func testUnsupportedInboundEventEmitsUpdateGuidance() async throws {
        let system = try await makeSystem()
        let clientId = UUID()

        await system.routes.handleUnsupportedInboundEvent(
            eventType: ConversationResponseCreatedEvent.eventType,
            ws: nil,
            clientId: clientId
        )

        let errors = await system.eventEmitter.errors
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual(
            errors.first,
            "This realtime event is no longer supported. Update the Mac app and client app to the latest version, then try again."
        )
    }

    func testUnknownInboundEventTypeEmitsUpdateGuidance() async throws {
        let system = try await makeSystem()
        let clientId = UUID()

        await system.routes.handleUnknownInboundEventType(
            "tool.execute.request",
            ws: nil,
            clientId: clientId
        )

        let errors = await system.eventEmitter.errors
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual(
            errors.first,
            "This realtime event is no longer supported. Update the Mac app and client app to the latest version, then try again."
        )
    }

    func testRealtimeCodecDecodesConversationToolsSkip() throws {
        let event = ConversationToolsSkipEvent(
            conversation_id: UUID(),
            response_id: UUID()
        )

        let data = try RealtimeEventCodec.encode(event)
        let decoded = try RealtimeEventCodec.decode(data)
        let typed = try XCTUnwrap(decoded as? ConversationToolsSkipEvent)
        XCTAssertEqual(typed, event)
    }

    func testRealtimeCodecDecodesToolExecuteAbort() throws {
        let event = ToolExecuteAbortEvent(
            request_id: UUID(),
            conversation_id: UUID(),
            response_id: UUID(),
            tool_call_id: UUID(),
            tool_name: CurrentDateTimeTool.name
        )

        let data = try RealtimeEventCodec.encode(event)
        let decoded = try RealtimeEventCodec.decode(data)
        let typed = try XCTUnwrap(decoded as? ToolExecuteAbortEvent)
        XCTAssertEqual(typed, event)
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

    func testHandleClientToolsUpdatedStoresSnapshotPerClient() async throws {
        let system = try await makeSystem()
        let clientId = await system.routes.clientHub.register()
        let event = ClientToolsUpdatedEvent(
            request_id: UUID(),
            use_server_tools: true,
            tools: [expectedNearbyPlacesTool(enabled: true)]
        )

        await system.routes.handleClientToolsUpdated(event, clientId: clientId)

        let snapshot = await system.routes.clientHub.clientToolsSnapshot(for: clientId)
        XCTAssertEqual(snapshot?.tools, [expectedNearbyPlacesTool(enabled: true)])
        XCTAssertEqual(snapshot?.useServerTools, true)
    }

    func testClientToolsUpdatedPayloadContainsIndividualSettingsOnly() throws {
        let event = ClientToolsUpdatedEvent(
            request_id: UUID(),
            use_server_tools: true,
            tools: [expectedNearbyPlacesTool(enabled: true)]
        )

        let envelope = try RealtimeEventEnvelope(event)
        let payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: envelope.payload) as? [String: Any]
        )

        XCTAssertNil(payload["tools_enabled"])
        XCTAssertEqual(payload["use_server_tools"] as? Bool, true)
        XCTAssertEqual((payload["tools"] as? [[String: Any]])?.count, 1)
    }

    func testUnregisterConnectionClearsClientToolsSnapshot() async throws {
        let system = try await makeSystem()
        let clientId = await system.routes.clientHub.register()
        let event = ClientToolsUpdatedEvent(
            request_id: UUID(),
            use_server_tools: false,
            tools: [expectedNearbyPlacesTool(enabled: false)]
        )

        await system.routes.handleClientToolsUpdated(event, clientId: clientId)
        await system.routes.unregisterConnection(clientId: clientId)

        let snapshot = await system.routes.clientHub.clientToolsSnapshot(for: clientId)
        XCTAssertNil(snapshot)
    }

}

private func expectedNearbyPlacesTool(enabled: Bool) -> ToolDefinitionDTO {
    ClientToolRegistry.nearbyPlaces.definition(enabled: enabled)
}

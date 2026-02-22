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

@MainActor
final class RealtimeRoutesIntegrationTests: XCTestCase {
    func testRealtimeInferenceCompletesThroughLocalPipeline() async throws {
        let system = try await makeIntegrationSystem()
        _ = try await system.configureProvider(kind: .ollama)

        let clientId = UUID()
        let conversationId = UUID()
        let messageId = UUID()
        let requestId = UUID()
        let responseId = UUID()

        let responseEnvelope = ConversationItemsCreateEvent.ResponseEnvelope(
            response_id: responseId,
            reply_to: messageId,
            model: "integration-model",
            params: nil
        )
        let ingestEvent = ConversationItemsCreateEvent(
            request_id: requestId,
            conversation_id: conversationId,
            items: [.init(text: "Hello from realtime", id: messageId)],
            create_response: responseEnvelope
        )

        await system.routes.handleConversationItemsCreate(ingestEvent, clientId: clientId)

        let snapshots = try await system.waitForAssistantMessage(conversationId: conversationId)
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(snapshots.map(\.role), [.user, .assistant])
        XCTAssertEqual(snapshots.last?.text, "Echo: Hello from realtime")

        let recordedRequests = await system.capabilityHandler.requests()
        XCTAssertEqual(recordedRequests.count, 1)
        XCTAssertEqual(recordedRequests.first?.history.map(\.text).last, "Hello from realtime")
        XCTAssertEqual(recordedRequests.first?.modelID, responseEnvelope.model)

        let conversation = try await system.storage.conversations.snapshot(conversationId)
        XCTAssertEqual(conversation?.state, .idle)

        let errors = await system.eventEmitter.errors
        XCTAssertTrue(errors.isEmpty)
    }

    func testServerBackedProviderTriggersLegacyGuard() async throws {
        let system = try await makeIntegrationSystem()
        _ = try await system.configureProvider(kind: .serverBacked)

        let clientId = UUID()
        let conversationId = UUID()
        let messageId = UUID()

        let ingestEvent = ConversationItemsCreateEvent(
            request_id: UUID(),
            conversation_id: conversationId,
            items: [.init(text: "Should route remotely", id: messageId)],
            create_response: .init(
                response_id: UUID(),
                reply_to: messageId,
                model: "integration-model",
                params: nil
            )
        )

        await system.routes.handleConversationItemsCreate(ingestEvent, clientId: clientId)

        let recordedRequests = await system.capabilityHandler.requests()
        XCTAssertTrue(recordedRequests.isEmpty)

        let messages = try await system.storage.messages.orderedMessages(conversationId: conversationId)
        XCTAssertTrue(messages.isEmpty)

        let errors = await system.eventEmitter.errors
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(errors.allSatisfy { $0.contains("server-backed") })
    }

    func testServerBackedBaseURLChangeUpdatesSessionState() async throws {
        let system = try await makeIntegrationSystem()
        let providerID = UUID()

        _ = try await system.configureProvider(
            kind: .serverBacked,
            providerID: providerID,
            baseURL: "https://primary.example"
        )
        var state = await system.stateRegistry.currentState(for: .llm)
        XCTAssertEqual(state.provider?.baseURL, "https://primary.example")

        _ = try await system.configureProvider(
            kind: .serverBacked,
            providerID: providerID,
            baseURL: "https://secondary.example"
        )
        try await system.waitUntilConnected()
        state = await system.stateRegistry.currentState(for: .llm)
        XCTAssertEqual(state.provider?.baseURL, "https://secondary.example")
    }

    func testAttachmentUploadIngestOverwritesDurableFileForSameAttachmentID() async throws {
        let system = try await makeIntegrationSystem()
        let attachmentID = UUID()
        let conversationID = UUID()
        let firstPayload = Data([0x01, 0x02, 0x03, 0x04])
        let secondPayload = Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE])

        let firstAck = try await system.routes.ingestAttachmentUpload(
            conversationID: conversationID,
            attachmentID: attachmentID,
            bytes: firstPayload,
            providedMimeType: "image/jpeg"
        )
        XCTAssertEqual(firstAck.attachment_id, attachmentID)

        let secondAck = try await system.routes.ingestAttachmentUpload(
            conversationID: conversationID,
            attachmentID: attachmentID,
            bytes: secondPayload,
            providedMimeType: "image/jpeg"
        )
        XCTAssertEqual(secondAck.attachment_id, attachmentID)

        let snapshot = try await system.storage.attachments.snapshot(attachmentID)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.byteSize, Int64(secondPayload.count))

        guard
            let rootURL = AttachmentFileCleanup.attachmentsRootURL(createIfMissing: false),
            let relativePath = snapshot?.originalRelativePath
        else {
            XCTFail("Attachment file path unavailable")
            return
        }
        let storedURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        let storedBytes = try Data(contentsOf: storedURL)
        XCTAssertEqual(storedBytes, secondPayload)
    }

    func testAttachmentUploadIngestWithEmptyExistingPathKeepsRootAndStoresFile() async throws {
        let system = try await makeIntegrationSystem()
        let attachmentID = UUID()
        let conversationID = UUID()
        let payload = Data([0x10, 0x20, 0x30, 0x40])

        let placeholder = AttachmentSnapshot(
            id: attachmentID,
            conversationId: IdGenerator.null,
            kind: .image,
            mimeType: "image/jpeg",
            width: 0,
            height: 0,
            byteSize: 0,
            sha256: "",
            originalRelativePath: "",
            previewRelativePath: "",
            createdAt: Date(),
            caption: ""
        )
        try await system.storage.attachments.upsert(placeholder)

        let ack = try await system.routes.ingestAttachmentUpload(
            conversationID: conversationID,
            attachmentID: attachmentID,
            bytes: payload,
            providedMimeType: "image/jpeg"
        )
        XCTAssertEqual(ack.attachment_id, attachmentID)

        let snapshot = try await system.storage.attachments.snapshot(attachmentID)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.byteSize, Int64(payload.count))
        XCTAssertFalse(snapshot?.originalRelativePath.isEmpty ?? true)

        guard
            let rootURL = AttachmentFileCleanup.attachmentsRootURL(createIfMissing: false),
            let relativePath = snapshot?.originalRelativePath
        else {
            XCTFail("Attachment file path unavailable")
            return
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: rootURL.path))

        let storedURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        let storedBytes = try Data(contentsOf: storedURL)
        XCTAssertEqual(storedBytes, payload)
    }

    func testAttachmentDownloadPayloadReturnsStoredBytesAndMimeType() async throws {
        let system = try await makeIntegrationSystem()
        let attachmentID = UUID()
        let conversationID = UUID()
        let payload = Data([0xAB, 0xCD, 0xEF])

        _ = try await system.routes.ingestAttachmentUpload(
            conversationID: conversationID,
            attachmentID: attachmentID,
            bytes: payload,
            providedMimeType: "image/png"
        )

        let downloaded = try await system.routes.downloadAttachmentPayload(attachmentID: attachmentID)
        XCTAssertEqual(downloaded.bytes, payload)
        XCTAssertEqual(downloaded.mimeType, "image/png")
    }
}

private struct TestSystem {
    let routes: RealtimeRoutes
    let facet: LocalMessageFacetStub
    let eventEmitter: TestEventEmitter
    let selection: SelectionHarness
}

@MainActor
private func makeSystem(
    registryClient: CapabilitySessionRegistryClient? = nil
) async throws -> TestSystem {
    let storage = try Valdis.Storage.makeInMemoryTestStorage()
    let conversationRepo = storage.conversations
    let messageRepo = storage.messages
    let runtimeStore = ConversationRuntimeStore()
    let socketStore = SocketStore()
    let clientHub = ClientHub()
    let eventEmitter = TestEventEmitter()

    let selectionHarness = SelectionHarness()
    let capabilitySessions = makeCapabilitySessions(selectionHarness: selectionHarness)

    let sessionRegistryClient = registryClient ?? CapabilitySessionRegistryClient(
        events: {
            AsyncStream { continuation in
                continuation.finish()
            }
        },
        sessionEvents: {
            AsyncStream { continuation in
                continuation.finish()
            }
        }
    )

    let context = LlmRealtimeContext(
        conversationRepo: conversationRepo,
        messageRepo: messageRepo,
        runtimeStore: runtimeStore,
        idGenerator: .live,
        dateProvider: .live,
        eventEmitter: eventEmitter,
        capabilitySessions: capabilitySessions,
        inferenceSessions: .noop,
        capabilitySessionRegistry: sessionRegistryClient
    )

    let realtimeDeps = RealtimeDependencies(
        clientHub: clientHub,
        socketStore: socketStore,
        context: context
    )

    let facet = LocalMessageFacetStub()
    let client = await facet.client()
    let conversationsFacet = LocalConversationsFacetStub()
    let conversationsClient = await conversationsFacet.client()

    let routes = RealtimeRoutes(
        storage: storage,
        realtimeDeps: realtimeDeps,
        localMessageFacet: client,
        localConversationsFacet: conversationsClient
    )

    return TestSystem(
        routes: routes,
        facet: facet,
        eventEmitter: eventEmitter,
        selection: selectionHarness
    )
}

private actor LocalMessageFacetStub {
    private var ingested: [LocalMessageRequest] = []
    private var started: [LocalMessageRequest] = []
    private var injectedError: Error?
    private var regenerateTitleResult: ConversationTitleGenerator.RequestResult = .started

    func client() -> LocalMessageFacetClient {
        LocalMessageFacetClient(
            ingest: { [weak self] request in
                guard let self else { return }
                try await self.handleIngest(request)
            },
            startResponse: { [weak self] request in
                guard let self else { return }
                try await self.handleStart(request)
            },
            submit: { [weak self] request in
                guard let self else { return }
                try await self.handleSubmit(request)
            },
            edit: { _ in },
            cancelActiveInference: { _ in },
            regenerateTitle: { [weak self] _, _ in
                guard let self else { return .inFlight }
                return await self.handleRegenerateTitle()
            }
        )
    }

    func setError(_ error: Error?) {
        injectedError = error
    }

    func setRegenerateTitleResult(_ result: ConversationTitleGenerator.RequestResult) {
        regenerateTitleResult = result
    }

    func recordedIngestRequests() -> [LocalMessageRequest] { ingested }

    func recordedStartRequests() -> [LocalMessageRequest] { started }

    private func recordIngest(_ request: LocalMessageRequest) {
        ingested.append(request)
    }

    private func recordStart(_ request: LocalMessageRequest) {
        started.append(request)
    }

    private func handleIngest(_ request: LocalMessageRequest) async throws {
        if let error = injectedError {
            throw error
        }
        recordIngest(request)
    }

    private func handleStart(_ request: LocalMessageRequest) async throws {
        if let error = injectedError {
            throw error
        }
        recordStart(request)
    }

    private func handleSubmit(_ request: LocalMessageRequest) async throws {
        try await handleIngest(request)
        try await handleStart(request)
    }

    private func handleRegenerateTitle() -> ConversationTitleGenerator.RequestResult {
        regenerateTitleResult
    }
}

private actor LocalConversationsFacetStub {
    func client() -> LocalConversationsFacetClient {
        LocalConversationsFacetClient(
            create: { _, _ in },
            edit: { _, _ in },
            delete: { _ in }
        )
    }
}

@MainActor
private func makeCapabilitySessions(selectionHarness: SelectionHarness) -> CapabilitySessionsClient {
    let defaultModels = ["test-model"]

    return CapabilitySessionsClient(
        current: { capability in
            guard capability == .llm else { return nil }
            guard let provider = await selectionHarness.currentProvider() else { return nil }
            return SessionState(
                capability: .llm,
                provider: provider,
                phase: .connected,
                failure: nil
            )
        },
        observeStream: { _, _ in AsyncStream { $0.finish() } },
        observeHistory: { _ in AsyncStream { $0.finish() } },
        withLlmSession: { body in
            guard let provider = await selectionHarness.currentProvider() else {
                throw CapabilitySessionRegistryError.capabilityNotConfigured(.llm)
            }
            let session = LlmSession(
                snapshot: provider,
                capability: TestLlmCapability(models: defaultModels),
                policy: SessionPolicy()
            )
            let state = SessionState(
                capability: .llm,
                provider: provider,
                phase: .connected,
                failure: nil
            )
            try await body(session, state)
        },
        withSttSession: { _ in },
        withTtsSession: { _ in },
        withHistorySession: { _ in },
        historySessionSnapshot: { nil },
        updateInventory: { _, _ in },
        refreshInventory: { _ in },
        ensurePersistentConnections: { }
    )
}

private struct TestLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    var models: [String]

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        models.map { LlmModel(id: $0) }
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        throw CancellationError()
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {}
}

private actor TestEventEmitter: RealtimeEventEmitting {
    private(set) var errors: [String] = []
    private(set) var createdMessages: [MessageDTO] = []
    private(set) var stateChanges: [ConversationDTO] = []
    private var lifecycleEventsStorage: [ProviderModelLifecycleEvent] = []

    func sendMessageIgnored(id _: UUID) async {}

    func sendMessageCreated(
        _ dto: MessageDTO,
        conversationId _: UUID
    ) async throws {
        createdMessages.append(dto)
    }

    func sendMessageUpdated(
        _ dto: MessageDTO,
        conversationId _: UUID
    ) async throws {}

    func sendConversationStateChanged(_ dto: ConversationDTO) async {
        stateChanges.append(dto)
    }

    func sendConversationDeleted(conversationId _: UUID) async {}

    func broadcastToAllConnections(_ event: any RealtimeEvent) async {
        if let lifecycle = event as? ProviderModelLifecycleEvent {
            lifecycleEventsStorage.append(lifecycle)
        }
    }

    func sendError(
        msg: String,
        ws _: WebSocket?,
        conversationId _: UUID?,
        details _: [String: String]
    ) async {
        errors.append(msg)
    }

    func messages() -> [MessageDTO] { createdMessages }

    func states() -> [ConversationDTO] { stateChanges }

    func lifecycleEvents() -> [ProviderModelLifecycleEvent] {
        lifecycleEventsStorage
    }
}

@MainActor
private final class SelectionHarness {
    private var provider: ProviderSnapshot?

    func setProvider(
        kind: ProviderKind,
        baseURL: String? = nil,
        id: UUID = UUID()
    ) async {
        provider = ProviderSnapshot(
            id: id,
            capability: .llm,
            kind: kind,
            label: "Provider",
            baseURL: baseURL ?? defaultBaseURL(for: kind)
        )
    }

    func currentProvider() -> ProviderSnapshot? {
        provider
    }

    private func defaultBaseURL(for kind: ProviderKind) -> String {
        switch kind {
        case .ollama:
            return "http://localhost"
        case .openAICompatible:
            return ProviderDefaults.LLM.OpenAICompatible.openAIBaseURL
        case .anthropic:
            return ProviderDefaults.LLM.Anthropic.baseURL
        case .serverBacked:
            return "https://example.invalid"
        case .apple, .whisper:
            return "http://localhost"
        }
    }
}

private final class CapabilityRegistryClientHarness: @unchecked Sendable {
    lazy var client: CapabilitySessionRegistryClient = {
        CapabilitySessionRegistryClient(
            events: { [weak self] in
                guard let self else {
                    return AsyncStream { $0.finish() }
                }
                guard self.streamConsumed == false else {
                    return AsyncStream { $0.finish() }
                }
                self.streamConsumed = true
                return self.stream
            },
            sessionEvents: {
                AsyncStream { continuation in
                    continuation.finish()
                }
            }
        )
    }()
    private let stream: AsyncStream<CapabilitySessionRegistryEvent>
    private let continuation: AsyncStream<CapabilitySessionRegistryEvent>.Continuation
    private var streamConsumed = false

    init() {
        var continuation: AsyncStream<CapabilitySessionRegistryEvent>.Continuation!
        let stream = AsyncStream<CapabilitySessionRegistryEvent> { continuation = $0 }
        self.stream = stream
        self.continuation = continuation
    }

    func send(_ event: CapabilitySessionRegistryEvent) {
        continuation.yield(event)
    }

    func finish() {
        continuation.finish()
    }
}

@MainActor
private func makeIntegrationSystem() async throws -> RealtimeInferenceTestSystem {
    let storage = try Valdis.Storage.makeInMemoryTestStorage()
    let runtimeStore = ConversationRuntimeStore()
    let socketStore = SocketStore()
    let clientHub = ClientHub()
    let eventEmitter = TestEventEmitter()
    let stateRegistry = CapabilitySessionStateRegistry()
    let handler = IntegrationTestLlmCapabilityHandler()
    let providerStore = ProviderSnapshotStore()

    let registry = CapabilitySessionRegistry(
        sessionRegistry: stateRegistry,
        llmFactory: LlmCapabilityFactory { _ in
            (IntegrationTestLlmCapability(handler: handler), nil)
        },
        sttFactory: .unsupported,
        ttsFactory: .unsupported,
        policy: SessionPolicy(),
        providerInstances: .test(store: providerStore),
        storageSelections: .noop,
    )

    let capabilitySessions = CapabilitySessionsClient.live(
        registry: registry,
        stateRegistry: stateRegistry
    )
    let inferenceSessions = InferenceSessionsClient.live(capabilitySessions: capabilitySessions)

    let inferenceRunner = InferenceRunner(
        conversationRepo: storage.conversations,
        messageRepo: storage.messages,
        runtimeStore: runtimeStore,
        eventEmitter: eventEmitter,
        idGenerator: .live,
        inferenceSessions: inferenceSessions,
        promptOrchestrator: PromptOrchestrator(promptTemplates: .testValue)
    )

    let localFacetActor = LocalMessageFacet(
        conversationRepo: storage.conversations,
        messageRepo: storage.messages,
        inferenceRunner: inferenceRunner,
        eventEmitter: eventEmitter,
        runtimeStore: runtimeStore,
        dateProvider: .live,
        capabilitySessions: capabilitySessions,
        inferenceSessions: inferenceSessions
    )
    let storageClient = StorageClient.live(storage: storage)
    let conversationsClient = ConversationsClient.live(storageClient: storageClient)
    let messageDeletionClient = MessageDeletionClient.live(
        messages: MessagesClient.live(repo: storage.messages),
        attachments: AttachmentDeletionClient.live(storageAttachments: storageClient.attachments)
    )
    let conversationDeletionClient = ConversationDeletionClient.live(
        conversations: conversationsClient,
        messages: messageDeletionClient
    )
    let localConversationsFacetActor = LocalConversationsFacet(
        conversations: conversationsClient,
        conversationDeletion: conversationDeletionClient,
        eventEmitter: eventEmitter,
        runtimeStore: runtimeStore,
        dateProvider: .live
    )

    let registryClient = CapabilitySessionRegistryClient.live(registry: registry)

    let context = LlmRealtimeContext(
        conversationRepo: storage.conversations,
        messageRepo: storage.messages,
        runtimeStore: runtimeStore,
        idGenerator: .live,
        dateProvider: .live,
        eventEmitter: eventEmitter,
        capabilitySessions: capabilitySessions,
        inferenceSessions: inferenceSessions,
        capabilitySessionRegistry: registryClient
    )

    let realtimeDeps = RealtimeDependencies(
        clientHub: clientHub,
        socketStore: socketStore,
        context: context
    )

    let routes = RealtimeRoutes(
        storage: storage,
        realtimeDeps: realtimeDeps,
        localMessageFacet: .live(facet: localFacetActor),
        localConversationsFacet: .live(facet: localConversationsFacetActor)
    )

    return RealtimeInferenceTestSystem(
        storage: storage,
        routes: routes,
        registry: registry,
        stateRegistry: stateRegistry,
        eventEmitter: eventEmitter,
        capabilityHandler: handler,
        providerStore: providerStore
    )
}

@MainActor
private struct RealtimeInferenceTestSystem {
    let storage: Valdis.Storage
    let routes: RealtimeRoutes
    let registry: CapabilitySessionRegistry
    let stateRegistry: CapabilitySessionStateRegistry
    let eventEmitter: TestEventEmitter
    let capabilityHandler: IntegrationTestLlmCapabilityHandler
    let providerStore: ProviderSnapshotStore

    func configureProvider(
        kind: ProviderKind,
        providerID: UUID = UUID(),
        baseURL: String? = nil
    ) async throws -> ProviderSnapshot {
        let snapshot = ProviderSnapshot(
            id: providerID,
            capability: .llm,
            kind: kind,
            label: "\(kind.rawValue.capitalized)",
            baseURL: baseURL ?? defaultBaseURL(for: kind)
        )
        try await applySelection(snapshot, capability: .llm, registry: registry, store: providerStore)
        try await waitUntilConnected()
        return snapshot
    }

    func waitUntilConnected(timeout seconds: Double = 2) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(seconds)
        while clock.now < deadline {
            let state = await stateRegistry.currentState(for: .llm)
            if state.phase == .connected {
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw RealtimeInferenceTestError.timeout("LLM session did not reach connected state")
    }

    func waitForAssistantMessage(conversationId: UUID, timeout seconds: Double = 2) async throws -> [MessageSnapshot] {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(seconds)
        while clock.now < deadline {
            let snapshots = try await storage.messages.orderedMessages(conversationId: conversationId)
            if snapshots.contains(where: { $0.role == MessageRole.assistant }) {
                return snapshots
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw RealtimeInferenceTestError.timeout("Assistant message was not persisted")
    }
}

private func defaultBaseURL(for kind: ProviderKind) -> String {
    switch kind {
    case .serverBacked:
        return "https://example.invalid"
    case .ollama, .openAICompatible, .anthropic, .apple, .whisper:
        return "http://localhost"
    }
}

private enum RealtimeInferenceTestError: Error {
    case timeout(String)
}

private actor IntegrationTestLlmCapabilityHandler {
    private var recordedRequests: [LlmInferenceRequest] = []
    private var recordedCancellations: [LlmResponseCancellation] = []

    func record(request: LlmInferenceRequest) {
        recordedRequests.append(request)
    }

    func recordCancellation(_ cancellation: LlmResponseCancellation) {
        recordedCancellations.append(cancellation)
    }

    func requests() -> [LlmInferenceRequest] {
        recordedRequests
    }
}

private struct IntegrationTestLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    let handler: IntegrationTestLlmCapabilityHandler

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        [LlmModel(id: "integration-model")]
    }

    func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        await handler.record(request: request)
        let now = Date()
        let echoedUser = request.promptEnvelope?
            .history
            .reversed()
            .first(where: { $0.role == .user })?
            .content
            ?? request.history.last(where: { $0.role == .user })?.text
            ?? request.items.last?.text
            ?? ""
        let dto = MessageDTO(
            id: UUID(),
            conversation_id: request.conversationID,
            seq: 0,
            role: .assistant,
            text: "Echo: \(echoedUser)",
            created_at: now,
            updated_at: now
        )
        let added = ConversationItemAddedEvent(
            conversation_id: request.conversationID,
            message: dto
        )
        let completion = ConversationResponseCompletedEvent(
            conversation_id: request.conversationID,
            response_id: request.responseID,
            updated_at: now
        )
        return .completed(message: added, completion: completion)
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        await handler.recordCancellation(cancellation)
    }
}

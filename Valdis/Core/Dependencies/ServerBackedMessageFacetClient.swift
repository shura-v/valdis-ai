import Dependencies
import Foundation
import XCTestDynamicOverlay

struct ServerBackedMessageStageRequest: Sendable, Equatable {
    var provider: ProviderSnapshot
    var conversationID: UUID
    var messageID: UUID
    var text: String
    var origin: MessageOrigin
    var createdAt: Date
    var isNewConversation: Bool
    var attachmentIDs: [UUID]

    init(
        provider: ProviderSnapshot,
        conversationID: UUID,
        messageID: UUID,
        text: String,
        origin: MessageOrigin = .text,
        createdAt: Date,
        isNewConversation: Bool,
        attachmentIDs: [UUID] = []
    ) {
        self.provider = provider
        self.conversationID = conversationID
        self.messageID = messageID
        self.text = text
        self.origin = origin
        self.createdAt = createdAt
        self.isNewConversation = isNewConversation
        self.attachmentIDs = attachmentIDs
    }
}

struct ServerBackedMessageSubmitRequest: Sendable, Equatable {
    var provider: ProviderSnapshot
    var conversationID: UUID
    var requestID: UUID
    var responseID: UUID
    var items: [ConversationItemsCreateEvent.Item]
    var model: String?
    var params: LLMParams?
    var promptMode: PromptMode
    var languageCode: String?
    var voiceGenderHint: TTSVoiceGender?

    init(
        provider: ProviderSnapshot,
        conversationID: UUID,
        requestID: UUID,
        responseID: UUID,
        items: [ConversationItemsCreateEvent.Item],
        model: String?,
        params: LLMParams?,
        promptMode: PromptMode = .text,
        languageCode: String? = nil,
        voiceGenderHint: TTSVoiceGender? = nil
    ) {
        self.provider = provider
        self.conversationID = conversationID
        self.requestID = requestID
        self.responseID = responseID
        self.items = items
        self.model = model
        self.params = params
        self.promptMode = promptMode
        self.languageCode = languageCode
        self.voiceGenderHint = voiceGenderHint
    }
}

struct ServerBackedMessageSubmitResult: Sendable, Equatable {
    var messageIDs: [UUID]

    init(messageIDs: [UUID]) {
        self.messageIDs = messageIDs
    }
}

struct ServerBackedResponseResumeRequest: Sendable, Equatable {
    var provider: ProviderSnapshot
    var conversationID: UUID
    var requestID: UUID
    var responseID: UUID
    var model: String?
    var params: LLMParams?
    var replyTo: UUID?
    var promptMode: PromptMode
    var languageCode: String?
    var voiceGenderHint: TTSVoiceGender?

    init(
        provider: ProviderSnapshot,
        conversationID: UUID,
        requestID: UUID,
        responseID: UUID,
        model: String?,
        params: LLMParams?,
        replyTo: UUID?,
        promptMode: PromptMode = .text,
        languageCode: String? = nil,
        voiceGenderHint: TTSVoiceGender? = nil
    ) {
        self.provider = provider
        self.conversationID = conversationID
        self.requestID = requestID
        self.responseID = responseID
        self.model = model
        self.params = params
        self.replyTo = replyTo
        self.promptMode = promptMode
        self.languageCode = languageCode
        self.voiceGenderHint = voiceGenderHint
    }
}

struct ServerBackedMessageEditRequest: Sendable, Equatable {
    var conversationID: UUID
    var messageID: UUID
    var text: String
    var attachmentIDs: [UUID]
    var requestID: UUID
    var createResponse: ConversationItemsCreateEvent.ResponseEnvelope?

    init(
        conversationID: UUID,
        messageID: UUID,
        text: String,
        attachmentIDs: [UUID] = [],
        requestID: UUID,
        createResponse: ConversationItemsCreateEvent.ResponseEnvelope?
    ) {
        self.conversationID = conversationID
        self.messageID = messageID
        self.text = text
        self.attachmentIDs = attachmentIDs
        self.requestID = requestID
        self.createResponse = createResponse
    }
}

struct ServerBackedMessageFacetClient: Sendable {
    var stage: @Sendable (_ request: ServerBackedMessageStageRequest) async throws -> Void
    var submitItemsCreate: @Sendable (_ request: ServerBackedMessageSubmitRequest) async throws -> ServerBackedMessageSubmitResult
    var edit: @Sendable (_ request: ServerBackedMessageEditRequest) async throws -> Void
    var resumeResponse: @Sendable (_ request: ServerBackedResponseResumeRequest) async throws -> Void
    var cancelActiveInference: @Sendable (_ conversationID: UUID) async -> Void
    var handleMessageCreated: @Sendable (_ event: ConversationItemAddedEvent) async -> Void
    var handleMessageUpdated: @Sendable (_ event: ConversationItemUpdatedEvent) async -> Void
    var handleConversationCreated: @Sendable (_ event: ConversationCreatedEvent) async -> Void
    var handleConversationUpdated: @Sendable (_ event: ConversationUpdatedEvent) async -> Void
    var handleConversationDeleted: @Sendable (_ event: ConversationDeletedEvent) async -> Void
}

extension ServerBackedMessageFacetClient {
    static let unimplemented = Self(
        stage: { _ in
            XCTFail("ServerBackedMessageFacetClient.stage is unimplemented")
        },
        submitItemsCreate: { _ in
            XCTFail("ServerBackedMessageFacetClient.submitItemsCreate is unimplemented")
            return ServerBackedMessageSubmitResult(messageIDs: [])
        },
        edit: { _ in
            XCTFail("ServerBackedMessageFacetClient.edit is unimplemented")
        },
        resumeResponse: { _ in
            XCTFail("ServerBackedMessageFacetClient.resumeResponse is unimplemented")
        },
        cancelActiveInference: { _ in
            XCTFail("ServerBackedMessageFacetClient.cancelActiveInference is unimplemented")
        },
        handleMessageCreated: { _ in
            XCTFail("ServerBackedMessageFacetClient.handleMessageCreated is unimplemented")
        },
        handleMessageUpdated: { _ in
            XCTFail("ServerBackedMessageFacetClient.handleMessageUpdated is unimplemented")
        },
        handleConversationCreated: { _ in
            XCTFail("ServerBackedMessageFacetClient.handleConversationCreated is unimplemented")
        },
        handleConversationUpdated: { _ in
            XCTFail("ServerBackedMessageFacetClient.handleConversationUpdated is unimplemented")
        },
        handleConversationDeleted: { _ in
            XCTFail("ServerBackedMessageFacetClient.handleConversationDeleted is unimplemented")
        }
    )

    static let testValue = Self(
        stage: { _ in },
        submitItemsCreate: { request in
            ServerBackedMessageSubmitResult(messageIDs: request.items.map(\.id))
        },
        edit: { _ in },
        resumeResponse: { _ in },
        cancelActiveInference: { _ in },
        handleMessageCreated: { _ in },
        handleMessageUpdated: { _ in },
        handleConversationCreated: { _ in },
        handleConversationUpdated: { _ in },
        handleConversationDeleted: { _ in }
    )

    static func live(facet: ServerBackedMessageFacet) -> Self {
        Self(
            stage: { request in
                try await facet.stage(request)
            },
            submitItemsCreate: { request in
                try await facet.submit(request)
            },
            edit: { request in
                try await facet.edit(request)
            },
            resumeResponse: { request in
                try await facet.resumeResponse(request)
            },
            cancelActiveInference: { conversationID in
                await facet.cancelActiveInference(conversationId: conversationID)
            },
            handleMessageCreated: { event in
                await facet.handleMessageCreated(event)
            },
            handleMessageUpdated: { event in
                await facet.handleMessageUpdated(event)
            },
            handleConversationCreated: { event in
                await facet.handleConversationCreated(event)
            },
            handleConversationUpdated: { event in
                await facet.handleConversationUpdated(event)
            },
            handleConversationDeleted: { event in
                await facet.handleConversationDeleted(event)
            }
        )
    }
}

private enum ServerBackedMessageFacetClientKey: DependencyKey, TestDependencyKey {
    static let liveValue = ServerBackedMessageFacetClient.unimplemented
    static let testValue = ServerBackedMessageFacetClient.testValue
    static let previewValue = ServerBackedMessageFacetClient.testValue
}

extension DependencyValues {
    var serverBackedMessageFacet: ServerBackedMessageFacetClient {
        get { self[ServerBackedMessageFacetClientKey.self] }
        set { self[ServerBackedMessageFacetClientKey.self] = newValue }
    }
}

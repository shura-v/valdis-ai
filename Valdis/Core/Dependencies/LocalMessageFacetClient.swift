import Dependencies
import Foundation
import IssueReporting

struct LocalMessageRequest: Sendable, Equatable {
    var session: SessionState?
    var expectedProvider: ProviderSnapshot?
    var conversationID: UUID
    var items: [ConversationInputItem]
    var model: String?
    var params: LLMParams?
    var source: LocalMessageSource
    var replyTo: UUID?
    var requestID: UUID?
    var responseID: UUID?
    var promptMode: PromptMode
    var languageCode: String?
    var voiceGenderHint: TTSVoiceGender?
    var globalSystemPrompt: String?
    var tools: [ToolDefinitionDTO]
    var useServerTools: Bool
    var realtimeClientID: UUID?
    var clientTools: [ToolDefinitionDTO]

    init(
        session: SessionState? = nil,
        conversationID: UUID,
        items: [ConversationInputItem],
        model: String? = nil,
        params: LLMParams?,
        source: LocalMessageSource,
        replyTo: UUID? = nil,
        requestID: UUID? = nil,
        responseID: UUID? = nil,
        promptMode: PromptMode = .text,
        languageCode: String? = nil,
        voiceGenderHint: TTSVoiceGender? = nil,
        globalSystemPrompt: String? = nil,
        tools: [ToolDefinitionDTO] = [],
        useServerTools: Bool = false,
        realtimeClientID: UUID? = nil,
        clientTools: [ToolDefinitionDTO] = [],
        expectedProvider: ProviderSnapshot? = nil
    ) {
        self.session = session
        self.expectedProvider = expectedProvider
        self.conversationID = conversationID
        self.items = items
        self.model = model
        self.params = params
        self.source = source
        self.replyTo = replyTo
        self.requestID = requestID
        self.responseID = responseID
        self.promptMode = promptMode
        self.languageCode = languageCode
        self.voiceGenderHint = voiceGenderHint
        self.globalSystemPrompt = globalSystemPrompt
        self.tools = tools
        self.useServerTools = useServerTools
        self.realtimeClientID = realtimeClientID
        self.clientTools = clientTools
    }
}

struct LocalMessageEditRequest: Sendable, Equatable {
    var conversationID: UUID
    var messageID: UUID
    var text: String
    var expectedProvider: ProviderSnapshot?
    var attachmentIDs: [UUID]?
    var requestID: UUID?

    init(
        conversationID: UUID,
        messageID: UUID,
        text: String,
        attachmentIDs: [UUID]? = nil,
        requestID: UUID? = nil,
        expectedProvider: ProviderSnapshot? = nil
    ) {
        self.expectedProvider = expectedProvider
        self.conversationID = conversationID
        self.messageID = messageID
        self.text = text
        self.attachmentIDs = attachmentIDs
        self.requestID = requestID
    }
}

enum LocalMessageSource: Equatable, Sendable {
    case ui
    case realtime
}

struct LocalMessageFacetClient: Sendable {
    var ingest: @Sendable (_ request: LocalMessageRequest) async throws -> Void
    var startResponse: @Sendable (_ request: LocalMessageRequest) async throws -> Void
    var submit: @Sendable (_ request: LocalMessageRequest) async throws -> Void
    var edit: @Sendable (_ request: LocalMessageEditRequest) async throws -> Void
    var cancelActiveInference: @Sendable (_ conversationID: UUID) async -> Void
    var regenerateTitle: @Sendable (_ conversationID: UUID, _ force: Bool) async -> ConversationTitleGenerator.RequestResult
}

extension LocalMessageFacetClient {
    static let unimplemented = Self(
        ingest: { _ in
            reportIssue("LocalMessageFacetClient.ingest is unimplemented")
        },
        startResponse: { _ in
            reportIssue("LocalMessageFacetClient.startResponse is unimplemented")
        },
        submit: { _ in
            reportIssue("LocalMessageFacetClient.submit is unimplemented")
        },
        edit: { _ in
            reportIssue("LocalMessageFacetClient.edit is unimplemented")
        },
        cancelActiveInference: { _ in
            reportIssue("LocalMessageFacetClient.cancelActiveInference is unimplemented")
        },
        regenerateTitle: { _, _ in
            reportIssue("LocalMessageFacetClient.regenerateTitle is unimplemented")
            return .inFlight
        }
    )

    static let testValue = Self(
        ingest: { _ in },
        startResponse: { _ in },
        submit: { _ in },
        edit: { _ in },
        cancelActiveInference: { _ in },
        regenerateTitle: { _, _ in .started }
    )

    static func live(facet: LocalMessageFacet) -> Self {
        Self(
            ingest: { request in
                try await facet.ingest(request)
            },
            startResponse: { request in
                try await facet.startResponse(request)
            },
            submit: { request in
                try await facet.submit(request)
            },
            edit: { request in
                try await facet.edit(request)
            },
            cancelActiveInference: { conversationID in
                await facet.cancelActiveInference(conversationId: conversationID)
            },
            regenerateTitle: { conversationID, force in
                await facet.regenerateTitle(
                    conversationId: conversationID,
                    force: force
                )
            }
        )
    }
}

private enum LocalMessageFacetClientKey: DependencyKey, TestDependencyKey {
    static let liveValue = LocalMessageFacetClient.unimplemented
    static let testValue = LocalMessageFacetClient.testValue
    static let previewValue = LocalMessageFacetClient.testValue
}

extension DependencyValues {
    var localMessageFacet: LocalMessageFacetClient {
        get { self[LocalMessageFacetClientKey.self] }
        set { self[LocalMessageFacetClientKey.self] = newValue }
    }
}

//
//  OllamaProvider.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import Foundation
import Logging

struct TagsResponse: Decodable {
    struct Tag: Decodable { let name: String }
    let models: [Tag]
}

protocol ConversationRepository: Sendable {
    func snapshot(_ id: UUID) async throws -> ConversationSnapshot?
    func markActivity(conversationId: UUID, at date: Date) async throws
    func updateState(conversationId: UUID, state: ConversationState) async throws
}

protocol MessageRepository: Sendable {
    func getSnapshot(_ id: UUID) async throws -> MessageSnapshot?
    func insert(_ value: MessageSnapshot) async throws
}

protocol GraphRunning: Sendable {
    func run(runId: String, conversationId: UUID, model: String, params: LLMParams?) async throws -> String
}

final class OllamaProvider: LLMProvider {
    let baseURL: String
    private let bearer: String?
    private var conversationRepo: (any ConversationRepository)?
    private var messageRepo: (any MessageRepository)?
    private var inferenceStore: InferenceContextStore?
    private var graphRunner: (any GraphRunning)?
    private var uuidGenerator: UUIDGenerator
    private var dateProvider: DateProvider
    private var eventEmitter: (any RealtimeEventEmitting)?
    private let logger = Logger(label: "OllamaProvider")

    init(
        baseURL: String,
        keychainRef: String = "",
        credentials: String = "",
        conversationRepo: (any ConversationRepository)? = nil,
        messageRepo: (any MessageRepository)? = nil,
        inferenceStore: InferenceContextStore? = nil,
        graphRunner: (any GraphRunning)? = nil,
        uuidGenerator: UUIDGenerator = .live,
        dateProvider: DateProvider = .live,
        eventEmitter: (any RealtimeEventEmitting)? = nil
    ) throws {
        self.baseURL = baseURL
        if keychainRef.isEmpty {
            self.bearer = HTTPAuth.normalizeBearer(credentials)
        } else {
            let token = try SecretRepo.shared.get(for: keychainRef)
            self.bearer = HTTPAuth.normalizeBearer(token ?? "")
        }
        self.conversationRepo = conversationRepo
        self.messageRepo = messageRepo
        self.inferenceStore = inferenceStore
        self.graphRunner = graphRunner
        self.uuidGenerator = uuidGenerator
        self.dateProvider = dateProvider
        self.eventEmitter = eventEmitter
    }

    func configureRealtimeContext(
        conversationRepo: any ConversationRepository,
        messageRepo: any MessageRepository,
        inferenceStore: InferenceContextStore,
        graphRunner: any GraphRunning,
        uuidGenerator: UUIDGenerator,
        dateProvider: DateProvider,
        eventEmitter: any RealtimeEventEmitting
    ) {
        self.conversationRepo = conversationRepo
        self.messageRepo = messageRepo
        self.inferenceStore = inferenceStore
        self.graphRunner = graphRunner
        self.uuidGenerator = uuidGenerator
        self.dateProvider = dateProvider
        self.eventEmitter = eventEmitter
    }

    private func makeRequest(path: String) -> URLRequest? {
        guard let url = URL(string: path, relativeTo: URL(string: baseURL)) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let header = HTTPAuth.bearerHeader(from: bearer) {
            req.setValue(header.value, forHTTPHeaderField: header.field)
        }
        return req
    }

    func listModels() async throws -> [String] {
        guard let req = makeRequest(path: "/api/tags") else { throw URLError(.badURL) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let decoded = try JSONDecoder().decode(TagsResponse.self, from: data)
        return decoded.models.map { $0.name }.sorted()
    }

    func probeConnection() async throws {
        _ = try await listModels()
    }

    func startStreamingCompletion(model: String, promptParts: [String]) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        // Capture local copies of state and a local request builder to avoid capturing self in Task
        let _baseURL = self.baseURL
        let _bearer = self.bearer
        func _makeRequest(path: String) -> URLRequest? {
            guard let url = URL(string: path, relativeTo: URL(string: _baseURL)) else { return nil }
            var req = URLRequest(url: url)
            req.timeoutInterval = 5
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if let header = HTTPAuth.bearerHeader(from: _bearer) {
                req.setValue(header.value, forHTTPHeaderField: header.field)
            }
            return req
        }
        return AsyncThrowingStream { continuation in
            Task {
                struct GenerateRequest: Encodable { let model: String; let prompt: String; let stream: Bool = true }
                struct GenerateChunk: Decodable { let response: String?; let done: Bool? }
                do {
                    guard var req = _makeRequest(path: "/api/generate") else { throw URLError(.badURL) }
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    // Streaming requests can take long; override the short default
                    req.timeoutInterval = 60 * 10

                    let prompt = promptParts.joined(separator: "\n\n")
                    req.httpBody = try JSONEncoder().encode(GenerateRequest(model: model, prompt: prompt))

                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                        throw URLError(.badServerResponse)
                    }

                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        if line.isEmpty { continue }
                        guard let data = line.data(using: .utf8) else { continue }
                        let chunk = try JSONDecoder().decode(GenerateChunk.self, from: data)
                        if let delta = chunk.response, !delta.isEmpty {
                            continuation.yield(.token(LLMStreamToken(textChunk: delta)))
                        }
                        if chunk.done == true {
                            continuation.yield(.done)
                            break
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    func handleProviderResponseCreate(
        _ event: ProviderResponseCreateEvent,
        connectionId: UUID
    ) async {
        guard
            let conversationRepo,
            let messageRepo,
            let inferenceStore,
            let graphRunner,
            let eventEmitter
        else {
            logger.error("Missing realtime dependencies for provider response")
            return
        }

        let now = dateProvider.now()
        logger.debug(
            "Starting provider response handling",
            metadata: [
                "connectionId": .string(connectionId.uuidString),
                "conversationId": .string(event.conversation_id.uuidString),
                "messageCount": .stringConvertible(event.messages.count)
            ]
        )

        do {
            let conversationId = event.conversation_id
            guard let conversation = try await conversationRepo.snapshot(conversationId) else {
                logger.error(
                    "Conversation not found during provider response",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                await eventEmitter.sendError(
                    msg: "Conversation not found",
                    ws: nil,
                    connectionId: connectionId,
                    details: [
                        "conversation_id": conversationId.uuidString,
                        "type": RealtimeEventType.providerResponseCreate.rawValue
                    ]
                )
                return
            }

            let hadActiveInference = await inferenceStore.hasActiveInference(for: conversationId)

            let isErrorState: Bool
            if case .error = conversation.state {
                isErrorState = true
            } else {
                isErrorState = false
            }

            if event.messages.isEmpty,
               hadActiveInference,
               isErrorState == false {
                logger.debug(
                    "Empty payload received with active inference",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                return
            }

            logger.debug(
                "Marking conversation activity",
                metadata: ["conversationId": .string(conversationId.uuidString)]
            )
            try await conversationRepo.markActivity(conversationId: conversationId, at: now)

            var ignoredMessageIds: [UUID] = []
            var createdMessages: [MessageSnapshot] = []
            var offset: TimeInterval = 0

            logger.debug(
                "Processing provider message payloads",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "messageCount": .stringConvertible(event.messages.count)
                ]
            )

            let isRetryRequest = event.messages.isEmpty

            for (index, payload) in event.messages.enumerated() {
                logger.debug(
                    "Processing provider payload",
                    metadata: [
                        "conversationId": .string(conversationId.uuidString),
                        "payloadIndex": .stringConvertible(index + 1),
                        "total": .stringConvertible(event.messages.count),
                        "messageId": .string(payload.id.uuidString)
                    ]
                )

                let trimmed = payload.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.isEmpty == false else {
                    logger.debug(
                        "Skipping empty provider payload",
                        metadata: ["messageId": .string(payload.id.uuidString)]
                    )
                    continue
                }

                if try await messageRepo.getSnapshot(payload.id) != nil {
                    logger.debug(
                        "Provider payload already exists",
                        metadata: ["messageId": .string(payload.id.uuidString)]
                    )
                    ignoredMessageIds.append(payload.id)
                    continue
                }

                let createdAt = now.addingTimeInterval(offset)
                let message = MessageSnapshot(
                    id: payload.id,
                    conversationId: conversationId,
                    seq: 0,
                    role: .user,
                    text: trimmed,
                    createdAt: createdAt,
                    updatedAt: createdAt
                )

                logger.debug(
                    "Inserting provider payload",
                    metadata: [
                        "messageId": .string(payload.id.uuidString),
                        "textLength": .stringConvertible(trimmed.count)
                    ]
                )
                try await messageRepo.insert(message)
                createdMessages.append(message)
                offset += 0.001
            }

            logger.debug(
                "Completed provider payload processing",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "created": .stringConvertible(createdMessages.count),
                    "ignored": .stringConvertible(ignoredMessageIds.count)
                ]
            )

            for ignoredId in ignoredMessageIds {
                logger.debug(
                    "Sending ignored notification",
                    metadata: [
                        "conversationId": .string(conversationId.uuidString),
                        "messageId": .string(ignoredId.uuidString)
                    ]
                )
                await eventEmitter.sendConversationMessageIgnored(id: ignoredId, connectionId: connectionId)
            }

            if createdMessages.isEmpty {
                logger.debug(
                    "No provider messages created",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                if isRetryRequest == false {
                    if hadActiveInference {
                        logger.debug(
                            "Active inference already running",
                            metadata: ["conversationId": .string(conversationId.uuidString)]
                        )
                        return
                    }
                    logger.debug(
                        "No active inference to resume",
                        metadata: ["conversationId": .string(conversationId.uuidString)]
                    )
                    return
                }
            } else {
                logger.debug(
                    "Broadcasting created provider messages",
                    metadata: [
                        "conversationId": .string(conversationId.uuidString),
                        "count": .stringConvertible(createdMessages.count)
                    ]
                )
                let userDTOs = createdMessages.map { MessageDTO(snapshot: $0) }
                for dto in userDTOs {
                    logger.debug(
                        "Sending message created event",
                        metadata: [
                            "conversationId": .string(conversationId.uuidString),
                            "messageId": .string(dto.id.uuidString)
                        ]
                    )
                    try await eventEmitter.sendConversationMessageCreated(
                        dto,
                        conversationId: conversationId,
                        initiating: connectionId
                    )
                }
            }

            if await inferenceStore.hasActiveInference(for: conversationId) {
                logger.debug(
                    "Cancelling existing inference",
                    metadata: ["conversationId": .string(conversationId.uuidString)]
                )
                await inferenceStore.cancel(conversationId: conversationId)
            }

            let inferenceId = uuidGenerator.next()
            logger.debug(
                "Starting new inference",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "inferenceId": .string(inferenceId.uuidString)
                ]
            )
            await inferenceStore.setActive(conversationId: conversationId, inferenceId: inferenceId)
            await applyConversationState(conversationId, state: .streaming)
            await startInference(
                conversationId: conversationId,
                inferenceId: inferenceId,
                model: event.model,
                params: event.params,
                graphRunner: graphRunner,
                inferenceStore: inferenceStore,
                messageRepo: messageRepo,
                conversationRepo: conversationRepo,
                eventEmitter: eventEmitter
            )

            logger.debug(
                "Completed provider response handling",
                metadata: ["conversationId": .string(conversationId.uuidString)]
            )
        } catch {
            let details: [String: String] = [
                "error": String(describing: error),
                "conversation_id": event.conversation_id.uuidString,
                "type": RealtimeEventType.providerResponseCreate.rawValue
            ]
            await eventEmitter?.sendError(
                msg: "Failed to handle provider.response.create",
                ws: nil,
                connectionId: connectionId,
                details: details
            )
        }
    }

    // MARK: - Private helpers

    private func startInference(
        conversationId: UUID,
        inferenceId: UUID,
        model: String,
        params: LLMParams?,
        graphRunner: any GraphRunning,
        inferenceStore: InferenceContextStore,
        messageRepo: any MessageRepository,
        conversationRepo: any ConversationRepository,
        eventEmitter: any RealtimeEventEmitting
    ) async {
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let text = try await self.runInference(
                    conversationId: conversationId,
                    inferenceId: inferenceId,
                    model: model,
                    params: params,
                    graphRunner: graphRunner
                )
                let stillActive = await inferenceStore.matches(conversationId: conversationId, inferenceId: inferenceId)
                guard stillActive else { return }
                try await self.handleInferenceSuccess(
                    conversationId: conversationId,
                    inferenceId: inferenceId,
                    text: text,
                    messageRepo: messageRepo,
                    conversationRepo: conversationRepo,
                    inferenceStore: inferenceStore,
                    eventEmitter: eventEmitter
                )
            } catch {
                let stillActive = await inferenceStore.matches(conversationId: conversationId, inferenceId: inferenceId)
                guard stillActive else { return }
                await self.handleInferenceFailure(
                    conversationId: conversationId,
                    inferenceId: inferenceId,
                    error: error,
                    inferenceStore: inferenceStore,
                    conversationRepo: conversationRepo,
                    eventEmitter: eventEmitter
                )
            }
        }
        await inferenceStore.attachTask(conversationId: conversationId, inferenceId: inferenceId, task: task)
    }

    private func runInference(
        conversationId: UUID,
        inferenceId: UUID,
        model: String,
        params: LLMParams?,
        graphRunner: any GraphRunning
    ) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                try await graphRunner.run(
                    runId: inferenceId.uuidString,
                    conversationId: conversationId,
                    model: model,
                    params: params
                )
            }

            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(120) * 1_000_000_000)
                throw InferenceTimeoutError()
            }

            guard let result = try await group.next() else {
                throw GraphRunnerError.cancelled
            }
            group.cancelAll()
            return result
        }
    }

    private func handleInferenceSuccess(
        conversationId: UUID,
        inferenceId: UUID,
        text: String,
        messageRepo: any MessageRepository,
        conversationRepo: any ConversationRepository,
        inferenceStore: InferenceContextStore,
        eventEmitter: any RealtimeEventEmitting
    ) async throws {
        let now = dateProvider.now()
        let assistantMessage = MessageSnapshot(
            id: uuidGenerator.next(),
            conversationId: conversationId,
            seq: 0,
            role: .assistant,
            text: text,
            createdAt: now,
            updatedAt: now
        )
        try await messageRepo.insert(assistantMessage)
        let dto = MessageDTO(snapshot: assistantMessage)
        try await eventEmitter.sendConversationMessageCreated(
            dto,
            conversationId: conversationId,
            initiating: nil
        )
        try await conversationRepo.markActivity(conversationId: conversationId, at: now)
        await applyConversationState(conversationId, state: .idle)
        _ = await inferenceStore.clear(conversationId: conversationId, inferenceId: inferenceId)
    }

    private func handleInferenceFailure(
        conversationId: UUID,
        inferenceId: UUID,
        error: Error,
        inferenceStore: InferenceContextStore,
        conversationRepo: any ConversationRepository,
        eventEmitter: any RealtimeEventEmitting
    ) async {
        let message = errorMessage(for: error)
        await applyConversationState(conversationId, state: .error(message))
        _ = await inferenceStore.clear(conversationId: conversationId, inferenceId: inferenceId)
    }

    private func errorMessage(for error: Error) -> String {
        if error is InferenceTimeoutError {
            return "\(AppEnvironment.shared.appName) response timed out."
        }
        if let graphError = error as? GraphRunnerError {
            return graphError.message
        }
        return "Assistant run failed"
    }

    private func applyConversationState(_ conversationId: UUID, state: ConversationState) async {
        guard let conversationRepo, let eventEmitter else { return }
        do {
            try await conversationRepo.updateState(conversationId: conversationId, state: state)
            if let snapshot = try await conversationRepo.snapshot(conversationId) {
                let dto = ConversationDTO(snapshot: snapshot)
                await eventEmitter.sendConversationStateChanged(dto, excluding: nil)
            }
        } catch {
            logger.error(
                "Failed to update conversation state",
                metadata: [
                    "conversationId": .string(conversationId.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
        }
    }
}

private struct InferenceTimeoutError: Error {}

extension ConversationRepo: ConversationRepository {}
extension MessageRepo: MessageRepository {}
extension GraphRunner: GraphRunning {}

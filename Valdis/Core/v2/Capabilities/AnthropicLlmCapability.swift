import Foundation
import Logging
@preconcurrency import SwiftAnthropic

private typealias MetadataValue = Logger.MetadataValue

/// Stateless LLM capability for Anthropic Claude via SwiftAnthropic SDK.
final actor AnthropicLlmCapability: ToolLoopContinuingLlmCapability {
    private enum EventTaskRegistration {
        case started
        case cancelledBeforeStart
        case duplicateInFlight
    }

    private struct LogMetadataContext: Sendable {
        let snapshot: ProviderSnapshot
        let conversationID: UUID?
        let responseID: UUID?

        init(
            snapshot: ProviderSnapshot,
            conversationID: UUID? = nil,
            responseID: UUID? = nil
        ) {
            self.snapshot = snapshot
            self.conversationID = conversationID
            self.responseID = responseID
        }

        func metadata(_ extra: Logger.Metadata = [:]) -> Logger.Metadata {
            var metadata = extra
            if let conversationID {
                metadata["conversationId"] = .string(conversationID.uuidString)
            }
            if let responseID {
                metadata["responseId"] = .string(responseID.uuidString)
            }
            metadata["providerKind"] = .string(snapshot.kind.rawValue)
            metadata["connectionType"] = .string(snapshot.connectionType.rawValue)
            if snapshot.baseURL.isEmpty == false {
                metadata["baseURL"] = .string(snapshot.baseURL)
            }
            return metadata
        }
    }

    private let snapshot: ProviderSnapshot
    private let keychain: KeychainClient
    private let dateProvider: @Sendable () -> Date
    private let uuidProvider: @Sendable () -> UUID
    private let logger = Logger(label: "Capabilities.AnthropicLlmCapability")
    private let promptBuilder = AnthropicPromptBuilder()
    private let attachmentBinaryResolver: AttachmentBinaryResolver
    private let attachmentPayloadEncoders: AttachmentPayloadEncoders

    private var conversationSequences: [UUID: Int] = [:]
    private var responseTasks: [UUID: Task<LlmResponseResult, Never>] = [:]
    private var responseEventTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingCancellations: Set<UUID> = []
    private var modelSupportCache: [String: LlmModelSupportSnapshot] = [:]

    init(
        snapshot: ProviderSnapshot,
        keychain: KeychainClient = .live,
        dateProvider: @escaping @Sendable () -> Date = Date.init,
        uuidProvider: @escaping @Sendable () -> UUID = UUID.init,
        attachmentBinaryResolver: AttachmentBinaryResolver = .noop,
        attachmentPayloadEncoders: AttachmentPayloadEncoders = .localLlmDefaults
    ) {
        self.snapshot = snapshot
        self.keychain = keychain
        self.dateProvider = dateProvider
        self.uuidProvider = uuidProvider
        self.attachmentBinaryResolver = attachmentBinaryResolver
        self.attachmentPayloadEncoders = attachmentPayloadEncoders
    }

    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var conversationsFacet: LlmConversationsFacet? { NoopConversationsFacet() }

    nonisolated func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        try await performListModels(request)
    }

    nonisolated func createResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        try await performCreateResponse(request)
    }

    nonisolated func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        try await performCreateResponseEvents(request)
    }

    nonisolated func resumeResponse(_ request: LlmResponseResumeRequest) async throws -> LlmResponseResult {
        throw ProviderError.operationFailed("Response resume not supported for Anthropic")
    }

    nonisolated func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        await cancel(taskFor: cancellation.responseID)
    }
}

extension AnthropicLlmCapability {
    func continueResponseEventsAfterToolResults(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope,
        rounds: [ToolExecutionRound]
    ) async throws -> AsyncStream<InferenceEvent> {
        try await continueResponseEventsAfterToolResultsImpl(
            request: request,
            promptEnvelope: promptEnvelope,
            rounds: rounds
        )
    }
}

private extension AnthropicLlmCapability {
    func continueResponseEventsAfterToolResultsImpl(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope,
        rounds: [ToolExecutionRound]
    ) async throws -> AsyncStream<InferenceEvent> {
        let requestContext = LogMetadataContext(
            snapshot: snapshot,
            conversationID: request.conversationID,
            responseID: request.responseID
        )
        let imageSourcesByAttachmentID = try await anthropicImageSourcesByAttachmentID(
            for: promptEnvelope.history,
            requestContext: requestContext
        )
        let maxTokens = sanitizedMaxTokens(from: request.params)
        let temperature = sanitizedTemperature(from: request.params)
        let baseParameter = makeMessageParameter(
            request: request,
            promptEnvelope: promptEnvelope,
            maxTokens: maxTokens,
            temperature: temperature,
            imageSourcesByAttachmentID: imageSourcesByAttachmentID
        )
        var messages = baseParameter.messages
        for round in rounds {
            messages.append(
                MessageParameter.Message(
                    role: .assistant,
                    content: .list(
                        assistantToolUseContentObjects(
                            leadingText: round.leadingText,
                            toolCalls: round.toolCalls
                        )
                    )
                )
            )
            for (toolCall, toolResult) in zip(round.toolCalls, round.toolResults) {
                messages.append(try toolResultMessage(for: toolCall, result: toolResult))
            }
        }

        let parameter = MessageParameter(
            model: .other(request.modelID),
            messages: messages,
            maxTokens: maxTokens,
            system: baseParameter.system,
            temperature: temperature,
            tools: anthropicTools(from: request.tools)
        )
        let errorDetails = [
            "providerKind": snapshot.kind.rawValue,
            "connectionType": snapshot.connectionType.rawValue
        ]
        let response = try await fetchMessageResponse(
            request: request,
            parameter: parameter,
            logger: logger
        )
        let providerEvents = await providerStepResults(
            from: response,
            request: request,
            errorDetails: errorDetails,
            logger: logger
        )
        let builder = LlmResponseEventStreamBuilder(
            dateProvider: dateProvider,
            uuidProvider: uuidProvider,
            nextSequence: nextSequence,
            providerStepProvider: { _, _ in providerEvents },
            errorPayloadProvider: { error in
                LlmCapabilityAppErrorMapper.realtimePayload(for: error, fallbackDetails: errorDetails)
            }
        )
        return builder.streamResponseEvents(request: request, promptEnvelope: promptEnvelope)
    }

    func performListModels(_ request: LlmModelListRequest) async throws -> [LlmModel] {
        try Task.checkCancellation()

        let logger = logger
        let snapshot = snapshot
        let basePath = snapshot.baseURL.nonEmpty ?? ProviderDefaults.LLM.Anthropic.baseURL
        let auth = try snapshot.authCredentials.resolved(using: keychain)
        guard case let .bearer(token) = auth else {
            throw ProviderError.operationFailed("Missing API key")
        }

        do {
            let models = try await fetchModels(basePath: basePath, token: token)
            modelSupportCache = makeUnknownModelSupportCache(models: models)
            logger.info(
                "Listing models",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "modelCount": MetadataValue.stringConvertible(models.count),
                    "requestId": .string(request.requestID.uuidString)
                ])
            )
            return models
        } catch {
            logger.error(
                "List models failed",
                metadata: LogMetadataContext(snapshot: snapshot).metadata([
                    "requestId": .string(request.requestID.uuidString),
                    "error": .string(error.localizedDescription)
                ])
            )
            throw error
        }
    }
    func performCreateResponse(_ request: LlmInferenceRequest) async throws -> LlmResponseResult {
        try Task.checkCancellation()
        let promptEnvelope = request.promptEnvelope
        let supportSnapshot = modelSupportCache[request.modelID] ?? .unknown
        let imageAttachmentCount = request.history.reduce(0) { partialResult, message in
            partialResult + message.attachmentIDs.count
        }

        var startMetadata: Logger.Metadata = [
            "model": .string(request.modelID),
            "historyCount": .stringConvertible(request.history.count),
            "modelSupportImage": .string(supportSnapshot.image.rawValue)
        ]
        if imageAttachmentCount > 0 {
            startMetadata["imageAttachmentCount"] = .stringConvertible(imageAttachmentCount)
        }
        if let promptEnvelope {
            startMetadata["systemPromptCount"] = .stringConvertible(promptEnvelope.systemPrompts.count)
            startMetadata["historyCount"] = .stringConvertible(promptEnvelope.history.count)
            if let numKeep = promptEnvelope.numKeepTokens {
                startMetadata["numKeepTokens"] = .stringConvertible(numKeep)
            }
        }
        logger.info(
            "Starting completion",
            metadata: LogMetadataContext(
                snapshot: snapshot,
                conversationID: request.conversationID,
                responseID: request.responseID
            ).metadata(startMetadata)
        )

        let snapshot = snapshot
        let dateProvider = dateProvider
        let uuidProvider = uuidProvider
        let promptBuilder = promptBuilder
        let logger = logger
        let errorDetails = [
            "providerKind": snapshot.kind.rawValue,
            "connectionType": snapshot.connectionType.rawValue
        ]
        let nextSequence: @Sendable (UUID) async -> Int = { [self] conversationID in
            await self.nextSequence(for: conversationID)
        }

        let task = Task<LlmResponseResult, Never> { () async -> LlmResponseResult in
            let errorPayloadProvider: LlmResponseResultCollector.ErrorPayloadProvider = { message in
                RealtimeErrorPayload(message: message, details: errorDetails)
            }

            guard let promptEnvelope else {
                let failure = ConversationResponseFailedEvent(
                    conversationID: request.conversationID,
                    responseID: request.responseID,
                    error: errorPayloadProvider("Prompt envelope missing"),
                    updatedAt: dateProvider()
                )
                return .failed(failure)
            }

            let providerStepProvider: LlmResponseEventStreamBuilder.ProviderStepProvider = { request, promptEnvelope in
                let response = try await self.fetchMessageResponse(
                    request: request,
                    promptEnvelope: promptEnvelope,
                    promptBuilder: promptBuilder,
                    logger: logger
                )
                return await self.providerStepResults(
                    from: response,
                    request: request,
                    errorDetails: errorDetails,
                    logger: logger
                )
            }

            let streamErrorPayloadProvider: LlmResponseEventStreamBuilder.ErrorPayloadProvider = { error in
                LlmCapabilityAppErrorMapper.realtimePayload(for: error, fallbackDetails: errorDetails)
            }

            let builder = LlmResponseEventStreamBuilder(
                dateProvider: dateProvider,
                uuidProvider: uuidProvider,
                nextSequence: nextSequence,
                providerStepProvider: providerStepProvider,
                errorPayloadProvider: streamErrorPayloadProvider
            )
            let events = builder.streamResponseEvents(
                request: request,
                promptEnvelope: promptEnvelope
            )
            let collector = LlmResponseResultCollector(
                dateProvider: dateProvider,
                errorPayloadProvider: errorPayloadProvider
            )
            return await collector.collectResponse(from: events, request: request)
        }

        responseTasks[request.responseID] = task
        let result = await task.value
        responseTasks.removeValue(forKey: request.responseID)

        switch result {
        case .completed:
            return result

        case .cancelled:
            let cancelled = ConversationResponseCancelledEvent(
                conversationID: request.conversationID,
                responseID: request.responseID,
                updatedAt: dateProvider()
            )
            logger.info(
                "Completion cancelled",
                metadata: LogMetadataContext(
                    snapshot: snapshot,
                    conversationID: request.conversationID,
                    responseID: request.responseID
                ).metadata()
            )
            return .cancelled(cancelled)

        case let .failed(payload):
            logger.error(
                "Completion failed",
                metadata: LogMetadataContext(
                    snapshot: snapshot,
                    conversationID: request.conversationID,
                    responseID: request.responseID
                ).metadata([
                    "error": .string(payload.error.message)
                ])
            )
            return .failed(payload)
        }
    }

    func performCreateResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        try Task.checkCancellation()
        guard let promptEnvelope = request.promptEnvelope else {
            throw ProviderError.operationFailed("Prompt envelope missing")
        }

        let errorDetails = [
            "providerKind": snapshot.kind.rawValue,
            "connectionType": snapshot.connectionType.rawValue
        ]
        let nextSequence: @Sendable (UUID) async -> Int = { [self] conversationID in
            await self.nextSequence(for: conversationID)
        }
        let providerStepProvider: LlmResponseEventStreamBuilder.ProviderStepProvider = { request, promptEnvelope in
            let response = try await self.fetchMessageResponse(
                request: request,
                promptEnvelope: promptEnvelope,
                promptBuilder: self.promptBuilder,
                logger: self.logger
            )
            return await self.providerStepResults(
                from: response,
                request: request,
                errorDetails: errorDetails,
                logger: self.logger
            )
        }
        let streamErrorPayloadProvider: LlmResponseEventStreamBuilder.ErrorPayloadProvider = { error in
            LlmCapabilityAppErrorMapper.realtimePayload(for: error, fallbackDetails: errorDetails)
        }
        let stream = AsyncStream<InferenceEvent> { continuation in
            let startSignal = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
            let task = Task<Void, Never> {
                var iterator = startSignal.stream.makeAsyncIterator()
                guard await iterator.next() != nil else {
                    return
                }
                try? Task.checkCancellation()

                let builder = LlmResponseEventStreamBuilder(
                    dateProvider: self.dateProvider,
                    uuidProvider: self.uuidProvider,
                    nextSequence: nextSequence,
                    providerStepProvider: providerStepProvider,
                    errorPayloadProvider: streamErrorPayloadProvider
                )
                let built = builder.streamResponseEvents(
                    request: request,
                    promptEnvelope: promptEnvelope
                )
                for await event in built {
                    continuation.yield(event)
                }
                continuation.finish()
                self.clearEventTask(for: request.responseID)
            }

            continuation.onTermination = { _ in
                startSignal.continuation.finish()
                task.cancel()
                Task<Void, Never> {
                    await self.clearEventTask(for: request.responseID)
                }
            }

            Task<Void, Never> {
                let registration = await self.registerEventTask(task, for: request.responseID)
                switch registration {
                case .started:
                    startSignal.continuation.yield(())
                    startSignal.continuation.finish()
                case .cancelledBeforeStart:
                    startSignal.continuation.finish()
                    task.cancel()
                    continuation.yield(
                        .cancelled(
                            ConversationResponseCancelledEvent(
                                conversationID: request.conversationID,
                                responseID: request.responseID,
                                updatedAt: self.dateProvider()
                            )
                        )
                    )
                    continuation.finish()
                case .duplicateInFlight:
                    startSignal.continuation.finish()
                    task.cancel()
                    let payload = RealtimeErrorPayload(
                        message: AppError.from(
                            ProviderError.operationFailed("Response already in flight for \(request.responseID)")
                        ).userFacingMessage,
                        details: [
                            "providerKind": self.snapshot.kind.rawValue,
                            "connectionType": self.snapshot.connectionType.rawValue
                        ]
                    )
                    continuation.yield(
                        .failed(
                            ConversationResponseFailedEvent(
                                conversationID: request.conversationID,
                                responseID: request.responseID,
                                error: payload,
                                updatedAt: self.dateProvider()
                            )
                        )
                    )
                    continuation.finish()
                }
            }
        }
        return stream
    }

    func fetchMessageResponse(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope,
        promptBuilder: AnthropicPromptBuilder,
        logger: Logger
    ) async throws -> MessageResponse {
        try Task.checkCancellation()

        let maxTokens = sanitizedMaxTokens(from: request.params)
        let temperature = sanitizedTemperature(from: request.params)
        let requestContext = LogMetadataContext(
            snapshot: snapshot,
            conversationID: request.conversationID,
            responseID: request.responseID
        )
        let imageSourcesByAttachmentID: [UUID: MessageParameter.Message.Content.ImageSource]
        do {
            imageSourcesByAttachmentID = try await anthropicImageSourcesByAttachmentID(
                for: promptEnvelope.history,
                requestContext: requestContext
            )
        } catch {
            logger.error(
                "Image payload assembly failed",
                metadata: requestContext.metadata([
                    "error": .string(error.localizedDescription)
                ])
            )
            throw error
        }
        let parameter = makeMessageParameter(
            request: request,
            promptEnvelope: promptEnvelope,
            maxTokens: maxTokens,
            temperature: temperature,
            imageSourcesByAttachmentID: imageSourcesByAttachmentID
        )
        return try await fetchMessageResponse(
            request: request,
            parameter: parameter,
            logger: logger
        )
    }

    func fetchMessageResponse(
        request: LlmInferenceRequest,
        parameter: MessageParameter,
        logger: Logger
    ) async throws -> MessageResponse {
        try Task.checkCancellation()
        guard parameter.messages.isEmpty == false else {
            throw ProviderError.operationFailed("Empty chat payload")
        }

        let service = try makeService()
        let response: MessageResponse
        do {
            response = try await service.createMessage(parameter)
        } catch {
            let message = describeAnthropicError(error)
            logger.error(
                "Chat completion failed",
                metadata: LogMetadataContext(
                    snapshot: snapshot,
                    conversationID: request.conversationID,
                    responseID: request.responseID
                ).metadata([
                    "error": .string(message)
                ])
            )
            throw ProviderError.operationFailed(message)
        }

        return response
    }

    func assistantToolUseContentObjects(
        leadingText: String?,
        toolCalls: [ProviderToolCallPayload]
    ) -> [MessageParameter.Message.Content.ContentObject] {
        var objects: [MessageParameter.Message.Content.ContentObject] = []
        if let leadingText {
            let trimmed = leadingText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty == false {
                objects.append(.text(trimmed))
            }
        }
        objects.append(
            contentsOf: toolCalls.map { toolCall in
                .toolUse(
                    toolCall.id,
                    toolCall.toolName,
                    Self.dynamicContentInput(from: toolCall.arguments)
                )
            }
        )
        return objects
    }

    func extractText(from response: MessageResponse) -> String {
        response.content.compactMap { content in
            if case let .text(text) = content {
                return text
            }
            return nil
        }
        .joined(separator: "\n\n")
    }

    func cancel(taskFor responseID: UUID) async {
        if let task = responseTasks[responseID] {
            task.cancel()
            responseEventTasks[responseID]?.cancel()
        } else {
            if let eventTask = responseEventTasks[responseID] {
                eventTask.cancel()
            } else {
                pendingCancellations.insert(responseID)
            }
        }
    }

    private func registerEventTask(_ task: Task<Void, Never>, for responseID: UUID) async -> EventTaskRegistration {
        if pendingCancellations.remove(responseID) != nil {
            return .cancelledBeforeStart
        }
        if responseTasks[responseID] != nil || responseEventTasks[responseID] != nil {
            return .duplicateInFlight
        }
        responseEventTasks[responseID] = task
        return .started
    }

    func clearEventTask(for responseID: UUID) {
        responseEventTasks.removeValue(forKey: responseID)
    }

    func nextSequence(for conversationID: UUID) -> Int {
        let next = conversationSequences[conversationID, default: 0] + 1
        conversationSequences[conversationID] = next
        return next
    }
}

extension AnthropicLlmCapability {
    func providerStepResults(
        from response: MessageResponse,
        request: LlmInferenceRequest,
        errorDetails: [String: String],
        logger: Logger
    ) async -> AsyncStream<LlmResponseEventStreamBuilder.ProviderStepResult> {
        let answer = extractText(from: response).trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedToolCalls = toolCalls(from: response)

        logger.info(
            "Completion finished",
            metadata: LogMetadataContext(
                snapshot: snapshot,
                conversationID: request.conversationID,
                responseID: request.responseID
            ).metadata([
                "outputTokens": MetadataValue.stringConvertible(response.usage.outputTokens),
                "inputTokens": MetadataValue.stringConvertible(response.usage.inputTokens ?? 0),
                "toolCallCount": MetadataValue.stringConvertible(parsedToolCalls.count)
            ])
        )

        if parsedToolCalls.isEmpty == false {
            return ProviderToolCallEventBridge.stream(
                leadingText: answer,
                toolCalls: parsedToolCalls,
                uuidProvider: uuidProvider,
                failurePayload: ProviderToolCallEventBridge.unavailableFailurePayload(
                    provider: "anthropic",
                    toolCalls: parsedToolCalls,
                    fallbackDetails: errorDetails
                )
            )
        }

        if answer.isEmpty {
            return AsyncStream { continuation in
                continuation.yield(
                    .failed(
                        RealtimeErrorPayload(
                            message: "Assistant returned empty content. Try increasing Max Response Tokens in Settings.",
                            details: errorDetails
                        )
                    )
                )
                continuation.finish()
            }
        }

        return AsyncStream { continuation in
            continuation.yield(.completed(.init(text: answer)))
            continuation.finish()
        }
    }

    func toolCalls(from response: MessageResponse) -> [ProviderToolCallPayload] {
        response.content.compactMap { content in
            guard case let .toolUse(toolUse) = content else {
                return nil
            }

            return ProviderToolCallPayload(
                id: toolUse.id,
                toolName: toolUse.name,
                arguments: .object(
                    toolUse.input.mapValues(Self.jsonValue(from:))
                )
            )
        }
    }
}

private extension AnthropicLlmCapability {
    static func jsonValue(from value: MessageResponse.Content.DynamicContent) -> JSONValue {
        switch value {
        case let .string(string):
            return .string(string)
        case let .integer(integer):
            return .number(Double(integer))
        case let .double(double):
            return .number(double)
        case let .dictionary(dictionary):
            return .object(dictionary.mapValues(jsonValue(from:)))
        case let .array(array):
            return .array(array.map(jsonValue(from:)))
        case let .bool(bool):
            return .bool(bool)
        case .null:
            return .null
        }
    }

    static func dynamicContent(from value: JSONValue) -> MessageResponse.Content.DynamicContent {
        switch value {
        case let .string(string):
            return .string(string)
        case let .number(number):
            if number.rounded(.towardZero) == number {
                let min = Double(Int.min)
                let max = Double(Int.max)
                if number >= min, number <= max {
                    return .integer(Int(number))
                }
            }
            return .double(number)
        case let .bool(bool):
            return .bool(bool)
        case let .array(array):
            return .array(array.map(dynamicContent(from:)))
        case let .object(object):
            return .dictionary(object.mapValues(dynamicContent(from:)))
        case .null:
            return .null
        }
    }

    static func dynamicContentInput(from value: JSONValue) -> MessageResponse.Content.Input {
        switch value {
        case let .object(object):
            return object.mapValues(dynamicContent(from:))
        default:
            return ["value": dynamicContent(from: value)]
        }
    }

    func toolResultMessage(
        for toolCall: ProviderToolCallPayload,
        result: ToolExecutionResult
    ) throws -> MessageParameter.Message {
        MessageParameter.Message(
            role: .user,
            content: .list([
                .toolResult(toolCall.id, try ToolExecutionOutputEncoder.string(from: result.output))
            ])
        )
    }

    func makeService() throws -> AnthropicService {
        let resolvedAuth = try snapshot.authCredentials.resolved(using: keychain)
        guard case let .bearer(token) = resolvedAuth else {
            throw ProviderError.operationFailed("Missing API key")
        }

        let basePath = snapshot.baseURL.nonEmpty ?? ProviderDefaults.LLM.Anthropic.baseURL
        return AnthropicServiceFactory.service(
            apiKey: token,
            basePath: basePath,
            betaHeaders: nil,
            debugEnabled: false
        )
    }

    func sanitizedMaxTokens(from params: LLMParams?) -> Int {
        let tokens = (params ?? LLMParams()).sanitizedMaxOutputTokens(
            maxCap: ProviderDefaults.LLM.Anthropic.maxOutputTokens
        )
        return max(1, tokens)
    }

    func sanitizedTemperature(from params: LLMParams?) -> Double {
        return (params ?? LLMParams()).sanitizedTemperature()
    }

    func makeMessageParameter(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope,
        maxTokens: Int,
        temperature: Double,
        imageSourcesByAttachmentID: [UUID: MessageParameter.Message.Content.ImageSource] = [:]
    ) -> MessageParameter {
        promptBuilder.makeParameter(
            envelope: promptEnvelope,
            model: request.modelID,
            maxTokens: maxTokens,
            temperature: temperature,
            imageSourcesByAttachmentID: imageSourcesByAttachmentID,
            tools: anthropicTools(from: request.tools)
        )
    }

    func describeAnthropicError(_ error: Error) -> String {
        guard let apiError = error as? APIError else {
            return error.localizedDescription
        }

        if case let .responseUnsuccessful(description) = apiError {
            let prefix = "status code"
            if description.lowercased().hasPrefix(prefix) {
                var trimmed = description.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
                while let first = trimmed.first, first.isNumber || first.isWhitespace {
                    trimmed = trimmed.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if trimmed.isEmpty == false { return trimmed }
            }
        }

        return apiError.displayDescription
    }

    private func anthropicImageSourcesByAttachmentID(
        for historyChunks: [PromptChunk],
        requestContext: LogMetadataContext
    ) async throws -> [UUID: MessageParameter.Message.Content.ImageSource] {
        guard attachmentPayloadEncoders.canEncode(.image) else { return [:] }
        let attachmentIDs = historyImageAttachmentIDs(historyChunks)
        guard attachmentIDs.isEmpty == false else { return [:] }
        logger.info(
            "Image context selected",
            metadata: requestContext.metadata([
                "historyChunkCount": .stringConvertible(historyChunks.count),
                "selectedAttachmentCount": .stringConvertible(attachmentIDs.count)
            ])
        )
        let resolved = try await attachmentBinaryResolver.resolve(attachmentIDs)
        logger.info(
            "Image binaries resolved",
            metadata: requestContext.metadata([
                "resolvedImageCount": .stringConvertible(resolved.filter { $0.kind == .image }.count),
                "resolvedTotalCount": .stringConvertible(resolved.count)
            ])
        )

        let encoded = try attachmentPayloadEncoders.encodeImagePayloads(
            resolved,
            config: .anthropic
        )
        logger.info(
            "Image binaries encoded",
            metadata: requestContext.metadata([
                "encodedImageCount": .stringConvertible(encoded.count),
                "encodedMimeSummary": .string(encodedMimeSummary(encoded))
            ])
        )

        var sourcesByAttachmentID: [UUID: MessageParameter.Message.Content.ImageSource] = [:]
        sourcesByAttachmentID.reserveCapacity(encoded.count)

        for payload in encoded {
            guard let mediaType = anthropicMediaType(from: payload.mimeType) else {
                throw ProviderError.operationFailed("Unsupported Anthropic image MIME: \(payload.mimeType)")
            }
            sourcesByAttachmentID[payload.id] = (
                .init(
                    type: .base64,
                    mediaType: mediaType,
                    data: payload.bytes.base64EncodedString()
                )
            )
        }

        logger.info(
            "Anthropic image parts prepared",
            metadata: requestContext.metadata([
                "imagePartCount": .stringConvertible(sourcesByAttachmentID.count)
            ])
        )

        return sourcesByAttachmentID
    }

    private func encodedMimeSummary(_ encoded: [EncodedImagePayload]) -> String {
        var counts: [String: Int] = [:]
        for payload in encoded {
            counts[payload.mimeType, default: 0] += 1
        }
        return counts
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: ",")
    }

    func anthropicMediaType(
        from mimeType: String
    ) -> MessageParameter.Message.Content.ImageSource.MediaType? {
        switch mimeType.lowercased() {
        case "image/jpeg":
            return .jpeg
        case "image/png":
            return .png
        case "image/gif":
            return .gif
        case "image/webp":
            return .webp
        default:
            return nil
        }
    }

    func historyImageAttachmentIDs(_ historyChunks: [PromptChunk]) -> [UUID] {
        var tailUserChunks: [PromptChunk] = []
        tailUserChunks.reserveCapacity(historyChunks.count)
        for chunk in historyChunks.reversed() {
            guard chunk.role == .user else { break }
            tailUserChunks.append(chunk)
        }

        var ids: [UUID] = []
        ids.reserveCapacity(tailUserChunks.count)
        for chunk in tailUserChunks.reversed() {
            ids.append(contentsOf: chunk.attachmentIDs)
        }
        if ids.count > 10 {
            return Array(ids.suffix(10))
        }
        return ids
    }

    nonisolated func fetchModels(basePath: String, token: String) async throws -> [LlmModel] {
        try Task.checkCancellation()

        guard let url = makeModelsURL(basePath: basePath) else {
            throw ProviderError.operationFailed("Invalid base URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(token, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ProviderError.operationFailed("Invalid response")
        }

        guard httpResponse.statusCode == 200 else {
            let message = decodeAnthropicErrorMessage(from: data)
            let description = message ?? "Model list failed (\(httpResponse.statusCode))"
            throw ProviderError.operationFailed(description)
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let modelsResponse = try decoder.decode(AnthropicModelsResponse.self, from: data)
        return modelsResponse.data.map { model in
            LlmModel(id: model.id, displayName: model.displayName)
        }
    }

    nonisolated func makeModelsURL(basePath: String) -> URL? {
        var trimmed = basePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        let urlString = "\(trimmed)/v1/models"
        return URL(string: urlString)
    }

    nonisolated func decodeAnthropicErrorMessage(from data: Data) -> String? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let errorResponse = try? decoder.decode(AnthropicModelsErrorResponse.self, from: data) else {
            return nil
        }
        return errorResponse.error.message
    }

    func anthropicTools(from definitions: [ToolDefinitionDTO]) -> [MessageParameter.Tool]? {
        let tools = definitions
            .filter(\.enabled)
            .compactMap(anthropicTool(from:))
        return tools.isEmpty ? nil : tools
    }

    func anthropicTool(from definition: ToolDefinitionDTO) -> MessageParameter.Tool? {
        MessageParameter.Tool(
            name: definition.name,
            description: definition.description,
            inputSchema: anthropicJSONSchema(from: definition.input_schema)
        )
    }

    func anthropicJSONSchema(from value: JSONValue) -> MessageParameter.Tool.JSONSchema? {
        switch value {
        case .object(let dictionary):
            let properties = dictionary["properties"].flatMap(anthropicProperties(from:))
            let required = dictionary["required"].flatMap(stringArray(from:))
            let pattern = dictionary["pattern"]?.stringValue
            let const = dictionary["const"]?.stringValue
            let enumValues = dictionary["enum"].flatMap(stringArray(from:))
            let multipleOf = dictionary["multipleOf"].flatMap(intValue(from:))
            let minimum = dictionary["minimum"].flatMap(intValue(from:))
            let maximum = dictionary["maximum"].flatMap(intValue(from:))
            guard let type = anthropicJSONType(from: dictionary["type"]) else { return nil }
            return .init(
                type: type,
                properties: properties,
                required: required,
                pattern: pattern,
                const: const,
                enumValues: enumValues,
                multipleOf: multipleOf,
                minimum: minimum,
                maximum: maximum
            )

        default:
            return nil
        }
    }

    func anthropicProperties(
        from value: JSONValue
    ) -> [String: MessageParameter.Tool.JSONSchema.Property]? {
        guard case .object(let dictionary) = value else { return nil }
        var properties: [String: MessageParameter.Tool.JSONSchema.Property] = [:]
        properties.reserveCapacity(dictionary.count)
        for (key, propertyValue) in dictionary {
            guard let property = anthropicProperty(from: propertyValue) else { return nil }
            properties[key] = property
        }
        return properties
    }

    func anthropicProperty(
        from value: JSONValue
    ) -> MessageParameter.Tool.JSONSchema.Property? {
        guard case .object(let dictionary) = value,
              let type = anthropicJSONType(from: dictionary["type"]) else {
            return nil
        }
        return .init(
            type: type,
            description: dictionary["description"]?.stringValue,
            format: dictionary["format"]?.stringValue,
            items: dictionary["items"].flatMap(anthropicItems(from:)),
            required: dictionary["required"].flatMap(stringArray(from:)),
            pattern: dictionary["pattern"]?.stringValue,
            const: dictionary["const"]?.stringValue,
            enumValues: dictionary["enum"].flatMap(stringArray(from:)),
            multipleOf: dictionary["multipleOf"].flatMap(intValue(from:)),
            minimum: dictionary["minimum"]?.doubleValue,
            maximum: dictionary["maximum"]?.doubleValue,
            minItems: dictionary["minItems"].flatMap(intValue(from:)),
            maxItems: dictionary["maxItems"].flatMap(intValue(from:)),
            uniqueItems: dictionary["uniqueItems"]?.boolValue
        )
    }

    func anthropicItems(
        from value: JSONValue
    ) -> MessageParameter.Tool.JSONSchema.Items? {
        guard case .object(let dictionary) = value,
              let type = anthropicJSONType(from: dictionary["type"]) else {
            return nil
        }
        return .init(
            type: type,
            properties: dictionary["properties"].flatMap(anthropicProperties(from:)),
            pattern: dictionary["pattern"]?.stringValue,
            const: dictionary["const"]?.stringValue,
            enumValues: dictionary["enum"].flatMap(stringArray(from:)),
            multipleOf: dictionary["multipleOf"].flatMap(intValue(from:)),
            minimum: dictionary["minimum"]?.doubleValue,
            maximum: dictionary["maximum"]?.doubleValue,
            minItems: dictionary["minItems"].flatMap(intValue(from:)),
            maxItems: dictionary["maxItems"].flatMap(intValue(from:)),
            uniqueItems: dictionary["uniqueItems"]?.boolValue
        )
    }

    func anthropicJSONType(from value: JSONValue?) -> MessageParameter.Tool.JSONSchema.JSONType? {
        guard let rawValue = value?.stringValue else { return nil }
        return .init(rawValue: rawValue)
    }

    func stringArray(from value: JSONValue) -> [String]? {
        guard case .array(let values) = value else { return nil }
        return values.compactMap(\.stringValue)
    }

    func intValue(from value: JSONValue) -> Int? {
        guard let double = value.doubleValue else { return nil }
        return Int(exactly: double)
    }
}

extension AnthropicLlmCapability {
    func makeToolResultMessage(
        for toolCall: ProviderToolCallPayload,
        result: ToolExecutionResult
    ) throws -> MessageParameter.Message {
        try toolResultMessage(for: toolCall, result: result)
    }

    func makeMessageParameterPayload(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope,
        maxTokens: Int,
        temperature: Double,
        imageSourcesByAttachmentID: [UUID: MessageParameter.Message.Content.ImageSource] = [:]
    ) throws -> JSONValue {
        let parameter = promptBuilder.makeParameter(
            envelope: promptEnvelope,
            model: request.modelID,
            maxTokens: maxTokens,
            temperature: temperature,
            imageSourcesByAttachmentID: imageSourcesByAttachmentID,
            tools: anthropicTools(from: request.tools)
        )
        let data = try JSONEncoder().encode(parameter)
        return try JSONValue(data: data, decoder: JSONDecoder())
    }
}

private struct AnthropicModelsResponse: Decodable, Sendable {
    struct Model: Decodable, Sendable {
        let id: String
        let displayName: String?
    }

    let data: [Model]
}

private struct AnthropicModelsErrorResponse: Decodable, Sendable {
    struct APIError: Decodable, Sendable {
        let message: String
    }

    let error: APIError
}

private struct AnthropicPromptBuilder: LlmPromptBuilder {
    struct Message: @unchecked Sendable {
        var role: MessageParameter.Message.Role
        var content: String
        var attachmentIDs: [UUID]
    }

    func makeMessages(envelope: PromptEnvelope) -> [Message] {
        buildComponents(envelope: envelope).messages
    }

    func makeParameter(
        envelope: PromptEnvelope,
        model: String,
        maxTokens: Int,
        temperature: Double,
        imageSourcesByAttachmentID: [UUID: MessageParameter.Message.Content.ImageSource] = [:],
        tools: [MessageParameter.Tool]? = nil
    ) -> MessageParameter {
        let components = buildComponents(envelope: envelope)
        var apiMessages: [MessageParameter.Message] = []
        apiMessages.reserveCapacity(components.messages.count)
        for message in components.messages {
            if message.role == .user, imageSourcesByAttachmentID.isEmpty == false {
                var contentObjects: [MessageParameter.Message.Content.ContentObject] = []
                let trimmed = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty == false {
                    contentObjects.append(.text(trimmed))
                }
                for attachmentID in message.attachmentIDs {
                    guard let source = imageSourcesByAttachmentID[attachmentID] else { continue }
                    contentObjects.append(.image(source))
                }
                guard contentObjects.isEmpty == false else { continue }
                apiMessages.append(
                    MessageParameter.Message(
                        role: .user,
                        content: .list(contentObjects)
                    )
                )
                continue
            }
            apiMessages.append(
                MessageParameter.Message(
                    role: message.role,
                    content: .text(message.content)
                )
            )
        }

        return MessageParameter(
            model: .other(model),
            messages: apiMessages,
            maxTokens: maxTokens,
            system: components.system,
            temperature: temperature,
            tools: tools
        )
    }

    private func buildComponents(envelope: PromptEnvelope) -> (messages: [Message], system: MessageParameter.System?) {
        var systemSegments: [String] = envelope.systemPrompts.map(\.content)
        var messages: [Message] = []

        for chunk in envelope.history {
            switch chunk.role {
            case .system:
                systemSegments.append(chunk.content)
            case .user:
                messages.append(
                    .init(
                        role: .user,
                        content: chunk.content,
                        attachmentIDs: chunk.attachmentIDs
                    )
                )
            case .assistant:
                messages.append(
                    .init(
                        role: .assistant,
                        content: chunk.content,
                        attachmentIDs: []
                    )
                )
            }
        }

        let system: MessageParameter.System? = systemSegments.isEmpty
            ? nil
            : .text(systemSegments.joined(separator: "\n\n"))

        return (messages, system)
    }
}

private extension JSONValue {
    var stringValue: String? {
        guard case let .string(value) = self else { return nil }
        return value
    }

    var doubleValue: Double? {
        guard case let .number(value) = self else { return nil }
        return value
    }

    var boolValue: Bool? {
        guard case let .bool(value) = self else { return nil }
        return value
    }
}

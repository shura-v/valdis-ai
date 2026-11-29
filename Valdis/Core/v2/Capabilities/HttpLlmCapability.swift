import AnyLanguageModel
import Foundation

actor HttpLlmCapability {
    struct Configuration: Equatable, Sendable {
        let apiType: LlmAPIType
        let baseURL: URL
        let keychainRef: String

        init(apiType: LlmAPIType, baseURL: String, keychainRef: String = "") throws {
            guard let url = URL(string: baseURL),
                  let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme),
                  url.host?.isEmpty == false else {
                throw AppError(code: .provider(.invalidBaseURL))
            }
            self.apiType = apiType
            self.baseURL = url
            self.keychainRef = keychainRef
        }
    }

    nonisolated let configuration: Configuration
    private let keychain: KeychainClient
    private let transport: any HTTPTransport
    let runtimeStore: ConversationRuntimeStore
    let attachmentBinaryResolver: AttachmentBinaryResolver

    init(
        configuration: Configuration,
        keychain: KeychainClient = .live,
        transport: any HTTPTransport = makeDefaultTransport(),
        runtimeStore: ConversationRuntimeStore = ConversationRuntimeStore(),
        attachmentBinaryResolver: AttachmentBinaryResolver = .init { _ in throw AttachmentBinaryResolverError.attachmentsRootUnavailable.appError }
    ) {
        self.configuration = configuration
        self.keychain = keychain
        self.transport = transport
        self.runtimeStore = runtimeStore
        self.attachmentBinaryResolver = attachmentBinaryResolver
    }

    func respond(
        modelID: String,
        to envelope: PromptEnvelope,
        tools: [any Tool] = [],
        executeTool: HttpLlmToolDelegate.Execute? = nil,
        params: LLMParams? = nil,
        extensions: Data? = nil
    ) async throws -> String {
        do {
            try Task.checkCancellation()
            let options = try generationOptions(params: params, extensions: extensions)
            let transport = try authorizedTransport()
            let model = try languageModel(modelID: modelID, apiKey: transport.apiKey, transport: transport)
            guard tools.isEmpty || executeTool != nil else {
                throw AppError(code: .inference(.toolExecutionUnavailable))
            }
            let turn = try await prepare(envelope)
            try Task.checkCancellation()
            let session = LanguageModelSession(model: model, tools: tools, transcript: turn.history)
            let delegate = HttpLlmToolDelegate(names: Set(tools.map(\.name)), execute: executeTool)
            session.toolExecutionDelegate = delegate
            let response = try await session.respond(to: turn.text, images: turn.images, options: options)
            if let error = await delegate.stopReason { throw error }
            try Task.checkCancellation()
            return response.content
        } catch let error as HTTPTransportError {
            let code: AppErrorCode = error.kind == .decodingError
                ? .inference(.decodingFailure) : .provider(.invalidResponse)
            throw AppError(code: code, underlying: AppError.from(error).underlying)
        } catch {
            throw AppError.from(error)
        }
    }

    func authorizedTransport() throws -> HttpLlmTransport {
        let token: String
        if configuration.keychainRef.isEmpty {
            token = ""
        } else {
            let stored: String?
            do {
                stored = try keychain.readToken(configuration.keychainRef)
            } catch {
                let diagnostic = AppError.from(error)
                throw AppError(code: .provider(.credentialUnavailable), details: diagnostic.details, underlying: diagnostic.underlying)
            }
            guard let stored, let normalized = HTTPAuth.normalizeBearer(stored) else {
                throw AppError(code: .provider(.credentialUnavailable))
            }
            token = normalized
        }
        return HttpLlmTransport(apiType: configuration.apiType, apiKey: token, upstream: transport)
    }

    private func generationOptions(params: LLMParams?, extensions: Data?) throws -> GenerationOptions {
        let temperature = params?.temperature ?? LLMParams.defaultTemperature
        let outputTokens = params?.maxOutputTokens ?? LLMParams.defaultMaxOutputTokens
        guard temperature.isFinite, temperature >= 0, outputTokens > 0 else {
            throw AppError(
                code: .inference(.invalidRequest),
                details: .init([
                    "source": "HttpLlmCapability.generationOptions",
                    "temperature": String(temperature),
                    "max_output_tokens": String(outputTokens)
                ])
            )
        }
        var body: [String: AnyLanguageModel.JSONValue] = [:]
        if let extensions {
            do {
                body = try JSONDecoder().decode([String: AnyLanguageModel.JSONValue].self, from: extensions)
            } catch {
                throw AppError(code: .inference(.invalidRequest), details: .init(["field": "extensions"]))
            }
        }
        let controlledFields: Set<String> = [
            "model", "stream", "messages", "input", "instructions", "system", "prompt", "store",
            "tools", "tool_choice", "functions", "function_call", "mcp_servers", "parallel_tool_calls", "previous_response_id", "conversation", "temperature",
            "max_tokens", "max_completion_tokens", "max_output_tokens", "n"
        ]
        if let field = body.keys.sorted().first(where: controlledFields.contains) {
            throw AppError(code: .inference(.invalidRequest), details: .init(["field": field]))
        }
        var options = GenerationOptions(temperature: temperature, maximumResponseTokens: outputTokens)
        switch configuration.apiType {
        case .completions, .responses:
            if configuration.apiType == .responses {
                // Stateless continuation must request encrypted reasoning to replay it.
                guard let include = (body["include"] ?? .array([])).arrayValue,
                      include.allSatisfy({ $0.stringValue != nil }) else {
                    throw AppError(code: .inference(.invalidRequest), details: .init(["field": "include"]))
                }
                let reasoning = AnyLanguageModel.JSONValue.string("reasoning.encrypted_content")
                if !include.contains(reasoning) { body["include"] = .array(include + [reasoning]) }
            }
            options[custom: OpenAILanguageModel.self] = .init(
                store: configuration.apiType == .responses ? false : nil,
                extraBody: body
            )
        case .anthropic:
            options[custom: AnthropicLanguageModel.self] = .init(extraBody: body)
        }
        return options
    }

    nonisolated func languageModel(
        modelID: String,
        apiKey: String,
        transport: any HTTPTransport
    ) throws -> any LanguageModel {
        guard modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            throw AppError(
                code: .inference(.invalidRequest),
                details: .init(["source": "HttpLlmCapability.languageModel", "reason": "Empty modelID"])
            )
        }
        switch configuration.apiType {
        case .completions:
            return OpenAILanguageModel(
                baseURL: configuration.baseURL,
                apiKey: apiKey,
                model: modelID,
                apiVariant: .chatCompletions,
                transport: transport
            )
        case .responses:
            return OpenAILanguageModel(
                baseURL: configuration.baseURL,
                apiKey: apiKey,
                model: modelID,
                apiVariant: .responses,
                transport: transport
            )
        case .anthropic:
            return AnthropicLanguageModel(
                baseURL: configuration.baseURL,
                apiKey: apiKey,
                model: modelID,
                transport: transport
            )
        }
    }
}

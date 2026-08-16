import Foundation

enum AppErrorCode: Equatable, Sendable {
    case network(Network)
    case location(Location)
    case session(Session)
    case realtime(Realtime)
    case server(Server)
    case auth(Auth)
    case stt(Stt)
    case tts(Tts)
    case inference(Inference)
    case provider(Provider)
    case mcp(MCP)
    case storage(Storage)
    case attachment(Attachment)
    case unknown

    enum Network: String, Sendable {
        case unreachable
        case timedOut
        case internalServerError = "internal_server_error"
        case connectionLost
        case tlsFailure
    }

    enum Location: String, Sendable {
        case permissionDenied = "permission_denied"
        case unavailable
        case networkUnavailable = "network_unavailable"
    }

    enum Session: Equatable, Sendable {
        case unavailable(SessionScope)
        case notConnected(SessionScope)
        case providerChanged(SessionScope)
    }

    enum SessionScope: String, Sendable {
        case tts
    }

    enum Realtime: String, Sendable {
        case socketNotConnected
        case sessionUnavailable = "session_unavailable"
        case serverError = "server_error"
        case conversationNotFound = "conversation_not_found"
        case sessionProviderMismatch = "session_provider_mismatch"
        case handshakeBadResponse
        case connectionRefused
        case unsupportedEvent
        case protocolMismatch
        case invalidEnvelope
        case invalidPayload
    }

    enum Server: String, Sendable {
        case localRuntimeUnavailable = "local_runtime_unavailable"
        case localRuntimeNotReady = "local_runtime_not_ready"
        case localRuntimeRequired = "local_runtime_required"
        case titleGenerationInFlight = "title_generation_in_flight"
        case titleGenerationSkipped = "title_generation_skipped"
    }

    enum Auth: String, Sendable {
        case unauthorized
        case forbidden
    }

    enum Stt: String, Sendable {
        case capabilityUnavailable = "capability_unavailable"
        case modelSupportUnavailable = "model_support_unavailable"
        case recordingAlreadyRunning = "recording_already_running"
        case tokenizerUnavailable = "tokenizer_unavailable"
        case modelNotPrepared = "model_not_prepared"
        case modelNotInstalled = "model_not_installed"
        case modelUnavailable = "model_unavailable"
        case microphonePermissionDenied = "microphone_permission_denied"
        case microphoneUnavailable = "microphone_unavailable"
        case microphoneNotSupported = "microphone_not_supported"
        case microphoneInputSilent = "microphone_input_silent"
        case transcriptionFailed = "transcription_failed"
        case transcriptionNotFound = "transcription_not_found"
        case provisioningIncomplete = "provisioning_incomplete"
    }

    enum Tts: String, Sendable {
        case selectionMissing = "selection_missing"
        case capabilityUnavailable = "capability_unavailable"
        case misconfigured
        case prewarmFailed = "prewarm_failed"
        case modelNotInstalled = "model_not_installed"
        case voiceNotSelected = "voice_not_selected"
        case voiceUnavailable = "voice_unavailable"
        case transportError = "transport_error"
        case transportDisconnected = "transport_disconnected"
        case sessionReset = "session_reset"
        case playbackEndedEarly = "playback_ended_early"
    }

    enum Inference: String, Sendable {
        case cancelled
        case invalidRequest = "invalid_request"
        case modelSelectionMissing = "model_selection_missing"
        case targetMessageNotFound = "target_message_not_found"
        case invalidMessageOperation = "invalid_message_operation"
        case messageConversationMismatch = "message_conversation_mismatch"
        case resumeUnavailable = "resume_unavailable"
        case toolLoopContinuationUnavailable = "tool_loop_continuation_unavailable"
        case summaryUnavailable = "summary_unavailable"
        case statefulCapabilityUnavailable = "stateful_capability_unavailable"
        case statefulSessionUnavailable = "stateful_session_unavailable"
        case toolLoopRequired = "tool_loop_required"
        case toolExecutionUnavailable = "tool_execution_unavailable"
        case toolExecutionNotReady = "tool_execution_not_ready"
        case toolExecutionFailed = "tool_execution_failed"
        case toolExecutionEncodingFailed = "tool_execution_encoding_failed"
        case toolExecutionInvalidInput = "tool_execution_invalid_input"
        case toolExecutionTimedOut = "tool_execution_timed_out"
        case toolExecutionRateLimited = "tool_execution_rate_limited"
        case toolExecutionUnknown = "tool_execution_unknown"
        case streamEndedEarly = "stream_ended_early"
        case unsupportedLanguage = "unsupported_language"
        case guardrailViolation = "guardrail_violation"
        case rateLimited = "rate_limited"
        case concurrentRequests = "concurrent_requests"
        case assetsUnavailable = "assets_unavailable"
        case decodingFailure = "decoding_failure"
        case refusal
        case unsupportedGuide = "unsupported_guide"
    }

    enum Provider: String, Sendable {
        case unavailable
        case unsupportedOnIOS = "unsupported_on_ios"
        case capabilityUnavailable = "capability_unavailable"
        case appleIntelligenceUnsupportedPlatform = "apple_intelligence_unsupported_platform"
        case appleIntelligenceUnavailable = "apple_intelligence_unavailable"
        case sessionUnavailable = "session_unavailable"
        case sessionProviderMismatch = "session_provider_mismatch"
        case sessionNotConnected = "session_not_connected"
        case misconfigured
        case apiKeyMissing = "api_key_missing"
        case invalidBaseURL = "invalid_base_url"
        case invalidResponse = "invalid_response"
        case emptyModelList = "empty_model_list"
        case emptyAssistantContent = "empty_assistant_content"
        case thinkingWithoutFinalAnswer = "thinking_without_final_answer"
        case operationFailed = "operation_failed"
        case credentialUnavailable = "credential_unavailable"
    }

    enum MCP: String, Sendable {
        case unsupportedPlatform = "unsupported_platform"
        case stdioUnsupportedPlatform = "stdio_unsupported_platform"
        case shellUnavailable = "shell_unavailable"
        case executableLookupLaunchFailed = "executable_lookup_launch_failed"
        case executableLookupTimedOut = "executable_lookup_timed_out"
        case executableLookupFailed = "executable_lookup_failed"
        case executableNotFound = "executable_not_found"
        case processLaunchFailed = "process_launch_failed"
        case openFailed = "open_failed"
        case readFailed = "read_failed"
        case writeFailed = "write_failed"
        case invalidEncoding = "invalid_encoding"
        case invalidJSON = "invalid_json"
        case invalidRootObject = "invalid_root_object"
        case missingServers = "missing_servers"
        case invalidServersValue = "invalid_servers_value"
        case invalidServerEntry = "invalid_server_entry"
        case missingTransport = "missing_transport"
        case conflictingTransports = "conflicting_transports"
        case invalidCommandValue = "invalid_command_value"
        case invalidArgsValue = "invalid_args_value"
        case invalidEnvValue = "invalid_env_value"
        case invalidURLValue = "invalid_url_value"
        case invalidHeadersValue = "invalid_headers_value"
        case authorizationNotPrepared = "authorization_not_prepared"
        case authorizationSessionStartFailed = "authorization_session_start_failed"
        case authorizationCancelled = "authorization_cancelled"
        case authorizationCallbackMissing = "authorization_callback_missing"
        case authorizationCallbackMismatch = "authorization_callback_mismatch"
        case initializationFailed = "initialization_failed"
        case toolsListFailed = "tools_list_failed"
    }

    enum Storage: String, Sendable {
        case conversationListFailed = "conversation_list_failed"
        case conversationRenameFailed = "conversation_rename_failed"
        case conversationDeleteFailed = "conversation_delete_failed"
        case historyLoadFailed = "history_load_failed"
        case historySyncFailed = "history_sync_failed"
    }

    enum Attachment: String, Sendable {
        case syncPreflightFailed = "sync_preflight_failed"
        case storageUnavailable = "storage_unavailable"
        case writeFailed = "write_failed"
        case maxCountExceeded
        case galleryItemsSkipped
        case noValidGalleryItems
        case fileItemsSkipped
        case noValidFileItems
        case modelDoesNotSupportAttachments
        case cameraProcessingFailed
        case missingImageInput
        case corruptImageInput
        case unreadableImageInput
    }
}

extension AppErrorCode {
    init?(stableCode: String) {
        let normalized = stableCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.isEmpty == false else { return nil }

        if normalized == "unknown" {
            self = .unknown
            return
        }

        switch normalized {
        case "tts.session_unavailable":
            self = .session(.unavailable(.tts))
            return
        case "tts.session_not_connected":
            self = .session(.notConnected(.tts))
            return
        case "tts.provider_changed":
            self = .session(.providerChanged(.tts))
            return
        default:
            break
        }

        let parts = normalized.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }

        let namespace = String(parts[0])
        let rawCode = String(parts[1])

        switch namespace {
        case "network":
            guard let code = Network(rawValue: rawCode) else { return nil }
            self = .network(code)
        case "location":
            guard let code = Location(rawValue: rawCode) else { return nil }
            self = .location(code)
        case "session":
            switch rawCode {
            case "tts_unavailable":
                self = .session(.unavailable(.tts))
            case "tts_not_connected":
                self = .session(.notConnected(.tts))
            case "tts_provider_changed":
                self = .session(.providerChanged(.tts))
            default:
                return nil
            }
        case "realtime":
            guard let code = Realtime(rawValue: rawCode) else { return nil }
            self = .realtime(code)
        case "server":
            guard let code = Server(rawValue: rawCode) else { return nil }
            self = .server(code)
        case "auth":
            guard let code = Auth(rawValue: rawCode) else { return nil }
            self = .auth(code)
        case "stt":
            guard let code = Stt(rawValue: rawCode) else { return nil }
            self = .stt(code)
        case "tts":
            guard let code = Tts(rawValue: rawCode) else { return nil }
            self = .tts(code)
        case "inference":
            guard let code = Inference(rawValue: rawCode) else { return nil }
            self = .inference(code)
        case "provider":
            guard let code = Provider(rawValue: rawCode) else { return nil }
            self = .provider(code)
        case "mcp":
            guard let code = MCP(rawValue: rawCode) else { return nil }
            self = .mcp(code)
        case "storage":
            guard let code = Storage(rawValue: rawCode) else { return nil }
            self = .storage(code)
        case "attachment":
            guard let code = Attachment(rawValue: rawCode) else { return nil }
            self = .attachment(code)
        default:
            return nil
        }
    }

    var stableCode: String {
        switch self {
        case .network(let code):
            return "network.\(code.rawValue)"
        case .location(let code):
            return "location.\(code.rawValue)"
        case .session(let code):
            switch code {
            case .unavailable(.tts):
                return "tts.session_unavailable"
            case .notConnected(.tts):
                return "tts.session_not_connected"
            case .providerChanged(.tts):
                return "tts.provider_changed"
            }
        case .realtime(let code):
            return "realtime.\(code.rawValue)"
        case .server(let code):
            return "server.\(code.rawValue)"
        case .auth(let code):
            return "auth.\(code.rawValue)"
        case .stt(let code):
            return "stt.\(code.rawValue)"
        case .tts(let code):
            return "tts.\(code.rawValue)"
        case .inference(let code):
            return "inference.\(code.rawValue)"
        case .provider(let code):
            return "provider.\(code.rawValue)"
        case .mcp(let code):
            return "mcp.\(code.rawValue)"
        case .storage(let code):
            return "storage.\(code.rawValue)"
        case .attachment(let code):
            return "attachment.\(code.rawValue)"
        case .unknown:
            return "unknown"
        }
    }

    var summary: String {
        switch self {
        case .network(.unreachable):
            return "Can't reach the server."
        case .network(.timedOut):
            return "The request timed out."
        case .network(.internalServerError):
            return "Server returned an internal error."
        case .network(.connectionLost):
            return "Connection was lost."
        case .network(.tlsFailure):
            return "Secure connection failed."
        case .location(.permissionDenied):
            return "Location access is denied."
        case .location(.unavailable):
            return "Current location is unavailable."
        case .location(.networkUnavailable):
            return "Location services couldn't reach the network."
        case .session(.unavailable(.tts)):
            return "TTS session is unavailable."
        case .session(.notConnected(.tts)):
            return "TTS session is not connected."
        case .session(.providerChanged(.tts)):
            return "The selected TTS provider changed."
        case .realtime(.socketNotConnected):
            return "Can't connect to the server."
        case .realtime(.sessionUnavailable):
            return "Server session is unavailable."
        case .realtime(.serverError):
            return "Server reported an error."
        case .realtime(.conversationNotFound):
            return "The conversation could not be found."
        case .realtime(.sessionProviderMismatch):
            return "The active server session changed."
        case .realtime(.handshakeBadResponse):
            return "Received an invalid response."
        case .realtime(.connectionRefused):
            return "Server refused the connection."
        case .realtime(.unsupportedEvent):
            return "This realtime event is no longer supported."
        case .realtime(.protocolMismatch):
            return "Client and server data did not match."
        case .realtime(.invalidEnvelope):
            return "Received an invalid realtime message."
        case .realtime(.invalidPayload):
            return "Failed to encode a realtime message."
        case .server(.localRuntimeUnavailable):
            return "The local runtime is unavailable."
        case .server(.localRuntimeNotReady):
            return "The local runtime isn't ready yet."
        case .server(.localRuntimeRequired):
            return "This request requires a local runtime."
        case .server(.titleGenerationInFlight):
            return "Title generation is already running."
        case .server(.titleGenerationSkipped):
            return "Title generation was skipped."
        case .provider(.unavailable):
            return "No provider is selected."
        case .provider(.unsupportedOnIOS):
            return "This provider isn't supported on iPhone or iPad."
        case .provider(.capabilityUnavailable):
            return "This runtime is unavailable."
        case .provider(.appleIntelligenceUnsupportedPlatform):
            return "Apple Intelligence requires a newer OS."
        case .provider(.appleIntelligenceUnavailable):
            return "Apple Intelligence is unavailable."
        case .provider(.sessionUnavailable):
            return "Inference runtime is unavailable."
        case .provider(.sessionProviderMismatch):
            return "The selected provider changed."
        case .provider(.sessionNotConnected):
            return "Inference runtime is not connected."
        case .auth(.unauthorized):
            return "You're not authorized."
        case .auth(.forbidden):
            return "Access to this resource is forbidden."
        case .stt(.capabilityUnavailable):
            return "The selected speech recognition provider is unavailable."
        case .stt(.modelSupportUnavailable):
            return "Couldn't load available speech recognition models."
        case .stt(.recordingAlreadyRunning):
            return "Speech recognition is already recording."
        case .stt(.tokenizerUnavailable):
            return "Speech recognition tokenizer is unavailable."
        case .stt(.modelNotPrepared):
            return "Speech recognition model isn't ready."
        case .stt(.modelNotInstalled):
            return "Speech recognition model isn't installed."
        case .stt(.modelUnavailable):
            return "The selected speech recognition model is unavailable."
        case .stt(.microphonePermissionDenied):
            return "Microphone access is required for speech recognition."
        case .stt(.microphoneUnavailable):
            return "No microphone is available."
        case .stt(.microphoneNotSupported):
            return "This microphone input isn't supported."
        case .stt(.microphoneInputSilent):
            return "Microphone input produced no audio."
        case .stt(.transcriptionFailed):
            return "Speech recognition failed."
        case .stt(.transcriptionNotFound):
            return "No active speech recognition request was found."
        case .stt(.provisioningIncomplete):
            return "Speech recognition model setup finished without a usable model."
        case .tts(.selectionMissing):
            return "TTS is not configured."
        case .tts(.capabilityUnavailable):
            return "The selected TTS provider is unavailable."
        case .tts(.misconfigured):
            return "The selected TTS provider is misconfigured."
        case .tts(.prewarmFailed):
            return "TTS warm-up failed."
        case .tts(.modelNotInstalled):
            return "TTS model isn't installed."
        case .tts(.voiceNotSelected):
            return "No TTS voice is selected."
        case .tts(.voiceUnavailable):
            return "The selected TTS voice is unavailable."
        case .tts(.transportError):
            return "TTS playback failed."
        case .tts(.transportDisconnected):
            return "TTS playback was disconnected."
        case .tts(.sessionReset):
            return "The TTS session was reset."
        case .tts(.playbackEndedEarly):
            return "TTS playback ended unexpectedly."
        case .inference(.cancelled):
            return "Request was cancelled."
        case .inference(.invalidRequest):
            return "Request payload is invalid."
        case .inference(.modelSelectionMissing):
            return "No model is selected for this request."
        case .inference(.targetMessageNotFound):
            return "The target message could not be found."
        case .inference(.invalidMessageOperation):
            return "This message can't be changed in that way."
        case .inference(.messageConversationMismatch):
            return "The message does not belong to this conversation."
        case .inference(.resumeUnavailable):
            return "This response can't be resumed."
        case .inference(.toolLoopContinuationUnavailable):
            return "This runtime can't continue after tool results."
        case .inference(.summaryUnavailable):
            return "This runtime can't summarize the conversation."
        case .inference(.statefulCapabilityUnavailable):
            return "This runtime doesn't support stateful conversations."
        case .inference(.statefulSessionUnavailable):
            return "Stateful conversation context is unavailable."
        case .inference(.toolLoopRequired):
            return "This response requires a tool loop."
        case .inference(.toolExecutionUnavailable):
            return "Tool execution is unavailable."
        case .inference(.toolExecutionNotReady):
            return "This tool isn't available yet."
        case .inference(.toolExecutionFailed):
            return "Tool execution failed."
        case .inference(.toolExecutionEncodingFailed):
            return "Tool output couldn't be encoded."
        case .inference(.toolExecutionInvalidInput):
            return "Tool input is invalid."
        case .inference(.toolExecutionTimedOut):
            return "Tool execution timed out."
        case .inference(.toolExecutionRateLimited):
            return "Tool execution was rate limited."
        case .inference(.toolExecutionUnknown):
            return "The model requested an unknown tool."
        case .inference(.streamEndedEarly):
            return "Inference ended unexpectedly."
        case .inference(.unsupportedLanguage):
            return "This language isn't supported."
        case .inference(.guardrailViolation):
            return "This request was blocked by safety rules."
        case .inference(.rateLimited):
            return "Too many requests were sent too quickly."
        case .inference(.concurrentRequests):
            return "Another request is already in progress."
        case .inference(.assetsUnavailable):
            return "Required model assets are unavailable."
        case .inference(.decodingFailure):
            return "The model response couldn't be decoded."
        case .inference(.refusal):
            return "The assistant refused this request."
        case .inference(.unsupportedGuide):
            return "This request used an unsupported guide."
        case .provider(.misconfigured):
            return "Provider configuration is invalid."
        case .provider(.apiKeyMissing):
            return "API key is missing."
        case .provider(.invalidBaseURL):
            return "Provider endpoint URL is invalid."
        case .provider(.invalidResponse):
            return "Provider returned an invalid response."
        case .provider(.emptyModelList):
            return "Provider returned no models."
        case .provider(.emptyAssistantContent):
            return "Assistant returned no content."
        case .provider(.thinkingWithoutFinalAnswer):
            return "Model returned thinking without a final answer."
        case .provider(.operationFailed):
            return "Provider request failed."
        case .provider(.credentialUnavailable):
            return "Saved credentials couldn't be read."
        case .mcp(.unsupportedPlatform):
            return "MCP config editing isn't supported on this platform."
        case .mcp(.stdioUnsupportedPlatform):
            return "Local MCP servers aren't supported on this platform."
        case .mcp(.shellUnavailable):
            return "The login shell couldn't be found."
        case .mcp(.executableLookupLaunchFailed):
            return "The login shell couldn't be started."
        case .mcp(.executableLookupTimedOut):
            return "Looking up the MCP executable timed out."
        case .mcp(.executableLookupFailed):
            return "The MCP executable lookup failed."
        case .mcp(.executableNotFound):
            return "The MCP executable couldn't be found."
        case .mcp(.processLaunchFailed):
            return "The MCP server couldn't be started."
        case .mcp(.openFailed):
            return "Couldn't open mcp.json."
        case .mcp(.readFailed):
            return "Couldn't read mcp.json."
        case .mcp(.writeFailed):
            return "Couldn't create mcp.json."
        case .mcp(.invalidEncoding):
            return "mcp.json must be valid UTF-8 text."
        case .mcp(.invalidJSON):
            return "mcp.json contains invalid JSON."
        case .mcp(.invalidRootObject):
            return "mcp.json must contain a top-level JSON object."
        case .mcp(.missingServers):
            return "mcp.json must contain an mcpServers object."
        case .mcp(.invalidServersValue):
            return "mcpServers must be a JSON object."
        case .mcp(.invalidServerEntry):
            return "Each MCP server must be a JSON object."
        case .mcp(.missingTransport):
            return "Each MCP server must define a command or URL."
        case .mcp(.conflictingTransports):
            return "Each MCP server must define either a command or URL, not both."
        case .mcp(.invalidCommandValue):
            return "Each MCP server command must be a non-empty string."
        case .mcp(.invalidArgsValue):
            return "Each MCP server args value must be an array of strings."
        case .mcp(.invalidEnvValue):
            return "Each MCP server env value must be a JSON object of strings."
        case .mcp(.invalidURLValue):
            return "Each remote MCP server URL must be a valid HTTP or HTTPS URL."
        case .mcp(.invalidHeadersValue):
            return "Each MCP server headers value must be a JSON object of strings."
        case .mcp(.authorizationNotPrepared):
            return "MCP authorization wasn't started."
        case .mcp(.authorizationSessionStartFailed):
            return "Couldn't start MCP authorization."
        case .mcp(.authorizationCancelled):
            return "MCP authorization was cancelled."
        case .mcp(.authorizationCallbackMissing):
            return "MCP authorization returned no callback URL."
        case .mcp(.authorizationCallbackMismatch):
            return "MCP authorization returned an unexpected callback."
        case .mcp(.initializationFailed):
            return "Couldn't connect to the MCP server."
        case .mcp(.toolsListFailed):
            return "Couldn't load tools from the MCP server."
        case .storage(.conversationListFailed):
            return "Couldn't load the conversation list."
        case .storage(.conversationRenameFailed):
            return "Couldn't rename the conversation."
        case .storage(.conversationDeleteFailed):
            return "Couldn't delete the conversation."
        case .storage(.historyLoadFailed):
            return "Couldn't load the conversation history."
        case .storage(.historySyncFailed):
            return "Couldn't sync the conversation history."
        case .attachment(.syncPreflightFailed):
            return "Couldn't prepare attachment sync."
        case .attachment(.storageUnavailable):
            return "Attachment storage is unavailable."
        case .attachment(.writeFailed):
            return "Couldn't save the attachment."
        case .attachment(.maxCountExceeded):
            return "We currently support only 10 attachments."
        case .attachment(.galleryItemsSkipped):
            return "Some selected photos were skipped because they could not be processed."
        case .attachment(.noValidGalleryItems):
            return "No valid photos were selected."
        case .attachment(.fileItemsSkipped):
            return "Some attachment items were skipped. Only images are supported."
        case .attachment(.noValidFileItems):
            return "No valid image attachments were found."
        case .attachment(.modelDoesNotSupportAttachments):
            return "This model does not support image attachments."
        case .attachment(.cameraProcessingFailed):
            return "Captured photo could not be processed."
        case .attachment(.missingImageInput):
            return "Some attached images could not be found."
        case .attachment(.corruptImageInput):
            return "Some attached images are corrupted or unsupported."
        case .attachment(.unreadableImageInput):
            return "Some attached images could not be read from disk."
        case .unknown:
            return "Something went wrong."
        }
    }

    var recovery: String? {
        switch self {
        case .network:
            switch self {
            case .network(.internalServerError):
                return "Internal server error."
            default:
                return "Check your connection and try again."
            }
        case .location(.permissionDenied):
            return "Allow location access and try again."
        case .location(.unavailable):
            return "Check location services and try again."
        case .location(.networkUnavailable):
            return "Check your connection and try again."
        case .session:
            switch self {
            case .session(.unavailable(.tts)):
                return "Reconnect TTS and try again."
            case .session(.notConnected(.tts)):
                return "Wait for TTS to connect, then try again."
            case .session(.providerChanged(.tts)):
                return "Refresh the selected TTS voice and try again."
            default:
                return "Check the session state and try again."
            }
        case .realtime:
            switch self {
            case .realtime(.unsupportedEvent):
                return "Update the Mac app and client app to the latest version, then try again."
            case .realtime(.protocolMismatch):
                return "Update the Mac app and client app to the latest version, then try again."
            case .realtime(.invalidEnvelope), .realtime(.invalidPayload):
                return "Update the Mac app and client app to the latest version, then try again."
            case .realtime(.conversationNotFound):
                return "Refresh the conversation list and try again."
            case .realtime(.sessionProviderMismatch):
                return "Try the request again."
            case .realtime(.serverError):
                return "Try again. If it keeps happening, check the server logs."
            default:
                return "Make sure your Mac is online, Valdis is running, and your server password matches, then retry."
            }
        case .server:
            switch self {
            case .server(.localRuntimeUnavailable):
                return "Choose a local runtime and try again."
            case .server(.localRuntimeNotReady):
                return "Wait for the local runtime to connect, then try again."
            case .server(.localRuntimeRequired):
                return "Choose a local runtime for this request and try again."
            case .server(.titleGenerationInFlight):
                return "Wait for the current title generation to finish and try again."
            case .server(.titleGenerationSkipped):
                return "Try again after the conversation becomes eligible for title generation."
            default:
                return "Try again."
            }
        case .auth:
            switch self {
            case .auth(.unauthorized):
                return "Check your credentials and try again."
            case .auth(.forbidden):
                return "Check your account permissions, selected model, or plan, then try again."
            default:
                return "Check your credentials and try again."
            }
        case .mcp:
            switch self {
            case .mcp(.unsupportedPlatform):
                return "Use the desktop app to edit this file."
            case .mcp(.stdioUnsupportedPlatform):
                return "Use a remote MCP server on this platform."
            case .mcp(.shellUnavailable):
                return "Configure a valid login shell and try again."
            case .mcp(.executableLookupLaunchFailed), .mcp(.executableLookupFailed):
                return "Check your shell startup files and try again."
            case .mcp(.executableLookupTimedOut):
                return "Remove blocking work from your shell startup files and try again."
            case .mcp(.executableNotFound):
                return "Install the command or provide an absolute executable path in mcp.json."
            case .mcp(.processLaunchFailed):
                return "Check the local server command, arguments, and environment, then try again."
            case .mcp(.authorizationNotPrepared):
                return "Press Sign in and try again."
            case .mcp(.authorizationSessionStartFailed):
                return "Press Reload and try again."
            case .mcp(.authorizationCancelled),
                .mcp(.authorizationCallbackMissing),
                .mcp(.authorizationCallbackMismatch):
                return "Press Sign in and try again."
            case .mcp(.initializationFailed), .mcp(.toolsListFailed):
                return "Check the server configuration and try again."
            case .mcp(.openFailed):
                return "Open the file manually from Application Support and try again."
            case .mcp(.readFailed), .mcp(.writeFailed):
                return "Check file permissions and try again."
            case .mcp(.invalidEncoding), .mcp(.invalidJSON), .mcp(.invalidRootObject),
                 .mcp(.missingServers), .mcp(.invalidServersValue), .mcp(.invalidServerEntry),
                 .mcp(.missingTransport), .mcp(.conflictingTransports),
                 .mcp(.invalidCommandValue), .mcp(.invalidArgsValue), .mcp(.invalidEnvValue),
                 .mcp(.invalidURLValue), .mcp(.invalidHeadersValue):
                return "Fix the file contents and press Reload."
            default:
                return "Try again."
            }
        case .stt:
            switch self {
            case .stt(.capabilityUnavailable):
                return "Choose a different speech recognition provider and try again."
            case .stt(.modelSupportUnavailable):
                return "Reconnect speech recognition and try again."
            case .stt(.recordingAlreadyRunning):
                return "Stop the current recording before starting another one."
            case .stt(.tokenizerUnavailable), .stt(.modelNotPrepared):
                return "Reinstall the selected speech recognition model and try again."
            case .stt(.modelNotInstalled):
                return "Install the selected speech recognition model and try again."
            case .stt(.modelUnavailable):
                return "Choose another speech recognition model and try again."
            case .stt(.microphonePermissionDenied):
                return "Allow microphone access in System Settings and try again."
            case .stt(.microphoneUnavailable), .stt(.microphoneNotSupported):
                return "Connect a supported microphone and try again."
            case .stt(.microphoneInputSilent):
                return "Try speaking closer to the microphone and try again."
            case .stt(.transcriptionFailed):
                return "Try recording again."
            case .stt(.transcriptionNotFound):
                return "Start a new recording and try again."
            case .stt(.provisioningIncomplete):
                return "Retry the model download and try again."
            default:
                return "Check speech recognition setup and try again."
            }
        case .tts:
            switch self {
            case .tts(.selectionMissing):
                return "Choose a TTS provider and voice, then try again."
            case .tts(.capabilityUnavailable):
                return "Choose a different TTS provider and try again."
            case .tts(.misconfigured):
                return "Check the selected TTS provider configuration and try again."
            case .tts(.prewarmFailed):
                return "Try voice playback again."
            case .tts(.modelNotInstalled):
                return "Install the selected TTS model in Setup and try again."
            case .tts(.voiceNotSelected):
                return "Choose a TTS voice and try again."
            case .tts(.voiceUnavailable):
                return "Choose a different TTS voice and try again."
            case .tts(.transportError), .tts(.transportDisconnected):
                return "Try playing the message again."
            case .tts(.sessionReset):
                return "Start playback again."
            case .tts(.playbackEndedEarly):
                return "Try playing the message again."
            default:
                return "Check TTS setup and try again."
            }
        case .inference(.cancelled):
            return "Try again when you're ready."
        case .inference(.invalidRequest):
            return "Review the request and try again."
        case .inference(.modelSelectionMissing):
            return "Choose a model and try again."
        case .inference(.targetMessageNotFound):
            return "Refresh the conversation and try again."
        case .inference(.invalidMessageOperation):
            return "Choose a user message and try again."
        case .inference(.messageConversationMismatch):
            return "Refresh the conversation and try again."
        case .inference(.resumeUnavailable):
            return "Start the request again from the beginning."
        case .inference(.toolLoopContinuationUnavailable):
            return "Use a runtime that supports continuing after tool results, or start a new request."
        case .inference(.summaryUnavailable):
            return "Use a runtime that supports summarization, or continue without it."
        case .inference(.statefulCapabilityUnavailable):
            return "Use a runtime that supports stateful conversations, or retry without stateful mode."
        case .inference(.statefulSessionUnavailable):
            return "Start a new stateful conversation and try again."
        case .inference(.toolLoopRequired):
            return "Disable tools for this request or finish the tool loop implementation and try again."
        case .inference(.toolExecutionUnavailable):
            return "Configure a tool executor or disable tools for this request and try again."
        case .inference(.toolExecutionNotReady):
            return "Try again without this tool for now."
        case .inference(.toolExecutionFailed):
            return "Try again."
        case .inference(.toolExecutionEncodingFailed):
            return "Try again. If it keeps failing, inspect the tool output format."
        case .inference(.toolExecutionInvalidInput):
            return "Review the tool arguments and try again."
        case .inference(.toolExecutionTimedOut):
            return "Try again."
        case .inference(.toolExecutionRateLimited):
            return "Wait a moment, then try again."
        case .inference(.toolExecutionUnknown):
            return "Try again. If it keeps happening, disable tools or choose another model."
        case .inference(.streamEndedEarly):
            return "Try the request again."
        case .inference(.unsupportedLanguage):
            return "Choose a supported language and try again."
        case .inference(.guardrailViolation):
            return "Rephrase the request and try again."
        case .inference(.rateLimited):
            return "Wait a moment, then try again."
        case .inference(.concurrentRequests):
            return "Wait for the current request to finish, then try again."
        case .inference(.assetsUnavailable):
            return "Check model setup and try again."
        case .inference(.decodingFailure):
            return "Try again."
        case .inference(.refusal):
            return "Try a different request."
        case .inference(.unsupportedGuide):
            return "Remove the unsupported guide and try again."
        case .provider:
            switch self {
            case .provider(.unavailable):
                return "Choose a provider and try again."
            case .provider(.unsupportedOnIOS):
                return "Use this provider on macOS or choose another provider."
            case .provider(.capabilityUnavailable):
                return "Check that the selected runtime is supported and available, then try again."
            case .provider(.appleIntelligenceUnsupportedPlatform):
                return "Update to a supported OS version or use another runtime."
            case .provider(.appleIntelligenceUnavailable):
                return "Turn on Apple Intelligence and try again."
            case .provider(.sessionUnavailable):
                return "Check your settings and try again."
            case .provider(.sessionProviderMismatch):
                return "Refresh the conversation and try again."
            case .provider(.sessionNotConnected):
                return "Wait for the runtime to connect, then try again."
            case .provider(.apiKeyMissing):
                return "Add your API key and try again."
            case .provider(.invalidBaseURL):
                return "Check the provider URL and try again."
            case .provider(.invalidResponse):
                return "Try again, or check whether the provider is compatible with this API."
            case .provider(.emptyModelList):
                return "Refresh the provider or check whether models are available."
            case .provider(.emptyAssistantContent):
                return "Try again or increase the response token limit."
            case .provider(.thinkingWithoutFinalAnswer):
                return "Disable thinking for this model or choose another model, then try again."
            case .provider(.operationFailed):
                return "Try again or review your provider settings."
            case .provider(.credentialUnavailable):
                return "Re-enter your API key and try again."
            default:
                return "Review your provider settings and try again."
            }
        case .storage:
            switch self {
            case .storage(.conversationListFailed):
                return "Refresh the conversation list and try again."
            case .storage(.conversationRenameFailed):
                return "Try renaming the conversation again."
            case .storage(.conversationDeleteFailed):
                return "Try deleting the conversation again."
            case .storage(.historyLoadFailed):
                return "Refresh the conversation and try again."
            case .storage(.historySyncFailed):
                return "Try syncing again."
            default:
                return "Try again."
            }
        case .attachment(.syncPreflightFailed):
            return "Try syncing attachments again."
        case .attachment(.storageUnavailable):
            return "Make sure local attachment storage is available, then try again."
        case .attachment(.writeFailed):
            return "Try again. If it keeps failing, check local storage access and free space."
        case .attachment(.maxCountExceeded):
            return "Remove one or more attachments to add another."
        case .attachment(.galleryItemsSkipped), .attachment(.noValidGalleryItems):
            return "Try selecting different photos and try again."
        case .attachment(.fileItemsSkipped), .attachment(.noValidFileItems):
            return "Attach images and try again."
        case .attachment(.modelDoesNotSupportAttachments):
            return "Choose a model with image input support and try again."
        case .attachment(.cameraProcessingFailed):
            return "Try capturing the photo again."
        case .attachment(.missingImageInput):
            return "Reattach the images and try again."
        case .attachment(.corruptImageInput):
            return "Use different images and try again."
        case .attachment(.unreadableImageInput):
            return "Check file access and try again."
        case .unknown:
            return nil
        }
    }

    var isRecoverableSessionIssue: Bool {
        switch self {
        case .realtime(.socketNotConnected),
             .realtime(.sessionUnavailable),
             .realtime(.connectionRefused),
             .realtime(.handshakeBadResponse),
             .network(.unreachable),
             .network(.connectionLost),
             .network(.timedOut),
             .network(.tlsFailure),
             .session(.unavailable(.tts)),
             .session(.notConnected(.tts)),
             .provider(.sessionUnavailable),
             .provider(.sessionNotConnected):
            return true
        default:
            return false
        }
    }
}

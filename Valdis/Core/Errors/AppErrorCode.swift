import Foundation

enum AppErrorCode: Equatable, Sendable {
    case network(Network)
    case location(Location)
    case realtime(Realtime)
    case auth(Auth)
    case inference(Inference)
    case provider(Provider)
    case attachment(Attachment)
    case unknown

    enum Network: String, Sendable {
        case unreachable
        case timedOut
        case connectionLost
        case tlsFailure
    }

    enum Location: String, Sendable {
        case permissionDenied = "permission_denied"
        case unavailable
        case networkUnavailable = "network_unavailable"
    }

    enum Realtime: String, Sendable {
        case socketNotConnected
        case sessionUnavailable = "session_unavailable"
        case sessionProviderMismatch = "session_provider_mismatch"
        case handshakeBadResponse
        case connectionRefused
        case unsupportedEvent
        case protocolMismatch
        case invalidEnvelope
        case invalidPayload
    }

    enum Auth: String, Sendable {
        case unauthorized
    }

    enum Inference: String, Sendable {
        case cancelled
        case toolLoopRequired = "tool_loop_required"
        case toolExecutionUnavailable = "tool_execution_unavailable"
        case toolExecutionNotReady = "tool_execution_not_ready"
        case toolExecutionFailed = "tool_execution_failed"
        case toolExecutionInvalidInput = "tool_execution_invalid_input"
        case toolExecutionTimedOut = "tool_execution_timed_out"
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
        case capabilityUnavailable = "capability_unavailable"
        case sessionUnavailable = "session_unavailable"
        case sessionNotConnected = "session_not_connected"
        case misconfigured
        case apiKeyMissing = "api_key_missing"
        case invalidBaseURL = "invalid_base_url"
        case invalidResponse = "invalid_response"
        case emptyModelList = "empty_model_list"
        case emptyAssistantContent = "empty_assistant_content"
        case operationFailed = "operation_failed"
        case credentialUnavailable = "credential_unavailable"
    }

    enum Attachment: String, Sendable {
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
        case "realtime":
            guard let code = Realtime(rawValue: rawCode) else { return nil }
            self = .realtime(code)
        case "auth":
            guard let code = Auth(rawValue: rawCode) else { return nil }
            self = .auth(code)
        case "inference":
            guard let code = Inference(rawValue: rawCode) else { return nil }
            self = .inference(code)
        case "provider":
            guard let code = Provider(rawValue: rawCode) else { return nil }
            self = .provider(code)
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
        case .realtime(let code):
            return "realtime.\(code.rawValue)"
        case .auth(let code):
            return "auth.\(code.rawValue)"
        case .inference(let code):
            return "inference.\(code.rawValue)"
        case .provider(let code):
            return "provider.\(code.rawValue)"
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
        case .realtime(.socketNotConnected):
            return "Can't connect to the server."
        case .realtime(.sessionUnavailable):
            return "Server session is unavailable."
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
        case .provider(.unavailable):
            return "No provider is selected."
        case .provider(.capabilityUnavailable):
            return "This runtime is unavailable."
        case .provider(.sessionUnavailable):
            return "Inference runtime is unavailable."
        case .provider(.sessionNotConnected):
            return "Inference runtime is not connected."
        case .auth(.unauthorized):
            return "You're not authorized."
        case .inference(.cancelled):
            return "Request was cancelled."
        case .inference(.toolLoopRequired):
            return "This response requires a tool loop."
        case .inference(.toolExecutionUnavailable):
            return "Tool execution is unavailable."
        case .inference(.toolExecutionNotReady):
            return "This tool isn't available yet."
        case .inference(.toolExecutionFailed):
            return "Tool execution failed."
        case .inference(.toolExecutionInvalidInput):
            return "Tool input is invalid."
        case .inference(.toolExecutionTimedOut):
            return "Tool execution timed out."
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
        case .provider(.operationFailed):
            return "Provider request failed."
        case .provider(.credentialUnavailable):
            return "Saved credentials couldn't be read."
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
            return "Check your connection and try again."
        case .location(.permissionDenied):
            return "Allow location access and try again."
        case .location(.unavailable):
            return "Check location services and try again."
        case .location(.networkUnavailable):
            return "Check your connection and try again."
        case .realtime:
            switch self {
            case .realtime(.unsupportedEvent):
                return "Update the Mac app and client app to the latest version, then try again."
            case .realtime(.protocolMismatch):
                return "Update the Mac app and client app to the latest version, then try again."
            case .realtime(.invalidEnvelope), .realtime(.invalidPayload):
                return "Update the Mac app and client app to the latest version, then try again."
            case .realtime(.sessionProviderMismatch):
                return "Try the request again."
            default:
                return "Make sure your Mac is online, Valdis is running, and your server password matches, then retry."
            }
        case .auth:
            return "Check your credentials and try again."
        case .inference(.cancelled):
            return "Try again when you're ready."
        case .inference(.toolLoopRequired):
            return "Disable tools for this request or finish the tool loop implementation and try again."
        case .inference(.toolExecutionUnavailable):
            return "Configure a tool executor or disable tools for this request and try again."
        case .inference(.toolExecutionNotReady):
            return "Try again without this tool for now."
        case .inference(.toolExecutionFailed):
            return "Try again."
        case .inference(.toolExecutionInvalidInput):
            return "Review the tool arguments and try again."
        case .inference(.toolExecutionTimedOut):
            return "Try again."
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
            case .provider(.capabilityUnavailable):
                return "Check that the selected runtime is supported and available, then try again."
            case .provider(.sessionUnavailable):
                return "Check your settings and try again."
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
            case .provider(.operationFailed):
                return "Try again or review your provider settings."
            case .provider(.credentialUnavailable):
                return "Re-enter your API key and try again."
            default:
                return "Review your provider settings and try again."
            }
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
             .provider(.sessionUnavailable),
             .provider(.sessionNotConnected):
            return true
        default:
            return false
        }
    }
}

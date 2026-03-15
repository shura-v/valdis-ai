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
        case toolLoopRequired = "tool_loop_required"
        case toolExecutionUnavailable = "tool_execution_unavailable"
        case toolExecutionNotReady = "tool_execution_not_ready"
        case toolExecutionFailed = "tool_execution_failed"
        case toolExecutionInvalidInput = "tool_execution_invalid_input"
        case toolExecutionTimedOut = "tool_execution_timed_out"
        case streamEndedEarly = "stream_ended_early"
    }

    enum Provider: String, Sendable {
        case unavailable
        case misconfigured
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
        case .auth(.unauthorized):
            return "You're not authorized."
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
        case .provider(.misconfigured):
            return "Provider configuration is invalid."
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
            default:
                return "Make sure your Mac is online, Valdis is running, and your server password matches, then retry."
            }
        case .auth:
            return "Check your credentials and try again."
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
        case .provider:
            switch self {
            case .provider(.unavailable):
                return "Choose a provider and try again."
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
}

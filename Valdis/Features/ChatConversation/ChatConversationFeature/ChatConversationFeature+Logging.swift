import Foundation
import Logging

let resumeLogger = Logger(label: "ChatConversationFeature.Resume")
let retryLogger = Logger(label: "ChatConversationFeature.Retry")
let sendLogger = Logger(label: "ChatConversationFeature.Send")
let conversationEventLogger = Logger(label: "ChatConversationFeature.Events")
let serverBackedConnectionErrorMessage =
    "Can't connect to the server. Make sure your Mac or VPN is online."

func sendMetadata(
    conversationId: UUID,
    extra: Logger.Metadata = [:]
) -> Logger.Metadata {
    var metadata = extra
    metadata["conversation_id"] = .string(conversationId.uuidString.lowercased())
    return metadata
}

func errorMessage(_ payload: RealtimeErrorPayload) -> String {
    let message = payload.message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard message.isEmpty == false else {
        return "Unexpected error."
    }
    if message.hasSuffix(".") {
        return message
    }
    return "\(message)."
}

func sessionFailureDisplayMessage(
    provider: ProviderSnapshot?,
    failure: SessionFailure?
) -> String {
    if provider?.conversationAuthority.isServerBacked == true {
        return serverBackedConnectionErrorMessage
    }
    if let failure {
        return failure.displayMessage
    }
    return "Session failed"
}

extension Logger.MetadataValue {
    static func bool(_ value: Bool) -> Logger.MetadataValue {
        .string(value ? "true" : "false")
    }
}

func userFacingErrorMessage(_ error: Error) -> String {
    if let registryError = error as? CapabilitySessionRegistryError {
        switch registryError {
        case .capabilityNotConfigured(.llm):
            return "Provider error. Your llama is chewing grass — check your provider settings and try again."
        case .capabilityNotConfigured(.stt):
            return "Speech-to-Text isn’t set up yet. Check your STT settings ☝️"
        case .capabilityNotConfigured(.tts):
            return "Text-to-Speech isn’t set up yet. Pick a voice in Settings and try again."
        }
    }

    if let localized = (error as? LocalizedError)?
        .errorDescription?
        .trimmingCharacters(in: .whitespacesAndNewlines),
       localized.isEmpty == false {
        return localized
    }
    let fallback = String(describing: error).trimmingCharacters(in: .whitespacesAndNewlines)
    return fallback.isEmpty ? "Something went wrong" : fallback
}

extension ChatConversationFeature.State.HistoryPhase {
    var logValue: String {
        switch self {
        case .idle:
            return "idle"
        case .syncing:
            return "syncing"
        case let .failed(message):
            return "failed:\(message)"
        }
    }

    var metadataValue: Logger.MetadataValue {
        .string(logValue)
    }
}

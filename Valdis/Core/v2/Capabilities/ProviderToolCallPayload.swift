import Foundation

struct ProviderToolCallPayload: Equatable, Sendable {
    let id: String
    let toolName: String
    let arguments: JSONValue
}

struct ProviderToolOutputPayload: Equatable, Sendable {
    let id: String
    let toolName: String
    let content: String
}

struct ProviderToolCallParseError: Error, Equatable, Sendable {
    let appError: AppError
}

enum ProviderToolCallParser {
    static func decodeArguments(
        _ json: String,
        provider: String,
        toolName: String,
        toolCallID: String
    ) throws -> JSONValue {
        do {
            return try JSONValue(data: Data(json.utf8))
        } catch {
            throw ProviderToolCallParseError(
                appError: AppError(
                    code: .unknown,
                    context: nil,
                    details: AppErrorDetails([
                        "provider": provider,
                        "tool_name": toolName,
                        "tool_call_id": toolCallID
                    ]),
                    underlying: AppErrorUnderlying(
                        domain: (error as NSError).domain,
                        code: (error as NSError).code,
                        description: error.localizedDescription
                    )
                )
            )
        }
    }
}

enum ProviderToolCallEventBridge {
    static func stream(
        leadingText: String? = nil,
        toolCalls: [ProviderToolCallPayload],
        uuidProvider: @escaping @Sendable () -> UUID,
        failurePayload: RealtimeErrorPayload
    ) -> AsyncStream<LlmResponseEventStreamBuilder.ProviderStepResult> {
        AsyncStream { continuation in
            if let leadingText, leadingText.isEmpty == false {
                continuation.yield(.textDelta(leadingText))
            }

            for toolCall in toolCalls {
                continuation.yield(
                    .toolCall(
                        .init(
                            toolCallID: uuidProvider(),
                            providerToolCallID: toolCall.id,
                            toolName: toolCall.toolName,
                            arguments: toolCall.arguments,
                            phase: .started
                        )
                    )
                )
            }

            continuation.yield(.failed(failurePayload))
            continuation.finish()
        }
    }

    static func unavailableFailurePayload(
        provider: String,
        toolCalls: [ProviderToolCallPayload],
        fallbackDetails: [String: String]
    ) -> RealtimeErrorPayload {
        var details = fallbackDetails
        details["provider"] = provider
        details["error_type"] = ConversationErrorType.failed.rawValue
        details["app_error_code"] = AppErrorCode.inference(.toolLoopRequired).stableCode
        details["tool_call_count"] = String(toolCalls.count)
        details["tool_names"] = toolCalls.map(\.toolName).joined(separator: ",")

        let appError = AppError(
            code: .inference(.toolLoopRequired),
            context: nil,
            details: AppErrorDetails(details),
            underlying: nil
        )
        return RealtimeErrorPayload(message: appError.userFacingMessage, details: details)
    }
}

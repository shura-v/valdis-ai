import Foundation
import SwiftData

func migratedAppErrorCodeRaw(from legacyStateErrorTypeRaw: String) -> String? {
    switch legacyStateErrorTypeRaw.trimmingCharacters(in: .whitespacesAndNewlines) {
    case "unfinished_response", "unfinishedResponse":
        return AppErrorCode.inference(.streamEndedEarly).stableCode
    case "cancelled":
        return AppErrorCode.inference(.cancelled).stableCode
    case "capability_unavailable":
        return AppErrorCode.provider(.capabilityUnavailable).stableCode
    case "unsupported_language", "unsupportedLanguage":
        return AppErrorCode.inference(.unsupportedLanguage).stableCode
    case "guardrail_violation", "guardrailViolation":
        return AppErrorCode.inference(.guardrailViolation).stableCode
    case "rate_limited", "rateLimited":
        return AppErrorCode.inference(.rateLimited).stableCode
    case "concurrent_requests", "concurrentRequests":
        return AppErrorCode.inference(.concurrentRequests).stableCode
    case "assets_unavailable", "assetsUnavailable":
        return AppErrorCode.inference(.assetsUnavailable).stableCode
    case "decoding_failure", "decodingFailure":
        return AppErrorCode.inference(.decodingFailure).stableCode
    case "refusal":
        return AppErrorCode.inference(.refusal).stableCode
    case "unsupported_guide", "unsupportedGuide":
        return AppErrorCode.inference(.unsupportedGuide).stableCode
    case "failed":
        return AppErrorCode.unknown.stableCode
    default:
        return nil
    }
}

func backfillConversationErrorCodes(_ context: ModelContext) throws {
    let conversations = try context.fetch(FetchDescriptor<Conversation>())
    for conversation in conversations {
        guard conversation.lastAppErrorCodeRaw.isEmpty,
              let stableCode = migratedAppErrorCodeRaw(from: conversation.stateErrorTypeRaw)
        else {
            continue
        }
        conversation.lastAppErrorCodeRaw = stableCode
    }

    if context.hasChanges {
        try context.save()
    }
}

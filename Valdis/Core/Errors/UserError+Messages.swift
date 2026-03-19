//
//  UserError+Errors.swift
//  Valdis
//
//  Created by super on 18.03.2026.
//

import Foundation

extension UserError {
    enum Scope: String, Codable, CaseIterable, Sendable {
        case llm
        case tts
        case stt
        case attachments
        case storage
        case transportRealtime

        fileprivate var label: String {
            switch self {
            case .llm:
                return "LLM"
            case .tts:
                return "TTS"
            case .stt:
                return "STT"
            case .attachments:
                return "Attachment"
            case .storage:
                return "Storage"
            case .transportRealtime:
                return "Realtime"
            }
        }
    }

    enum Kind: String, Codable, CaseIterable, Sendable {
        case requestFailed = "request_failed"
        case providerFailed = "provider_failed"
        case misconfigured
        case capabilityUnavailable = "capability_unavailable"
        case sessionUnavailable = "session_unavailable"
        case unknown

        func defaultMessage(for scope: Scope) -> String {
            switch self {
            case .requestFailed:
                return "\(scope.label) request failed."
            case .providerFailed:
                return "\(scope.label) provider failed."
            case .misconfigured:
                return "\(scope.label) is misconfigured."
            case .capabilityUnavailable:
                return "\(scope.label) is unavailable."
            case .sessionUnavailable:
                return "\(scope.label) session is unavailable."
            case .unknown:
                return "Unknown error."
            }
        }
    }
}

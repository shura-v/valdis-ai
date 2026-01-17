//
//  Conversation.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//

import Foundation
import SwiftData

enum ConversationErrorType: String, Codable, Equatable, Sendable {
    case unfinishedResponse = "unfinished_response"
    case cancelled = "cancelled"
    case failed = "failed"
    case unsupportedLanguage = "unsupported_language"
    case capabilityUnavailable = "capability_unavailable"
    case guardrailViolation = "guardrail_violation"
    case rateLimited = "rate_limited"
    case concurrentRequests = "concurrent_requests"
    case assetsUnavailable = "assets_unavailable"
    case decodingFailure = "decoding_failure"
    case refusal = "refusal"
    case unsupportedGuide = "unsupported_guide"

    init(details: [String: String]) {
        if let raw = details["error_type"], let mapped = ConversationErrorType(rawValue: raw) {
            self = mapped
            return
        }
        self = .failed
    }
}

enum ConversationState: Codable, Equatable, Sendable {
    private enum CodingKeys: CodingKey {
        case caseName
        case errorType
    }

    private enum CaseName: String, Codable {
        case idle
        case streaming
        case error
    }

    case idle
    case streaming
    case error(ConversationErrorType)

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let caseNameString = try container.decodeIfPresent(String.self, forKey: .caseName)
        let resolved: CaseName
        if caseNameString == "sending" {
            resolved = .idle
        } else {
            resolved = caseNameString.flatMap(CaseName.init(rawValue:)) ?? .idle
        }
        switch resolved {
        case .idle:
            self = .idle
        case .streaming:
            self = .streaming
        case .error:
            let typeRaw = try container.decodeIfPresent(String.self, forKey: .errorType)
            let type = typeRaw.flatMap(ConversationErrorType.init(rawValue:)) ?? .failed
            self = .error(type)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .idle:
            try container.encode(CaseName.idle, forKey: .caseName)
        case .streaming:
            try container.encode(CaseName.streaming, forKey: .caseName)
        case .error(let error):
            try container.encode(CaseName.error, forKey: .caseName)
            try container.encode(error.rawValue, forKey: .errorType)
        }
    }
}

@Model
final class Conversation {
    var id: UUID = IdGenerator.null
    var title: String? = nil
    var createdAt: Date = Date()
    var metadataJSON: Data = Data()

    /// Last activity timestamp (UTC). Updated whenever a message arrives.
    var lastActivityAt: Date = Date()
    var lastErrorMessage: String = ""

    /// Indicates whether the conversation has been soft-deleted locally.
    var isSoftDeleted: Bool = false

    var stateRaw: String = ConversationStateCase.idle.rawValue
    var stateErrorTypeRaw: String = ""

    var state: ConversationState {
        get {
            switch ConversationStateCase(rawValue: stateRaw) {
            case .idle:
                return .idle
            case .streaming:
                return .streaming
            case .error:
                let type = ConversationErrorType(rawValue: stateErrorTypeRaw) ?? .failed
                return .error(type)
            case nil:
                if stateRaw == "sending" { return .idle }
                return .idle
            }
        }
        set {
            switch newValue {
            case .idle:
                stateRaw = ConversationStateCase.idle.rawValue
                stateErrorTypeRaw = ""
            case .streaming:
                stateRaw = ConversationStateCase.streaming.rawValue
                stateErrorTypeRaw = ""
            case .error(let error):
                stateRaw = ConversationStateCase.error.rawValue
                stateErrorTypeRaw = error.rawValue
            }
        }
    }

    init(
        id: UUID = UUID(),
        title: String? = nil,
        createdAt: Date = Date(),
        lastActivityAt: Date = Date(),
        lastErrorMessage: String = "",
        state: ConversationState = .idle,
        isSoftDeleted: Bool = false
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.lastErrorMessage = lastErrorMessage
        self.state = state
        self.isSoftDeleted = isSoftDeleted
    }

    func markActivity(at date: Date = Date()) {
        self.lastActivityAt = date
    }
}

struct ConversationSnapshot: Sendable, Identifiable, Equatable, Codable {
    let id: UUID
    let title: String?
    let createdAt: Date
    let lastActivityAt: Date
    let lastErrorMessage: String
    let state: ConversationState
    let isDeleted: Bool

    init(
        id: UUID,
        title: String?,
        createdAt: Date,
        lastActivityAt: Date,
        lastErrorMessage: String = "",
        state: ConversationState,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.lastErrorMessage = lastErrorMessage
        self.state = state
        self.isDeleted = isDeleted
    }
}

extension Conversation {
    func toSnapshot() -> ConversationSnapshot {
        ConversationSnapshot(
            id: self.id,
            title: self.title,
            createdAt: self.createdAt,
            lastActivityAt: self.lastActivityAt,
            lastErrorMessage: self.lastErrorMessage,
            state: self.state,
            isDeleted: self.isSoftDeleted
        )
    }
}

extension ConversationSnapshot {
    func toModel() -> Conversation {
        Conversation(
            id: id,
            title: title,
            createdAt: createdAt,
            lastActivityAt: lastActivityAt,
            lastErrorMessage: lastErrorMessage,
            state: state,
            isSoftDeleted: isDeleted
        )
    }

    var listDisplayTitle: String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), title.isEmpty == false {
            return title
        }

        let formatted = Self.fallbackDateFormatter.string(from: lastActivityAt)
        return "New chat (\(formatted))"
    }

    private static let fallbackDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMMM HH:mm"
        return formatter
    }()
}

enum ConversationStateCase: String {
    case idle
    case streaming
    case error
}

extension Conversation {
    var displayTitle: String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), title.isEmpty == false {
            return title
        }
        return "New chat"
    }

    var listDisplayTitle: String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), title.isEmpty == false {
            return title
        }

        let formatted = Conversation.fallbackDateFormatter.string(from: lastActivityAt)
        return "New chat (\(formatted))"
    }

    private static let fallbackDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMMM HH:mm"
        return formatter
    }()
}

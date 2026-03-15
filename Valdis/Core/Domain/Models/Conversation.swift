//
//  Conversation.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//

import Foundation
import SwiftData

enum ConversationState: Codable, Equatable, Sendable {
    private enum CodingKeys: CodingKey {
        case caseName
    }

    private enum CaseName: String, Codable {
        case idle
        case streaming
        case error
    }

    case idle
    case streaming
    case error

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
            self = .error
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .idle:
            try container.encode(CaseName.idle, forKey: .caseName)
        case .streaming:
            try container.encode(CaseName.streaming, forKey: .caseName)
        case .error:
            try container.encode(CaseName.error, forKey: .caseName)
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
    var lastAppErrorCodeRaw: String = ""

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
                return .error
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
            case .error:
                stateRaw = ConversationStateCase.error.rawValue
                stateErrorTypeRaw = ""
            }
        }
    }

    var lastAppErrorCode: AppErrorCode? {
        AppErrorCode(stableCode: lastAppErrorCodeRaw)
    }

    init(
        id: UUID = UUID(),
        title: String? = nil,
        createdAt: Date = Date(),
        lastActivityAt: Date = Date(),
        lastErrorMessage: String = "",
        lastAppErrorCode: AppErrorCode? = nil,
        state: ConversationState = .idle,
        isSoftDeleted: Bool = false
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.lastErrorMessage = lastErrorMessage
        self.lastAppErrorCodeRaw = lastAppErrorCode?.stableCode ?? ""
        self.state = state
        self.isSoftDeleted = isSoftDeleted
    }

    func markActivity(at date: Date = Date()) {
        self.lastActivityAt = date
    }
}

struct ConversationSnapshot: Sendable, Identifiable, Equatable, Codable {
    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case createdAt
        case lastActivityAt
        case lastErrorMessage
        case lastAppErrorCode
        case state
        case isDeleted
    }

    let id: UUID
    let title: String?
    let createdAt: Date
    let lastActivityAt: Date
    let lastErrorMessage: String
    let lastAppErrorCode: AppErrorCode?
    let state: ConversationState
    let isDeleted: Bool

    init(
        id: UUID,
        title: String?,
        createdAt: Date,
        lastActivityAt: Date,
        lastErrorMessage: String = "",
        lastAppErrorCode: AppErrorCode? = nil,
        state: ConversationState,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.lastErrorMessage = lastErrorMessage
        self.lastAppErrorCode = lastAppErrorCode
        self.state = state
        self.isDeleted = isDeleted
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        lastActivityAt = try container.decode(Date.self, forKey: .lastActivityAt)
        lastErrorMessage = try container.decodeIfPresent(String.self, forKey: .lastErrorMessage) ?? ""
        let stableCode = try container.decodeIfPresent(String.self, forKey: .lastAppErrorCode)
        lastAppErrorCode = stableCode.flatMap(AppErrorCode.init(stableCode:))
        state = try container.decode(ConversationState.self, forKey: .state)
        isDeleted = try container.decodeIfPresent(Bool.self, forKey: .isDeleted) ?? false
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(lastActivityAt, forKey: .lastActivityAt)
        try container.encode(lastErrorMessage, forKey: .lastErrorMessage)
        try container.encodeIfPresent(lastAppErrorCode?.stableCode, forKey: .lastAppErrorCode)
        try container.encode(state, forKey: .state)
        try container.encode(isDeleted, forKey: .isDeleted)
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
            lastAppErrorCode: self.lastAppErrorCode,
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
            lastAppErrorCode: lastAppErrorCode,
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

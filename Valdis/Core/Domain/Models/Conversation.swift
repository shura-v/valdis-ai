//
//  Conversation.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//

import Foundation
import SwiftData

public enum ConversationState: Codable, Equatable, Sendable {
    private enum CodingKeys: CodingKey {
        case caseName
        case errorMessage
    }

    private enum CaseName: String, Codable {
        case idle
        case sending
        case streaming
        case error
    }

    case idle
    case sending
    case streaming
    case error(String)

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let caseName = try container.decode(CaseName.self, forKey: .caseName)
        switch caseName {
        case .idle:
            self = .idle
        case .sending:
            self = .sending
        case .streaming:
            self = .streaming
        case .error:
            let message = try container.decode(String.self, forKey: .errorMessage)
            self = .error(message)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .idle:
            try container.encode(CaseName.idle, forKey: .caseName)
        case .sending:
            try container.encode(CaseName.sending, forKey: .caseName)
        case .streaming:
            try container.encode(CaseName.streaming, forKey: .caseName)
        case .error(let message):
            try container.encode(CaseName.error, forKey: .caseName)
            try container.encode(message, forKey: .errorMessage)
        }
    }
}

@Model
public final class Conversation {
    public var id: UUID = UUIDGenerator.null
    public var title: String? = nil
    public var createdAt: Date = Date()

    /// Last activity timestamp (UTC). Updated whenever a message arrives.
    public var lastActivityAt: Date = Date()

    /// Indicates whether the conversation has been soft-deleted locally.
    public var isDeleted: Bool = false

    public var stateRaw: String = ConversationStateCase.idle.rawValue
    public var stateErrorMessage: String? = nil

    public var state: ConversationState {
        get {
            guard let stored = ConversationStateCase(rawValue: stateRaw) else { return .idle }
            switch stored {
            case .idle:
                return .idle
            case .sending:
                return .sending
            case .streaming:
                return .streaming
            case .error:
                return .error(stateErrorMessage ?? "Unknown error")
            }
        }
        set {
            switch newValue {
            case .idle:
                stateRaw = ConversationStateCase.idle.rawValue
                stateErrorMessage = nil
            case .sending:
                stateRaw = ConversationStateCase.sending.rawValue
                stateErrorMessage = nil
            case .streaming:
                stateRaw = ConversationStateCase.streaming.rawValue
                stateErrorMessage = nil
            case .error(let message):
                stateRaw = ConversationStateCase.error.rawValue
                stateErrorMessage = message
            }
        }
    }

    public init(
        id: UUID = UUID(),
        title: String? = nil,
        createdAt: Date = Date(),
        lastActivityAt: Date = Date(),
        state: ConversationState = .idle,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.state = state
        self.isDeleted = isDeleted
    }

    public func markActivity(at date: Date = Date()) {
        self.lastActivityAt = date
    }
}

public struct ConversationSnapshot: Sendable, Identifiable, Equatable, Codable {
    public let id: UUID
    public let title: String?
    public let createdAt: Date
    public let lastActivityAt: Date
    public let state: ConversationState
    public let isDeleted: Bool

    public init(
        id: UUID,
        title: String?,
        createdAt: Date,
        lastActivityAt: Date,
        state: ConversationState,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.state = state
        self.isDeleted = isDeleted
    }
}

public extension Conversation {
    func toSnapshot() -> ConversationSnapshot {
        ConversationSnapshot(
            id: self.id,
            title: self.title,
            createdAt: self.createdAt,
            lastActivityAt: self.lastActivityAt,
            state: self.state,
            isDeleted: self.isDeleted
        )
    }
}

public extension ConversationSnapshot {
    func toModel() -> Conversation {
        Conversation(
            id: id,
            title: title,
            createdAt: createdAt,
            lastActivityAt: lastActivityAt,
            state: state,
            isDeleted: isDeleted
        )
    }
}

enum ConversationStateCase: String {
    case idle
    case sending
    case streaming
    case error
}

public extension Conversation {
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
        formatter.locale = .current
        formatter.dateFormat = "d MMMM HH:mm"
        return formatter
    }()
}

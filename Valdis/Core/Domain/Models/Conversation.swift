//
//  Conversation.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//

import Foundation
import SwiftData

public enum ConversationState: Equatable, Sendable {
    case idle
    case streaming
    case error(String)
}

extension ConversationState: Codable {
    private enum CodingKeys: CodingKey {
        case caseName
        case errorMessage
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let caseNameRaw = try container.decode(String.self, forKey: .caseName)
        let caseName = CaseName(rawValue: caseNameRaw) ?? .idle
        let errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage)
        self = ConversationState(caseName: caseName, errorMessage: errorMessage)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let caseName = self.caseName
        try container.encode(caseName.rawValue, forKey: .caseName)
        if let message = errorMessage {
            try container.encode(message, forKey: .errorMessage)
        }
    }
}

@Model
public final class Conversation {
    public var id: UUID = UUID.null
    public var title: String? = nil
    public var createdAt: Date = Date()

    /// Last activity timestamp (UTC). Updated whenever a message arrives.
    public var lastActivityAt: Date = Date()

    public var stateRaw: String = ConversationState.CaseName.idle.rawValue
    public var stateErrorMessage: String? = nil

    public var state: ConversationState {
        get {
            ConversationState(
                caseName: .init(rawValue: stateRaw) ?? .idle,
                errorMessage: stateErrorMessage
            )
        }
        set {
            stateRaw = newValue.caseName.rawValue
            stateErrorMessage = newValue.errorMessage
        }
    }

    public init(
        id: UUID = UUID(),
        title: String? = nil,
        createdAt: Date = Date(),
        lastActivityAt: Date = Date(),
        state: ConversationState = .idle
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.state = state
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
}

public extension Conversation {
    func toSnapshot() -> ConversationSnapshot {
        ConversationSnapshot(
            id: self.id,
            title: self.title,
            createdAt: self.createdAt,
            lastActivityAt: self.lastActivityAt,
            state: self.state
        )
    }
}

public extension ConversationState {
    enum CaseName: String {
        case idle
        case streaming
        case error
    }

    var caseName: CaseName {
        switch self {
        case .idle:
            return .idle
        case .streaming:
            return .streaming
        case .error:
            return .error
        }
    }

    var errorMessage: String? {
        switch self {
        case .error(let message):
            return message
        default:
            return nil
        }
    }

    init(caseName: CaseName, errorMessage: String?) {
        switch caseName {
        case .idle:
            self = .idle
        case .streaming:
            self = .streaming
        case .error:
            self = .error(errorMessage ?? "Unknown error")
        }
    }
}

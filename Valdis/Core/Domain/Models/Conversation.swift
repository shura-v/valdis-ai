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

extension ConversationState: RawRepresentable {
    public init?(rawValue: String) {
        switch rawValue {
        case Storage.idle:
            self = .idle
        case Storage.streaming:
            self = .streaming
        case Storage.error:
            self = .error(Storage.defaultErrorMessage)
        default:
            return nil
        }
    }

    public var rawValue: String {
        switch self {
        case .idle:
            return Storage.idle
        case .streaming:
            return Storage.streaming
        case .error:
            return Storage.error
        }
    }
}

extension ConversationState: Codable {
    private enum CodingKeys: CodingKey {
        case rawValue
        case errorMessage
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawValue = try container.decode(String.self, forKey: .rawValue)
        let errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage)
        self = ConversationState(rawValue: rawValue, errorMessage: errorMessage)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.rawValue, forKey: .rawValue)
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

    public var stateRaw: String = ConversationState.idle.rawValue
    public var stateErrorMessage: String? = nil

    public var state: ConversationState {
        get {
            ConversationState(rawValue: stateRaw, errorMessage: stateErrorMessage)
        }
        set {
            stateRaw = newValue.rawValue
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
    var errorMessage: String? {
        switch self {
        case .error(let message):
            return message
        default:
            return nil
        }
    }

    init(rawValue: String, errorMessage: String?) {
        switch rawValue {
        case Storage.idle:
            self = .idle
        case Storage.streaming:
            self = .streaming
        case Storage.error:
            self = .error(errorMessage ?? Storage.defaultErrorMessage)
        default:
            self = .idle
        }
    }
}

private extension ConversationState {
    enum Storage {
        static let idle = "idle"
        static let streaming = "streaming"
        static let error = "error"
        static let defaultErrorMessage = "Unknown error"
    }
}

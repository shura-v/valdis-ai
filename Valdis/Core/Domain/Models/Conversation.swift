//
//  Conversation.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//

import Foundation
import SwiftData

public enum ConversationState: Codable, Equatable, Sendable {
    public enum Storage {
        public static let idle = "idle"
        public static let streaming = "streaming"
        public static let error = "error"
    }

    private enum CodingKeys: CodingKey {
        case caseName
        case errorMessage
    }

    case idle
    case streaming
    case error(String)

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let caseName = try container.decode(String.self, forKey: .caseName)
        switch caseName {
        case Storage.idle:
            self = .idle
        case Storage.streaming:
            self = .streaming
        case Storage.error:
            let message = try container.decode(String.self, forKey: .errorMessage)
            self = .error(message)
        default:
            self = .idle
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .idle:
            try container.encode(Storage.idle, forKey: .caseName)
        case .streaming:
            try container.encode(Storage.streaming, forKey: .caseName)
        case .error(let message):
            try container.encode(Storage.error, forKey: .caseName)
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

    public var stateRaw: String = ConversationState.Storage.idle
    public var stateErrorMessage: String? = nil

    public var state: ConversationState {
        get {
            ConversationState.fromStorage(caseName: stateRaw, errorMessage: stateErrorMessage)
        }
        set {
            stateRaw = newValue.storageCaseName
            stateErrorMessage = newValue.storageErrorMessage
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

fileprivate extension ConversationState {
    var storageCaseName: String {
        switch self {
        case .idle:
            return Storage.idle
        case .streaming:
            return Storage.streaming
        case .error:
            return Storage.error
        }
    }

    var storageErrorMessage: String? {
        switch self {
        case .error(let message):
            return message
        default:
            return nil
        }
    }

    static func fromStorage(caseName: String, errorMessage: String?) -> ConversationState {
        switch caseName {
        case Storage.idle:
            return .idle
        case Storage.streaming:
            return .streaming
        case Storage.error:
            return .error(errorMessage ?? "Unknown error")
        default:
            return .idle
        }
    }
}

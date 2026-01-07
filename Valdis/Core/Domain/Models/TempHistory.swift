//
//  TempHistory.swift
//  Valdis
//
//  Created by ChatGPT on 2025-11-09.
//

import Foundation
import SwiftData

enum TempPromotionError: Error, Equatable {
    case identifierMismatch(expected: UUID, actual: UUID)
}

@Model
final class TempConversation {
    var id: UUID = IdGenerator.null
    var title: String? = nil
    var createdAt: Date = Date()
    var lastActivityAt: Date = Date()
    var stateRaw: String = ConversationStateCase.idle.rawValue
    var stateErrorTypeRaw: String = ""
    var metadataJSON: Data = Data()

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
        state: ConversationState = .idle
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.state = state
    }
}

extension TempConversation {
    func toSnapshot() -> TempConversationSnapshot {
        TempConversationSnapshot(
            id: id,
            title: title,
            createdAt: createdAt,
            lastActivityAt: lastActivityAt,
            state: state
        )
    }
}


struct TempConversationSnapshot: Sendable, Identifiable, Equatable {
    let id: UUID
    let title: String?
    let createdAt: Date
    let lastActivityAt: Date
    let state: ConversationState

    init(
        id: UUID,
        title: String?,
        createdAt: Date,
        lastActivityAt: Date,
        state: ConversationState
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
        self.state = state
    }
}


extension TempConversationSnapshot {
    func toModel() -> TempConversation {
        TempConversation(
            id: id,
            title: title,
            createdAt: createdAt,
            lastActivityAt: lastActivityAt,
            state: state
        )
    }

    func toConversationSnapshot(isDeleted: Bool = false) -> ConversationSnapshot {
        ConversationSnapshot(
            id: id,
            title: title,
            createdAt: createdAt,
            lastActivityAt: lastActivityAt,
            state: state,
            isDeleted: isDeleted
        )
    }
}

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
@available(*, deprecated, message: "Legacy migration model. Do not use in runtime code.")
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

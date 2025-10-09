//
//  AssistantService+ComposerStore.swift
//  Valdis
//
//  Created by ChatGPT on 2025-09-21.
//

import Combine
import Foundation
import SwiftUI

extension AssistantService {
    @MainActor
    final class ComposerStore: ObservableObject {
        @Published private(set) var isAwaitingResponse: Bool = false
        @Published private(set) var isResponding: Bool = false
        @Published private(set) var canCancel: Bool = false
        @Published private var drafts: [DraftKey: String] = [:]

        func update(
            isAwaitingResponse newAwaitingValue: Bool,
            isStreaming: Bool,
            hasInFlightResponse: Bool
        ) {
            let newIsResponding = newAwaitingValue || isStreaming
            let newCanCancel = newAwaitingValue || isStreaming || hasInFlightResponse

            if isAwaitingResponse != newAwaitingValue {
                isAwaitingResponse = newAwaitingValue
            }
            if isResponding != newIsResponding {
                isResponding = newIsResponding
            }
            if canCancel != newCanCancel {
                canCancel = newCanCancel
            }
        }

        func binding(for conversationId: UUID?) -> Binding<String> {
            Binding(
                get: { [unowned self] in
                    draft(for: conversationId)
                },
                set: { [unowned self] newValue in
                    setDraft(newValue, for: conversationId)
                }
            )
        }

        func draft(for conversationId: UUID?) -> String {
            drafts[key(for: conversationId)] ?? ""
        }

        func clearDraft(for conversationId: UUID?) {
            setDraft("", for: conversationId)
        }

        func setDraft(_ value: String, for conversationId: UUID?) {
            let key = key(for: conversationId)

            if value.isEmpty {
                if drafts[key] != nil {
                    drafts.removeValue(forKey: key)
                }
                return
            }

            if drafts[key] == value { return }
            drafts[key] = value
        }

        private func key(for conversationId: UUID?) -> DraftKey {
            if let conversationId {
                return .existing(conversationId)
            }
            return .newConversation
        }
    }
}

extension AssistantService.ComposerStore {
    enum DraftKey: Hashable {
        case existing(UUID)
        case newConversation
    }
}

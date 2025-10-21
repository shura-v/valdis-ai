import Combine
import Foundation
import SwiftUI

@MainActor
final class ChatComposerDraftStore: ObservableObject {
    @Published private var drafts: [DraftKey: String] = [:]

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

extension ChatComposerDraftStore {
    enum DraftKey: Hashable {
        case existing(UUID)
        case newConversation
    }
}

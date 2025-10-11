//
//  AssistantService+State.swift
//  Valdis
//
//  Created by ChatGPT on 2025-09-21.
//

import Foundation

extension AssistantService {
    /// This service orchestrates realtime interactions for multiple conversations at once,
    /// so every piece of transient state must be scoped per conversation (e.g. stored in maps).
    enum State: Equatable {
        case idle
        case loading
        case error(String)
    }

    enum ConversationListState: Equatable {
        case idle
        case loading
        case error(String)
    }

    struct ConversationSummary: Identifiable, Equatable {
        enum UIState: Equatable {
            case idle
            case sending
            case streaming
            case error(String)
        }

        let id: UUID
        var title: String?
        var createdAt: Date
        var lastActivityAt: Date
        var state: UIState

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
            self.state = Self.mapState(state)
        }

        init(dto: ConversationDTO) {
            self.init(
                id: dto.id,
                title: dto.title,
                createdAt: dto.created_at,
                lastActivityAt: dto.last_activity_at,
                state: dto.state
            )
        }

        /// Возвращает отображаемый заголовок беседы
        var displayTitle: String {
            if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                return title
            }
            return "New chat"
        }

        /// Возвращает заголовок с датой для списка чатов (fallback)
        var listDisplayTitle: String {
            if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                return title
            }

            let formatted = Self.fallbackDateFormatter.string(from: lastActivityAt)
            return "New chat (\(formatted))"
        }

        private static let fallbackDateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = .current
            formatter.dateFormat = "d MMMM HH:mm"
            return formatter
        }()

        private static func mapState(_ state: ConversationState) -> UIState {
            switch state {
            case .idle:
                return .idle
            case .streaming:
                return .streaming
            case .error(let message):
                return .error(message)
            }
        }
    }
}

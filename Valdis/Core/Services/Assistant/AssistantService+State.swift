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
        let id: UUID
        var title: String?
        var createdAt: Date
        var lastActivityAt: Date

        init(id: UUID, title: String?, createdAt: Date, lastActivityAt: Date) {
            self.id = id
            self.title = title
            self.createdAt = createdAt
            self.lastActivityAt = lastActivityAt
        }

        init(dto: ConversationDTO) {
            self.init(
                id: dto.id,
                title: dto.title,
                createdAt: dto.created_at,
                lastActivityAt: dto.last_activity_at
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
    }
}

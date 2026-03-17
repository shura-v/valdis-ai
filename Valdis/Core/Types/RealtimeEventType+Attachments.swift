//
//  RealtimeEvent+Attachments.swift
//  Valdis
//
//  Created by super on 17.03.2026.
//

import Foundation

struct AttachmentUploadAckPayload: Codable, Equatable, Sendable {
    let attachment_id: UUID
}

struct AttachmentSyncPreflightRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.attachmentSyncPreflightRequest

    let request_id: UUID
    let conversation_id: UUID
    let cursor: HistorySyncCursor
    let candidate_attachment_ids: [UUID]

    init(
        request_id: UUID,
        conversation_id: UUID,
        cursor: HistorySyncCursor,
        candidate_attachment_ids: [UUID]
    ) {
        self.request_id = request_id
        self.conversation_id = conversation_id
        self.cursor = cursor
        self.candidate_attachment_ids = candidate_attachment_ids
    }
}

